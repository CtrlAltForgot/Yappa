class ChatAttachment {
  final String id;
  final String serverId;
  final String channelId;
  final String? messageId;
  final String kind;
  final String name;
  final String originalName;
  final String storedName;
  final String mimeType;
  final int sizeBytes;
  final String url;
  final String relativePath;
  final DateTime createdAt;
  final DateTime? expiresAt;
  final DateTime? deletedAt;

  const ChatAttachment({
    required this.id,
    required this.serverId,
    required this.channelId,
    required this.messageId,
    required this.kind,
    required this.name,
    required this.originalName,
    required this.storedName,
    required this.mimeType,
    required this.sizeBytes,
    required this.url,
    required this.relativePath,
    required this.createdAt,
    required this.expiresAt,
    required this.deletedAt,
  });

  bool get isImage => kind == 'image' || mimeType.startsWith('image/');
  bool get isVideo => kind == 'video' || mimeType.startsWith('video/');
  bool get isAudio => kind == 'audio' || mimeType.startsWith('audio/');

  ChatAttachment copyWith({
    String? id,
    String? serverId,
    String? channelId,
    String? messageId,
    String? kind,
    String? name,
    String? originalName,
    String? storedName,
    String? mimeType,
    int? sizeBytes,
    String? url,
    String? relativePath,
    DateTime? createdAt,
    DateTime? expiresAt,
    DateTime? deletedAt,
  }) {
    return ChatAttachment(
      id: id ?? this.id,
      serverId: serverId ?? this.serverId,
      channelId: channelId ?? this.channelId,
      messageId: messageId ?? this.messageId,
      kind: kind ?? this.kind,
      name: name ?? this.name,
      originalName: originalName ?? this.originalName,
      storedName: storedName ?? this.storedName,
      mimeType: mimeType ?? this.mimeType,
      sizeBytes: sizeBytes ?? this.sizeBytes,
      url: url ?? this.url,
      relativePath: relativePath ?? this.relativePath,
      createdAt: createdAt ?? this.createdAt,
      expiresAt: expiresAt ?? this.expiresAt,
      deletedAt: deletedAt ?? this.deletedAt,
    );
  }

  ChatAttachment resolvedAgainst(String baseUrl) {
    final raw = url.trim();
    if (raw.isEmpty) {
      return this;
    }

    if (raw.startsWith('http://') || raw.startsWith('https://')) {
      return this;
    }

    final normalizedBase = baseUrl.replaceFirst(RegExp(r'/*$'), '');
    final normalizedPath = raw.startsWith('/') ? raw : '/$raw';

    return copyWith(url: '$normalizedBase$normalizedPath');
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'serverId': serverId,
    'channelId': channelId,
    'messageId': messageId,
    'kind': kind,
    'name': name,
    'originalName': originalName,
    'storedName': storedName,
    'mimeType': mimeType,
    'sizeBytes': sizeBytes,
    'url': url,
    'relativePath': relativePath,
    'createdAt': createdAt.toIso8601String(),
    'expiresAt': expiresAt?.toIso8601String(),
    'deletedAt': deletedAt?.toIso8601String(),
  };

  factory ChatAttachment.fromJson(Map<String, dynamic> json) {
    DateTime? parseOptionalDate(dynamic value) {
      if (value == null) return null;
      final text = value.toString().trim();
      if (text.isEmpty) return null;
      return DateTime.tryParse(text);
    }

    return ChatAttachment(
      id: json['id']?.toString() ?? '',
      serverId: json['serverId']?.toString() ?? '',
      channelId: json['channelId']?.toString() ?? '',
      messageId: json['messageId']?.toString(),
      kind: (json['kind'] as String?) ?? 'file',
      name:
          (json['name'] as String?) ??
          (json['originalName'] as String?) ??
          'file',
      originalName:
          (json['originalName'] as String?) ??
          (json['name'] as String?) ??
          'file',
      storedName: (json['storedName'] as String?) ?? '',
      mimeType: (json['mimeType'] as String?) ?? 'application/octet-stream',
      sizeBytes: (json['sizeBytes'] as num?)?.toInt() ?? 0,
      url: (json['url'] as String?) ?? '',
      relativePath: (json['relativePath'] as String?) ?? '',
      createdAt:
          DateTime.tryParse((json['createdAt'] as String?) ?? '') ??
          DateTime.now(),
      expiresAt: parseOptionalDate(json['expiresAt']),
      deletedAt: parseOptionalDate(json['deletedAt']),
    );
  }
}

class ChatReaction {
  final String emoji;
  final List<String> userIds;

  const ChatReaction({required this.emoji, required this.userIds});

  int get count => userIds.length;

  bool includesUser(String? userId) =>
      userId != null && userIds.contains(userId);

  Map<String, dynamic> toJson() => {'emoji': emoji, 'userIds': userIds};

  factory ChatReaction.fromJson(Map<String, dynamic> json) {
    return ChatReaction(
      emoji: json['emoji']?.toString() ?? '',
      userIds: (json['userIds'] as List? ?? const [])
          .map((value) => value.toString())
          .where((value) => value.isNotEmpty)
          .toSet()
          .toList(growable: false),
    );
  }
}

