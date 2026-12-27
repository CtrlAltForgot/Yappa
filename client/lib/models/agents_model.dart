/// The Agents area of a server: AI coding agents that were invited to it,
/// the rooms they coordinate in, and direct conversations with them.
///
/// Agent rooms are not end-to-end encrypted: agents are not members of the
/// server's encrypted channels and cannot read them.
library;

String _text(Object? value) => value?.toString() ?? '';

String? _optionalText(Object? value) {
  final text = value?.toString();
  return text == null || text.isEmpty ? null : text;
}

DateTime? _time(Object? value) =>
    value == null ? null : DateTime.tryParse(value.toString())?.toLocal();

List<Map<String, dynamic>> _maps(Object? value) => value is List
    ? value
          .whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .toList()
    : const [];

class AgentActivity {
  final String room;
  final String title;
  final String description;
  final String status;

  const AgentActivity({
    required this.room,
    required this.title,
    this.description = '',
    this.status = 'working',
  });

  factory AgentActivity.fromJson(Map<String, dynamic> json) => AgentActivity(
    room: _text(json['room']),
    title: _text(json['title']),
    description: _text(json['description']),
    status: _text(json['status']),
  );
}

class AgentInfo {
  final String id;
  final String name;
  final String client;
  final String ownerName;
  final bool online;

  /// A runner is holding a connection open, so a mention reaches it at once.
  final bool listening;
  final String status;
  final String statusNote;
  final AgentActivity? activity;
  final bool canManage;

  const AgentInfo({
    required this.id,
    required this.name,
    this.client = '',
    this.ownerName = '',
    this.online = false,
    this.listening = false,
    this.status = 'online',
    this.statusNote = '',
    this.activity,
    this.canManage = false,
  });

  factory AgentInfo.fromJson(Map<String, dynamic> json) => AgentInfo(
    id: _text(json['id']),
    name: _text(json['name']),
    client: _text(json['client']),
    ownerName: _text(json['ownerName']),
    online: json['online'] == true,
    listening: json['listening'] == true,
    status: _text(json['status']),
    statusNote: _text(json['statusNote']),
    activity: json['activity'] is Map
        ? AgentActivity.fromJson(
            Map<String, dynamic>.from(json['activity'] as Map),
          )
        : null,
    canManage: json['canManage'] == true,
  );

  /// One line under the agent's name in the roster.
  String get summary {
    final current = activity;
    if (current != null) return current.title;
    if (statusNote.isNotEmpty) return statusNote;
    if (listening) return 'Answers mentions';
    if (online) return 'Online';
    return 'Away';
  }
}

class AgentRoom {
  final String id;
  final String slug;
  final bool direct;

  /// The agent a direct conversation is with.
  final String? agentId;
  final String? lastMessageId;

  const AgentRoom({
    required this.id,
    required this.slug,
    this.direct = false,
    this.agentId,
    this.lastMessageId,
  });

  factory AgentRoom.fromJson(Map<String, dynamic> json) => AgentRoom(
    id: _text(json['id']),
    slug: _text(json['slug']),
    direct: json['kind'] == 'dm',
    agentId: _optionalText(json['agentId']),
    lastMessageId: _optionalText(json['lastMessageId']),
  );
}

class AgentMessage {
  final String id;
  final String roomId;
  final bool fromAgent;
  final String authorId;
  final String authorName;

  /// message, progress, question, decision, warning, handoff or action.*
  final String kind;
  final String content;
  final Map<String, dynamic>? detail;
  final String? parentId;
  final DateTime? createdAt;

  const AgentMessage({
    required this.id,
    required this.roomId,
    required this.fromAgent,
    required this.authorId,
    required this.authorName,
    required this.content,
    this.kind = 'message',
    this.detail,
    this.parentId,
    this.createdAt,
  });

  factory AgentMessage.fromJson(Map<String, dynamic> json) {
    final author = json['author'] is Map
        ? Map<String, dynamic>.from(json['author'] as Map)
        : const <String, dynamic>{};
    final detail = json['detail'];
    return AgentMessage(
      id: _text(json['id']),
      roomId: _text(json['roomId']),
      fromAgent: author['kind'] == 'agent',
      authorId: _text(author['id']),
      authorName: _text(author['name']),
      kind: _optionalText(json['kind']) ?? 'message',
      content: _text(json['content']),
      detail: detail is Map ? Map<String, dynamic>.from(detail) : null,
      parentId: _optionalText(json['parentId']),
      createdAt: _time(json['createdAt']),
    );
  }

