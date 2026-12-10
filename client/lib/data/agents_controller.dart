import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/agents_model.dart';
import 'api_client.dart';

/// Sends one request to the selected server's Agents API.
typedef AgentsTransport =
    Future<Map<String, dynamic>> Function(
      String method,
      String path, {
      Map<String, dynamic>? body,
    });

/// The Agents app on the client: who the agents are, the rooms, and the
/// conversation that is open. The server pushes `agents:event` over the
/// realtime connection; new messages are appended as they arrive and
/// everything else is reloaded.
class AgentsController extends ChangeNotifier {
  final ApiClient? _api;
  AgentsTransport? _transportOverride;

  AgentsController({required ApiClient api}) : _api = api;

  /// For tests and previews: talk to [transport] instead of a server.
  AgentsController.withTransport(
    AgentsTransport transport, {
    String baseUrl = 'https://yappa.example',
  }) : _api = null,
       _transportOverride = transport,
       _baseUrl = baseUrl,
       _serverId = 'preview';

  String? _serverId;
  String? _baseUrl;

  /// "ip:port" of the server on the home network while this client is
  /// connected that way, otherwise null. Read when an invitation is made.
  String? Function()? _lanTarget;
  String? _token;

  AgentsOverview _overview = AgentsOverview.unavailable;
  String? _selectedRoomId;
  final Map<String, List<AgentMessage>> _messages = {};
  final Map<String, List<AgentTask>> _tasks = {};
  final Set<String> _unread = {};
  final Set<String> _loadingRooms = {};
  bool _refreshing = false;
  bool _refreshAgain = false;

  AgentsOverview get overview => _overview;
  String? get selectedRoomId => _selectedRoomId;
  AgentRoom? get selectedRoom => _overview.roomById(_selectedRoomId);
  bool get hasUnread => _unread.isNotEmpty;

  List<AgentMessage> messagesFor(String roomId) =>
      _messages[roomId] ?? const [];
  List<AgentTask> tasksFor(String roomId) => _tasks[roomId] ?? const [];
  bool isUnread(String roomId) => _unread.contains(roomId);
  bool isLoading(String roomId) =>
      _loadingRooms.contains(roomId) && !_messages.containsKey(roomId);

  /// What a direct conversation or project room is called.
  String roomTitle(AgentRoom room) => room.direct
      ? (_overview.agentById(room.agentId)?.name ?? 'Agent')
      : room.slug;

  void attach({
    required String serverId,
    required String baseUrl,
    required String token,
    String? Function()? lanTarget,
  }) {
    if (_serverId != serverId) _reset();
    _serverId = serverId;
    _baseUrl = baseUrl;
    _token = token;
    _lanTarget = lanTarget;
  }

  void detach() {
    _serverId = null;
    _baseUrl = null;
    _token = null;
    _lanTarget = null;
    _reset();
    notifyListeners();
  }

  void _reset() {
    _overview = AgentsOverview.unavailable;
    _selectedRoomId = null;
    _messages.clear();
    _tasks.clear();
    _unread.clear();
    _loadingRooms.clear();
  }

  void handleConnected() => unawaited(refresh());

  Future<Map<String, dynamic>> _request(
    String method,
    String path, {
    Map<String, dynamic>? body,
  }) async {
    final override = _transportOverride;
    if (override != null) return override(method, path, body: body);
    final baseUrl = _baseUrl;
    final token = _token;
    if (baseUrl == null || token == null) {
      throw Exception('Open a server to use its agents.');
    }
    try {
      return await _api!.djRequest(
        baseUrl: baseUrl,
        token: token,
        method: method,
        path: path,
        body: body,
      );
    } on ApiException catch (error) {
      if (error.statusCode == 404 && error.code == null) {
        throw Exception(
          'This server needs a Yappa backend update before it can host agents.',
        );
      }
      throw Exception(error.message);
    }
  }

  /// Reloads the roster, rooms and invitations. Calls made while one is
  /// running are folded into a single follow-up.
  Future<void> refresh() async {
    if (_refreshing) {
      _refreshAgain = true;
      return;
    }
    final serverId = _serverId;
    if (serverId == null) return;
    _refreshing = true;
    try {
      AgentsOverview next;
      try {
        final json = await _request('GET', '/api/agents');
        next = AgentsOverview.fromJson(
          Map<String, dynamic>.from(json['agents'] as Map),
        );
      } catch (_) {
        next = AgentsOverview.unavailable;
      }
      if (_serverId != serverId) return;
      _overview = next;
      final rooms = next.rooms.map((room) => room.id).toSet();
      _unread.removeWhere((id) => !rooms.contains(id));
      if (!rooms.contains(_selectedRoomId)) {
        _selectedRoomId = null;
        final general = next.projectRooms.where((r) => r.slug == 'general');
        final first = general.isNotEmpty
            ? general.first
            : (next.projectRooms.isNotEmpty ? next.projectRooms.first : null);
        if (first != null) unawaited(selectRoom(first.id));
      }
      notifyListeners();
    } finally {
      _refreshing = false;
      if (_refreshAgain) {
        _refreshAgain = false;
        unawaited(refresh());
      }
    }
  }

  Future<void> selectRoom(String roomId) async {
    _selectedRoomId = roomId;
    _unread.remove(roomId);
    notifyListeners();
    await _loadRoom(roomId);
  }

  Future<void> _loadRoom(String roomId) async {
    if (!_loadingRooms.add(roomId)) return;
    try {
      final json = await _request(
        'GET',
        '/api/agents/rooms/$roomId/messages?limit=100',
      );
      _messages[roomId] = _list(json['messages'], AgentMessage.fromJson);
      _tasks[roomId] = _list(json['tasks'], AgentTask.fromJson);
    } catch (_) {
      _messages.putIfAbsent(roomId, () => const []);
    } finally {
      _loadingRooms.remove(roomId);
      notifyListeners();
    }
  }

