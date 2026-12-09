import 'voice_channel_settings.dart';

enum ChannelType { text, voice }

enum ChannelEncryptionMode { legacy, e2ee, unsupported }

class ChatChannel {
  final String id;
  final String serverId;
  final String name;
  final ChannelType type;
  final int position;
  final String? glyph;
  final DateTime? createdAt;
  final ChannelEncryptionMode encryptionMode;
  final int encryptionVersion;

  /// Stricter rules on top of end-to-end encryption, chosen per channel by
  /// the server owner: a voice call takes a fresh key whenever someone joins,
  /// and the text feed's history is never copied to another device.
  final bool enhancedEncryption;

  /// The sidebar category holding this channel, or null when it sits above
  /// the first category. Always null on servers without categories.
  final String? categoryId;

  /// Quality settings of a voice deck. Defaults on text channels and on
  /// servers older than backend schema 16.
  final VoiceChannelSettings voiceSettings;

  const ChatChannel({
    required this.id,
    required this.serverId,
    required this.name,
    required this.type,
    this.position = 0,
    this.glyph,
    this.createdAt,
    this.encryptionMode = ChannelEncryptionMode.legacy,
    this.encryptionVersion = 0,
    this.enhancedEncryption = false,
    this.categoryId,
    this.voiceSettings = VoiceChannelSettings.defaults,
  });

  /// This channel at another place in the sidebar.
  ChatChannel withPlacement({required int position, String? categoryId}) =>
      ChatChannel(
        id: id,
        serverId: serverId,
        name: name,
        type: type,
        position: position,
        glyph: glyph,
        createdAt: createdAt,
        encryptionMode: encryptionMode,
        encryptionVersion: encryptionVersion,
        enhancedEncryption: enhancedEncryption,
        categoryId: categoryId,
        voiceSettings: voiceSettings,
      );

  /// Text channels carry a feed. Voice channels carry an encrypted side chat
  /// once their server has moved them into the encrypted boundary (backend
  /// schema 10); a legacy voice channel on an older server has no chat.
  bool get hasTextFeed =>
      type == ChannelType.text ||
      (type == ChannelType.voice &&
          encryptionMode == ChannelEncryptionMode.e2ee);

  bool get allowsPlaintextMessaging =>
      encryptionMode == ChannelEncryptionMode.legacy && encryptionVersion == 0;

  Map<String, dynamic> toJson() => {
    'id': id,
    'serverId': serverId,
    'name': name,
    'type': type.name,
    'position': position,
    'glyph': glyph,
    'createdAt': createdAt?.toIso8601String(),
    'encryptionMode': encryptionMode.name,
    'encryptionVersion': encryptionVersion,
    'enhancedEncryption': enhancedEncryption,
    'categoryId': categoryId,
    if (type == ChannelType.voice) 'voiceSettings': voiceSettings.toJson(),
  };

  factory ChatChannel.fromJson(Map<String, dynamic> json) {
    final rawEncryptionMode = json['encryptionMode']?.toString();
    return ChatChannel(
      id: json['id'].toString(),
      serverId: json['serverId'].toString(),
      name: json['name'] as String,
      type: ChannelType.values.firstWhere(
        (value) => value.name == json['type'],
        orElse: () => ChannelType.text,
      ),
      position: (json['position'] as num?)?.toInt() ?? 0,
      glyph: (json['glyph'] as String?)?.trim().isEmpty ?? true
          ? null
          : (json['glyph'] as String).trim(),
      createdAt: json['createdAt'] is String
          ? DateTime.tryParse(json['createdAt'] as String)
          : null,
      encryptionMode: switch (rawEncryptionMode) {
        null => ChannelEncryptionMode.legacy,
        'legacy' => ChannelEncryptionMode.legacy,
        'e2ee' => ChannelEncryptionMode.e2ee,
        _ => ChannelEncryptionMode.unsupported,
      },
      encryptionVersion: (json['encryptionVersion'] as num?)?.toInt() ?? 0,
      enhancedEncryption: json['enhancedEncryption'] == true,
      categoryId: json['categoryId']?.toString(),
      voiceSettings: VoiceChannelSettings.fromJson(json['voiceSettings']),
    );
  }
}
