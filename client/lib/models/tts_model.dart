/// One installed text to speech voice.
class TtsVoice {
  /// Piper's name for the voice, such as `en_US-lessac-medium`.
  final String key;
  final String name;
  final String language;
  final String languageName;
  final String quality;

  /// How many different speakers the voice file holds.
  final int speakers;

  /// `builtin` voices ship with the server; `catalog` ones were added.
  final String source;
  final bool enabled;
  final int sizeBytes;

  const TtsVoice({
    required this.key,
    required this.name,
    this.language = '',
    this.languageName = '',
    this.quality = '',
    this.speakers = 1,
    this.source = 'catalog',
    this.enabled = true,
    this.sizeBytes = 0,
  });

  bool get builtin => source == 'builtin';

  /// "Lessac · English (United States)".
  String get label {
    final where = languageName.isNotEmpty ? languageName : language;
    return where.isEmpty ? name : '$name · $where';
  }

  String get qualityLabel => switch (quality) {
    'x_low' => 'Smallest',
    'low' => 'Small',
    'medium' => 'Standard',
    'high' => 'High quality',
    _ => quality,
  };

  factory TtsVoice.fromJson(Map<String, dynamic> json) => TtsVoice(
    key: json['key']?.toString() ?? '',
    name: json['name']?.toString() ?? '',
    language: json['language']?.toString() ?? '',
    languageName: json['languageName']?.toString() ?? '',
    quality: json['quality']?.toString() ?? '',
    speakers: json['speakers'] is num ? (json['speakers'] as num).toInt() : 1,
    source: json['source']?.toString() ?? 'catalog',
    enabled: json['enabled'] != false,
    sizeBytes: json['sizeBytes'] is num
        ? (json['sizeBytes'] as num).toInt()
        : 0,
  );
}

/// A voice from Piper's published list that the owner can add.
class TtsCatalogVoice {
  final TtsVoice voice;
  final bool installed;

  const TtsCatalogVoice({required this.voice, required this.installed});

  factory TtsCatalogVoice.fromJson(Map<String, dynamic> json) =>
      TtsCatalogVoice(
        voice: TtsVoice.fromJson(json),
        installed: json['installed'] == true,
      );
}

/// A voice the server is downloading, or failed to download.
class TtsInstall {
  final String key;
  final bool failed;
  final int receivedBytes;
  final int totalBytes;
  final String? error;

  const TtsInstall({
    required this.key,
    required this.failed,
    this.receivedBytes = 0,
    this.totalBytes = 0,
    this.error,
  });

  double? get progress =>
      totalBytes > 0 ? (receivedBytes / totalBytes).clamp(0.0, 1.0) : null;

  factory TtsInstall.fromJson(Map<String, dynamic> json) => TtsInstall(
    key: json['key']?.toString() ?? '',
    failed: json['state'] == 'failed',
    receivedBytes: json['receivedBytes'] is num
        ? (json['receivedBytes'] as num).toInt()
        : 0,
    totalBytes: json['totalBytes'] is num
        ? (json['totalBytes'] as num).toInt()
        : 0,
    error: json['error']?.toString(),
  );
}

/// A server's text to speech setup, as this account sees it.
class ServerTts {
  /// The owner has TTS switched on.
  final bool enabled;

  /// The server has its speech tools installed.
  final bool toolsReady;

  /// Messages can be read aloud right now.
  final bool ready;
  final bool announceNames;

  /// Members may pick their own voice.
  final bool voiceChoice;
  final int maxChars;
  final String defaultVoice;

  /// The owner stopped TTS from reading this account's messages.
  final bool muted;

  /// Voices this account can use (the owner also sees switched-off ones).
  final List<TtsVoice> voices;

  /// This account's own voice, or null for the server's default.
  final String? myVoiceKey;
  final int? mySpeaker;

  /// This account wants its voice chat messages read aloud.
  final bool speak;

