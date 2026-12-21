import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:record/record.dart';
import 'package:yappa/data/mic_input_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('microphone readings reach the meter without waking the whole app', () {
    // Creating the service calls the microphone plugin, which has no native
    // side in tests. Unanswered, that call failed just after the test had
    // finished, which sometimes failed the whole run without naming the test.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.llfbandit.record/messages'),
          (_) async => null,
        );
    final service = MicInputService();
    var appWakeups = 0;
    var meterUpdates = 0;
    service.addListener(() => appWakeups++);
    service.meter.addListener(() => meterUpdates++);

    // Quiet room noise, a different reading every time, as a real
    // microphone gives 25 times a second for a whole call.
    for (var i = 0; i < 250; i++) {
      service.debugHandleAmplitude(
        Amplitude(current: -58 + (i % 7) * 0.2, max: 0),
      );
    }
    expect(meterUpdates, greaterThan(200));
    expect(appWakeups, 0);

    // Starting to talk is something the rest of the app shows.
    for (var i = 0; i < 25; i++) {
      service.debugHandleAmplitude(Amplitude(current: -6, max: 0));
    }
    expect(service.voiceDetected, isTrue);
    expect(appWakeups, 1);
  });
}
