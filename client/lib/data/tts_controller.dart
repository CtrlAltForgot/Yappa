import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/tts_model.dart';
import 'api_client.dart';

/// Plays one clip file and completes when it has finished.
typedef TtsClipPlayer =
    Future<void> Function(File file, TtsClip clip, double volume);

/// Text to speech for the selected server: what the server offers, this
/// account's voice, and the queue of clips this device plays while it is in
/// a voice channel.
///
/// The server makes the audio. Every device in the call downloads each clip
/// and plays it itself, so nothing is mixed into the call and each person
/// has their own TTS volume.
class TtsController extends ChangeNotifier {
  static const _volumeKey = 'yappa_tts_volume';
  static const _deafenedKey = 'yappa_tts_deafened';

  final ApiClient _api;

  /// The voice channel this device is in right now, or null.
  final String? Function() currentVoiceChannelId;

  /// Called with true when speech starts playing on this device and false
  /// when the queue runs dry (also after errors and stops), so music can
  /// lower itself meanwhile.
  final void Function(bool playing)? onPlayingChanged;

  /// How loud a person is for this device (the volume set by right-clicking
  /// them in a call, up to 1.5), which also scales their TTS.
  final double Function(String userId)? personVolume;

  /// Replaces the audio player in tests.
  @visibleForTesting
  TtsClipPlayer? debugPlayer;

  TtsController({
    required ApiClient api,
    required this.currentVoiceChannelId,
    this.onPlayingChanged,
    this.personVolume,
  }) : _api = api;

  String? _serverId;
  String? _baseUrl;
  String? _token;
  ServerTts _info = ServerTts.unavailable;
  double _volume = 1.0;
  String _currentSpeaker = '';
  bool _deafened = false;
  bool _prefsLoaded = false;
  String? _notice;
  bool _disposed = false;

  final Queue<_QueuedClip> _queue = Queue<_QueuedClip>();
  bool _draining = false;
  bool _playing = false;
  int _generation = 0;
  AudioPlayer? _player;
  AudioPlayer? _previewPlayer;
  Completer<void>? _playback;
  Directory? _cacheDir;

  ServerTts get info => _info;

  /// How loud TTS is on this device, 0 to 1.
  double get volume => _volume;

  /// This device does not play TTS at all.
  bool get deafened => _deafened;

  /// Speech is playing on this device.
  bool get playing => _playing;

  /// The latest thing worth telling the person, such as a failed message.
  String? get notice => _notice;

  void clearNotice() {
    if (_notice == null) return;
    _notice = null;
    notifyListeners();
  }

  @visibleForTesting
  void debugSetInfo(ServerTts info) {
    _info = info;
    notifyListeners();
  }

  Future<void> loadPreferences() async {
    if (_prefsLoaded) return;
    final prefs = await SharedPreferences.getInstance();
    _volume = (prefs.getDouble(_volumeKey) ?? 1.0).clamp(0.0, 1.0);
    _deafened = prefs.getBool(_deafenedKey) ?? false;
    _prefsLoaded = true;
  }

