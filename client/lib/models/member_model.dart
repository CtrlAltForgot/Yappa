import 'voice_models.dart';

class Member {
  final String id;
  final String username;
  final String name;
  final String? avatarUrl;

  /// Bundled font id this member picked for their name on this server, or
  /// null to use each reader's own font. See `YappaFonts`.
  final String? nameFont;

  /// Bundled font id this member picked for their messages on this server.
  final String? messageFont;
  final String role;
  final bool isOnline;
  final String status;

  /// What others see: `online`, `away`, `dnd` or `offline`. Invisible
  /// members are `offline`. Older servers send none, so it follows
  /// [isOnline].
  final String presence;
  final String? voiceChannelId;
  final DateTime? voiceJoinedAt;
  final VoicePresenceState voiceState;
  final DateTime? createdAt;
  final DateTime? lastLoginAt;

  const Member({
    required this.id,
    required this.username,
    required this.name,
    required this.avatarUrl,
    this.nameFont,
    this.messageFont,
    required this.role,
    required this.isOnline,
    required this.status,
    String? presence,
    required this.voiceChannelId,
    required this.voiceJoinedAt,
    required this.voiceState,
    required this.createdAt,
    required this.lastLoginAt,
  }) : presence = presence ?? (isOnline ? 'online' : 'offline');

  bool get isAway => presence == 'away';
  bool get isDoNotDisturb => presence == 'dnd';

  bool get isOwner => role == 'owner';
  bool get isAdmin => role == 'admin';

  /// Name of this member's role as shown in the app.
  String get roleLabel => switch (role) {
    'owner' => 'Owner',
    'admin' => 'Admin',
    _ => 'Member',
  };
  bool get isInVoiceDeck =>
      voiceChannelId != null && voiceChannelId!.trim().isNotEmpty;
  bool get isSpeaking => voiceState.speaking;

  factory Member.fromJson(Map<String, dynamic> json) {
    return Member(
      id: (json['id'] ?? '').toString(),
      username: (json['username'] ?? '').toString(),
      name: (json['name'] ?? json['username'] ?? '').toString(),
      avatarUrl: json['avatarUrl']?.toString(),
      nameFont: _fontId(json['nameFont']),
      messageFont: _fontId(json['messageFont']),
      role: (json['role'] ?? 'member').toString(),
      isOnline: json['isOnline'] == true,
      status: (json['status'] ?? 'offline').toString(),
      presence: _presence(json['presence'], json['isOnline'] == true),
      voiceChannelId: json['voiceChannelId']?.toString(),
      voiceJoinedAt: json['voiceJoinedAt'] == null
          ? null
          : DateTime.tryParse(json['voiceJoinedAt'].toString()),
      voiceState: json['voiceState'] is Map<String, dynamic>
          ? VoicePresenceState.fromJson(
              json['voiceState'] as Map<String, dynamic>,
            )
          : json['voiceState'] is Map
          ? VoicePresenceState.fromJson(
              Map<String, dynamic>.from(json['voiceState'] as Map),
            )
          : const VoicePresenceState.defaults(),
      createdAt: json['createdAt'] == null
          ? null
          : DateTime.tryParse(json['createdAt'].toString()),
      lastLoginAt: json['lastLoginAt'] == null
          ? null
          : DateTime.tryParse(json['lastLoginAt'].toString()),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'username': username,
      'name': name,
      'avatarUrl': avatarUrl,
      'nameFont': nameFont,
      'messageFont': messageFont,
      'role': role,
      'isOnline': isOnline,
      'status': status,
      'presence': presence,
      'voiceChannelId': voiceChannelId,
      'voiceJoinedAt': voiceJoinedAt?.toIso8601String(),
      'voiceState': voiceState.toJson(),
      'createdAt': createdAt?.toIso8601String(),
      'lastLoginAt': lastLoginAt?.toIso8601String(),
    };
  }

  Member copyWith({
    String? id,
    String? username,
    String? name,
    String? avatarUrl,
    String? nameFont,
    String? messageFont,
    bool clearNameFont = false,
    bool clearMessageFont = false,
    String? role,
    bool? isOnline,
    String? status,
    String? presence,
    String? voiceChannelId,
    DateTime? voiceJoinedAt,
    VoicePresenceState? voiceState,
    DateTime? createdAt,
    DateTime? lastLoginAt,
    bool clearAvatarUrl = false,
    bool clearVoiceChannelId = false,
    bool clearVoiceJoinedAt = false,
  }) {
    return Member(
      id: id ?? this.id,
      username: username ?? this.username,
      name: name ?? this.name,
      avatarUrl: clearAvatarUrl ? null : (avatarUrl ?? this.avatarUrl),
      nameFont: clearNameFont ? null : (nameFont ?? this.nameFont),
      messageFont: clearMessageFont ? null : (messageFont ?? this.messageFont),
      role: role ?? this.role,
      isOnline: isOnline ?? this.isOnline,
      status: status ?? this.status,
      presence: presence ?? this.presence,
      voiceChannelId: clearVoiceChannelId
          ? null
          : (voiceChannelId ?? this.voiceChannelId),
      voiceJoinedAt: clearVoiceJoinedAt
          ? null
          : (voiceJoinedAt ?? this.voiceJoinedAt),
      voiceState: voiceState ?? this.voiceState,
      createdAt: createdAt ?? this.createdAt,
      lastLoginAt: lastLoginAt ?? this.lastLoginAt,
    );
  }

  static String _presence(Object? raw, bool isOnline) {
    final value = raw?.toString().trim().toLowerCase();
    if (value == 'online' ||
        value == 'away' ||
        value == 'dnd' ||
        value == 'offline') {
      return value!;
    }
    return isOnline ? 'online' : 'offline';
  }

  static String? _fontId(Object? raw) {
    final value = raw?.toString().trim().toLowerCase();
    return value == null || value.isEmpty ? null : value;
  }
}
