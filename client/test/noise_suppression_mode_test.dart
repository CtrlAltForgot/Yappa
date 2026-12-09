import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/yappa_noise_suppression.dart';
import 'package:yappa/data/audio_preferences.dart';
import 'package:yappa/data/noise_suppression_controller.dart';
import 'package:yappa/features/settings/yappa_settings_dialog.dart';

void main() {
  group('saved noise suppression mode', () {
    test('a saved mode wins over the old switch', () {
      for (final mode in YappaNoiseSuppressionMode.values) {
        expect(
          YappaAudioPreferences.noiseSuppressionModeFromStored(
            mode: mode.name,
            legacyEnabled: false,
          ),
          mode,
        );
      }
    });

    test('the old switch maps on to High and off to Off', () {
      expect(
        YappaAudioPreferences.noiseSuppressionModeFromStored(
          mode: null,
          legacyEnabled: true,
        ),
        YappaNoiseSuppressionMode.high,
      );
      expect(
        YappaAudioPreferences.noiseSuppressionModeFromStored(
          mode: null,
          legacyEnabled: false,
        ),
        YappaNoiseSuppressionMode.off,
      );
    });

    test('new installs and unknown values start on High', () {
      expect(
        YappaAudioPreferences.noiseSuppressionModeFromStored(
          mode: null,
          legacyEnabled: null,
        ),
        YappaNoiseSuppressionMode.high,
      );
      expect(
        YappaAudioPreferences.noiseSuppressionModeFromStored(
          mode: 'extreme',
          legacyEnabled: null,
        ),
        YappaNoiseSuppressionMode.high,
      );
    });
  });

  test('native status tolerates missing and integer-typed fields', () {
    final status = YappaNoiseSuppressionStatus.fromMap(<Object?, Object?>{
      'available': true,
      'enabled': true,
      'delayMs': 30,
      'processedFrames': 1234567890123,
    });
    expect(status.available, isTrue);
    expect(status.enabled, isTrue);
    expect(status.delayMs, 30);
    expect(status.processedFrames, 1234567890123);
    expect(status.bypassedFrames, 0);
    expect(YappaNoiseSuppressionStatus.unavailable.enabled, isFalse);
  });

  test('High says so when the model is missing on this device', () {
    expect(
      noiseSuppressionModeDescription(
        YappaNoiseSuppressionMode.high,
        highAvailable: false,
        checked: true,
      ),
      contains('not available'),
    );
    expect(
      noiseSuppressionModeDescription(
        YappaNoiseSuppressionMode.high,
        highAvailable: true,
        checked: true,
      ),
      contains('30 ms'),
    );
    expect(
      noiseSuppressionModeDescription(
        YappaNoiseSuppressionMode.standard,
        highAvailable: true,
        checked: true,
      ),
      contains('singing'),
    );
  });

  test('High steps down while this person sings along', () {
    expect(
      YappaNoiseSuppressionController.wantsModel(
        mode: YappaNoiseSuppressionMode.high,
        singing: false,
      ),
      isTrue,
    );
    expect(
      YappaNoiseSuppressionController.wantsModel(
        mode: YappaNoiseSuppressionMode.high,
        singing: true,
      ),
      isFalse,
    );
    expect(
      YappaNoiseSuppressionController.wantsModel(
        mode: YappaNoiseSuppressionMode.standard,
        singing: false,
      ),
      isFalse,
    );
  });
}