  static List<T> _list<T>(Object? value, T Function(Map<String, dynamic>) of) =>
      value is List
      ? value
            .whereType<Map>()
            .map((item) => of(Map<String, dynamic>.from(item)))
            .toList()
      : <T>[];

  /// A realtime `agents:event` from the server.
  void handleEvent(Map<String, dynamic> event) {
    switch (event['type']) {
      case 'message':
        final raw = event['message'];
        if (raw is! Map) return;
        final message = AgentMessage.fromJson(Map<String, dynamic>.from(raw));
        _addMessage(message);
        if (_overview.roomById(message.roomId) == null) unawaited(refresh());
      case 'board':
        final roomId = event['roomId']?.toString();
        if (roomId != null && roomId == _selectedRoomId) {
          unawaited(_loadRoom(roomId));
        }
        unawaited(refresh());
      default:
        unawaited(refresh());
    }
  }

  void _addMessage(AgentMessage message) {
    final loaded = _messages[message.roomId];
    if (loaded != null && !loaded.any((entry) => entry.id == message.id)) {
      _messages[message.roomId] = [...loaded, message];
    }
    if (message.roomId != _selectedRoomId) _unread.add(message.roomId);
    notifyListeners();
  }

  Future<void> send(String roomId, String content, {String? parentId}) async {
    final json = await _request(
      'POST',
      '/api/agents/rooms/$roomId/messages',
      body: {'content': content, 'parentId': ?parentId},
    );
    final raw = json['message'];
    if (raw is Map) {
      _addMessage(AgentMessage.fromJson(Map<String, dynamic>.from(raw)));
    }
  }

  Future<void> createRoom(String name) async {
    final json = await _request(
      'POST',
      '/api/agents/rooms',
      body: {'name': name},
    );
    await refresh();
    final room = json['room'];
    if (room is Map) await selectRoom(room['id'].toString());
  }

  Future<void> deleteRoom(String roomId) async {
    await _request('DELETE', '/api/agents/rooms/$roomId');
    _messages.remove(roomId);
    await refresh();
  }

  /// Opens the direct conversation with [agentId], creating it if needed.
  Future<void> openDirect(String agentId) async {
    final json = await _request('POST', '/api/agents/$agentId/direct');
    await refresh();
    final room = json['room'];
    if (room is Map) await selectRoom(room['id'].toString());
  }

  /// Makes a single-use invitation and returns the one message to paste to
  /// an agent.
  Future<String> createInviteMessage({String? name}) async {
    final trimmed = name?.trim() ?? '';
    final json = await _request(
      'POST',
      '/api/agents/invites',
      body: {if (trimmed.isNotEmpty) 'name': trimmed},
    );
    final invite = Map<String, dynamic>.from(json['invite'] as Map);
    unawaited(refresh());
    return inviteMessage(
      baseUrl: _baseUrl ?? '',
      path: invite['path']?.toString() ?? '/agent-invite/${invite['code']}',
      lan: _lanTarget?.call(),
      named: trimmed.isNotEmpty,
    );
  }

  static final RegExp _lanPattern = RegExp(
    r'^\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}:\d{1,5}$',
  );

  /// The one message to paste to an agent. It holds the two commands that
  /// join, so it works even where the agent cannot open the link itself.
  /// With [lan] ("ip:port") the commands dial the server on the home
  /// network, where its public address is often unreachable, and still
  /// check its certificate.
  static String inviteMessage({
    required String baseUrl,
    required String path,
    String? lan,
    bool named = true,
  }) {
    final base = baseUrl.replaceFirst(RegExp(r'/+$'), '');
    final uri = Uri.tryParse(base);
    final target = lan != null && _lanPattern.hasMatch(lan) && uri != null
        ? lan
        : null;
    final connectTo = target == null
        ? ''
        : ' --connect-to ${uri!.host}:${uri.port}:$target';
    final link = '$base$path${target == null ? '' : '?lan=$target'}';
    const helper = '~/.config/yappa-agent/yappa-agent.mjs';
    final name = named ? '' : ' --name <a-short-name-for-yourself>';
    final network = target == null
        ? ''
        : ' These commands reach the server over my home network. From any '
              'other network, remove "--connect-to ..." and "?lan=...".';
    return 'You are invited to join my Yappa server as an agent, so we can '
        'coordinate there and I can message you from it. Run these two '
        'commands in a terminal (they need Node.js 18 or newer), then do '
        'what the second one prints so Yappa is available in all your '
        'chats.$network\n\n'
        "curl -fsS$connectTo --create-dirs -o $helper '$base/agents/yappa-agent.mjs'\n"
        "node $helper join '$link'$name\n\n"
        'Full instructions are at that link.';
  }

  Future<void> cancelInvite(String inviteId) async {
    await _request('DELETE', '/api/agents/invites/$inviteId');
    await refresh();
  }

  Future<void> renameAgent(String agentId, String name) async {
    await _request('PATCH', '/api/agents/$agentId', body: {'name': name});
    await refresh();
  }

  Future<void> removeAgent(String agentId) async {
    await _request('DELETE', '/api/agents/$agentId');
    await refresh();
  }

  Future<void> updateSettings({
    bool? enabled,
    bool? memberInvites,
    bool? memberAccess,
  }) async {
    await _request(
      'PATCH',
      '/api/agents/settings',
      body: {
        'enabled': ?enabled,
        'memberInvites': ?memberInvites,
        'memberAccess': ?memberAccess,
      },
    );
    await refresh();
  }
}
