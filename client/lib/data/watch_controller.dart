import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/watch_model.dart';
import 'api_client.dart';

/// Sends one request to the selected server's Watch API.
typedef WatchTransport =
    Future<Map<String, dynamic>> Function(
      String method,
      String path, {
      Map<String, dynamic>? body,
    });

/// The Watch app on the client: the shared YouTube room of the selected
/// server.
///
/// The server holds what is on, whether it plays and where it is; this
/// keeps a copy, an estimate of the server's clock, and sends what the
/// person does. The video itself is played by the Watch view. The room is
/// only followed while the view is open ([open] / [close]); the rest of the
/// time just the one-line [activity] for the sidebar arrives.
class WatchController extends ChangeNotifier {
  final ApiClient? _api;
  WatchTransport? _transportOverride;
  final int Function() _clock;

  WatchController({required ApiClient api, int Function()? clock})
    : _api = api,
      _clock = clock ?? _wallClock;

  /// For tests and previews: talk to [transport] instead of a server.
  WatchController.withTransport(
    WatchTransport transport, {
    int Function()? clock,
  }) : _api = null,
       _transportOverride = transport,
       _clock = clock ?? _wallClock,
       _serverId = 'preview';

  static int _wallClock() => DateTime.now().millisecondsSinceEpoch;

  String? _serverId;
  String? _baseUrl;
  String? _token;
  void Function(bool watching, bool observing)? _emitWatching;

  WatchInfo _info = WatchInfo.unavailable;
  WatchActivity _activity = WatchActivity.idle;
  WatchRoomState _room = WatchRoomState.empty;
  bool _open = false;
  bool _joined = false;
  bool _loaded = false;
  int _clockOffsetMs = 0;
  int _bestRttMs = 1 << 30;
  int _localRevision = 0;

  WatchInfo get info => _info;
  WatchActivity get activity => _activity;
  WatchRoomState get room => _room;

  /// Whether the Watch view is showing on this device.
  bool get isOpen => _open;

  /// Whether this device is tuned in to the room, like being in a call:
  /// the video plays here (even with another screen open) and counts as a
  /// viewer. Opening the tab alone only shows the room.
  bool get joined => _joined;

  /// Whether this device wants the room's state pushed to it.
  bool get following => _open || _joined;

  /// False until the room has arrived once since the view opened.
  bool get loaded => _loaded;

  /// Changes whenever playback in [room] changes, from the server or from
  /// something this person just did.
  int get playbackRevision => _localRevision;

  int get serverNow => _clock() + _clockOffsetMs;

  /// Where the video should be right now.
  int get positionMs => _room.positionAt(serverNow);

  /// True while this device is showing a video that is playing, so other
  /// sound (the DJ) can make way.
  bool get audible => _joined && _room.current != null && _room.playing;

  void attach({
    required String serverId,
    required String baseUrl,
    required String token,
    required void Function(bool watching, bool observing) emitWatching,
  }) {
    if (_serverId != serverId) {
      _reset();
      _joined = false;
    }
    _serverId = serverId;
    _baseUrl = baseUrl;
    _token = token;
    _emitWatching = emitWatching;
  }

  void detach() {
    _serverId = null;
    _baseUrl = null;
    _token = null;
    _emitWatching = null;
    _joined = false;
    _reset();
    notifyListeners();
  }

  void _reset() {
    _info = WatchInfo.unavailable;
    _activity = WatchActivity.idle;
    _room = WatchRoomState.empty;
    _loaded = false;
    _clockOffsetMs = 0;
    _bestRttMs = 1 << 30;
  }

  /// The realtime connection is up (again): the server has forgotten that
  /// this device was watching.
  void handleConnected() {
    unawaited(refreshInfo());
    if (following) {
      _tellServer();
      unawaited(refreshState());
    }
  }

  void handleSettingsChanged() => unawaited(refreshInfo());

  void handleActivity(Map<String, dynamic> json) {
    _activity = WatchActivity.fromJson(json);
    notifyListeners();
  }

  void handleRealtimeState(Map<String, dynamic> json) {
    if (!following) return;
    final state = WatchRoomState.fromJson(json);
    // Without a timed round trip yet, the push itself is the best reading
    // of the server's clock.
    if (_bestRttMs == 1 << 30 && state.serverTime > 0) {
      _clockOffsetMs = state.serverTime - _clock();
    }
    _applyRoom(state);
  }

