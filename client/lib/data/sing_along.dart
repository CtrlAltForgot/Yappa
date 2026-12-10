import 'dart:async';
import 'dart:convert';
import 'dart:math';

/// Sing along: keeps DJ music and voice as close together as a network
/// allows while people are in a voice deck with the DJ playing. Nothing to
/// switch on.
///
/// Two things happen:
///
/// 1. Everyone's music is held tightly to the server clock (see
///    `DjController.setVoiceSync`), so people singing to their own speakers
///    are singing to the same beat.
/// 2. When one person is singing, every other device plays its music later
///    by the time that person's voice takes to arrive, so the voice lands on
///    the beat. The singer's own music does not move.
///
/// The second step has a hard limit that no setting removes: voice takes
/// time to travel, so only one direction can be exact. The person the room
/// is lined up to hears everyone else late by about two trips.
///
/// This file holds the parts that need no audio or network: who counts as
/// the singer, how long their voice takes, and when the music should move.

/// How long, in milliseconds, a voice spends between the singer's
/// microphone and the media server, apart from the network trip: capture
/// buffering and one 20 ms Opus frame. A typical figure; devices differ,
/// which is what the fine-tune setting is for.
const double singCaptureMs = 30;

/// How long a decoded voice takes to leave the speakers beyond the jitter
/// buffer, in milliseconds. Also a typical figure.
const double singPlayoutMs = 25;

/// The topic of the LiveKit data messages that carry each device's sending
/// delay to the others in the call.
const String singDelayTopic = 'yappa.sing.delay';

/// The longest music shift that is ever applied.
const int singMaxDelayMs = 1500;

String encodeSingDelay(int sendDelayMs) =>
    jsonEncode({'v': 1, 'sendDelayMs': sendDelayMs});

/// Reads a sending delay another device published. Null when it is not one.
int? decodeSingDelay(List<int> data) {
  if (data.length > 200) return null;
  try {
    final decoded = jsonDecode(utf8.decode(data));
    if (decoded is! Map || decoded['v'] != 1) return null;
    final value = decoded['sendDelayMs'];
    if (value is! num || !value.isFinite) return null;
    return value.round().clamp(0, singMaxDelayMs);
  } catch (_) {
    return null;
  }
}

/// What WebRTC's statistics say about one audio stream.
class VoicePathStats {
  /// Round trip to the media server in milliseconds, when reported.
  final double? roundTripMs;

  /// Running totals from `inbound-rtp`: seconds of jitter buffer delay and
  /// the number of samples that left the buffer.
  final double? jitterBufferDelaySeconds;
  final double? jitterBufferEmittedCount;

  const VoicePathStats({
    this.roundTripMs,
    this.jitterBufferDelaySeconds,
    this.jitterBufferEmittedCount,
  });

  /// Picks the figures out of a WebRTC stats report, given as
  /// `(type, values)` pairs.
  factory VoicePathStats.fromReports(
    Iterable<({String type, Map<dynamic, dynamic> values})> reports,
  ) {
    double? number(Object? value) {
      if (value is num) return value.toDouble();
      if (value is String) return double.tryParse(value);
      return null;
    }

    double? pairRtt;
    double? fallbackPairRtt;
    double? remoteRtt;
    double? delay;
    double? emitted;
    for (final report in reports) {
      final values = report.values;
      switch (report.type) {
        case 'candidate-pair':
          final rtt = number(values['currentRoundTripTime']);
          if (rtt == null || rtt <= 0) break;
          final selected =
              values['nominated'] == true ||
              values['nominated'] == 'true' ||
              values['selected'] == true ||
              values['state'] == 'succeeded';
          if (selected) {
            pairRtt = pairRtt == null ? rtt : min(pairRtt, rtt);
          } else {
            fallbackPairRtt ??= rtt;
          }
        case 'remote-inbound-rtp':
          final rtt = number(values['roundTripTime']);
          if (rtt != null && rtt > 0) remoteRtt = rtt;
        case 'inbound-rtp':
          final kind = values['kind'] ?? values['mediaType'];
          if (kind != null && kind != 'audio') break;
          delay = number(values['jitterBufferDelay']) ?? delay;
          emitted = number(values['jitterBufferEmittedCount']) ?? emitted;
      }
    }
    final rtt = pairRtt ?? remoteRtt ?? fallbackPairRtt;
    return VoicePathStats(
      roundTripMs: rtt == null ? null : rtt * 1000,
      jitterBufferDelaySeconds: delay,
      jitterBufferEmittedCount: emitted,
    );
  }

