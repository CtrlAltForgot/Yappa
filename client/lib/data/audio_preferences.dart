import 'package:shared_preferences/shared_preferences.dart';

enum YappaVoiceInputMode { pushToTalk, alwaysOn, voiceActivityDetection }

/// How hard Yappa cleans background noise out of the microphone.
enum YappaNoiseSuppressionMode {
  /// The microphone is sent as it is.
  off,

  /// WebRTC's built-in filter: takes the edge off steady noise such as fans
  /// and adds no delay. The gentlest on singing and instruments.
  standard,

  /// The built-in filter plus Yappa's speech model (DPDFNet, or DeepFilterNet3
  /// on a computer too slow for it), which also removes keyboards, traffic,
  /// and other changing noise. Adds 80 ms (60 ms with DeepFilterNet3).
  high,
}

class YappaAudioPreferences {
  static const _preferredInputDeviceIdKey =
      'yappa_audio_preferred_input_device_id';
  static const _preferredOutputDeviceIdKey =
      'yappa_audio_preferred_output_device_id';
  static const _voiceInputModeKey = 'yappa_audio_voice_input_mode';
  static const _pushToTalkKeyLabelKey = 'yappa_audio_push_to_talk_key_label';
  static const _inputGainKey = 'yappa_audio_input_gain';
  static const _automaticSensitivityKey = 'yappa_audio_automatic_sensitivity';
  static const _manualSensitivityKey = 'yappa_audio_manual_sensitivity';
  static const _echoCancellationKey = 'yappa_audio_echo_cancellation';
  static const _noiseSuppressionKey = 'yappa_audio_noise_suppression';
  static const _noiseSuppressionModeKey = 'yappa_audio_noise_suppression_mode';
  static const _autoGainControlKey = 'yappa_audio_auto_gain_control';
  static const _duckForVoiceKey = 'yappa_audio_duck_for_voice';
  static const _duckForOwnVoiceKey = 'yappa_audio_duck_for_own_voice';
  static const _duckForSpeechKey = 'yappa_audio_duck_for_speech';
  static const _duckLevelKey = 'yappa_audio_duck_level';

  static bool _loaded = false;

  static String? preferredInputDeviceId;
  static String? preferredOutputDeviceId;
  static YappaVoiceInputMode voiceInputMode =
      YappaVoiceInputMode.voiceActivityDetection;
  static String pushToTalkKeyLabel = 'Mouse 4';

  /// Microphone volume range: half to one and a half times.
  static const double inputGainMin = 0.5;
  static const double inputGainMax = 1.5;
  static double inputGain = 1.0;
  static bool automaticSensitivity = true;

  /// The voice gate's opening level when set by hand, on the meter's 0 to 1
  /// scale. Shown in dB (see [sensitivityDb]); 0.12 is -53 dB.
  static double manualSensitivity = 0.12;

  /// The quietest sound the level meter shows, in dB below full scale. The
  /// meter and the sensitivity run evenly from here (0) to 0 dB (1).
  static const double meterFloorDb = -60;

  /// A meter level or sensitivity in dB below full scale, as Discord shows
  /// it: -60 is the quietest the meter shows, 0 the loudest.
  static double sensitivityDb(double level) =>
      meterFloorDb * (1 - level.clamp(0.0, 1.0));

  /// [sensitivityDb] as text, such as "-53 dB".
  static String describeSensitivity(double level) =>
      '${sensitivityDb(level).round()} dB';
  static bool echoCancellation = true;
  static YappaNoiseSuppressionMode noiseSuppressionMode =
      YappaNoiseSuppressionMode.high;

  /// Whether any noise suppression is on.
  static bool get noiseSuppression =>
      noiseSuppressionMode != YappaNoiseSuppressionMode.off;
  static bool autoGainControl = true;

  /// Ducking: lower the DJ music on this device while someone in the call
  /// talks ([duckForVoice]) or text to speech plays ([duckForSpeech]), to
  /// [duckLevel] of its normal volume.
  static bool duckForVoice = true;
  static bool duckForSpeech = true;

  /// Also lower the music while this person talks themselves.
  static bool duckForOwnVoice = false;
  static double duckLevel = 0.35;
  static const double duckLevelMin = 0.05;
  static const double duckLevelMax = 0.9;