  void _applyRoom(WatchRoomState state) {
    final before = _room;
    _room = state;
    _loaded = true;
    if (before.current?.playId != state.current?.playId ||
        before.playing != state.playing ||
        (before.positionAt(serverNow) - state.positionAt(serverNow)).abs() >
            300) {
      _localRevision += 1;
    }
    notifyListeners();
  }

  Future<Map<String, dynamic>> _request(
    String method,
    String path, {
    Map<String, dynamic>? body,
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final override = _transportOverride;
    if (override != null) return override(method, path, body: body);
    final baseUrl = _baseUrl;
    final token = _token;
    if (baseUrl == null || token == null) {
      throw Exception('Open a server to watch together.');
    }
    try {
      return await _api!.djRequest(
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
          'This server needs a Yappa backend update before it can use Watch.',
        );
      }
      throw Exception(error.message);
    }
  }

  Future<void> refreshInfo() async {
    final serverId = _serverId;
    if (serverId == null) return;
    WatchInfo next;
    var activity = WatchActivity.idle;
    try {
      final json = await _request('GET', '/api/watch');
      next = WatchInfo.fromJson(
        Map<String, dynamic>.from(json['watch'] as Map),
      );
      final line = json['activity'];
      if (line is Map) {
        activity = WatchActivity.fromJson(Map<String, dynamic>.from(line));
      }
    } catch (_) {
      // An older backend has no Watch app; the tab stays hidden.
      next = WatchInfo.unavailable;
    }
    if (_serverId != serverId) return;
    _info = next;
    _activity = activity;
    notifyListeners();
  }

  /// Fetches the room and, from the round trip, the server's clock.
  Future<void> refreshState() async {
    final serverId = _serverId;
    if (serverId == null || !_info.canView) return;
    try {
      final sentAt = _clock();
      final json = await _request('GET', '/api/watch/state');
      final receivedAt = _clock();
      if (_serverId != serverId) return;
      final state = WatchRoomState.fromJson(
        Map<String, dynamic>.from(json['state'] as Map),
      );
      final rtt = receivedAt - sentAt;
      if (state.serverTime > 0 && rtt <= _bestRttMs) {
        _bestRttMs = rtt;
        _clockOffsetMs = state.serverTime + rtt ~/ 2 - receivedAt;
      }
      // A push that arrived while this was in flight is newer.
      if (state.revision >= _room.revision || !_loaded) _applyRoom(state);
    } catch (_) {}
  }

  void _tellServer() => _emitWatching?.call(_joined, _open && !_joined);

  /// The Watch view came on screen: the room shows, nothing plays yet.
  void open() {
    if (_open) return;
    final wasFollowing = following;
    _open = true;
    _tellServer();
    if (!wasFollowing) unawaited(refreshState());
    notifyListeners();
  }

  /// The Watch view left the screen. A device that joined keeps playing.
  void close() {
    if (!_open) return;
    _open = false;
    if (!following) _loaded = false;
    _tellServer();
    notifyListeners();
  }

  /// Tune in: the video plays on this device until [leave], on any screen.
  void join() {
    if (_joined || _serverId == null || !_info.canView) return;
    final wasFollowing = following;
    _joined = true;
    _tellServer();
    if (!wasFollowing) unawaited(refreshState());
    notifyListeners();
  }

  /// Tune out: the video stops on this device.
  void leave() {
    if (!_joined) return;
    _joined = false;
    if (!following) _loaded = false;
    _tellServer();
    notifyListeners();
  }

  // -- what the person does. The room changes here at once so the player
  // and the buttons answer immediately; the server's answer follows.

  void _applyLocal({bool? playing, int? positionMs}) {
    if (_room.current == null) return;
    final now = serverNow;
    _room = _room.copyWith(
      playing: playing ?? _room.playing,
      positionMs: positionMs ?? _room.positionAt(now),
      anchorAt: now,
    );
    _localRevision += 1;
    notifyListeners();
  }

  Future<String?> _act(
    String path, {
    Map<String, dynamic>? body,
    String method = 'POST',
  }) async {
    try {
      await _request(method, path, body: body ?? const {});
      return null;
    } catch (error) {
      // Whatever was shown early is replaced by what the server says.
      unawaited(refreshState());
      return _message(error);
    }
  }

