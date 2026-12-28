import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:audioplayers/audioplayers.dart';
import 'package:crypto/crypto.dart' as hashes;
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:convert';

import '../models/dj_model.dart';
import 'api_client.dart';
import 'audio_preferences.dart';
import 'sing_along.dart';

/// The DJ app on the client: what the selected server's DJ room is doing,
/// and the local player that keeps this device in sync with it.
///
/// The backend prepares each song as an MP3 and announces when it starts on
/// the server clock. This controller downloads the file over the same
/// authenticated connection as everything else (so a server's pinned
/// certificate and LAN route apply), plays it from `serverNow - startedAt`,
/// and nudges the player back whenever it drifts. The next songs are
/// downloaded while the current one plays.
///
/// Listening is on whenever the server is open and the DJ is enabled, unless
/// the person turns it off. Volume and that choice are local to this device.
class DjController extends ChangeNotifier {
  static const _volumeKey = 'yappa_dj_volume';
  static const _listeningKey = 'yappa_dj_listening';
  static const _lyricsKey = 'yappa_dj_lyrics';
  static const _lyricsHeightKey = 'yappa_dj_lyrics_height';
  static const defaultLyricsHeight = 260.0;
  static const minLyricsHeight = 110.0;
  static const maxLyricsHeight = 900.0;

  final ApiClient _api;

  DjController({required ApiClient api}) : _api = api;

  ServerDj _info = ServerDj.unavailable;
  DjRoomState _room = DjRoomState.empty;
  String? _serverId;
  String? _baseUrl;
  String? _token;
  void Function(bool listening)? _emitListen;
  bool? _lastSentListen;

  int _clockOffsetMs = 0;
  int _bestRttMs = 1 << 30;
  double _volume = 0.6;
  bool _listeningEnabled = true;
  bool _prefsLoaded = false;

  String? _notice;
  int _noticeSerial = 0;
  String? _playbackProblem;
  int _playlistsRevision = 0;

  AudioPlayer? _player;
  String? _loadedPlayId;
  int? _loadedStartedAt;
  bool _playing = false;
  int _lastSeekAt = 0;
  // In a voice call the music is held much closer to the clock, so people
  // singing along are on the same beat (see sing_along.dart).
  final PlaybackAligner _aligner = PlaybackAligner();
  int _musicDelayMs = 0;
  // Ducking: what is asking for quieter music (a voice in the call, text to
  // speech) and the level each wants, as a share of this device's volume.
  final Map<String, double> _duckRequests = {};
  double _duckGain = 1;
  // The volume the player is at right now; it follows [_volume] in a short
  // fade so a click on the slider never jumps. [_entryGain] fades the music
  // in when this device starts partway through a song.
  double _volumeNow = 0.6;
  double _entryGain = 1;
  Timer? _duckTimer;
  bool _calibrating = false;
  bool _syncing = false;
  bool _syncAgain = false;
  Timer? _syncTimer;
  Timer? _startTimer;
  Timer? _calibrateTimer;
  final Map<String, Future<File?>> _downloads = {};
  final Map<String, Future<Uint8List?>> _artwork = {};
  final Set<String> _failedArtwork = {};
  final Map<String, int> _downloadFailedAt = {};
  final Map<String, String> _downloadErrors = {};
  Directory? _cacheDir;

  bool _showLyrics = true;
  double _lyricsHeight = defaultLyricsHeight;
  DjLyrics? _lyrics;
  String? _lyricsFor;
  bool _lyricsLoading = false;
  Timer? _lyricsRetryTimer;
  // How far the player was from the clock when last measured. Out of a call
  // it may sit up to 600 ms off, which would show in the lyrics.
  int _playerErrorMs = 0;

  ServerDj get info => _info;
  DjRoomState get room => _room;
  double get volume => _volume;
  bool get listeningEnabled => _listeningEnabled;
  String? get notice => _notice;
  int get noticeSerial => _noticeSerial;
  String? get playbackProblem => _playbackProblem;
  int get playlistsRevision => _playlistsRevision;
  bool get attached => _serverId != null;

  /// True while this device should be playing the room.
  bool get shouldListen =>
      _serverId != null && _info.canView && _listeningEnabled;

  /// True when sound is coming out right now.
  bool get audible => shouldListen && _playing;

  /// How far behind the room this device plays, to line the music up with
  /// someone singing in the voice call. Zero most of the time.
  int get musicDelayMs => _musicDelayMs;