  /// The average time audio waited in the jitter buffer since [earlier], in
  /// milliseconds. Null when nothing played in between.
  double? jitterBufferMsSince(VoicePathStats? earlier) {
    final delay = jitterBufferDelaySeconds;
    final emitted = jitterBufferEmittedCount;
    if (delay == null || emitted == null) return null;
    final delayBefore = earlier?.jitterBufferDelaySeconds ?? 0;
    final emittedBefore = earlier?.jitterBufferEmittedCount ?? 0;
    final samples = emitted - emittedBefore;
    if (samples <= 0 || delay < delayBefore) return null;
    return (delay - delayBefore) / samples * 1000;
  }
}

/// This device's share of a singer's delay: the trip down from the media
/// server, the jitter buffer and the speakers.
double receiveDelayMs({double? roundTripMs, double? jitterBufferMs}) =>
    (roundTripMs ?? 40) / 2 + (jitterBufferMs ?? 60) + singPlayoutMs;

/// The share only the sending device can measure: microphone, encoder and
/// the trip up to the media server.
double sendDelayMs({double? roundTripMs}) =>
    singCaptureMs + (roundTripMs ?? 40) / 2;

/// Decides who the room is singing along with.
///
/// Fed a few times a second with who is making sound. Someone becomes the
/// singer after holding a voice for most of [window]; talking in short
/// bursts does not count. When two people start together the lower id wins,
/// so every device picks the same person. The singer stays the singer until
/// they have been quiet for [releaseAfter], because moving the music is
/// audible and should be rare.
class SingerTracker {
  final Duration window;
  final Duration releaseAfter;
  final double startFraction;

  SingerTracker({
    this.window = const Duration(seconds: 3),
    this.releaseAfter = const Duration(seconds: 12),
    this.startFraction = 0.7,
  });

  final Map<String, List<({int at, bool on})>> _history = {};
  String? _singer;
  int _singerLastHeardAt = 0;

  String? get singer => _singer;

  void reset() {
    _history.clear();
    _singer = null;
  }

  /// [voicing] is everyone making sound right now, this device included
  /// under [localId]. Returns the singer, which may be [localId], or null.
  String? update({
    required int nowMs,
    required Set<String> voicing,
    required Set<String> present,
  }) {
    final cutoff = nowMs - window.inMilliseconds;
    _history.removeWhere((id, _) => !present.contains(id));
    for (final id in present) {
      final samples = _history.putIfAbsent(id, () => []);
      samples.add((at: nowMs, on: voicing.contains(id)));
      samples.removeWhere((sample) => sample.at < cutoff);
    }

    final current = _singer;
    if (current != null) {
      if (!present.contains(current)) {
        _singer = null;
      } else {
        if (voicing.contains(current)) _singerLastHeardAt = nowMs;
        if (nowMs - _singerLastHeardAt >= releaseAfter.inMilliseconds) {
          _singer = null;
        }
      }
    }
    if (_singer != null) return _singer;

    final candidates = <String>[
      for (final id in present)
        if (_sustained(id, nowMs)) id,
    ]..sort();
    if (candidates.isEmpty) return null;
    _singer = candidates.first;
    _singerLastHeardAt = nowMs;
    return _singer;
  }

  bool _sustained(String id, int nowMs) {
    final samples = _history[id];
    if (samples == null || samples.length < 4) return false;
    // Needs most of a full window of history, not just a loud first second.
    if (nowMs - samples.first.at < window.inMilliseconds * 0.8) return false;
    final on = samples.where((sample) => sample.on).length;
    return on / samples.length >= startFraction;
  }
}

/// Smooths the measured delay and decides when the music should move.
///
/// Measurements wobble by a few milliseconds each time; every move of the
/// music is a small audible skip. So the applied value follows the median
/// of recent measurements and only changes when that is off by more than
/// [deadbandMs].
class MusicDelaySmoother {
  final int deadbandMs;
  final int samples;

  MusicDelaySmoother({this.deadbandMs = 30, this.samples = 5});

  final List<double> _recent = [];
  int _applied = 0;

  int get applied => _applied;

  void reset() {
    _recent.clear();
    _applied = 0;
  }

  /// Adds a measurement and returns the delay to apply.
  int add(double measuredMs) {
    _recent.add(measuredMs);
    if (_recent.length > samples) _recent.removeAt(0);
    final sorted = [..._recent]..sort();
    final median = sorted[sorted.length ~/ 2];
    final target = median.round().clamp(0, singMaxDelayMs);
    if (_applied == 0 || (target - _applied).abs() > deadbandMs) {
      _applied = target;
    }
    return _applied;
  }
}

/// What the coordinator needs from the voice call.
abstract class SingAlongVoice {
  /// This device's user id in the call, or null when not in one.
  String? get localId;

  /// Everyone else in the call.
  Set<String> get remoteIds;

  /// Everyone making sound right now, this device included.
  Set<String> get voicingIds;

  /// Round trip to the media server for what this device sends.
  Future<double?> measureUplinkRoundTripMs();

