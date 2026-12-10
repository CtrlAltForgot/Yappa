import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/data/dj_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yappa/data/api_client.dart';
import 'package:yappa/data/sing_along.dart';
import 'package:yappa/data/voice_transport_service.dart';

class _FakeVoice implements SingAlongVoice {
  @override
  String? localId = 'me';
  @override
  Set<String> remoteIds = {'ana', 'bo'};
  @override
  Set<String> voicingIds = {};
  double? receive = 110;
  final Map<String, int> sendDelays = {};
  final List<int> published = [];

  @override
  Future<double?> measureUplinkRoundTripMs() async => 30;
  @override
  Future<double?> measureReceiveDelayMs(String peerId) async => receive;
  @override
  int? publishedSendDelayMs(String peerId) => sendDelays[peerId];
  @override
  Future<void> publishSendDelayMs(int value) async => published.add(value);
}

void main() {
  test('voice statistics give the round trip and jitter buffer time', () {
    final first = VoicePathStats.fromReports([
      (
        type: 'candidate-pair',
        values: {'nominated': true, 'currentRoundTripTime': 0.048},
      ),
      (
        type: 'candidate-pair',
        values: {'nominated': false, 'currentRoundTripTime': 0.3},
      ),
      (
        type: 'inbound-rtp',
        values: {
          'kind': 'audio',
          'jitterBufferDelay': 96000.0,
          'jitterBufferEmittedCount': 960000,
        },
      ),
    ]);
    expect(first.roundTripMs, closeTo(48, 0.001));
    expect(first.jitterBufferMsSince(null), closeTo(100, 0.001));

    final later = VoicePathStats.fromReports([
      (
        type: 'inbound-rtp',
        values: {
          'jitterBufferDelay': '101760',
          'jitterBufferEmittedCount': '1056000',
        },
      ),
      (type: 'remote-inbound-rtp', values: {'roundTripTime': 0.02}),
    ]);
    // Only what played since the earlier reading counts.
    expect(later.jitterBufferMsSince(first), closeTo(60, 0.001));
    expect(later.roundTripMs, closeTo(20, 0.001));
    // Nothing played in between: no reading.
    expect(later.jitterBufferMsSince(later), isNull);

    expect(
      receiveDelayMs(roundTripMs: 48, jitterBufferMs: 60),
      24 + 60 + singPlayoutMs,
    );
    expect(sendDelayMs(roundTripMs: 30), singCaptureMs + 15);
  });

  test('sending delays survive the trip and junk is ignored', () {
    expect(decodeSingDelay(encodeSingDelay(72).codeUnits), 72);
    expect(decodeSingDelay('{"v":1,"sendDelayMs":99999}'.codeUnits), 1500);
    expect(decodeSingDelay('{"v":2,"sendDelayMs":10}'.codeUnits), isNull);
    expect(decodeSingDelay('nope'.codeUnits), isNull);
    expect(decodeSingDelay(List.filled(500, 32)), isNull);
  });

  test('someone holding a voice becomes the singer; chatter does not', () {
    final tracker = SingerTracker();
    final present = {'me', 'ana', 'bo'};
    var now = 0;
    String? step(Set<String> voicing) {
      now += 250;
      return tracker.update(nowMs: now, voicing: voicing, present: present);
    }

    // Bo talks in short bursts: on a quarter of the time.
    for (var i = 0; i < 40; i += 1) {
      expect(step(i % 4 == 0 ? {'bo'} : {}), isNull);
    }
    // Ana sings. Not the singer in the first second...
    for (var i = 0; i < 4; i += 1) {
      expect(step({'ana'}), isNull);
    }
    // ...but within about three.
    String? singer;
    for (var i = 0; i < 10; i += 1) {
      singer = step({'ana'});
    }
    expect(singer, 'ana');
    // A breath, and Bo joining in, change nothing.
    for (var i = 0; i < 20; i += 1) {
      expect(step(i < 8 ? {} : {'bo', 'ana'}), 'ana');
    }
    // Ana stops; Bo carries on and takes over once Ana has been quiet.
    for (var i = 0; i < 47; i += 1) {
      expect(step({'bo'}), 'ana');
    }
    expect(step({'bo'}), 'bo');
    // The singer leaving the call frees the room at once.
    present.remove('bo');
    expect(step({}), isNull);
  });

  test('two people starting together agree on one singer', () {
    final mine = SingerTracker();
    final theirs = SingerTracker();
    String? a;
    String? b;
    for (var now = 250; now <= 4000; now += 250) {
      a = mine.update(nowMs: now, voicing: {'u7', 'u3'}, present: {'u7', 'u3'});
      b = theirs.update(
        nowMs: now + 90,
        voicing: {'u3', 'u7'},
        present: {'u3', 'u7'},
      );
    }
    expect(a, 'u3');
    expect(b, 'u3');
  });

  test('the music only moves when the delay really changed', () {
    final smoother = MusicDelaySmoother();
    expect(smoother.add(150), 150);
    // Wobble and one wild reading: stays put.
    for (final reading in [158.0, 144.0, 420.0, 152.0, 161.0]) {
      expect(smoother.add(reading), 150);
    }
    // The connection really got slower.
    for (final reading in [230.0, 236.0, 228.0]) {
      smoother.add(reading);
    }
    expect(smoother.applied, inInclusiveRange(228, 236));
  });

  test('a player that misses its seeks is aimed off, then given slack', () {
    final aligner = PlaybackAligner();
    expect(aligner.toleranceMs, 600);
    expect(aligner.shouldCorrect(400), isFalse);

    aligner.tight = true;
    expect(aligner.toleranceMs, 35);
    expect(aligner.shouldCorrect(20), isFalse);

    // This player lands 100 ms late after every seek.
    int landing() => -100 + aligner.seekBiasMs;
    expect(aligner.shouldCorrect(-180), isTrue);
    expect(aligner.seekBiasMs, 0, reason: 'drift is not a missed seek');
    var seeks = 1;
    while (aligner.shouldCorrect(landing())) {
      seeks += 1;
      expect(seeks, lessThan(5));
    }
    expect(landing().abs(), lessThanOrEqualTo(35));
    expect(aligner.toleranceMs, 35);

    // This one lands somewhere else every time: stop chasing it.
    final hopeless = PlaybackAligner()..tight = true;
    var sign = 1;
    for (var i = 0; i < 5; i += 1) {
      expect(hopeless.shouldCorrect(60 * (sign = -sign)), isTrue);
    }
    expect(hopeless.toleranceMs, 70);
    expect(hopeless.shouldCorrect(60), isFalse);

    aligner.tight = false;
    expect(aligner.seekBiasMs, 0);
    expect(aligner.toleranceMs, 600);
  });

  test('listeners shift to the singer; the singer does not move', () async {
    final voice = _FakeVoice();
    final applied = <({bool tight, int delay})>[];
    var now = 100000;
    var fineTune = 0;
    var follow = true;
    final coordinator = SingAlongCoordinator(
      voice: voice,
      apply: ({required tight, required musicDelayMs}) =>
          applied.add((tight: tight, delay: musicDelayMs)),
      fineTuneMs: () => fineTune,
      followSinger: () => follow,
      now: () => now,
    );
    Future<void> run(int ticks) async {
      for (var i = 0; i < ticks; i += 1) {
        now += 250;
        await coordinator.tick();
      }
    }

    coordinator.setActive(true);
    expect(applied.single, (tight: true, delay: 0));
    await run(8);
    expect(applied, hasLength(1), reason: 'nobody is singing');
    expect(voice.published, isNotEmpty);
    expect(voice.published.last, (singCaptureMs + 15).round());

    // Ana sings; she published a 70 ms sending delay, and her voice takes
    // 110 ms on this side.
    voice.voicingIds = {'ana'};
    voice.sendDelays['ana'] = 70;
    await run(16);
    expect(coordinator.singerId, 'ana');
    expect(applied.last, (tight: true, delay: 180));
    final moves = applied.length;

    // Readings wobble: no further moves.
    voice.receive = 122;
    await run(16);
    expect(applied, hasLength(moves));

    // The fine-tune is added on top.
    fineTune = 40;
    await run(8);
    expect(applied.last.delay, 220);
    fineTune = 0;

    // Switched off in Settings: back on the clock.
    follow = false;
    await run(1);
    expect(applied.last, (tight: true, delay: 0));
    follow = true;

    // I am the one singing: my music stays on the clock.
    voice.voicingIds = {'me'};
    await run(60);
    expect(coordinator.singerId, 'me');
    expect(applied.last.delay, 0);

    // Leaving the call relaxes everything.
    coordinator.setActive(false);
    expect(applied.last, (tight: false, delay: 0));
    final count = applied.length;
    await run(8);
    expect(applied, hasLength(count));
    coordinator.dispose();
  });

  test('the DJ player takes the shift only while in a call', () {
    final controller = DjController(api: ApiClient());
    expect(controller.tightSync, isFalse);
    controller.setVoiceSync(tight: true, musicDelayMs: 180);
    expect(controller.tightSync, isTrue);
    expect(controller.musicDelayMs, 180);
    controller.setVoiceSync(tight: true, musicDelayMs: 99999);
    expect(controller.musicDelayMs, 1500);
    controller.setVoiceSync(tight: false, musicDelayMs: 180);
    expect(controller.tightSync, isFalse);
    expect(controller.musicDelayMs, 0);
    controller.dispose();
  });

  test(
    'music ducks for talk, half as far for the singer, not for me',
    () async {
      final voice = _FakeVoice();
      final ducks = <double?>[];
      var now = 100000;
      double? level = 0.3;
      final coordinator = SingAlongCoordinator(
        voice: voice,
        apply: ({required tight, required musicDelayMs}) {},
        fineTuneMs: () => 0,
        followSinger: () => true,
        duck: ducks.add,
        duckLevel: () => level,
        now: () => now,
      );
      Future<void> run(int ticks) async {
        for (var i = 0; i < ticks; i += 1) {
          now += 125;
          await coordinator.tick();
        }
      }

      coordinator.setActive(true);
      await run(4);
      expect(ducks, isEmpty);

      // My own voice leaves my music alone.
      voice.voicingIds = {'me'};
      await run(4);
      expect(ducks, isEmpty);

      // Bo says something: down at once.
      voice.voicingIds = {'bo'};
      await run(1);
      expect(ducks, [0.3]);
      // A gap between words does not bring it back...
      voice.voicingIds = {};
      await run(4);
      expect(ducks, [0.3]);
      // ...but a real pause does.
      await run(3);
      expect(ducks, [0.3, null]);

      // Ana holds a note long enough to be the singer: the music comes
      // halfway back so the song is still there under her.
      voice.voicingIds = {'ana'};
      await run(40);
      expect(coordinator.singerId, 'ana');
      expect(ducks.last, closeTo(0.65, 0.0001));
      // Bo talks over her: all the way down again.
      voice.voicingIds = {'ana', 'bo'};
      await run(1);
      expect(ducks.last, 0.3);

      // Switched off in Settings.
      level = null;
      await run(1);
      expect(ducks.last, isNull);
      final count = ducks.length;
      await run(8);
      expect(ducks, hasLength(count));

      // Leaving the call always lets the music back up.
      level = 0.3;
      await run(1);
      expect(ducks.last, 0.3);
      coordinator.setActive(false);
      expect(ducks.last, isNull);
      coordinator.dispose();
    },
  );

  testWidgets('the DJ player fades down fast and back up slowly', (
    tester,
  ) async {
    {
      final controller = DjController(api: ApiClient());
      expect(controller.duckGain, 1);
      controller.setDuck('voice', 0.4);
      await tester.pump(const Duration(milliseconds: 60));
      expect(controller.duckGain, inExclusiveRange(0.4, 1));
      await tester.pump(const Duration(milliseconds: 120));
      expect(controller.duckGain, 0.4);

      // The lowest request wins, and one source leaving keeps the other.
      controller.setDuck('speech:tts', 0.2);
      await tester.pump(const Duration(milliseconds: 200));
      expect(controller.duckGain, 0.2);
      controller.setDuck('speech:tts', null);
      await tester.pump(const Duration(milliseconds: 400));
      expect(controller.duckGain, 0.4);

      controller.setDuck('voice', null);
      await tester.pump(const Duration(milliseconds: 200));
      expect(controller.duckGain, inExclusiveRange(0.4, 1));
      await tester.pump(const Duration(milliseconds: 400));
      expect(controller.duckGain, 1);
      controller.dispose();
    }
  });

  test(
    'my own voice ducks my music only when I ask, and not my singing',
    () async {
      final voice = _FakeVoice();
      final ducks = <double?>[];
      var now = 100000;
      var own = false;
      var micHearsMe = false;
      final coordinator = SingAlongCoordinator(
        voice: voice,
        apply: ({required tight, required musicDelayMs}) {},
        fineTuneMs: () => 0,
        followSinger: () => true,
        duck: ducks.add,
        duckLevel: () => 0.3,
        duckForOthers: () => false,
        duckForOwnVoice: () => own,
        localTalking: () => micHearsMe,
        now: () => now,
      );
      Future<void> run(int ticks) async {
        for (var i = 0; i < ticks; i += 1) {
          now += 125;
          await coordinator.tick();
        }
      }

      coordinator.setActive(true);
      micHearsMe = true;
      voice.voicingIds = {'bo'};
      await run(4);
      expect(ducks, isEmpty, reason: 'both switches are off');

      own = true;
      await run(1);
      expect(ducks, [0.3]);
      micHearsMe = false;
      voice.voicingIds = {};
      await run(7);
      expect(ducks, [0.3, null]);

      // Holding a note makes me the singer: the song comes back.
      micHearsMe = true;
      voice.voicingIds = {'me'};
      await run(1);
      expect(ducks.last, 0.3);
      await run(40);
      expect(coordinator.singerId, 'me');
      expect(ducks.last, isNull);
      coordinator.dispose();
    },
  );

  testWidgets('a DJ volume change is a short fade, not a jump', (tester) async {
    SharedPreferences.setMockInitialValues({'yappa_dj_volume': 0.2});
    final controller = DjController(api: ApiClient());
    await controller.loadPreferences();
    expect(controller.volumeNow, 0.2);

    unawaited(controller.setVolume(0.8));
    expect(controller.volume, 0.8, reason: 'the slider shows it at once');
    expect(controller.volumeNow, 0.2);
    await tester.pump(const Duration(milliseconds: 90));
    expect(controller.volumeNow, inExclusiveRange(0.2, 0.8));
    await tester.pump(const Duration(milliseconds: 150));
    expect(controller.volumeNow, 0.8);

    // Dragging down mid-fade turns around from where it is.
    unawaited(controller.setVolume(0.0));
    await tester.pump(const Duration(milliseconds: 60));
    unawaited(controller.setVolume(0.7));
    await tester.pump(const Duration(milliseconds: 300));
    expect(controller.volumeNow, 0.7);
    controller.dispose();
  });

  test('a person\'s call volume eases to its new value', () {
    // First time heard: straight to their volume.
    expect(PeerGainFade.step(null, 1.2, step: false), 1.2);
    // A change holds until the fade timer steps it.
    expect(PeerGainFade.step(1.0, 0.0, step: false), 1.0);
    var gain = 1.0;
    var steps = 0;
    while (gain != 0.0) {
      final next = PeerGainFade.step(gain, 0.0, step: true);
      expect(next, lessThan(gain));
      gain = next;
      steps += 1;
    }
    // Deafen takes about a third of a second.
    expect(steps * PeerGainFade.stepMs, inInclusiveRange(270, 360));
    // A small nudge is quick and never overshoots.
    expect(PeerGainFade.step(0.5, 0.55, step: true), 0.55);
    expect(PeerGainFade.step(0.55, 0.5, step: true), 0.5);
  });
}