  Future<void> setVolume(double value) async {
    _volume = value.clamp(0.0, 1.0);
    notifyListeners();
    await _player?.setVolume(volumeForSpeaker(_currentSpeaker));
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_volumeKey, _volume);
  }

  Future<void> setDeafened(bool value) async {
    if (_deafened == value) return;
    _deafened = value;
    notifyListeners();
    if (value) await stopPlayback();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_deafenedKey, value);
  }

  // A squared curve feels more even than a linear one.
  double get _playerVolume => _volume * _volume;

  /// The player volume for a clip [userId] spoke: this device's TTS volume
  /// times that person's own volume, at most the player's full volume.
  double volumeForSpeaker(String userId) {
    final person = userId.isEmpty ? 1.0 : (personVolume?.call(userId) ?? 1.0);
    return (_playerVolume * person.clamp(0.0, 1.5)).clamp(0.0, 1.0).toDouble();
  }

  // ---- Server binding ----

  void attach({
    required String serverId,
    required String baseUrl,
    required String token,
  }) {
    if (_serverId != serverId) {
      _info = ServerTts.unavailable;
      _notice = null;
      unawaited(stopPlayback());
    }
    _serverId = serverId;
    _baseUrl = baseUrl;
    _token = token;
    unawaited(loadPreferences().then((_) => refresh()));
  }

  void detach() {
    _serverId = null;
    _baseUrl = null;
    _token = null;
    _info = ServerTts.unavailable;
    unawaited(stopPlayback());
    if (!_disposed) notifyListeners();
  }

  void handleConnected() => unawaited(refresh());

  void handleChanged() => unawaited(refresh());

  void handleNotice(String message) {
    _notice = message;
    notifyListeners();
  }

  Future<Map<String, dynamic>> _request(
    String method,
    String path, {
    Map<String, dynamic>? body,
    Duration timeout = const Duration(seconds: 10),
  }) {
    final baseUrl = _baseUrl;
    final token = _token;
    if (baseUrl == null || token == null) {
      throw ApiException('Not connected to a server.');
    }
    return _api.djRequest(
      baseUrl: baseUrl,
      token: token,
      method: method,
      path: path,
      body: body,
      timeout: timeout,
    );
  }

  void _apply(Map<String, dynamic> response) {
    final tts = response['tts'];
    if (tts is Map) {
      _info = ServerTts.fromJson(Map<String, dynamic>.from(tts));
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> refresh() async {
    final serverId = _serverId;
    if (serverId == null) return;
    try {
      final response = await _request('GET', '/api/tts');
      if (_serverId != serverId) return;
      _apply(response);
    } on ApiException catch (error) {
      if (_serverId != serverId) return;
      // A server from before TTS existed answers 404.
      if (error.statusCode == 404) {
        _info = ServerTts.unavailable;
        if (!_disposed) notifyListeners();
      }
    } catch (_) {}
  }

  // ---- Speaking ----

  /// Whether a message typed in [channelId]'s chat would be read aloud.
  bool willSpeakIn(String channelId) =>
      _info.ready &&
      _info.speak &&
      !_info.muted &&
      currentVoiceChannelId() == channelId;

  /// Asks the server to read [text] to the voice channel this device is in.
  /// Quietly does nothing when TTS would not read it.
  Future<void> speak(
    String text, {
    required String channelId,
    bool hasImage = false,
  }) async {
    if (!willSpeakIn(channelId)) return;
    if (text.trim().isEmpty && !hasImage) return;
    try {
      await _request(
        'POST',
        '/api/tts/speak',
        body: {'text': text, 'channelId': channelId, 'hasImage': hasImage},
      );
    } on ApiException catch (error) {
      _notice = error.statusCode == 429
          ? error.message
          : 'TTS could not read that message.';
      if (!_disposed) notifyListeners();
    } catch (_) {}
  }

  /// Stops what is being read in this device's voice channel, for everyone.
  Future<void> stopForEveryone() async {
    try {
      await _request('POST', '/api/tts/stop');
    } catch (_) {}
  }

  Future<void> setSpeak(bool value) async {
    _apply(await _request('PATCH', '/api/tts/me', body: {'speak': value}));
  }

  /// Chooses this account's voice; null goes back to the server's default.
  Future<void> setVoice(String? key, {int? speaker}) async {
    _apply(
      await _request(
        'PATCH',
        '/api/tts/me',
        body: {'voiceKey': key, if (key != null) 'speaker': speaker},
      ),
    );
  }

  // ---- Custom voices ----

  /// Reads this account's messages in a custom voice; null stops that.
  Future<void> setCustomVoice(String? id) async {
    _apply(await _request('PATCH', '/api/tts/me', body: {'customVoiceId': id}));
  }

  /// Makes a custom voice from a recording. Returns the new voice's id.
  Future<String?> addCustomVoice({
    required String name,
    required Uint8List audio,
  }) async {
    final baseUrl = _baseUrl;
    final token = _token;
    if (baseUrl == null || token == null) {
      throw ApiException('Not connected to a server.');
    }
    final response = await _api.uploadTtsVoice(
      baseUrl: baseUrl,
      token: token,
      name: name,
      audio: audio,
    );
    _apply(response);
    return response['voiceId']?.toString();
  }

  Future<void> renameCustomVoice(String id, String name) async {
    _apply(
      await _request(
        'PATCH',
        '/api/tts/custom-voices/${Uri.encodeComponent(id)}',
        body: {'name': name},
      ),
    );
  }

  /// Asks for a voice to be shared with the server (someone who manages TTS
  /// approves it), or takes it back.
  Future<void> setCustomVoiceShared(String id, bool shared) async {
    _apply(
      await _request(
        'PATCH',
        '/api/tts/custom-voices/${Uri.encodeComponent(id)}',
        body: {'shared': shared},
      ),
    );
  }

  Future<void> removeCustomVoice(String id) async {
    _apply(
      await _request(
        'DELETE',
        '/api/tts/custom-voices/${Uri.encodeComponent(id)}',
      ),
    );
  }

  Future<void> updateCustomSettings(Map<String, dynamic> patch) async {
    _apply(await _request('PATCH', '/api/tts/custom-settings', body: patch));
  }

  /// Plays a sample spoken in a custom voice on this device only.
  Future<void> previewCustomVoice(String id) async {
    final response = await _request(
      'POST',
      '/api/tts/custom-voices/${Uri.encodeComponent(id)}/preview',
      timeout: const Duration(seconds: 60),
    );
    final clip = TtsClip.fromJson({...response, 'id': 'preview'});
    if (clip == null) throw ApiException('The sample could not be played.');
    final file = await _download(clip);
    if (file == null) throw ApiException('The sample could not be downloaded.');
    await _playPreviewFile(file, clip);
  }

  /// Plays the recording a custom voice was made from.
  Future<void> playCustomVoiceRecording(TtsCustomVoice voice) async {
    final baseUrl = _baseUrl;
    final token = _token;
    if (baseUrl == null || token == null) {
      throw ApiException('Not connected to a server.');
    }
    final bytes = await _api.downloadTtsReference(
      baseUrl: baseUrl,
      token: token,
      voiceId: voice.id,
    );
    await playLocalRecording(bytes, seconds: voice.seconds);
  }

  /// Plays WAV [bytes] (a recording just made, for example) on this device.
  Future<void> playLocalRecording(
    Uint8List bytes, {
    double seconds = 20,
  }) async {
    final dir = await _cacheDirectory();
    final file = File(
      '${dir.path}/recording-${DateTime.now().microsecondsSinceEpoch}.wav',
    );
    await file.writeAsBytes(bytes, flush: true);
    await _playPreviewFile(
      file,
      TtsClip(
        id: 'recording',
        channelId: '',
        userId: '',
        audioKey: 'recording',
        mime: 'audio/wav',
        durationMs: (seconds * 1000).round(),
      ),
    );
  }

  Future<void> stopPreview() async {
    try {
      await _previewPlayer?.stop();
    } catch (_) {}
  }

  Future<void> _playPreviewFile(File file, TtsClip clip) async {
    final custom = debugPlayer;
    if (custom != null) return custom(file, clip, _playerVolume);
    final player = _previewPlayer ??= _createPlayer('yappa-tts-preview');
    await player.stop();
    await player.setVolume(_playerVolume);
    await player.play(DeviceFileSource(file.path, mimeType: clip.mime));
    Timer(Duration(milliseconds: clip.durationMs + 5000), () {
      unawaited(file.delete().then((_) {}, onError: (_) {}));
    });
  }

  // ---- Owner actions ----

  Future<void> updateSettings(Map<String, dynamic> patch) async {
    _apply(await _request('PATCH', '/api/tts/settings', body: patch));
  }

  Future<List<TtsCatalogVoice>> loadCatalog() async {
    final response = await _request(
      'GET',
      '/api/tts/catalog',
      timeout: const Duration(seconds: 30),
    );
    final voices = response['voices'];
    if (voices is! List) return const <TtsCatalogVoice>[];
    return voices
        .whereType<Map>()
        .map(
          (entry) => TtsCatalogVoice.fromJson(Map<String, dynamic>.from(entry)),
        )
        .toList(growable: false);
  }

  Future<void> installVoice(String key) async {
    _apply(
      await _request(
        'POST',
        '/api/tts/voices',
        body: {'key': key},
        timeout: const Duration(seconds: 30),
      ),
    );
  }

  Future<void> setVoiceEnabled(String key, bool enabled) async {
    _apply(
      await _request(
        'PATCH',
        '/api/tts/voices/${Uri.encodeComponent(key)}',
        body: {'enabled': enabled},
      ),
    );
  }

  Future<void> removeVoice(String key) async {
    _apply(
      await _request('DELETE', '/api/tts/voices/${Uri.encodeComponent(key)}'),
    );
  }

  // ---- Playback ----

  /// Where clips are kept while they wait to play, in tests.
  @visibleForTesting
  set debugCacheDir(Directory dir) => _cacheDir = dir;

  Future<Directory> _cacheDirectory() async {
    final existing = _cacheDir;
    if (existing != null) return existing;
    final base = await getTemporaryDirectory();
    final dir = Directory('${base.path}/yappa-tts');
    await dir.create(recursive: true);
    _cacheDir = dir;
    return dir;
  }

  Future<File?> _download(TtsClip clip) async {
    final baseUrl = _baseUrl;
    final token = _token;
    if (baseUrl == null || token == null) return null;
    try {
      final bytes = await _api.downloadTtsAudio(
        baseUrl: baseUrl,
        token: token,
        audioKey: clip.audioKey,
      );
      final dir = await _cacheDirectory();
      final file = File('${dir.path}/${clip.audioKey}.${clip.extension}');
      await file.writeAsBytes(bytes, flush: true);
      return file;
    } catch (error) {
      debugPrint('TTS download failed: $error');
      return null;
    }
  }

  /// A clip arrived from the server. Clips play in the order they arrive.
  void handleSpeak(Map<String, dynamic> payload) {
    final clip = TtsClip.fromJson(payload);
    if (clip == null || _deafened) return;
    if (currentVoiceChannelId() != clip.channelId) return;
    if (_queue.length >= 40) return;
    // Download right away so a clip is ready when its turn comes.
    _queue.add(_QueuedClip(clip, _download(clip)));
    unawaited(_drain());
  }

  /// The server said to go quiet in [channelId].
  void handleStop(String channelId) {
    if (channelId.isNotEmpty && currentVoiceChannelId() != channelId) {
      // Not this device's call, but nothing should be playing then either.
    }
    unawaited(stopPlayback());
  }

  void _setPlaying(bool value) {
    if (_playing == value) return;
    _playing = value;
    try {
      onPlayingChanged?.call(value);
    } catch (_) {}
    if (!_disposed) notifyListeners();
  }

  Future<void> _drain() async {
    if (_draining) return;
    _draining = true;
    final generation = _generation;
    try {
      while (_queue.isNotEmpty && generation == _generation) {
        final next = _queue.removeFirst();
        final file = await next.file;
        if (file == null) continue;
        try {
          if (generation != _generation ||
              _deafened ||
              currentVoiceChannelId() != next.clip.channelId) {
            continue;
          }
          _setPlaying(true);
          await _play(file, next.clip);
        } catch (error) {
          debugPrint('TTS playback failed: $error');
        } finally {
          unawaited(file.delete().then((_) {}, onError: (_) {}));
        }
      }
    } finally {
      _draining = false;
      if (generation == _generation) _setPlaying(false);
    }
  }

  Future<void> _play(File file, TtsClip clip) async {
    final custom = debugPlayer;
    _currentSpeaker = clip.userId;
    final volume = volumeForSpeaker(clip.userId);
    if (custom != null) return custom(file, clip, volume);
    final player = _player ??= _createPlayer('yappa-tts');
    final done = Completer<void>();
    _playback = done;
    final finished = player.onPlayerComplete.listen((_) {
      if (!done.isCompleted) done.complete();
    });
    try {
      const step = Duration(seconds: 10);
      await player.stop().timeout(step);
      await player.setVolume(volume).timeout(step);
      await player
          .play(DeviceFileSource(file.path, mimeType: clip.mime))
          .timeout(step);
      // A clip that never reports its end must not block the queue.
      await done.future.timeout(
        Duration(milliseconds: clip.durationMs + 4000),
        onTimeout: () {},
      );
    } finally {
      await finished.cancel();
      if (identical(_playback, done)) _playback = null;
    }
  }

  AudioPlayer _createPlayer(String id) {
    final player = AudioPlayer(playerId: id);
    unawaited(player.setReleaseMode(ReleaseMode.stop));
    return player;
  }

  /// Drops every queued clip and stops the one playing on this device.
  Future<void> stopPlayback() async {
    _generation += 1;
    final dropped = _queue.toList(growable: false);
    _queue.clear();
    for (final entry in dropped) {
      unawaited(
        entry.file.then<void>((file) async {
          try {
            await file?.delete();
          } catch (_) {}
        }),
      );
    }
    final playback = _playback;
    if (playback != null && !playback.isCompleted) playback.complete();
    _setPlaying(false);
    try {
      await _player?.stop().timeout(const Duration(seconds: 5));
    } catch (_) {}
  }

  /// Plays a short sample of [voiceKey] on this device only.
  Future<void> preview(String voiceKey, {int? speaker, String? text}) async {
    final response = await _request(
      'POST',
      '/api/tts/preview',
      body: {'voiceKey': voiceKey, 'speaker': ?speaker, 'text': ?text},
      timeout: const Duration(seconds: 45),
    );
    final clip = TtsClip.fromJson({...response, 'id': 'preview'});
    if (clip == null) throw ApiException('The sample could not be played.');
    final file = await _download(clip);
    if (file == null) throw ApiException('The sample could not be downloaded.');
    await _playPreviewFile(file, clip);
  }

  @override
  void dispose() {
    _disposed = true;
    _generation += 1;
    _queue.clear();
    final playback = _playback;
    if (playback != null && !playback.isCompleted) playback.complete();
    if (_playing) {
      _playing = false;
      try {
        onPlayingChanged?.call(false);
      } catch (_) {}
    }
    unawaited(_player?.dispose());
    unawaited(_previewPlayer?.dispose());
    super.dispose();
  }
}

class _QueuedClip {
  final TtsClip clip;
  final Future<File?> file;

  const _QueuedClip(this.clip, this.file);
}
