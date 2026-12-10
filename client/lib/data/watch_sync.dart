/// Keeps one embedded video player in step with the shared Watch room, and
/// tells apart "the room changed, move the player" from "the person used the
/// player's own buttons, change the room".
///
/// It has no clock, player or network of its own: the Watch player feeds it
/// what the room says ([WatchShared]) and what the player reports
/// ([WatchReading]), and carries out what comes back ([WatchSyncResult]).
library;

/// What the room says right now.
class WatchShared {
  final int playId;
  final bool playing;

  /// Where the video should be at this moment.
  final int positionMs;
  final int durationMs;
  final bool live;

  /// Whether this person may play, pause and seek for everyone.
  final bool canControl;

  const WatchShared({
    required this.playId,
    required this.playing,
    required this.positionMs,
    this.durationMs = 0,
    this.live = false,
    this.canControl = true,
  });
}

/// What the player in the page reports.
class WatchReading {
  /// `tick` for the regular report, or the media event that caused it:
  /// `play`, `pause`, `seeked`, `ended`, `ready`.
  final String event;
  final bool paused;
  final int positionMs;
  final int durationMs;
  final bool ended;

  /// An advert is on instead of the video; nothing is compared meanwhile.
  final bool ad;

  const WatchReading({
    this.event = 'tick',
    required this.paused,
    required this.positionMs,
    this.durationMs = 0,
    this.ended = false,
    this.ad = false,
  });
}

/// An order for the player in the page.
class WatchCommand {
  final bool play;

  /// Where to jump first, or null to stay put.
  final int? seekToMs;

  const WatchCommand({required this.play, this.seekToMs});

  @override
  String toString() => 'WatchCommand(play: $play, seekToMs: $seekToMs)';
}

enum WatchIntentKind { play, pause, seek, ended }

/// Something the person did in the player that the room should follow.
class WatchIntent {
  final WatchIntentKind kind;
  final int positionMs;

  const WatchIntent(this.kind, this.positionMs);

  @override
  String toString() => 'WatchIntent(${kind.name}, $positionMs)';
}

class WatchSyncResult {
  final WatchCommand? command;
  final WatchIntent? intent;

  const WatchSyncResult({this.command, this.intent});

  static const none = WatchSyncResult();
}

class WatchSync {
  /// How far a settled player may wander before it is pulled back.
  static const driftToleranceMs = 1500;

  /// How close a player has to land to count as in step again.
  static const settleToleranceMs = 1000;

  /// A jump at least this big inside the player is the person seeking.
  static const userSeekMs = 2000;

  /// How long an order gets to take effect before it is given again. The
  /// wait doubles each time (up to [maxRetryAfterMs]) so a slow connection
  /// is not made to start loading over and over.
  static const retryAfterMs = 1500;
  static const maxRetryAfterMs = 12000;

  int? _playId;
  bool _settled = false;
  int _lastCommandAt = -1 << 40;
  bool _endedSent = false;
  int _attempts = 0;
  bool? _sharedPlaying;
  int _sharedPositionMs = 0;
  int _sharedAt = 0;
  WatchReading? _lastReading;
  int _lastReadingAt = 0;

  /// Whether the player matched the room the last time it was compared.
  bool get settled => _settled;

  bool _agrees(WatchShared shared, WatchReading reading, int toleranceMs) {
    if (reading.paused == shared.playing) return false;
    if (shared.live) return true;
    return (reading.positionMs - shared.positionMs).abs() <= toleranceMs;
  }

  WatchSyncResult _order(WatchCommand command, int nowMs) {
    _settled = false;
    _lastCommandAt = nowMs;
    _attempts += 1;
    return WatchSyncResult(command: command);
  }

  int get _retryWaitMs {
    var wait = retryAfterMs;
    for (var i = 1; i < _attempts && wait < maxRetryAfterMs; i += 1) {
      wait *= 2;
    }
    return wait > maxRetryAfterMs ? maxRetryAfterMs : wait;
  }

  WatchCommand _commandFor(WatchShared shared, WatchReading? reading) {
    final off =
        reading == null ||
        (reading.positionMs - shared.positionMs).abs() > settleToleranceMs ~/ 2;
    return WatchCommand(
      play: shared.playing,
      seekToMs: shared.live || !off ? null : shared.positionMs,
    );
  }