  static Future<void> load() async {
    if (_loaded) return;

    final prefs = await SharedPreferences.getInstance();

    preferredInputDeviceId = prefs.getString(_preferredInputDeviceIdKey);
    preferredOutputDeviceId = prefs.getString(_preferredOutputDeviceIdKey);

    final savedMode = prefs.getString(_voiceInputModeKey);
    voiceInputMode = YappaVoiceInputMode.values.firstWhere(
      (value) => value.name == savedMode,
      orElse: () => YappaVoiceInputMode.voiceActivityDetection,
    );

    pushToTalkKeyLabel =
        prefs.getString(_pushToTalkKeyLabelKey)?.trim().isNotEmpty == true
        ? prefs.getString(_pushToTalkKeyLabelKey)!.trim()
        : 'Mouse 4';

    inputGain = (prefs.getDouble(_inputGainKey) ?? 1.0).clamp(
      inputGainMin,
      inputGainMax,
    );
    automaticSensitivity = prefs.getBool(_automaticSensitivityKey) ?? true;
    manualSensitivity = (prefs.getDouble(_manualSensitivityKey) ?? 0.12).clamp(
      0.0,
      0.95,
    );
    echoCancellation = prefs.getBool(_echoCancellationKey) ?? true;
    noiseSuppressionMode = noiseSuppressionModeFromStored(
      mode: prefs.getString(_noiseSuppressionModeKey),
      legacyEnabled: prefs.getBool(_noiseSuppressionKey),
    );
    autoGainControl = prefs.getBool(_autoGainControlKey) ?? true;
    duckForVoice = prefs.getBool(_duckForVoiceKey) ?? true;
    duckForSpeech = prefs.getBool(_duckForSpeechKey) ?? true;
    duckForOwnVoice = prefs.getBool(_duckForOwnVoiceKey) ?? false;
    duckLevel = (prefs.getDouble(_duckLevelKey) ?? 0.35).clamp(
      duckLevelMin,
      duckLevelMax,
    );

    _loaded = true;
  }

  static Future<void> setPreferredInputDeviceId(String? value) async {
    await load();

    preferredInputDeviceId = (value == null || value.trim().isEmpty)
        ? null
        : value.trim();

    final prefs = await SharedPreferences.getInstance();
    if (preferredInputDeviceId == null) {
      await prefs.remove(_preferredInputDeviceIdKey);
    } else {
      await prefs.setString(
        _preferredInputDeviceIdKey,
        preferredInputDeviceId!,
      );
    }
  }

  static Future<void> setPreferredOutputDeviceId(String? value) async {
    await load();

    preferredOutputDeviceId = (value == null || value.trim().isEmpty)
        ? null
        : value.trim();

    final prefs = await SharedPreferences.getInstance();
    if (preferredOutputDeviceId == null) {
      await prefs.remove(_preferredOutputDeviceIdKey);
    } else {
      await prefs.setString(
        _preferredOutputDeviceIdKey,
        preferredOutputDeviceId!,
      );
    }
  }

  static Future<void> setVoiceInputMode(YappaVoiceInputMode value) async {
    await load();
    voiceInputMode = value;

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_voiceInputModeKey, value.name);
  }

  static Future<void> setPushToTalkKeyLabel(String value) async {
    await load();
    final cleaned = value.trim();
    if (cleaned.isEmpty) return;

    pushToTalkKeyLabel = cleaned;

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_pushToTalkKeyLabelKey, pushToTalkKeyLabel);
  }

  static Future<void> setInputGain(double value) async {
    await load();
    inputGain = value.clamp(inputGainMin, inputGainMax);

    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_inputGainKey, inputGain);
  }

  static Future<void> setAutomaticSensitivity(bool value) async {
    await load();
    automaticSensitivity = value;

    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_automaticSensitivityKey, automaticSensitivity);
  }

  static Future<void> setManualSensitivity(double value) async {
    await load();
    manualSensitivity = value.clamp(0.0, 0.95);

    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_manualSensitivityKey, manualSensitivity);
  }

  static Future<void> setEchoCancellation(bool value) async {
    await load();
    echoCancellation = value;

    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_echoCancellationKey, value);
  }

  /// The saved mode, or for settings from before modes existed: the old
  /// on/off switch, where "on" now means the strongest mode.
  static YappaNoiseSuppressionMode noiseSuppressionModeFromStored({
    required String? mode,
    required bool? legacyEnabled,
  }) {
    for (final value in YappaNoiseSuppressionMode.values) {
      if (value.name == mode) return value;
    }
    return legacyEnabled == false
        ? YappaNoiseSuppressionMode.off
        : YappaNoiseSuppressionMode.high;
  }

  static Future<void> setNoiseSuppressionMode(
    YappaNoiseSuppressionMode value,
  ) async {
    await load();
    noiseSuppressionMode = value;

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_noiseSuppressionModeKey, value.name);
    // Kept in step for older builds that only know the switch.
    await prefs.setBool(
      _noiseSuppressionKey,
      value != YappaNoiseSuppressionMode.off,
    );
  }

  static Future<void> setDuckForVoice(bool value) async {
    await load();
    duckForVoice = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_duckForVoiceKey, value);
  }

  static Future<void> setDuckForOwnVoice(bool value) async {
    await load();
    duckForOwnVoice = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_duckForOwnVoiceKey, value);
  }

  static Future<void> setDuckForSpeech(bool value) async {
    await load();
    duckForSpeech = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_duckForSpeechKey, value);
  }

  static Future<void> setDuckLevel(double value) async {
    await load();
    duckLevel = value.clamp(duckLevelMin, duckLevelMax);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_duckLevelKey, duckLevel);
  }

  static Future<void> setAutoGainControl(bool value) async {
    await load();
    autoGainControl = value;

    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_autoGainControlKey, value);
  }
}