  /// Owner only.
  final List<String> ignoredUserIds;
  final List<TtsInstall> installs;

  const ServerTts({
    this.enabled = false,
    this.toolsReady = true,
    this.ready = false,
    this.announceNames = true,
    this.voiceChoice = true,
    this.maxChars = 1000,
    this.defaultVoice = '',
    this.muted = false,
    this.voices = const <TtsVoice>[],
    this.myVoiceKey,
    this.mySpeaker,
    this.speak = true,
    this.ignoredUserIds = const <String>[],
    this.installs = const <TtsInstall>[],
  });

  /// TTS is off, or the server is too old to have it.
  static const unavailable = ServerTts();

  List<TtsVoice> get usableVoices =>
      voices.where((voice) => voice.enabled).toList(growable: false);

  TtsVoice? voiceFor(String? key) {
    for (final voice in voices) {
      if (voice.key == key) return voice;
    }
    return null;
  }

  /// The voice this account's messages are read in.
  TtsVoice? get effectiveVoice {
    final mine = voiceChoice ? voiceFor(myVoiceKey) : null;
    if (mine != null && mine.enabled) return mine;
    return voiceFor(defaultVoice);
  }

  factory ServerTts.fromJson(Map<String, dynamic> json) {
    List<T> list<T>(Object? value, T Function(Map<String, dynamic>) parse) =>
        value is List
        ? value
              .whereType<Map>()
              .map((entry) => parse(Map<String, dynamic>.from(entry)))
              .toList(growable: false)
        : <T>[];
    final me = json['me'] is Map
        ? Map<String, dynamic>.from(json['me'] as Map)
        : const <String, dynamic>{};
    final ignored = json['ignoredUserIds'];
    return ServerTts(
      enabled: json['enabled'] == true,
      toolsReady: json['toolsReady'] != false,
      ready: json['ready'] == true,
      announceNames: json['announceNames'] != false,
      voiceChoice: json['voiceChoice'] != false,
      maxChars: json['maxChars'] is num
          ? (json['maxChars'] as num).toInt()
          : 1000,
      defaultVoice: json['defaultVoice']?.toString() ?? '',
      muted: json['muted'] == true,
      voices: list(json['voices'], TtsVoice.fromJson),
      myVoiceKey: me['voiceKey']?.toString(),
      mySpeaker: me['speaker'] is num ? (me['speaker'] as num).toInt() : null,
      speak: me['speak'] != false,
      ignoredUserIds: ignored is List
          ? ignored.map((id) => id.toString()).toList(growable: false)
          : const <String>[],
      installs: list(json['installs'], TtsInstall.fromJson),
    );
  }
}

/// One clip the server asked this device to play.
class TtsClip {
  final String id;
  final String channelId;
  final String userId;
  final String audioKey;
  final String mime;
  final int durationMs;

  const TtsClip({
    required this.id,
    required this.channelId,
    required this.userId,
    required this.audioKey,
    required this.mime,
    required this.durationMs,
  });

  String get extension => mime == 'audio/wav' ? 'wav' : 'mp3';

  static TtsClip? fromJson(Map<String, dynamic> json) {
    final audioKey = json['audioKey']?.toString() ?? '';
    // The key becomes part of a file name, so only accept what the server
    // generates.
    if (!RegExp(r'^[A-Za-z0-9_-]{8,64}$').hasMatch(audioKey)) return null;
    return TtsClip(
      id: json['id']?.toString() ?? audioKey,
      channelId: json['channelId']?.toString() ?? '',
      userId: json['userId']?.toString() ?? '',
      audioKey: audioKey,
      mime: json['mime']?.toString() == 'audio/wav'
          ? 'audio/wav'
          : 'audio/mpeg',
      durationMs: json['durationMs'] is num
          ? (json['durationMs'] as num).toInt().clamp(0, 120000)
          : 0,
    );
  }
}