  /// Notes what the room says, so a change in it is not later mistaken for
  /// the person's own doing. Call it before [onReading] whenever the room
  /// may have changed. Returns true when playback itself changed.
  bool noteShared(WatchShared shared, int nowMs) {
    var changed = false;
    if (_playId != shared.playId) {
      _playId = shared.playId;
      _endedSent = false;
      _lastCommandAt = -1 << 40;
      _attempts = 0;
      changed = true;
    } else if (_sharedPlaying != shared.playing) {
      changed = true;
    } else {
      // Where the last known state said the video would be by now.
      final predicted =
          _sharedPositionMs + (shared.playing ? nowMs - _sharedAt : 0);
      if ((predicted - shared.positionMs).abs() > 500 &&
          !(shared.durationMs > 0 && shared.positionMs >= shared.durationMs)) {
        changed = true;
      }
    }
    _sharedPlaying = shared.playing;
    _sharedPositionMs = shared.positionMs;
    _sharedAt = nowMs;
    if (changed) {
      _settled = false;
      // A new instruction from the room is carried out at once.
      _lastCommandAt = -1 << 40;
      _attempts = 0;
    }
    return changed;
  }

  /// The room may have changed. Returns an order when the player has to
  /// follow it now, or null when nothing changed or the player is already
  /// there (as it is when the change came from the player's own buttons).
  WatchCommand? onShared(WatchShared shared, int nowMs) {
    if (!noteShared(shared, nowMs)) return null;
    final last = _lastReading;
    if (last == null || last.ad) return null;
    // Where the player is by now, going by its last report.
    final reading = WatchReading(
      paused: last.paused,
      positionMs: last.positionMs + (last.paused ? 0 : nowMs - _lastReadingAt),
      durationMs: last.durationMs,
    );
    if (_agrees(shared, reading, settleToleranceMs)) {
      _settled = true;
      return null;
    }
    return _order(_commandFor(shared, reading), nowMs).command;
  }

  /// Forgets the last report: the page is loading another video.
  void playerReloading() {
    _lastReading = null;
    _settled = false;
  }

  /// Compares what the player reports with the room.
  WatchSyncResult onReading(
    WatchShared shared,
    WatchReading reading,
    int nowMs,
  ) {
    noteShared(shared, nowMs);
    _lastReading = reading;
    _lastReadingAt = nowMs;
    if (reading.ad) return WatchSyncResult.none;

    if (reading.ended || reading.event == 'ended') {
      if (shared.live || _endedSent) return WatchSyncResult.none;
      // An end that the room does not expect yet (someone else just sought
      // back) is settled by the next order instead.
      final nearEnd =
          shared.durationMs <= 0 ||
          shared.positionMs >= shared.durationMs - 8000;
      if (shared.playing && nearEnd) {
        _endedSent = true;
        return WatchSyncResult(
          intent: WatchIntent(WatchIntentKind.ended, reading.positionMs),
        );
      }
      if (shared.playing) _settled = false;
    }

    if (_agrees(
      shared,
      reading,
      _settled ? driftToleranceMs : settleToleranceMs,
    )) {
      _settled = true;
      _attempts = 0;
      return WatchSyncResult.none;
    }

    if (!_settled) {
      // Still being brought into step: give the order, then wait for it.
      if (nowMs - _lastCommandAt < _retryWaitMs) return WatchSyncResult.none;
      return _order(_commandFor(shared, reading), nowMs);
    }

    // It was in step and now is not, and the room has not changed: either
    // the person used the player's own controls, or the player fell behind.
    final wrongPlayState = reading.paused == shared.playing;
    if (wrongPlayState) {
      if (shared.canControl) {
        return WatchSyncResult(
          intent: WatchIntent(
            reading.paused ? WatchIntentKind.pause : WatchIntentKind.play,
            reading.positionMs,
          ),
        );
      }
      return _order(_commandFor(shared, reading), nowMs);
    }

    final jump = (reading.positionMs - shared.positionMs).abs();
    if (reading.event == 'seeked' && jump >= userSeekMs && shared.canControl) {
      return WatchSyncResult(
        intent: WatchIntent(WatchIntentKind.seek, reading.positionMs),
      );
    }
    return _order(
      WatchCommand(play: shared.playing, seekToMs: shared.positionMs),
      nowMs,
    );
  }
}
