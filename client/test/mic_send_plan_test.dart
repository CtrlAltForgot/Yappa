import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/data/audio_preferences.dart';
import 'package:yappa/data/mic_send_plan.dart';

void main() {
  MicSendPlan plan({
    bool blocked = false,
    YappaVoiceInputMode mode = YappaVoiceInputMode.voiceActivityDetection,
    bool speaking = false,
    bool held = false,
    bool gate = true,
  }) => planMicSend(
    blocked: blocked,
    mode: mode,
    speaking: speaking,
    pushToTalkHeld: held,
    gateSupported: gate,
  );

  group('with a gate', () {
    test('pauses in speech close the gate and leave the track unmuted', () {
      expect(
        plan(speaking: false),
        const MicSendPlan(trackMuted: false, gateOpen: false),
      );
      expect(
        plan(speaking: true),
        const MicSendPlan(trackMuted: false, gateOpen: true),
      );
    });

    test('push to talk opens the gate only while held', () {
      expect(
        plan(mode: YappaVoiceInputMode.pushToTalk, speaking: true),
        const MicSendPlan(trackMuted: false, gateOpen: false),
      );
      expect(
        plan(mode: YappaVoiceInputMode.pushToTalk, held: true),
        const MicSendPlan(trackMuted: false, gateOpen: true),
      );
    });

    test('always on keeps the gate open', () {
      expect(
        plan(mode: YappaVoiceInputMode.alwaysOn),
        const MicSendPlan(trackMuted: false, gateOpen: true),
      );
    });

    test('a muted or absent microphone mutes the track and shuts the gate', () {
      for (final mode in YappaVoiceInputMode.values) {
        expect(
          plan(blocked: true, mode: mode, speaking: true, held: true),
          const MicSendPlan(trackMuted: true, gateOpen: false),
        );
      }
    });
  });

  group('without a gate', () {
    test('the track is muted whenever the person is not talking', () {
      expect(plan(gate: false, speaking: false).trackMuted, isTrue);
      expect(plan(gate: false, speaking: true).trackMuted, isFalse);
      expect(
        plan(gate: false, mode: YappaVoiceInputMode.pushToTalk).trackMuted,
        isTrue,
      );
      expect(
        plan(gate: false, mode: YappaVoiceInputMode.alwaysOn).trackMuted,
        isFalse,
      );
      expect(
        plan(gate: false, blocked: true, speaking: true).trackMuted,
        isTrue,
      );
    });
  });
}
