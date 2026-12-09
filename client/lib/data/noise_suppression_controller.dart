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

  /// Switches the ML stage to match the saved mode.
  static Future<YappaNoiseSuppressionStatus> apply() async {
    if (!_supported) return status.value;
    await YappaAudioPreferences.load();
    status.value = await YappaNoiseSuppression.configure(
      enabled:
          YappaAudioPreferences.noiseSuppressionMode ==
          YappaNoiseSuppressionMode.high,
    );
    return status.value;
  }

  /// Reads the counters again without changing anything.
  static Future<YappaNoiseSuppressionStatus> refresh() async {
    if (!_supported) return status.value;
    status.value = await YappaNoiseSuppression.status();
    return status.value;
  }
}