class MessageHistoryPage {
  final List<ChatMessage> messages;
  final String direction;
  final bool hasMore;
  final String? nextCursor;
  final String? forwardCursor;
  final String? backwardCursor;

  const MessageHistoryPage({
    required this.messages,
    required this.direction,
    required this.hasMore,
    required this.nextCursor,
    required this.forwardCursor,
    required this.backwardCursor,
  });
}

/// Where a message this device wrote is on its way to the server. Messages
/// from the server are always [sent].
enum MessageDeliveryState { sent, sending, failed }

class ChatMessage {
  final String id;
  final String channelId;
  final String author;
  final String authorId;
  final String authorRole;
  final String content;
  final DateTime sentAt;
  final DateTime? updatedAt;
  final List<ChatAttachment> attachments;
  final List<ChatReaction> reactions;

  /// Never stored or sent: only this device knows about an unsent message.
  final MessageDeliveryState deliveryState;

  /// Whether a failed message may still be thrown away. False once its
  /// encrypted form exists, because it may already have reached the server.
  final bool canDiscard;

  const ChatMessage({
    required this.id,
    required this.channelId,
    required this.author,
    required this.authorId,
    required this.authorRole,
    required this.content,
    required this.sentAt,
    required this.updatedAt,
    this.attachments = const [],
    this.reactions = const [],
    this.deliveryState = MessageDeliveryState.sent,
    this.canDiscard = false,
  });

  bool get isSending => deliveryState == MessageDeliveryState.sending;
  bool get isUnsent => deliveryState != MessageDeliveryState.sent;
  bool get hasAttachments => attachments.isNotEmpty;
  bool get isEdited => updatedAt != null;

  ChatMessage copyWith({
    String? id,
    String? channelId,
    String? author,
    String? authorId,
    String? authorRole,
    String? content,
    DateTime? sentAt,
    DateTime? updatedAt,
    List<ChatAttachment>? attachments,
    List<ChatReaction>? reactions,
    MessageDeliveryState? deliveryState,
    bool? canDiscard,
  }) {
    return ChatMessage(
      id: id ?? this.id,
      channelId: channelId ?? this.channelId,
      author: author ?? this.author,
      authorId: authorId ?? this.authorId,
      authorRole: authorRole ?? this.authorRole,
      content: content ?? this.content,
      sentAt: sentAt ?? this.sentAt,
      updatedAt: updatedAt ?? this.updatedAt,
      attachments: attachments ?? this.attachments,
      reactions: reactions ?? this.reactions,
      deliveryState: deliveryState ?? this.deliveryState,
      canDiscard: canDiscard ?? this.canDiscard,
    );
  }

  ChatMessage resolvedAgainst(String baseUrl) {
    return copyWith(
      attachments: attachments
          .map((attachment) => attachment.resolvedAgainst(baseUrl))
          .toList(),
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'channelId': channelId,
    'author': author,
    'authorId': authorId,
    'authorRole': authorRole,
    'content': content,
    'sentAt': sentAt.toIso8601String(),
    'updatedAt': updatedAt?.toIso8601String(),
    'attachments': attachments.map((item) => item.toJson()).toList(),
    'reactions': reactions.map((item) => item.toJson()).toList(),
  };

  factory ChatMessage.fromJson(Map<String, dynamic> json) {
    String author = 'Unknown';
    String authorId = '';
    String authorRole = 'member';

    final authorJson = json['author'];
    if (authorJson is Map<String, dynamic>) {
      author =
          (authorJson['name'] as String?) ??
          (authorJson['username'] as String?) ??
          'Unknown';
      authorId = authorJson['id']?.toString() ?? '';
      authorRole = (authorJson['role'] as String?) ?? 'member';
    } else {
      author = (json['author'] as String?) ?? 'Unknown';
      authorId = json['authorId']?.toString() ?? '';
      authorRole = (json['authorRole'] as String?) ?? 'member';
    }

    final rawTime =
        (json['createdAt'] as String?) ?? (json['sentAt'] as String?);
    final sentAt = rawTime == null
        ? DateTime.now()
        : (DateTime.tryParse(rawTime) ?? DateTime.now());
    final rawUpdatedAt =
        (json['updatedAt'] as String?) ?? (json['editedAt'] as String?);
    final updatedAt = rawUpdatedAt == null || rawUpdatedAt.trim().isEmpty
        ? null
        : DateTime.tryParse(rawUpdatedAt);

    final attachmentsJson = (json['attachments'] as List? ?? const [])
        .whereType<Map>()
        .map((item) => ChatAttachment.fromJson(Map<String, dynamic>.from(item)))
        .toList();
    final reactionsJson = (json['reactions'] as List? ?? const [])
        .whereType<Map>()
        .map((item) => ChatReaction.fromJson(Map<String, dynamic>.from(item)))
        .where((item) => item.emoji.isNotEmpty && item.userIds.isNotEmpty)
        .toList(growable: false);

    return ChatMessage(
      id: json['id']?.toString() ?? '',
      channelId: json['channelId']?.toString() ?? '',
      author: author,
      authorId: authorId,
      authorRole: authorRole,
      content: (json['content'] as String?) ?? '',
      sentAt: sentAt,
      updatedAt: updatedAt,
      attachments: attachmentsJson,
      reactions: reactionsJson,
    );
  }
}