  /// True while the music is being held tight to the clock for a call.
  bool get tightSync => _aligner.tight;

  /// Called by sing along. [tight] while this device is in a voice call;
  /// [musicDelayMs] is how much later than the room to play.
  void setVoiceSync({required bool tight, required int musicDelayMs}) {
    final delay = tight ? musicDelayMs.clamp(0, 1500) : 0;
    if (tight == _aligner.tight && delay == _musicDelayMs) return;
    final becameTight = tight && !_aligner.tight;
    _aligner.tight = tight;
    _musicDelayMs = delay;
    _aligner.targetMoved();
    // Move now instead of waiting out the pause between corrections.
    _lastSeekAt = 0;
    if (becameTight) unawaited(_calibrateClock());
    notifyListeners();
    _sync();
  }

  /// Several quick round trips; the fastest gives the best clock reading.
  Future<void> _calibrateClock() async {
    if (_calibrating) return;
    _calibrating = true;
    try {
      for (var i = 0; i < 5 && _aligner.tight && _serverId != null; i += 1) {
        await refreshState();
        await Future<void>.delayed(const Duration(milliseconds: 150));
      }
    } finally {
      _calibrating = false;
    }
  }

  /// Where the player should be in the current song, in milliseconds.
  int _expectedMs(DjNowPlaying current) =>
      serverNow - current.startedAt - _musicDelayMs;

  /// Milliseconds since the epoch on the server's clock.
  int get serverNow => DateTime.now().millisecondsSinceEpoch + _clockOffsetMs;

  /// How far into the current song the room is.
  Duration get position {
    final current = _room.current;
    if (current == null) return Duration.zero;
    final paused = current.pausedAt;
    final ms = (paused ?? serverNow - current.startedAt).clamp(
      0,
      current.durationMs,
    );
    return Duration(milliseconds: ms);
  }

  /// Whether this device shows lyrics.
  bool get showLyrics => _showLyrics;

  /// How tall this device shows the lyrics in the DJ room.
  double get lyricsHeight => _lyricsHeight;

  /// The playing song's lyrics; null while they are looked up or when that
  /// failed.
  DjLyrics? get lyrics => _lyrics;
  bool get lyricsLoading => _lyricsLoading;

  /// Where the lyrics should be: what this device's speakers are playing,
  /// or the room when it is not listening here.
  int get lyricsPositionMs {
    final room = position.inMilliseconds;
    return audible ? room - _musicDelayMs + _playerErrorMs : room;
  }

  @visibleForTesting
  void debugSetInfo(ServerDj info, {DjRoomState? room, DjLyrics? lyrics}) {
    _info = info;
    if (room != null) _room = room;
    if (lyrics != null) _lyrics = lyrics;
    notifyListeners();
  }

  Future<void> loadPreferences() async {
    if (_prefsLoaded) return;
    final prefs = await SharedPreferences.getInstance();
    _volume = (prefs.getDouble(_volumeKey) ?? 0.6).clamp(0.0, 1.0);
    _volumeNow = _volume;
    _listeningEnabled = prefs.getBool(_listeningKey) ?? true;
    _showLyrics = prefs.getBool(_lyricsKey) ?? true;
    _lyricsHeight = (prefs.getDouble(_lyricsHeightKey) ?? defaultLyricsHeight)
        .clamp(minLyricsHeight, maxLyricsHeight);
    _prefsLoaded = true;
  }

  // ---- Server binding ----

  /// Binds to the server whose realtime connection was just opened.
  void attach({
    required String serverId,
    required String baseUrl,
    required String token,
    required void Function(bool listening) emitListen,
  }) {
    if (_serverId != serverId) {
      _info = ServerDj.unavailable;
      _room = DjRoomState.empty;
      _clockOffsetMs = 0;
      _bestRttMs = 1 << 30;
      _aligner.reset();
      _downloads.clear();
      _downloadFailedAt.clear();
      _cacheDir = null;
    }
    _serverId = serverId;
    _baseUrl = baseUrl;
    _token = token;
    _emitListen = emitListen;
    _lastSentListen = null;
    _syncTimer ??= Timer.periodic(const Duration(seconds: 1), (_) => _sync());
    _calibrateTimer ??= Timer.periodic(
      const Duration(seconds: 45),
      (_) => unawaited(refreshState()),
    );
    unawaited(
      loadPreferences().then((_) {
        _updateLyrics();
        notifyListeners();
      }),
    );
  }