  /// This device's share of [peerId]'s delay ([receiveDelayMs]), or null
  /// when their voice is not arriving.
  Future<double?> measureReceiveDelayMs(String peerId);

  /// The sending delay [peerId] last published, if any.
  int? publishedSendDelayMs(String peerId);

  Future<void> publishSendDelayMs(int value);
}

/// Runs sing along while a call and the DJ are both live: watches for a
/// singer, measures their delay and tells the player how far to shift.
class SingAlongCoordinator {
  final SingAlongVoice voice;

  /// Called with whether the music must hold tight to the clock and how
  /// far to shift it.
  final void Function({required bool tight, required int musicDelayMs}) apply;

  /// Extra shift chosen by the person, in milliseconds (may be negative).
  final int Function() fineTuneMs;

  /// False when the person switched lining up off; the music then stays
  /// tight to the clock but never shifts.
  final bool Function() followSinger;

  /// Called with the level the music should drop to while someone in the
  /// call is talking, or null when it should come back.
  final void Function(double? level)? duck;

  /// The level to duck to (0 to 1), or null when the person switched
  /// ducking for voices off.
  final double? Function()? duckLevel;

  /// Whether other people's voices duck the music. Yes when left out.
  final bool Function()? duckForOthers;

  /// Whether this person's own voice ducks their music, for people who
  /// cannot talk and listen at once. No when left out.
  final bool Function()? duckForOwnVoice;

  /// True while this device's microphone hears its person talking in the
  /// call. Quicker than the media server's speaking flag, which is used as
  /// well.
  final bool Function()? localTalking;

  /// Called when this device starts or stops being the singer, so noise
  /// suppression can ease off a voice it would treat as noise.
  final void Function(bool singing)? localSinging;

  final int Function() _now;

  SingAlongCoordinator({
    required this.voice,
    required this.apply,
    required this.fineTuneMs,
    required this.followSinger,
    this.duck,
    this.duckLevel,
    this.duckForOthers,
    this.duckForOwnVoice,
    this.localTalking,
    this.localSinging,
    int Function()? now,
  }) : _now = now ?? (() => DateTime.now().millisecondsSinceEpoch);

  static const _tick = Duration(milliseconds: 125);

  /// How long the music stays down after the last word, so it does not
  /// pump up and down between words.
  static const _duckHoldMs = 700;
  static const _measureEveryMs = 2000;
  static const _publishEveryMs = 5000;

  final SingerTracker _tracker = SingerTracker();
  final MusicDelaySmoother _smoother = MusicDelaySmoother();
  Timer? _timer;
  bool _active = false;
  bool _measuring = false;
  int _lastMeasuredAt = 0;
  int _lastPublishedAt = 0;
  String? _singer;
  int _musicDelayMs = 0;
  int _lastTalkAt = 0;
  double? _ducked;

  /// Who the music is lined up to, or null. This device's own id when it
  /// is the singer.
  String? get singerId => _singer;

  int get musicDelayMs => _musicDelayMs;

  /// [active] is true while this device is in a call and playing the DJ.
  void setActive(bool active) {
    if (active == _active) return;
    _active = active;
    _timer?.cancel();
    _timer = null;
    _tracker.reset();
    _smoother.reset();
    if (_singer != null && _singer == voice.localId) localSinging?.call(false);
    _singer = null;
    _musicDelayMs = 0;
    _lastPublishedAt = 0;
    _lastMeasuredAt = 0;
    _lastTalkAt = 0;
    _setDuck(null);
    if (active) {
      _timer = Timer.periodic(_tick, (_) => unawaited(tick()));
    }
    apply(tight: active, musicDelayMs: 0);
  }

  /// One step. Public so tests can drive it without a timer.
  Future<void> tick() async {
    if (!_active) return;
    final localId = voice.localId;
    if (localId == null) return;
    final now = _now();
    final remotes = voice.remoteIds;
    final voicing = voice.voicingIds;
    final singer = _tracker.update(
      nowMs: now,
      voicing: voicing,
      present: {localId, ...remotes},
    );
    _updateDuck(now, voicing, localId, singer);

    if (now - _lastPublishedAt >= _publishEveryMs) {
      _lastPublishedAt = now;
      unawaited(_publish());
    }

    if (singer != _singer) {
      if ((singer == localId) != (_singer == localId)) {
        localSinging?.call(singer == localId);
      }
      _singer = singer;
      _smoother.reset();
      _lastMeasuredAt = 0;
    }
    if (singer == null || singer == localId || !followSinger()) {
      _set(0);
      return;
    }
    if (_measuring || now - _lastMeasuredAt < _measureEveryMs) return;
    _measuring = true;
    _lastMeasuredAt = now;
    try {
      final receive = await voice.measureReceiveDelayMs(singer);
      if (!_active || _singer != singer || receive == null) return;
      final send =
          voice.publishedSendDelayMs(singer)?.toDouble() ?? sendDelayMs();
      final smoothed = _smoother.add(send + receive);
      _set((smoothed + fineTuneMs()).clamp(0, singMaxDelayMs));
    } catch (_) {
      // A failed reading keeps the last shift.
    } finally {
      _measuring = false;
    }
  }

