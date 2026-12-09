import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/data/voice_activity_gate.dart';

void main() {
  bool feed(
    VoiceActivityGate gate,
    double level, {
    int times = 1,
    bool automatic = true,
    double manualThreshold = 0.12,
  }) {
    var open = gate.isOpen;
    for (var index = 0; index < times; index += 1) {
      open = gate.update(
        level,
        automatic: automatic,
        manualThreshold: manualThreshold,
      );
    }
    return open;
  }

  group('automatic sensitivity', () {
    test('a quiet room opens for speech and closes after it', () {
      final gate = VoiceActivityGate();
      expect(feed(gate, 0.03, times: 20), isFalse);
      expect(gate.openThreshold, closeTo(0.15, 0.001));

      expect(feed(gate, 0.45), isTrue);
      expect(feed(gate, 0.38, times: 10), isTrue);
      expect(feed(gate, 0.03), isFalse);
    });

    test('a noisy room raises the bar instead of sending the noise', () {
      final gate = VoiceActivityGate();
      expect(feed(gate, 0.30, times: 60), isFalse);
      expect(gate.noiseFloor, closeTo(0.30, 0.01));
      expect(gate.openThreshold, closeTo(0.42, 0.01));

      // Small bumps in the noise stay shut; a voice over it gets through.
      expect(feed(gate, 0.36, times: 3), isFalse);
      expect(feed(gate, 0.62), isTrue);
    });

    test('noise that starts later is learned and stops being sent', () {
      final gate = VoiceActivityGate();
      feed(gate, 0.03, times: 20);
      // A fan switches on: loud enough to open the gate at first.
      expect(feed(gate, 0.50), isTrue);
      expect(feed(gate, 0.50, times: 1000), isFalse);
      expect(feed(gate, 0.50, times: 50), isFalse);
      // Speech over the fan still opens it.
      expect(feed(gate, 0.80), isTrue);
    });

    test('speech does not drag the noise estimate up', () {
      final gate = VoiceActivityGate();
      feed(gate, 0.04, times: 20);
      // Ten seconds of talking with short gaps between words.
      for (var word = 0; word < 20; word += 1) {
        expect(feed(gate, 0.50, times: 6), isTrue);
        feed(gate, 0.05);
      }
      expect(gate.noiseFloor, lessThan(0.10));
      expect(gate.openThreshold, lessThan(0.22));
    });

    test('a level hovering around the line does not chatter', () {
      final gate = VoiceActivityGate();
      feed(gate, 0.03, times: 20);
      expect(feed(gate, 0.16), isTrue);
      var flips = 0;
      var last = true;
      for (var index = 0; index < 40; index += 1) {
        final open = feed(gate, index.isEven ? 0.14 : 0.16);
        if (open != last) flips += 1;
        last = open;
      }
      expect(flips, 0);
    });

    test('the bar stays inside sensible limits', () {
      final silent = VoiceActivityGate();
      feed(silent, 0.0, times: 50);
      expect(
        silent.openThreshold,
        greaterThanOrEqualTo(VoiceActivityGate.minAutomaticThreshold),
      );
      expect(silent.openThreshold, closeTo(0.12, 0.001));
      expect(feed(silent, 0.05), isFalse);
      expect(feed(silent, 0.20), isTrue);

      final deafening = VoiceActivityGate();
      feed(deafening, 0.95, times: 5);
      for (var index = 0; index < 5000; index += 1) {
        deafening.update(0.95, automatic: true, manualThreshold: 0.12);
      }
      expect(
        deafening.openThreshold,
        lessThanOrEqualTo(VoiceActivityGate.maxAutomaticThreshold),
      );
    });

    test('a loud first moment is not taken for the room noise', () {
      final gate = VoiceActivityGate();
      expect(feed(gate, 0.70), isTrue);
      expect(gate.noiseFloor, lessThanOrEqualTo(0.30));
    });
  });

  group('manual sensitivity', () {
    test('opens at the chosen level and closes a little under it', () {
      final gate = VoiceActivityGate();
      bool at(double level) =>
          feed(gate, level, automatic: false, manualThreshold: 0.50);

      expect(at(0.45), isFalse);
      expect(gate.openThreshold, 0.50);
      expect(at(0.52), isTrue);
      expect(at(0.48), isTrue);
      expect(at(0.40), isFalse);
      expect(at(0.48), isFalse);
    });

    test('ignores the room noise entirely', () {
      final gate = VoiceActivityGate();
      feed(gate, 0.40, times: 200, automatic: false, manualThreshold: 0.20);
      expect(gate.openThreshold, 0.20);
      expect(gate.isOpen, isTrue);
    });

    test('a level of zero never counts as speech', () {
      final gate = VoiceActivityGate();
      expect(
        feed(gate, 0.0, times: 5, automatic: false, manualThreshold: 0.0),
        isFalse,
      );
      expect(
        feed(gate, 0.02, automatic: false, manualThreshold: 0.0),
        isTrue,
      );
      expect(feed(gate, 0.0, automatic: false, manualThreshold: 0.0), isFalse);
    });
  });

  test('switching modes takes effect on the next sample', () {
    final gate = VoiceActivityGate();
    feed(gate, 0.03, times: 20);
    expect(feed(gate, 0.20), isTrue);
    expect(
      feed(gate, 0.20, automatic: false, manualThreshold: 0.60),
      isFalse,
    );
    expect(feed(gate, 0.20), isTrue);
  });

  test('bad samples are treated as silence and reset starts over', () {
    final gate = VoiceActivityGate();
    expect(feed(gate, double.nan), isFalse);
    expect(feed(gate, 7.0), isTrue);
    expect(feed(gate, -3.0), isFalse);

    feed(gate, 0.50, times: 30);
    gate.reset();
    expect(gate.isOpen, isFalse);
    expect(gate.noiseFloor, 0);
    expect(gate.openThreshold, VoiceActivityGate.minAutomaticThreshold);
  });
}