  /// Leaves the server: stops the music and forgets the room.
  void detach() {
    _serverId = null;
    _baseUrl = null;
    _token = null;
    _emitListen = null;
    _lastSentListen = null;
    _info = ServerDj.unavailable;
    _room = DjRoomState.empty;
    _syncTimer?.cancel();
    _syncTimer = null;
    _calibrateTimer?.cancel();
    _calibrateTimer = null;
    _startTimer?.cancel();
    _startTimer = null;
    _duckTimer?.cancel();
    _duckTimer = null;
    _duckRequests.clear();
    _duckGain = 1;
    _volumeNow = _volume;
    _entryGain = 1;
    _updateLyrics();
    unawaited(_stopPlayer());
    notifyListeners();
  }

  /// The realtime connection (re)connected. The server forgets listeners
  /// with their sockets, so say again whether this device is listening.
  void handleConnected() {
    _lastSentListen = null;
    // Covers that failed to load while the server was unreachable are
    // forgotten so the next build fetches them again.
    if (_failedArtwork.isNotEmpty) {
      _failedArtwork.forEach(_artwork.remove);
      _failedArtwork.clear();
      notifyListeners();
    }
    unawaited(refreshInfo());
  }

  void _sendListen() {
    final emit = _emitListen;
    if (emit == null) return;
    final value = shouldListen;
    if (_lastSentListen == value) return;
    _lastSentListen = value;
    emit(value);
  }

  Future<Map<String, dynamic>> _request(
    String method,
    String path, {
    Map<String, dynamic>? body,
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final baseUrl = _baseUrl;
    final token = _token;
    if (baseUrl == null || token == null) {
      throw Exception('Open a server to use its DJ.');
    }
    try {
      return await _api.djRequest(
        baseUrl: baseUrl,
        token: token,
        method: method,
        path: path,
        body: body,
        timeout: timeout,
      );
    } on ApiException catch (error) {
      if (error.statusCode == 404 && error.code == null) {
        throw Exception(
          'This server needs a Yappa backend update before it can use the DJ.',
        );
      }
      throw Exception(error.message);
    }
  }

  Future<void> refreshInfo() async {
    final serverId = _serverId;
    if (serverId == null) return;
    ServerDj next;
    try {
      final json = await _request('GET', '/api/dj');
      next = ServerDj.fromJson(Map<String, dynamic>.from(json['dj'] as Map));
    } catch (_) {
      next = ServerDj.unavailable;
    }
    if (_serverId != serverId) return;
    _info = next;
    _sendListen();
    if (next.canView) {
      await refreshState();
    } else {
      _room = DjRoomState.empty;
      unawaited(_stopPlayer());
    }
    _updateLyrics();
    notifyListeners();
  }

  /// Fetches the room over HTTP, which also measures the server clock.
  Future<void> refreshState() async {
    final serverId = _serverId;
    if (serverId == null || !_info.canView) return;
    final sentAt = DateTime.now().millisecondsSinceEpoch;
    try {
      final json = await _request('GET', '/api/dj/state');
      final receivedAt = DateTime.now().millisecondsSinceEpoch;
      if (_serverId != serverId) return;
      final state = DjRoomState.fromJson(
        Map<String, dynamic>.from(json['state'] as Map),
      );
      final rtt = receivedAt - sentAt;
      // The fastest round trip gives the best clock estimate.
      // A reading is off by at most half its round trip, so in a call only
      // one about as fast as the best so far may replace it.
      if (rtt <= _bestRttMs + (_aligner.tight ? 5 : 50)) {
        _bestRttMs = rtt < _bestRttMs ? rtt : _bestRttMs;
        _clockOffsetMs = state.serverTime + rtt ~/ 2 - receivedAt;
      }
      _applyRoom(state);
    } catch (_) {}
  }

  /// A `dj:state` push from the server.
  void handleRealtimeState(Map<String, dynamic> json) {
    if (_serverId == null) return;
    final state = DjRoomState.fromJson(json);
    if (_bestRttMs == 1 << 30 && state.serverTime > 0) {
      _clockOffsetMs = state.serverTime - DateTime.now().millisecondsSinceEpoch;
    }
    _applyRoom(state);
  }

  void handleNotice(String message) {
    _notice = message;
    _noticeSerial += 1;
    notifyListeners();
  }

  void handlePlaylistsChanged() {
    _playlistsRevision += 1;
    notifyListeners();
  }

  void handleSettingsChanged() {
    unawaited(refreshInfo());
  }

  void _applyRoom(DjRoomState state) {
    final previous = _room.current?.playId;
    _room = state;
    if (state.current?.playId != previous) _playbackProblem = null;
    _updateLyrics();
    notifyListeners();
    _sync();
  }

  // ---- Lyrics ----

  Future<void> setShowLyrics(bool value) async {
    _showLyrics = value;
    _updateLyrics();
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_lyricsKey, value);
  }

