import '../data/video_preferences.dart';

/// Camera capture quality a voice deck asks its members to publish at.
enum VoiceCameraQuality {
  p360('360p', '360p · 20 FPS', 640, 360, 20, 450000),
  p720('720p', '720p · 30 FPS', 1280, 720, 30, 1700000),
  p1080('1080p', '1080p · 30 FPS', 1920, 1080, 30, 3000000);

  const VoiceCameraQuality(
    this.wireName,
    this.label,
    this.width,
    this.height,
    this.framesPerSecond,
    this.maxBitrate,
  );

  /// The value the server stores.
  final String wireName;
  final String label;
  final int width;
  final int height;
  final int framesPerSecond;
  final int maxBitrate;
}

/// Quality settings of one voice deck, set by the server owner and applied
/// by every member's client when it publishes there (backend schema 16).
///
/// The defaults are what a deck uses on a server that has never changed
/// them, and what an older server (which sends no settings) gets: the
/// highest audio quality that costs no delay.
class VoiceChannelSettings {
  static const int minAudioBitrateKbps = 16;
  static const int maxAudioBitrateKbps = 256;
  static const int maxUserLimit = 99;

  /// The bitrates offered in the editor, lowest to highest.
  static const List<int> audioBitrateChoicesKbps = [
    24,
    32,
    48,
    64,
    96,
    128,
    192,
    256,
  ];

  static const VoiceChannelSettings defaults = VoiceChannelSettings();

  /// Microphone bitrate ceiling, in kbps.
  final int audioBitrateKbps;

  /// Stop sending audio packets during silence. Saves a little bandwidth at
  /// the cost of occasionally clipped word starts.
  final bool audioDtx;

  final VoiceCameraQuality cameraQuality;

  /// The best screen share quality a member may use here. A member's own
  /// screen share preference still applies below this ceiling.
  final YappaScreenShareQuality screenShareMaxQuality;

  /// How many people may be in the deck at once; 0 means no limit. Enforced
  /// by the server.
  final int userLimit;

  const VoiceChannelSettings({
    this.audioBitrateKbps = 96,
    this.audioDtx = false,
    this.cameraQuality = VoiceCameraQuality.p720,
    this.screenShareMaxQuality = YappaScreenShareQuality.high1440p60,
    this.userLimit = 0,
  });

  int get audioBitrateBps => audioBitrateKbps * 1000;

  /// The member's preferred screen share quality, lowered to this deck's
  /// ceiling when it is above it.
  YappaScreenShareQuality effectiveScreenShareQuality(
    YappaScreenShareQuality preferred,
  ) => preferred.index > screenShareMaxQuality.index
      ? screenShareMaxQuality
      : preferred;

  VoiceChannelSettings copyWith({
    int? audioBitrateKbps,
    bool? audioDtx,
    VoiceCameraQuality? cameraQuality,
    YappaScreenShareQuality? screenShareMaxQuality,
    int? userLimit,
  }) => VoiceChannelSettings(
    audioBitrateKbps: audioBitrateKbps ?? this.audioBitrateKbps,
    audioDtx: audioDtx ?? this.audioDtx,
    cameraQuality: cameraQuality ?? this.cameraQuality,
    screenShareMaxQuality: screenShareMaxQuality ?? this.screenShareMaxQuality,
    userLimit: userLimit ?? this.userLimit,
  );

  Map<String, dynamic> toJson() => {
    'audioBitrateKbps': audioBitrateKbps,
    'audioDtx': audioDtx,
    'cameraQuality': cameraQuality.wireName,
    'screenShareMaxQuality': screenShareMaxQuality.name,
    'userLimit': userLimit,
  };

  /// Reads server JSON. Anything missing, malformed or out of range falls
  /// back to its default, so a newer server never breaks an older client.
  factory VoiceChannelSettings.fromJson(Object? json) {
    if (json is! Map) return defaults;
    final bitrate = json['audioBitrateKbps'];
    final limit = json['userLimit'];
    final dtx = json['audioDtx'];
    return VoiceChannelSettings(
      audioBitrateKbps:
          bitrate is int &&
              bitrate >= minAudioBitrateKbps &&
              bitrate <= maxAudioBitrateKbps
          ? bitrate
          : defaults.audioBitrateKbps,
      audioDtx: dtx is bool ? dtx : defaults.audioDtx,
      cameraQuality: VoiceCameraQuality.values.firstWhere(
        (value) => value.wireName == json['cameraQuality'],
        orElse: () => defaults.cameraQuality,
      ),
      screenShareMaxQuality: YappaScreenShareQuality.values.firstWhere(
        (value) => value.name == json['screenShareMaxQuality'],
        orElse: () => defaults.screenShareMaxQuality,
      ),
      userLimit: limit is int && limit >= 0 && limit <= maxUserLimit
          ? limit
          : defaults.userLimit,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is VoiceChannelSettings &&
      other.audioBitrateKbps == audioBitrateKbps &&
      other.audioDtx == audioDtx &&
      other.cameraQuality == cameraQuality &&
      other.screenShareMaxQuality == screenShareMaxQuality &&
      other.userLimit == userLimit;

  @override
  int get hashCode => Object.hash(
    audioBitrateKbps,
    audioDtx,
    cameraQuality,
    screenShareMaxQuality,
    userLimit,
  );
}