  Future<void> _publish() async {
    try {
      final rtt = await voice.measureUplinkRoundTripMs();
      if (!_active) return;
      // Sent every time, changed or not: people join mid-call and these
      // messages are not kept for them.
      await voice.publishSendDelayMs(sendDelayMs(roundTripMs: rtt).round());
    } catch (_) {}
  }

  /// Lowers the music while someone else in the call is making sound. A
  /// person's own voice only ducks their own music when they ask for that. For someone the room
  /// is singing along with, the music only drops halfway, so a singer is
  /// clear without the song disappearing under them.
  void _updateDuck(
    int now,
    Set<String> voicing,
    String localId,
    String? singer,
  ) {
    final level = duckLevel?.call();
    if (level == null) {
      _setDuck(null);
      return;
    }
    final others = duckForOthers?.call() ?? true
        ? voicing.where((id) => id != localId).toSet()
        : const <String>{};
    // Someone singing needs to hear the song, so once this person is the
    // singer their own voice stops ducking it.
    final me =
        (duckForOwnVoice?.call() ?? false) &&
        singer != localId &&
        (voicing.contains(localId) || (localTalking?.call() ?? false));
    if (others.isNotEmpty || me) _lastTalkAt = now;
    if (now - _lastTalkAt >= _duckHoldMs) {
      _setDuck(null);
      return;
    }
    // While holding after the last word, keep the level as it was.
    if (others.isEmpty && !me) return;
    final onlySinger =
        !me && singer != null && others.every((id) => id == singer);
    _setDuck(onlySinger ? (1 + level) / 2 : level);
  }

  void _setDuck(double? level) {
    if (level == _ducked) return;
    _ducked = level;
    duck?.call(level);
  }

  void _set(int musicDelayMs) {
    if (musicDelayMs == _musicDelayMs) return;
    _musicDelayMs = musicDelayMs;
    apply(tight: true, musicDelayMs: musicDelayMs);
  }

  void dispose() {
    _timer?.cancel();
    _timer = null;
    _active = false;
  }
}

/// Decides when a music player that has wandered from where it should be
/// is moved back, and where to aim.
///
/// Out of a call the player may be 600 ms off before it is touched, which
/// nobody notices. In a call it is held to 35 ms. A seek rarely lands
/// exactly where asked and takes time, so the aligner learns by how much
/// this player misses ([seekBiasMs]) and aims off by that. A player that
/// still cannot be placed precisely would skip again and again, so after
/// five misses in a row the tolerance doubles, up to the relaxed one.
class PlaybackAligner {
  static const relaxedToleranceMs = 600;
  static const tightToleranceMs = 35;

  bool _tight = false;
  int _floorMs = tightToleranceMs;
  int _seekBiasMs = 0;
  int _missesInARow = 0;
  // True when the last thing that moved the player was a correction, so
  // the next error measures how far that correction missed.
  bool _correctionPending = false;

  bool get tight => _tight;
  set tight(bool value) {
    if (value == _tight) return;
    _tight = value;
    targetMoved();
  }

  int get toleranceMs => _tight ? _floorMs : relaxedToleranceMs;

  /// Added to the position a seek asks for.
  int get seekBiasMs => _tight ? _seekBiasMs : 0;

  /// The pause between corrections, in milliseconds.
  int get minIntervalMs => _tight ? 1500 : 3000;

  /// Forget what was learned (another server, another player).
  void reset() {
    _floorMs = tightToleranceMs;
    _seekBiasMs = 0;
    targetMoved();
  }

  /// The place to play from changed for a reason other than a correction.
  void targetMoved() {
    _missesInARow = 0;
    _correctionPending = false;
  }

  /// [errorMs] is the player's position minus where it should be. Returns
  /// true when the player should be moved now.
  bool shouldCorrect(int errorMs) {
    if (errorMs.abs() <= toleranceMs) {
      _missesInARow = 0;
      _correctionPending = false;
      return false;
    }
    if (_tight) {
      if (_correctionPending && errorMs.abs() < relaxedToleranceMs) {
        _seekBiasMs = (_seekBiasMs - (errorMs * 0.8).round()).clamp(-500, 500);
      }
      _missesInARow += 1;
      if (_missesInARow >= 5) {
        _missesInARow = 0;
        _floorMs = (_floorMs * 2).clamp(tightToleranceMs, relaxedToleranceMs);
      }
    }
    _correctionPending = true;
    return true;
  }
}