  /// Resizes the lyrics; [save] once the person lets go.
  Future<void> setLyricsHeight(double value, {bool save = true}) async {
    _lyricsHeight = value.clamp(minLyricsHeight, maxLyricsHeight);
    notifyListeners();
    if (!save) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_lyricsHeightKey, _lyricsHeight);
  }

  /// Fetches the lyrics when the song changed, or forgets them when none are
  /// wanted.
  void _updateLyrics() {
    final wanted = _prefsLoaded && _showLyrics && _info.canView && _info.lyrics
        ? _room.current?.audioKey
        : null;
    if (wanted == _lyricsFor) return;
    _lyricsFor = wanted;
    _lyrics = null;
    _lyricsLoading = wanted != null;
    _lyricsRetryTimer?.cancel();
    _lyricsRetryTimer = null;
    if (wanted != null) unawaited(_loadLyrics(wanted, 1));
  }

  Future<void> _loadLyrics(String audioKey, int attempt) async {
    final serverId = _serverId;
    DjLyrics? found;
    try {
      final json = await _request(
        'GET',
        '/api/dj/lyrics/$audioKey',
        // The server waits up to 20 s for its own lookup.
        timeout: const Duration(seconds: 30),
      );
      found = DjLyrics.tryParse(json['lyrics']);
    } catch (_) {}
    if (_lyricsFor != audioKey || _serverId != serverId) return;
    _lyrics = found;
    if (found == null && attempt < 4) {
      _lyricsRetryTimer = Timer(
        Duration(seconds: 10 * attempt),
        () => unawaited(_loadLyrics(audioKey, attempt + 1)),
      );
    } else {
      _lyricsLoading = false;
    }
    notifyListeners();
  }

  // ---- Local listening ----

  Future<void> setListeningEnabled(bool value) async {
    _listeningEnabled = value;
    notifyListeners();
    _sendListen();
    _sync();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_listeningKey, value);
  }

  Future<void> setVolume(double value) async {
    _volume = value.clamp(0.0, 1.0);
    notifyListeners();
    _startFade();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_volumeKey, _volume);
  }

  // A squared curve feels more even than a linear one.
  double get _playerVolume {
    final level = _volumeNow * _duckGain * _entryGain;
    return level * level;
  }

  // ---- Ducking ----

  /// The music's level right now as a share of this device's volume: 1
  /// normally, lower while speech is being kept clear of it.
  double get duckGain => _duckGain;

  /// Text to speech (or anything else that speaks on this device) calls
  /// this when it starts and stops, and the music drops out of its way if
  /// the person has that switched on. [source] names the caller, so two
  /// kinds of speech do not cancel each other's request.
  void setSpeechPlaying(String source, bool playing) => setDuck(
    'speech:$source',
    playing && YappaAudioPreferences.duckForSpeech
        ? YappaAudioPreferences.duckLevel
        : null,
  );

  /// Asks for the music at [level] (0 to 1) on this device only, or
  /// withdraws the request with null. The lowest level asked for wins.
  /// The change is a short fade, quick down and slower back up.
  void setDuck(String source, double? level) {
    if (level == null) {
      if (_duckRequests.remove(source) == null) return;
    } else {
      final safe = level.clamp(0.0, 1.0);
      if (_duckRequests[source] == safe) return;
      _duckRequests[source] = safe;
    }
    _startFade();
  }

  /// Every volume change on the player goes through one fade.
  void _startFade() {
    _duckTimer ??= Timer.periodic(
      const Duration(milliseconds: _duckStepMs),
      (_) => _stepDuck(),
    );
  }

  /// The volume the player is at right now, on the slider's 0 to 1 scale.
  @visibleForTesting
  double get volumeNow => _volumeNow;

  static const _duckStepMs = 30;
  static const _duckDownMs = 150;
  static const _duckUpMs = 600;
  // The whole slider in this long; a small change is proportionally quicker.
  static const _volumeFadeMs = 300;
  static const _entryFadeMs = 400;

  double get _duckTarget =>
      _duckRequests.values.fold(1.0, (lowest, level) => min(lowest, level));

  void _stepDuck() {
    final target = _duckTarget;
    if (target < _duckGain) {
      _duckGain = max(target, _duckGain - _duckStepMs / _duckDownMs);
    } else {
      _duckGain = min(target, _duckGain + _duckStepMs / _duckUpMs);
    }
    final volumeStep = _duckStepMs / _volumeFadeMs;
    _volumeNow = _volumeNow < _volume
        ? min(_volume, _volumeNow + volumeStep)
        : max(_volume, _volumeNow - volumeStep);
    _entryGain = min(1, _entryGain + _duckStepMs / _entryFadeMs);
    if (_duckGain == target && _volumeNow == _volume && _entryGain == 1) {
      _duckTimer?.cancel();
      _duckTimer = null;
    }
    final player = _player;
    if (player != null && _playing) {
      unawaited(player.setVolume(_playerVolume).catchError((_) {}));
    }
  }

  Future<Directory> _cacheDirectory() async {
    final existing = _cacheDir;
    if (existing != null) return existing;
    final base = await getTemporaryDirectory();
    final serverTag = hashes.sha256
        .convert(utf8.encode(_baseUrl ?? 'none'))
        .toString()
        .substring(0, 16);
    final dir = Directory('${base.path}/yappa-dj/$serverTag');
    await dir.create(recursive: true);
    _cacheDir = dir;
    return dir;
  }

  Future<File?> _ensureDownloaded(String audioKey) {
    final pending = _downloads[audioKey];
    if (pending != null) return pending;
    final failedAt = _downloadFailedAt[audioKey];
    if (failedAt != null &&
        DateTime.now().millisecondsSinceEpoch - failedAt < 3000) {
      return Future.value(null);
    }
    final baseUrl = _baseUrl;
    final token = _token;
    if (baseUrl == null || token == null) return Future.value(null);
    final future = () async {
      final dir = await _cacheDirectory();
      final file = File('${dir.path}/$audioKey.mp3');
      if (await file.exists() && await file.length() > 0) return file;
      await _api.downloadDjAudio(
        baseUrl: baseUrl,
        token: token,
        audioKey: audioKey,
        destination: file,
      );
      return file;
    }();
    final guarded = future
        .then<File?>((file) {
          _downloadErrors.remove(audioKey);
          return file;
        })
        .catchError((Object error) {
          _downloads.remove(audioKey);
          _downloadFailedAt[audioKey] = DateTime.now().millisecondsSinceEpoch;
          _downloadErrors[audioKey] = _describe(error);
          debugPrint('DJ download failed: ${_downloadErrors[audioKey]}');
          return null;
        });
    _downloads[audioKey] = guarded;
    return guarded;
  }

  static String _describe(Object error) {
    if (error is ApiException) {
      final code = error.statusCode;
      return code == null ? error.message : '${error.message} (HTTP $code)';
    }
    return error.toString().replaceFirst(RegExp(r'^Exception: '), '');
  }

  Future<void> _pruneCache(Set<String> keep) async {
    final dir = _cacheDir;
    if (dir == null) return;
    try {
      final files = await dir
          .list()
          .where((entry) => entry is File && entry.path.endsWith('.mp3'))
          .cast<File>()
          .toList();
      files.sort(
        (a, b) => b.statSync().modified.compareTo(a.statSync().modified),
      );
      var kept = 0;
      for (final file in files) {
        final key = file.uri.pathSegments.last.replaceAll('.mp3', '');
        if (keep.contains(key)) continue;
        kept += 1;
        if (kept > 4) {
          _downloads.remove(key);
          await file.delete();
        }
      }
    } catch (_) {}
  }

  AudioPlayer _createPlayer() {
    final player = AudioPlayer(playerId: 'yappa-dj');
    unawaited(player.setReleaseMode(ReleaseMode.stop));
    return player;
  }

  Future<void> _stopPlayer() async {
    _startTimer?.cancel();
    _startTimer = null;
    final player = _player;
    _loadedPlayId = null;
    _loadedStartedAt = null;
    if (_playing) {
      _playing = false;
      notifyListeners();
    }
    if (player == null) return;
    try {
      await player.stop();
    } catch (_) {}
  }

  void _sync() {
    if (_syncing) {
      _syncAgain = true;
      return;
    }
    _syncing = true;
    _syncOnce().whenComplete(() {
      _syncing = false;
      if (_syncAgain) {
        _syncAgain = false;
        _sync();
      }
    });
  }

  Future<void> _syncOnce() async {
    final current = _room.current;
    if (!shouldListen || current == null) {
      await _stopPlayer();
      return;
    }
    final file = await _ensureDownloaded(current.audioKey);
    for (final key in _room.upNext) {
      unawaited(_ensureDownloaded(key));
    }
    if (_room.current?.playId != current.playId || !shouldListen) return;
    if (file == null) {
      final why = _downloadErrors[current.audioKey];
      _setProblem(
        why == null
            ? 'Downloading the song from the server…'
            : 'Could not download the song: $why. Retrying…',
      );
      return;
    }
    const step = Duration(seconds: 15);
    final player = _player ??= _createPlayer();
    try {
      if (_loadedPlayId != current.playId) {
        _playing = false;
        await player.stop().timeout(step);
        await player.setVolume(_playerVolume).timeout(step);
        await player
            .setSource(DeviceFileSource(file.path, mimeType: 'audio/mpeg'))
            .timeout(step);
        _loadedPlayId = current.playId;
        _loadedStartedAt = current.startedAt;
        unawaited(_pruneCache({current.audioKey, ..._room.upNext}));
      }
      // Paused by the owner: hold still at the shared position.
      if (current.pausedAt != null) {
        if (_playing) {
          await player.pause().timeout(step);
          _playing = false;
          notifyListeners();
        }
        _setProblem(null);
        return;
      }
      var expected = _expectedMs(current);
      if (expected >= current.durationMs - 250) {
        await _stopPlayer();
        return;
      }
      if (expected < 0) {
        if (_playing) {
          await player.pause().timeout(step);
          _playing = false;
        }
        _startTimer?.cancel();
        _startTimer = Timer(Duration(milliseconds: -expected), _sync);
        _loadedStartedAt = current.startedAt;
        return;
      }
      final now = DateTime.now().millisecondsSinceEpoch;
      // The owner moved the song (seek, restart or resume): jump right away.
      final moved = _loadedStartedAt != current.startedAt;
      if (!_playing || moved) {
        await _seekTo(player, current, step);
        if (!_playing) {
          // Joining partway through a song fades in; a song starting at
          // its beginning does not, so its first notes are not softened.
          if (expected > 1000) {
            _entryGain = 0;
            await player.setVolume(0).timeout(step);
            _startFade();
          }
          await player.resume().timeout(step);
        }
        _playing = true;
        _loadedStartedAt = current.startedAt;
        _lastSeekAt = DateTime.now().millisecondsSinceEpoch;
        _aligner.targetMoved();
        _setProblem(null);
        notifyListeners();
        return;
      }
      if (now - _lastSeekAt < _aligner.minIntervalMs) return;
      // Reading the position takes a moment; compare it with where the
      // song should have been halfway through the read.
      final before = _expectedMs(current);
      final actual = await player.getCurrentPosition().timeout(step);
      if (actual == null) return;
      expected = (before + _expectedMs(current)) ~/ 2;
      _playerErrorMs = (actual.inMilliseconds - expected).clamp(-1000, 1000);
      if (!_aligner.shouldCorrect(actual.inMilliseconds - expected)) return;
      await _seekTo(player, current, step);
      _lastSeekAt = DateTime.now().millisecondsSinceEpoch;
    } catch (error) {
      _playing = false;
      _loadedPlayId = null;
      _loadedStartedAt = null;
      debugPrint('DJ playback failed: $error');
      _setProblem(
        error is TimeoutException
            ? 'This device\'s audio player did not respond. On Linux, check '
                  'that GStreamer and its MP3 plugin (gst-plugins-good) are '
                  'installed.'
            : 'This device could not play the song: ${_describe(error)}',
      );
      // A stuck player is replaced on the next try.
      final stuck = _player;
      _player = null;
      if (stuck != null) unawaited(stuck.dispose().catchError((_) {}));
    }
  }

  Future<void> _seekTo(
    AudioPlayer player,
    DjNowPlaying current,
    Duration step,
  ) async {
    final target = (_expectedMs(current) + _aligner.seekBiasMs).clamp(
      0,
      current.durationMs,
    );
    await player.seek(Duration(milliseconds: target)).timeout(step);
    _playerErrorMs = 0;
  }

  void _setProblem(String? problem) {
    if (_playbackProblem == problem) return;
    _playbackProblem = problem;
    notifyListeners();
  }

  /// Cover art bytes, fetched once per address through the server.
  Future<Uint8List?> artwork(String url) {
    final cached = _artwork[url];
    if (cached != null) return cached;
    final baseUrl = _baseUrl;
    final token = _token;
    if (baseUrl == null || token == null) return Future.value(null);
    final future = _api
        .downloadDjArtwork(baseUrl: baseUrl, token: token, artworkUrl: url)
        .then<Uint8List?>((bytes) => bytes)
        .catchError((Object _) {
          _failedArtwork.add(url);
          return null;
        });
    if (_artwork.length > 150) _artwork.remove(_artwork.keys.first);
    _artwork[url] = future;
    return future;
  }

  // ---- Room actions ----

  Future<String?> queue(String input) async {
    final json = await _request(
      'POST',
      '/api/dj/queue',
      body: {'input': input},
      timeout: const Duration(seconds: 90),
    );
    final note = json['note']?.toString();
    return note == null || note.isEmpty ? null : note;
  }

  /// Queues a song from history (used by the popular list).
  Future<void> queueFromHistory(String historyId) =>
      _request('POST', '/api/dj/queue', body: {'fromHistoryId': historyId});

  /// The most liked and most played songs on this server lately.
  Future<List<DjTrack>> popular() async {
    final json = await _request('GET', '/api/dj/popular');
    final rows = json['popular'];
    if (rows is! List) return const <DjTrack>[];
    return [
      for (final (index, row) in rows.indexed)
        if (row is Map)
          DjTrack.fromJson({...Map<String, dynamic>.from(row), 'id': '$index'}),
    ];
  }

  /// Sends songs read from Spotify in batches, to the queue or to a server
  /// playlist. Returns how many were added. The server matches each one on
  /// YouTube just before it plays.
  Future<({int added, int skipped})> importTracks(
    List<Map<String, dynamic>> tracks, {
    String? playlistId,
    void Function(int sent, int total)? onProgress,
  }) async {
    const batch = 200;
    var added = 0;
    var skipped = 0;
    final path = playlistId == null
        ? '/api/dj/queue'
        : '/api/dj/playlists/${Uri.encodeComponent(playlistId)}/tracks';
    for (var start = 0; start < tracks.length; start += batch) {
      final chunk = tracks.sublist(start, min(start + batch, tracks.length));
      try {
        final json = await _request(
          'POST',
          path,
          body: {'tracks': chunk},
          timeout: const Duration(seconds: 30),
        );
        added += json['added'] is num ? (json['added'] as num).toInt() : 0;
        skipped += json['skipped'] is num
            ? (json['skipped'] as num).toInt()
            : 0;
      } catch (error) {
        // Stop once the queue is full, but keep what already went in.
        if (added == 0) rethrow;
        skipped += tracks.length - start;
        break;
      }
      onProgress?.call(min(start + batch, tracks.length), tracks.length);
    }
    return (added: added, skipped: skipped);
  }

  Future<List<DjTrack>> search(String query) async {
    final json = await _request(
      'GET',
      '/api/dj/search?q=${Uri.encodeQueryComponent(query)}',
      timeout: const Duration(seconds: 45),
    );
    final results = json['results'];
    if (results is! List) return const <DjTrack>[];
    return [
      for (final (index, item) in results.indexed)
        if (item is Map)
          DjTrack.fromJson({
            ...Map<String, dynamic>.from(item),
            'id': '$index',
          }),
    ];
  }

  Future<void> vote(String vote) =>
      _request('POST', '/api/dj/vote', body: {'vote': vote});

  Future<void> skipVote(bool skip) =>
      _request('POST', '/api/dj/skip-vote', body: {'skip': skip});

  Future<void> skip() => _request('POST', '/api/dj/skip');

  /// Starts the queue when the room is idle (turning listening on first,
  /// because the room only plays while someone listens).
  Future<void> startRoom() async {
    if (!_listeningEnabled) await setListeningEnabled(true);
    await _request('POST', '/api/dj/start');
  }

  /// Owner controls.
  Future<void> setPaused(bool paused) =>
      _request('POST', '/api/dj/pause', body: {'paused': paused});

  Future<void> seekTo(Duration position) => _request(
    'POST',
    '/api/dj/seek',
    body: {'positionMs': position.inMilliseconds},
  );

  Future<void> previous() => _request('POST', '/api/dj/previous');

  Future<void> stopRoom() => _request('POST', '/api/dj/stop');

  Future<void> removeQueueItem(String id) =>
      _request('DELETE', '/api/dj/queue/${Uri.encodeComponent(id)}');

  Future<void> moveQueueItem(String id, int index) => _request(
    'PATCH',
    '/api/dj/queue/${Uri.encodeComponent(id)}',
    body: {'index': index},
  );

  Future<void> clearQueue() => _request('POST', '/api/dj/queue/clear');

  /// Rates a song that already played (`like`, `dislike` or `none`).
  Future<void> rateHistory(String historyId, String vote) =>
      _request('POST', '/api/dj/history/$historyId/vote', body: {'vote': vote});

  Future<List<DjTrack>> history() async {
    final json = await _request('GET', '/api/dj/history');
    final rows = json['history'];
    if (rows is! List) return const <DjTrack>[];
    return [
      for (final row in rows)
        if (row is Map) DjTrack.fromJson(Map<String, dynamic>.from(row)),
    ];
  }

  Future<ServerDj> updateSettings(Map<String, dynamic> patch) async {
    final json = await _request('PATCH', '/api/dj/settings', body: patch);
    _info = ServerDj.fromJson(Map<String, dynamic>.from(json['dj'] as Map));
    _sendListen();
    notifyListeners();
    unawaited(refreshState());
    return _info;
  }

  Future<List<DjPlaylist>> playlists() async {
    final json = await _request('GET', '/api/dj/playlists');
    final rows = json['playlists'];
    if (rows is! List) return const <DjPlaylist>[];
    return [
      for (final row in rows)
        if (row is Map) DjPlaylist.fromJson(Map<String, dynamic>.from(row)),
    ];
  }

  Future<({DjPlaylist playlist, List<DjTrack> tracks})> playlist(
    String id,
  ) async {
    final json = await _request(
      'GET',
      '/api/dj/playlists/${Uri.encodeComponent(id)}',
    );
    final tracks = json['tracks'];
    return (
      playlist: DjPlaylist.fromJson(
        Map<String, dynamic>.from(json['playlist'] as Map),
      ),
      tracks: tracks is List
          ? [
              for (final row in tracks)
                if (row is Map)
                  DjTrack.fromJson(Map<String, dynamic>.from(row)),
            ]
          : const <DjTrack>[],
    );
  }

  Future<DjPlaylist> createPlaylist(String name) async {
    final json = await _request(
      'POST',
      '/api/dj/playlists',
      body: {'name': name},
    );
    return DjPlaylist.fromJson(
      Map<String, dynamic>.from(json['playlist'] as Map),
    );
  }

  Future<void> renamePlaylist(String id, String name) => _request(
    'PATCH',
    '/api/dj/playlists/${Uri.encodeComponent(id)}',
    body: {'name': name},
  );

  Future<void> deletePlaylist(String id) =>
      _request('DELETE', '/api/dj/playlists/${Uri.encodeComponent(id)}');

  /// Adds a typed request, the playing song (`fromCurrent`), or a song from
  /// history to a playlist.
  Future<String?> addToPlaylist(
    String id, {
    String? input,
    bool fromCurrent = false,
    String? fromHistoryId,
  }) async {
    final json = await _request(
      'POST',
      '/api/dj/playlists/${Uri.encodeComponent(id)}/tracks',
      body: {
        'input': ?input,
        if (fromCurrent) 'fromCurrent': true,
        'fromHistoryId': ?fromHistoryId,
      },
      timeout: const Duration(seconds: 90),
    );
    final note = json['note']?.toString();
    return note == null || note.isEmpty ? null : note;
  }

  Future<void> removeFromPlaylist(
    String playlistId,
    String trackId,
  ) => _request(
    'DELETE',
    '/api/dj/playlists/${Uri.encodeComponent(playlistId)}/tracks/${Uri.encodeComponent(trackId)}',
  );

  Future<int> queuePlaylist(String id, {bool shuffle = false}) async {
    final json = await _request(
      'POST',
      '/api/dj/playlists/${Uri.encodeComponent(id)}/queue',
      body: {'shuffle': shuffle},
    );
    return json['added'] is num ? (json['added'] as num).toInt() : 0;
  }

  @override
  void dispose() {
    _syncTimer?.cancel();
    _calibrateTimer?.cancel();
    _startTimer?.cancel();
    _duckTimer?.cancel();
    _lyricsRetryTimer?.cancel();
    final player = _player;
    _player = null;
    if (player != null) unawaited(player.dispose());
    super.dispose();
  }
}
