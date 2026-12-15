import 'package:flutter/services.dart';

/// What the native ML noise suppressor is doing, see
/// [YappaNoiseSuppression].
class YappaNoiseSuppressionStatus {
  const YappaNoiseSuppressionStatus({
    required this.available,
    required this.enabled,
    required this.sampleRateHz,
    required this.delayMs,
    required this.processedFrames,
    required this.bypassedFrames,
    required this.failedFrames,
    this.lateFrames = 0,
    this.overloaded = false,
    this.modelAverageUs = 0,
    this.modelMaxUs = 0,
    this.model = YappaNoiseSuppressionModel.best,
  });

  /// The plugin has no suppressor (other platforms, or an older build).
  static const unavailable = YappaNoiseSuppressionStatus(
    available: false,
    enabled: false,
    sampleRateHz: 0,
    delayMs: 0,
    processedFrames: 0,
    bypassedFrames: 0,
    failedFrames: 0,
  );

  factory YappaNoiseSuppressionStatus.fromMap(Map<Object?, Object?> map) {
    int number(String key) => (map[key] as num?)?.toInt() ?? 0;
    return YappaNoiseSuppressionStatus(
      available: map['available'] == true,
      enabled: map['enabled'] == true,
      sampleRateHz: number('sampleRateHz'),
      delayMs: number('delayMs'),
      processedFrames: number('processedFrames'),
      bypassedFrames: number('bypassedFrames'),
      failedFrames: number('failedFrames'),
      lateFrames: number('lateFrames'),
      overloaded: map['overloaded'] == true,
      modelAverageUs: number('modelAverageUs'),
      modelMaxUs: number('modelMaxUs'),
      model: number('model') == 1
          ? YappaNoiseSuppressionModel.light
          : YappaNoiseSuppressionModel.best,
    );
  }

  /// The model library loaded.
  final bool available;

  /// Microphone frames are being sent through the model.
  final bool enabled;

  /// The rate WebRTC last reported for the capture stage, 0 before a call.
  final int sampleRateHz;

  /// How much later the microphone is sent while the model runs.
  final int delayMs;

  /// 10 ms microphone frames the model has cleaned since the app started.
  final int processedFrames;

  /// Frames passed through untouched while enabled (not 48 kHz).
  final int bypassedFrames;

  /// Frames the model failed on; it stays off after the first.
  final int failedFrames;

  /// Frames the model was not finished with in time; each one was sent as
  /// 10 ms of silence. Since the app started.
  final int lateFrames;

  /// The model could not keep up on this machine and was set aside until it
  /// is switched on again; the microphone is sent uncleaned.
  final bool overloaded;

  /// How long the model took per 10 ms frame since the previous status read,
  /// on average and at most, in microseconds.
  final int modelAverageUs;
  final int modelMaxUs;

  /// The model in use. [YappaNoiseSuppressionModel.light] means this machine
  /// could not keep up with the best one.
  final YappaNoiseSuppressionModel model;
}

/// The two speech models of High noise suppression.
enum YappaNoiseSuppressionModel {
  /// DPDFNet: the clearest result. 50 ms, plus 30 ms of headroom.
  best,

  /// DeepFilterNet3: about a third of the CPU time. 30 ms, plus 30 ms.
  light,
}

/// Yappa's ML microphone noise suppressor (DPDFNet, or DeepFilterNet3 on a
/// slower machine), which runs inside
/// WebRTC's capture pipeline on Linux and Windows.
class YappaNoiseSuppression {
  static const MethodChannel _channel = MethodChannel('FlutterWebRTC.Method');

  /// Turns the suppressor on or off for the microphone. It takes effect on
  /// the next 10 ms of audio, also in the middle of a call.
  ///
  /// [attenuationLimitDb] caps how far noise is turned down; 100 removes it
  /// entirely.
  static Future<YappaNoiseSuppressionStatus> configure({
    required bool enabled,
    double attenuationLimitDb = 100,
  }) async {
    try {
      final map = await _channel.invokeMapMethod<Object?, Object?>(
        'yappaSetNoiseSuppression',
        <String, Object?>{
          'enabled': enabled,
          'attenuationLimitDb': attenuationLimitDb,
        },
      );
      return map == null
          ? YappaNoiseSuppressionStatus.unavailable
          : YappaNoiseSuppressionStatus.fromMap(map);
    } on MissingPluginException {
      return YappaNoiseSuppressionStatus.unavailable;
    } on PlatformException {
      return YappaNoiseSuppressionStatus.unavailable;
    }
  }

  static Future<YappaNoiseSuppressionStatus> status() async {
    try {
      final map = await _channel.invokeMapMethod<Object?, Object?>(
        'yappaNoiseSuppressionStatus',
      );
      return map == null
          ? YappaNoiseSuppressionStatus.unavailable
          : YappaNoiseSuppressionStatus.fromMap(map);
    } on MissingPluginException {
      return YappaNoiseSuppressionStatus.unavailable;
    } on PlatformException {
      return YappaNoiseSuppressionStatus.unavailable;
    }
  }

  /// Opens or closes the microphone gate: while closed the microphone is
  /// sent as silence, without muting the track. Returns false where the
  /// plugin has no gate, so the caller can mute the track instead.
  static Future<bool> setGateOpen(bool open) async {
    try {
      return await _channel.invokeMethod<bool>(
            'yappaSetMicGate',
            <String, Object?>{'open': open},
          ) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Sets the microphone volume as a gain on the sent audio (1 = unchanged).
  /// Returns false where the plugin cannot do it.
  static Future<bool> setInputGain(double gain) async {
    try {
      return await _channel.invokeMethod<bool>(
            'yappaSetMicGain',
            <String, Object?>{'gain': gain},
          ) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }
}