  static String _message(Object error) =>
      error.toString().replaceFirst(RegExp(r'^Exception: '), '');

  /// Each returns null when it worked, or what to tell the person.
  Future<String?> play({int? positionMs}) {
    join();
    final current = _room.current;
    final finished =
        current != null &&
        current.video.durationMs > 0 &&
        this.positionMs >= current.video.durationMs - 500;
    _applyLocal(playing: true, positionMs: finished ? 0 : positionMs);
    return _act(
      '/api/watch/play',
      body: {if (positionMs != null && !finished) 'positionMs': positionMs},
    );
  }

  Future<String?> pause({int? positionMs}) {
    _applyLocal(playing: false, positionMs: positionMs);
    return _act(
      '/api/watch/pause',
      body: {'positionMs': positionMs ?? this.positionMs},
    );
  }

  Future<String?> seek(int positionMs) {
    final duration = _room.current?.video.durationMs ?? 0;
    final target = positionMs < 0
        ? 0
        : (duration > 0 && positionMs > duration ? duration : positionMs);
    _applyLocal(positionMs: target);
    return _act('/api/watch/seek', body: {'positionMs': target});
  }

  Future<String?> skip() => _act('/api/watch/skip');

  Future<String?> playQueued(int id) => _act('/api/watch/queue/$id/play');

  Future<String?> removeQueued(int id) =>
      _act('/api/watch/queue/$id', method: 'DELETE');

  Future<String?> moveQueued(int id, int toIndex) =>
      _act('/api/watch/queue/$id', method: 'PATCH', body: {'toIndex': toIndex});

  Future<String?> clearQueue() => _act('/api/watch/queue/clear');

  /// Adds a pasted YouTube link (a video or a playlist).
  Future<String?> addLink(String input) {
    var link = input.trim();
    if (!RegExp(r'^https?://', caseSensitive: false).hasMatch(link) &&
        link.contains('/')) {
      link = 'https://$link';
    }
    return _add({'input': link});
  }

  /// Adds a search result.
  Future<String?> addVideo(String videoId) => _add({'videoId': videoId});

  Future<String?> _add(Map<String, dynamic> body) async {
    // Whoever starts an empty room wants to see it.
    if (_room.current == null) join();
    try {
      // Looking a video up can take the server a few seconds.
      await _request(
        'POST',
        '/api/watch/queue',
        body: body,
        timeout: const Duration(seconds: 45),
      );
      return null;
    } catch (error) {
      return _message(error);
    }
  }

  Future<List<WatchVideo>> search(String query) async {
    final json = await _request(
      'GET',
      '/api/watch/search?q=${Uri.encodeQueryComponent(query.trim())}',
      timeout: const Duration(seconds: 45),
    );
    final results = json['results'];
    return results is List
        ? results
              .whereType<Map>()
              .map(
                (item) => WatchVideo.fromJson(Map<String, dynamic>.from(item)),
              )
              .toList()
        : const [];
  }

  /// From the player, not the person: the video reached its end.
  void reportEnded(int playId) {
    unawaited(_act('/api/watch/ended', body: {'playId': playId}));
  }

  /// From the player: how long a video with no known length is.
  void reportDuration(int playId, int durationMs) {
    final current = _room.current;
    if (current == null || current.playId != playId) return;
    if (current.video.durationMs > 0 || current.video.live) return;
    _room = _room.copyWith(current: current.withDuration(durationMs));
    notifyListeners();
    unawaited(
      _act(
        '/api/watch/duration',
        body: {'playId': playId, 'durationMs': durationMs},
      ),
    );
  }

  Future<WatchInfo> updateSettings(Map<String, dynamic> patch) async {
    final json = await _request('PATCH', '/api/watch/settings', body: patch);
    _info = WatchInfo.fromJson(Map<String, dynamic>.from(json['watch'] as Map));
    notifyListeners();
    return _info;
  }

  /// Whether text in the add box is a link (added as it is) or words (which
  /// are searched for).
  static bool looksLikeLink(String input) {
    final text = input.trim();
    return RegExp(r'^https?://', caseSensitive: false).hasMatch(text) ||
        RegExp(
          r'^(www\.|m\.|music\.)?(youtube\.com|youtu\.be)/',
        ).hasMatch(text);
  }
}
