import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/yappa_noise_suppression.dart';

import 'audio_preferences.dart';

/// Applies [YappaAudioPreferences.noiseSuppressionMode] to the native ML
/// noise suppressor in the WebRTC plugin.
///
/// WebRTC's own filter is a capture constraint and is chosen when the
/// microphone track is created (see `VoiceTransportService`); the ML stage
/// sits after it and can be switched at any time, also in a call.
class YappaNoiseSuppressionController {
  /// What the native suppressor reported last.
  static final ValueNotifier<YappaNoiseSuppressionStatus> status =
      ValueNotifier(YappaNoiseSuppressionStatus.unavailable);

  /// How much later the microphone is sent because of noise suppression, for
  /// features that line the voice up with other audio.
  static int get addedMicrophoneDelayMs =>
      status.value.enabled ? status.value.delayMs : 0;

  static bool get _supported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.linux ||
          defaultTargetPlatform == TargetPlatform.windows);

  static bool _singing = false;

  /// Whether the ML stage should run: High is chosen and this person is not
  /// singing along with the DJ. The model is trained on speech and thins out
  /// held notes, so High steps down to Standard for as long as they sing.
  static bool wantsModel({
    required YappaNoiseSuppressionMode mode,
    required bool singing,
  }) => mode == YappaNoiseSuppressionMode.high && !singing;

  /// Sing along reports when this device becomes or stops being the singer.
  static void setSinging(bool singing) {
    if (_singing == singing) return;
    _singing = singing;
    unawaited(apply());
  }

  /// Switches the ML stage to match the saved mode.
  static Future<YappaNoiseSuppressionStatus> apply() async {
    if (!_supported) return status.value;
    await YappaAudioPreferences.load();
    await applyInputGain();
    status.value = await YappaNoiseSuppression.configure(
      enabled: wantsModel(
        mode: YappaAudioPreferences.noiseSuppressionMode,
        singing: _singing,
      ),
    );
    return status.value;
  }

  /// Sends the saved microphone volume to the capture stage, where it
  /// changes how loud the person is for everyone else. Takes effect on the
  /// next 10 ms of audio, also during a call.
  static Future<void> applyInputGain() async {
    if (!_supported) return;
    await YappaNoiseSuppression.setInputGain(YappaAudioPreferences.inputGain);
  }

  static bool _gateSupported = _supported;

  /// Whether the plugin can send the microphone as silence without muting
  /// the track. False on platforms without Yappa's capture stage.
  static bool get gateSupported => _gateSupported;

  /// Opens or closes the microphone gate. Returns false, from then on also
  /// from [gateSupported], when the plugin turns out not to have one.
  static Future<bool> setGateOpen(bool open) async {
    if (!_gateSupported) return false;
    final applied = await YappaNoiseSuppression.setGateOpen(open);
    if (!applied) _gateSupported = false;
    return applied;
  }

  /// Reads the counters again without changing anything.
  static Future<YappaNoiseSuppressionStatus> refresh() async {
    if (!_supported) return status.value;
    status.value = await YappaNoiseSuppression.status();
    return status.value;
  }
}

/// One line about the ML noise suppressor for the call connection readout,
/// or null when it is not running. Shows which model runs and whether it
/// keeps up on this machine: it has 10 ms for each 10 ms of microphone audio.
String? describeNoiseSuppression(YappaNoiseSuppressionStatus status) {
  String ms(int us) => (us / 1000).toStringAsFixed(1);
  if (status.overloaded) {
    return 'Noise suppression (High): this computer could not keep up even '
        'with the lighter model, so it is sending your microphone uncleaned '
        '(${status.lateFrames} late frames)';
  }
  if (!status.enabled) return null;
  final model = status.model == YappaNoiseSuppressionModel.light
      ? 'DeepFilterNet3, the lighter model, because this computer could not '
            'keep up with DPDFNet'
      : 'DPDFNet';
  if (status.modelAverageUs <= 0) {
    return 'Noise suppression (High, $model): on, waiting for microphone '
        'audio';
  }
  return 'Noise suppression (High, $model): ${ms(status.modelAverageUs)} ms '
      'average, ${ms(status.modelMaxUs)} ms slowest per 10 ms of audio, '
      '${status.lateFrames} late frames';
}
