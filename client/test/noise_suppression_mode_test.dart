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

  test('native status carries the model timing and late frames', () {
    final status = YappaNoiseSuppressionStatus.fromMap(<Object?, Object?>{
      'available': true,
      'enabled': true,
      'delayMs': 80,
      'lateFrames': 3,
      'overloaded': false,
      'modelAverageUs': 640,
      'modelMaxUs': 3700,
    });
    expect(status.lateFrames, 3);
    expect(status.overloaded, isFalse);
    expect(status.modelAverageUs, 640);
    expect(status.modelMaxUs, 3700);
    expect(status.model, YappaNoiseSuppressionModel.best);
    expect(
      describeNoiseSuppression(status),
      'Noise suppression (High, DPDFNet): 0.6 ms average, 3.7 ms slowest per '
      '10 ms of audio, 3 late frames',
    );
  });

  test('the readout says when the lighter model took over', () {
    final status = YappaNoiseSuppressionStatus.fromMap(<Object?, Object?>{
      'available': true,
      'enabled': true,
      'delayMs': 60,
      'model': 1,
      'modelAverageUs': 800,
      'modelMaxUs': 1500,
    });
    expect(status.model, YappaNoiseSuppressionModel.light);
    expect(describeNoiseSuppression(status), contains('DeepFilterNet3'));
    expect(describeNoiseSuppression(status), contains('could not keep up'));
  });

  test(
    'the readout says when the model could not keep up, or says nothing',
    () {
      expect(
        describeNoiseSuppression(YappaNoiseSuppressionStatus.unavailable),
        isNull,
      );
      final overloaded = YappaNoiseSuppressionStatus.fromMap(<Object?, Object?>{
        'available': true,
        'enabled': true,
        'overloaded': true,
        'lateFrames': 40,
      });
      expect(
        describeNoiseSuppression(overloaded),
        contains('could not keep up'),
      );
      final idle = YappaNoiseSuppressionStatus.fromMap(<Object?, Object?>{
        'available': true,
        'enabled': true,
      });
      expect(describeNoiseSuppression(idle), contains('waiting'));
    },
  );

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
      contains('80 ms'),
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