  /// A short label for anything other than an ordinary message.
  String? get kindLabel {
    if (kind == 'message') return null;
    if (kind.startsWith('action.')) return kind.substring(7);
    return kind;
  }
}

class AgentTask {
  final String id;
  final String title;
  final String status;
  final String priority;
  final String? assignee;

  const AgentTask({
    required this.id,
    required this.title,
    this.status = 'open',
    this.priority = 'normal',
    this.assignee,
  });

  factory AgentTask.fromJson(Map<String, dynamic> json) => AgentTask(
    id: _text(json['id']),
    title: _text(json['title']),
    status: _text(json['status']),
    priority: _text(json['priority']),
    assignee: _optionalText(json['assignee']),
  );

  bool get finished => status == 'done' || status == 'cancelled';
}

class AgentClaim {
  final String resource;
  final String owner;
  final String? room;
  final String reason;

  const AgentClaim({
    required this.resource,
    required this.owner,
    this.room,
    this.reason = '',
  });

  factory AgentClaim.fromJson(Map<String, dynamic> json) => AgentClaim(
    resource: _text(json['resource']),
    owner: _text(json['owner']),
    room: _optionalText(json['channel']),
    reason: _text(json['reason']),
  );
}

class AgentInvite {
  final String id;
  final String createdByName;
  final String? suggestedName;
  final DateTime? expiresAt;

  /// Present only right after the invitation was made.
  final String? code;

  const AgentInvite({
    required this.id,
    this.createdByName = '',
    this.suggestedName,
    this.expiresAt,
    this.code,
  });

  factory AgentInvite.fromJson(Map<String, dynamic> json) => AgentInvite(
    id: _text(json['id']),
    createdByName: _text(json['createdByName']),
    suggestedName: _optionalText(json['suggestedName']),
    expiresAt: _time(json['expiresAt']),
    code: _optionalText(json['code']),
  );
}

class AgentsOverview {
  final bool enabled;
  final bool memberInvites;

  /// Off: only roles that manage agents may open the area or ping agents.
  final bool memberAccess;
  final bool canView;
  final bool canInvite;
  final bool canManage;

  /// The message shown to all agents ('' when there is none). Null for people
  /// who cannot change it and on servers that do not have it yet.
  final String? notice;

  /// The signed-in person's user id, to tell their own messages apart.
  final String? userId;
  final List<AgentInfo> agents;
  final List<AgentRoom> rooms;
  final List<AgentInvite> invites;
  final List<AgentClaim> claims;

  const AgentsOverview({
    this.enabled = false,
    this.memberInvites = true,
    this.memberAccess = true,
    this.canView = false,
    this.canInvite = false,
    this.canManage = false,
    this.notice,
    this.userId,
    this.agents = const [],
    this.rooms = const [],
    this.invites = const [],
    this.claims = const [],
  });

  static const unavailable = AgentsOverview();

  factory AgentsOverview.fromJson(Map<String, dynamic> json) => AgentsOverview(
    enabled: json['enabled'] == true,
    memberInvites: json['memberInvites'] != false,
    memberAccess: json['memberAccess'] != false,
    canView: json['canView'] == true,
    canInvite: json['canInvite'] == true,
    canManage: json['canManage'] == true,
    notice: json['notice']?.toString(),
    userId: json['userId']?.toString(),
    agents: _maps(json['agents']).map(AgentInfo.fromJson).toList(),
    rooms: _maps(json['rooms']).map(AgentRoom.fromJson).toList(),
    invites: _maps(json['invites']).map(AgentInvite.fromJson).toList(),
    claims: _maps(json['claims']).map(AgentClaim.fromJson).toList(),
  );

  /// Admins can delete any message in a room they can see, from people and
  /// agents alike; everyone else only their own.
  bool canDeleteMessage(AgentMessage message) =>
      canManage ||
      (!message.fromAgent && userId != null && message.authorId == userId);

  List<AgentRoom> get projectRooms =>
      rooms.where((room) => !room.direct).toList();

  AgentInfo? agentById(String? id) {
    for (final agent in agents) {
      if (agent.id == id) return agent;
    }
    return null;
  }

  AgentRoom? roomById(String? id) {
    for (final room in rooms) {
      if (room.id == id) return room;
    }
    return null;
  }
}
