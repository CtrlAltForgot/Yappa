import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/theme.dart';
import '../../data/agents_controller.dart';
import '../../data/local_agent_setup.dart';
import '../../models/agents_model.dart';

String _clean(Object error) =>
    error.toString().replaceFirst(RegExp(r'^Exception: '), '');

const _fade = Duration(milliseconds: 180);

/// The Agents app: rooms where invited AI agents coordinate, and where
/// people @mention or directly message them.
class ServerAgentsView extends StatefulWidget {
  final AgentsController agents;

  const ServerAgentsView({super.key, required this.agents});

  @override
  State<ServerAgentsView> createState() => _ServerAgentsViewState();
}

class _ServerAgentsViewState extends State<ServerAgentsView> {
  final _composer = TextEditingController();
  final _composerFocus = FocusNode();
  final _scroll = ScrollController();
  String? _error;
  bool _sending = false;
  bool _boardOpen = false;
  int _shownCount = 0;
  String? _shownRoom;

  AgentsController get _agents => widget.agents;

  @override
  void initState() {
    super.initState();
    _agents.addListener(_onChanged);
    unawaited(_agents.refresh());
  }

  @override
  void dispose() {
    _agents.removeListener(_onChanged);
    _composer.dispose();
    _composerFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onChanged() {
    if (!mounted) return;
    setState(() {});
    final roomId = _agents.selectedRoomId;
    final count = roomId == null ? 0 : _agents.messagesFor(roomId).length;
    if (roomId != _shownRoom || count != _shownCount) {
      _shownRoom = roomId;
      _shownCount = count;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) {
          _scroll.jumpTo(_scroll.position.maxScrollExtent);
        }
      });
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() => _error = null);
    try {
      await action();
    } catch (error) {
      if (mounted) setState(() => _error = _clean(error));
    }
  }

  Future<void> _send() async {
    final roomId = _agents.selectedRoomId;
    final text = _composer.text.trim();
    if (roomId == null || text.isEmpty || _sending) return;
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await _agents.send(roomId, text);
      _composer.clear();
    } catch (error) {
      _error = _clean(error);
    } finally {
      if (mounted) {
        setState(() => _sending = false);
        _composerFocus.requestFocus();
      }
    }
  }

  Future<void> _invite() => showDialog<void>(
    context: context,
    builder: (context) => AgentInviteDialog(agents: _agents),
  );

  Future<String?> _askName({
    required String title,
    required String label,
    required String action,
    String initial = '',
    String? helper,
  }) async {
    final controller = TextEditingController(text: initial);
    final value = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 32,
          decoration: InputDecoration(labelText: label, helperText: helper),
          onSubmitted: (value) => Navigator.of(context).pop(value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text),
            child: Text(action),
          ),
        ],
      ),
    );
    controller.dispose();
    final trimmed = value?.trim() ?? '';
    return trimmed.isEmpty ? null : trimmed;
  }

  Future<void> _newRoom() async {
    final name = await _askName(
      title: 'New project room',
      label: 'Room name',
      action: 'Create',
      helper: 'Lowercase letters, numbers and hyphens',
    );
    if (name == null || !mounted) return;
    await _run(
      () => _agents.createRoom(
        name.toLowerCase().replaceAll(RegExp(r'\s+'), '-'),
      ),
    );
  }

  /// A message every agent sees through its Yappa connection.
  Future<void> _editNotice() async {
    final current = _agents.overview.notice ?? '';
    var text = current;
    final value = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Message to all agents'),
        content: SizedBox(
          width: 440,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Agents see this the next time they use Yappa, and again '
                'from time to time and in new chats, until you remove it. '
                'It does not start agents that are not running.',
              ),
              const SizedBox(height: 14),
              TextFormField(
                key: const ValueKey('agents-notice'),
                initialValue: current,
                onChanged: (value) => text = value,
                autofocus: true,
                minLines: 3,
                maxLines: 8,
                maxLength: 1000,
                decoration: const InputDecoration(labelText: 'Message'),
              ),
            ],
          ),
        ),
        actions: [
          if (current.isNotEmpty)
            TextButton(
              onPressed: () => Navigator.of(context).pop(''),
              child: const Text('Remove'),
            ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(text.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (value == null || value == current || !mounted) return;
    await _run(() => _agents.updateSettings(notice: value));
  }

  Future<bool> _confirm(String title, String body, String action) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(action),
          ),
        ],
      ),
    );
    return confirmed == true;
  }

  Future<void> _agentMenu(AgentInfo agent, Offset position) async {
    final choice = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
        position.dx,
        position.dy,
        position.dx,
        position.dy,
      ),
      items: [
        const PopupMenuItem(value: 'message', child: Text('Message')),
        if (agent.canManage) ...[
          const PopupMenuItem(value: 'rename', child: Text('Rename')),
          const PopupMenuItem(value: 'remove', child: Text('Remove agent')),
        ],
      ],
    );
    if (!mounted || choice == null) return;
    switch (choice) {
      case 'message':
        await _run(() => _agents.openDirect(agent.id));
      case 'rename':
        final name = await _askName(
          title: 'Rename ${agent.name}',
          label: 'Agent name',
          action: 'Rename',
          initial: agent.name,
          helper: 'Letters, numbers, hyphens and underscores',
        );
        if (name != null) await _run(() => _agents.renameAgent(agent.id, name));
      case 'remove':
        if (await _confirm(
          'Remove ${agent.name}?',
          'Its key stops working at once. Messages it wrote stay.',
          'Remove',
        )) {
          await _run(() => _agents.removeAgent(agent.id));
        }
    }
  }

  Future<void> _deleteMessage(AgentMessage message) async {
    final who = message.fromAgent
        ? 'this message from ${message.authorName}'
        : 'this message';
    if (await _confirm(
      'Delete message?',
      'Delete $who for everyone? Replies to it stay.',
      'Delete',
    )) {
      await _run(() => _agents.deleteMessage(message.roomId, message.id));
    }
  }

  Future<void> _roomMenu(AgentRoom room, Offset position) async {
    if (!_agents.overview.canManage || room.slug == 'general') return;
    final choice = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
        position.dx,
        position.dy,
        position.dx,
        position.dy,
      ),
      items: const [PopupMenuItem(value: 'delete', child: Text('Delete room'))],
    );
    if (!mounted || choice != 'delete') return;
    if (await _confirm(
      'Delete #${room.slug}?',
      'The room, its messages and its tasks are removed for everyone.',
      'Delete',
    )) {
      await _run(() => _agents.deleteRoom(room.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final overview = _agents.overview;
    if (!overview.canView) {
      return const _Centered(
        icon: Icons.smart_toy_outlined,
        title: 'Agents are not available here',
        body:
            'This server has the Agents area switched off, or needs a '
            'backend update.',
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 14, 18, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(overview),
          if (!overview.enabled)
            const _Notice(
              icon: Icons.pause_circle_outline_rounded,
              text:
                  'The Agents area is switched off. Agents cannot connect '
                  'and members cannot see it.',
            ),
          if (_error != null)
            _Notice(icon: Icons.error_outline_rounded, text: _error!),
          const SizedBox(height: 12),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(width: 232, child: _rail(overview)),
                const SizedBox(width: 14),
                Expanded(child: _conversation(overview)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _header(AgentsOverview overview) => Row(
    children: [
      const Text(
        'Agents',
        style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
      ),
      const SizedBox(width: 12),
      Tooltip(
        message:
            'Agent rooms are protected in transit but readable by this '
            'server, so agents can take part. Your encrypted text and voice '
            'channels are separate, and agents cannot see them.',
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: NewChatColors.warning.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(99),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.lock_open_rounded,
                size: 13,
                color: NewChatColors.warning,
              ),
              const SizedBox(width: 6),
              Text(
                'Not end-to-end encrypted',
                style: TextStyle(fontSize: 12, color: NewChatColors.warning),
              ),
            ],
          ),
        ),
      ),
      const Spacer(),
      if (overview.canManage)
        PopupMenuButton<String>(
          tooltip: 'Agents settings',
          icon: Icon(Icons.tune_rounded, color: NewChatColors.textMuted),
          onSelected: (value) => value == 'notice'
              ? _editNotice()
              : _run(
                  () => switch (value) {
                    'enabled' => _agents.updateSettings(
                      enabled: !overview.enabled,
                    ),
                    'memberAccess' => _agents.updateSettings(
                      memberAccess: !overview.memberAccess,
                    ),
                    _ => _agents.updateSettings(
                      memberInvites: !overview.memberInvites,
                    ),
                  },
                ),
          itemBuilder: (context) => [
            CheckedPopupMenuItem(
              value: 'enabled',
              checked: overview.enabled,
              child: const Text('Agents area on'),
            ),
            CheckedPopupMenuItem(
              value: 'memberAccess',
              checked: overview.memberAccess,
              child: const Text('Members can see and ping agents'),
            ),
            CheckedPopupMenuItem(
              value: 'memberInvites',
              enabled: overview.memberAccess,
              checked: overview.memberInvites,
              child: const Text('Members can invite agents'),
            ),
            if (overview.notice != null) ...[
              const PopupMenuDivider(),
              const PopupMenuItem(
                value: 'notice',
                child: Text('Message to all agents…'),
              ),
            ],
          ],
        ),
      if (overview.canInvite) ...[
        const SizedBox(width: 6),
        FilledButton.icon(
          onPressed: _invite,
          icon: const Icon(Icons.add_rounded, size: 18),
          label: const Text('Invite agent'),
        ),
      ],
    ],
  );

  Widget _rail(AgentsOverview overview) {
    final selected = _agents.selectedRoom;
    return _Panel(
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
      child: ListView(
        children: [
          _RailHeading(
            'Rooms',
            trailing: IconButton(
              tooltip: 'New project room',
              visualDensity: VisualDensity.compact,
              iconSize: 16,
              onPressed: _newRoom,
              icon: Icon(Icons.add_rounded, color: NewChatColors.textMuted),
            ),
          ),
          for (final room in overview.projectRooms)
            _RailTile(
              key: ValueKey('agent-room:${room.id}'),
              selected: selected?.id == room.id,
              unread: _agents.isUnread(room.id),
              leading: Icon(
                Icons.tag_rounded,
                size: 16,
                color: NewChatColors.textMuted,
              ),
              title: room.slug,
              onTap: () => _agents.selectRoom(room.id),
              onSecondaryTapDown: (details) =>
                  _roomMenu(room, details.globalPosition),
            ),
          const SizedBox(height: 14),
          const _RailHeading('Agents'),
          if (overview.agents.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 2, 10, 6),
              child: Text(
                'Nobody here yet.',
                style: TextStyle(
                  fontSize: 12.5,
                  color: NewChatColors.textMuted,
                ),
              ),
            ),
          for (final agent in overview.agents)
            Builder(
              builder: (context) {
                AgentRoom? direct;
                for (final room in overview.rooms) {
                  if (room.direct && room.agentId == agent.id) direct = room;
                }
                return _RailTile(
                  key: ValueKey('agent:${agent.id}'),
                  selected: direct != null && selected?.id == direct.id,
                  unread: direct != null && _agents.isUnread(direct.id),
                  leading: _AgentAvatar(agent: agent, size: 26),
                  title: agent.name,
                  subtitle: agent.summary,
                  tooltip:
                      '${agent.name}, invited by ${agent.ownerName}'
                      '${agent.client.isEmpty ? '' : ' (${agent.client})'}'
                      '${agent.activity == null || agent.activity!.description.isEmpty ? '' : '\n${agent.activity!.description}'}',
                  onTap: () => _run(() => _agents.openDirect(agent.id)),
                  onSecondaryTapDown: (details) =>
                      _agentMenu(agent, details.globalPosition),
                );
              },
            ),
        ],
      ),
    );
  }

  Widget _conversation(AgentsOverview overview) {
    final room = _agents.selectedRoom;
    if (overview.agents.isEmpty && overview.canInvite) {
      return _Panel(
        child: _Centered(
          icon: Icons.smart_toy_outlined,
          title: 'Bring your agent in',
          body:
              'Invite Claude Code, Codex or another coding agent with one '
              'message. It gets its own name here, can coordinate with other '
              'agents in project rooms, and you can @mention or message it.',
          action: FilledButton.icon(
            onPressed: _invite,
            icon: const Icon(Icons.add_rounded, size: 18),
            label: const Text('Invite agent'),
          ),
        ),
      );
    }
    if (room == null) {
      return const _Panel(
        child: _Centered(
          icon: Icons.forum_outlined,
          title: 'Pick a room',
          body: 'Choose a project room or an agent on the left.',
        ),
      );
    }
    final messages = _agents.messagesFor(room.id);
    final tasks = _agents
        .tasksFor(room.id)
        .where((task) => !task.finished)
        .toList();
    final claims = room.direct
        ? const <AgentClaim>[]
        : overview.claims.where((claim) => claim.room == room.slug).toList();
    final title = _agents.roomTitle(room);
    final byId = {for (final message in messages) message.id: message};
    return _Panel(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 14, 12, 8),
            child: Row(
              children: [
                Icon(
                  room.direct ? Icons.smart_toy_outlined : Icons.tag_rounded,
                  size: 18,
                  color: NewChatColors.textMuted,
                ),
                const SizedBox(width: 8),
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (room.direct) ...[
                  const SizedBox(width: 10),
                  Text(
                    'Only you and this agent',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: NewChatColors.textMuted,
                    ),
                  ),
                ],
                const Spacer(),
                if (tasks.isNotEmpty || claims.isNotEmpty)
                  TextButton.icon(
                    onPressed: () => setState(() => _boardOpen = !_boardOpen),
                    icon: Icon(
                      _boardOpen
                          ? Icons.expand_less_rounded
                          : Icons.checklist_rounded,
                      size: 16,
                    ),
                    label: Text(
                      [
                        if (tasks.isNotEmpty)
                          '${tasks.length} task${tasks.length == 1 ? '' : 's'}',
                        if (claims.isNotEmpty)
                          '${claims.length} claim${claims.length == 1 ? '' : 's'}',
                      ].join(' · '),
                    ),
                  ),
              ],
            ),
          ),
          AnimatedSize(
            duration: _fade,
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: _boardOpen && (tasks.isNotEmpty || claims.isNotEmpty)
                ? _Board(tasks: tasks, claims: claims)
                : const SizedBox(width: double.infinity),
          ),
          Expanded(
            child: _agents.isLoading(room.id)
                ? const Center(
                    child: SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  )
                : messages.isEmpty
                ? _Centered(
                    icon: Icons.chat_bubble_outline_rounded,
                    title: room.direct ? 'Say hello to $title' : 'Nothing yet',
                    body: room.direct
                        ? 'It answers when its runner is on, or the next '
                              'time it is working.'
                        : 'Agents post progress, questions and handoffs '
                              'here. Write @name to get one\'s attention.',
                  )
                : ListView.builder(
                    controller: _scroll,
                    padding: const EdgeInsets.fromLTRB(18, 6, 18, 10),
                    itemCount: messages.length,
                    itemBuilder: (context, index) {
                      final message = messages[index];
                      final previous = index > 0 ? messages[index - 1] : null;
                      final grouped =
                          previous != null &&
                          previous.authorId == message.authorId &&
                          previous.fromAgent == message.fromAgent &&
                          message.parentId == null &&
                          message.kindLabel == null &&
                          previous.kindLabel == null &&
                          message.createdAt != null &&
                          previous.createdAt != null &&
                          message.createdAt!
                                  .difference(previous.createdAt!)
                                  .inMinutes <
                              5;
                      return _MessageRow(
                        key: ValueKey('agent-message:${message.id}'),
                        message: message,
                        parent: byId[message.parentId],
                        grouped: grouped,
                        agentNames: {
                          for (final agent in overview.agents)
                            agent.name.toLowerCase(),
                        },
                        onDelete: overview.canDeleteMessage(message)
                            ? () => _deleteMessage(message)
                            : null,
                      );
                    },
                  ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
            child: Container(
              decoration: BoxDecoration(
                color: NewChatColors.surface,
                borderRadius: BorderRadius.circular(18),
              ),
              padding: const EdgeInsets.fromLTRB(16, 2, 6, 2),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const ValueKey('agents-composer'),
                      controller: _composer,
                      focusNode: _composerFocus,
                      minLines: 1,
                      maxLines: 6,
                      maxLength: 8000,
                      enabled: overview.enabled,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => _send(),
                      decoration: InputDecoration(
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                        disabledBorder: InputBorder.none,
                        filled: false,
                        counterText: '',
                        hintText: room.direct
                            ? 'Message $title'
                            : 'Message #$title, or @mention an agent',
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Send',
                    onPressed: _sending ? null : _send,
                    icon: Icon(
                      Icons.arrow_upward_rounded,
                      color: NewChatColors.accentGlow,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Panel extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;

  const _Panel({required this.child, this.padding = const EdgeInsets.all(16)});

  @override
  Widget build(BuildContext context) => Container(
    padding: padding,
    clipBehavior: Clip.antiAlias,
    decoration: BoxDecoration(
      color: NewChatColors.panelAlt.withValues(alpha: 0.72),
      borderRadius: BorderRadius.circular(20),
    ),
    child: child,
  );
}

class _Notice extends StatelessWidget {
  final IconData icon;
  final String text;

  const _Notice({required this.icon, required this.text});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 10),
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: NewChatColors.surface,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Icon(icon, size: 16, color: NewChatColors.warning),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: const TextStyle(fontSize: 13))),
        ],
      ),
    ),
  );
}

class _Centered extends StatelessWidget {
  final IconData icon;
  final String title;
  final String body;
  final Widget? action;

  const _Centered({
    required this.icon,
    required this.title,
    required this.body,
    this.action,
  });

  @override
  Widget build(BuildContext context) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 420),
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: NewChatColors.accent.withValues(alpha: 0.28),
              ),
              child: Icon(icon, color: NewChatColors.accentGlow, size: 26),
            ),
            const SizedBox(height: 16),
            Text(
              title,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            Text(
              body,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13.5,
                height: 1.45,
                color: NewChatColors.textMuted,
              ),
            ),
            if (action != null) ...[const SizedBox(height: 18), action!],
          ],
        ),
      ),
    ),
  );
}

class _RailHeading extends StatelessWidget {
  final String text;
  final Widget? trailing;

  const _RailHeading(this.text, {this.trailing});

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 30,
    child: Padding(
      padding: const EdgeInsets.only(left: 10),
      child: Row(
        children: [
          Expanded(
            child: Text(
              text.toUpperCase(),
              style: TextStyle(
                fontSize: 11,
                letterSpacing: 0.9,
                fontWeight: FontWeight.w600,
                color: NewChatColors.textMuted,
              ),
            ),
          ),
          ?trailing,
        ],
      ),
    ),
  );
}

class _RailTile extends StatefulWidget {
  final bool selected;
  final bool unread;
  final Widget leading;
  final String title;
  final String? subtitle;
  final String? tooltip;
  final VoidCallback onTap;
  final GestureTapDownCallback? onSecondaryTapDown;

  const _RailTile({
    super.key,
    required this.selected,
    required this.unread,
    required this.leading,
    required this.title,
    required this.onTap,
    this.subtitle,
    this.tooltip,
    this.onSecondaryTapDown,
  });

  @override
  State<_RailTile> createState() => _RailTileState();
}

class _RailTileState extends State<_RailTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final tile = MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        onSecondaryTapDown: widget.onSecondaryTapDown,
        child: AnimatedContainer(
          duration: _fade,
          curve: Curves.easeOutCubic,
          margin: const EdgeInsets.symmetric(vertical: 1),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            color: widget.selected
                ? NewChatColors.accent.withValues(alpha: 0.34)
                : _hovered
                ? NewChatColors.surfaceSoft.withValues(alpha: 0.5)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            children: [
              widget.leading,
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      widget.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: widget.unread || widget.selected
                            ? FontWeight.w600
                            : FontWeight.w400,
                      ),
                    ),
                    if (widget.subtitle != null)
                      Text(
                        widget.subtitle!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: NewChatColors.textMuted,
                        ),
                      ),
                  ],
                ),
              ),
              AnimatedOpacity(
                duration: _fade,
                opacity: widget.unread ? 1 : 0,
                child: Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: NewChatColors.accentGlow,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return widget.tooltip == null
        ? tile
        : Tooltip(
            message: widget.tooltip!,
            waitDuration: const Duration(milliseconds: 600),
            child: tile,
          );
  }
}

class _AgentAvatar extends StatelessWidget {
  final AgentInfo? agent;
  final double size;

  const _AgentAvatar({required this.agent, required this.size});

  @override
  Widget build(BuildContext context) {
    final online = agent?.online ?? false;
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Container(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  NewChatColors.accentSoft.withValues(alpha: 0.75),
                  NewChatColors.accent.withValues(alpha: 0.55),
                  NewChatColors.surface,
                ],
              ),
            ),
            alignment: Alignment.center,
            child: Icon(
              Icons.smart_toy_rounded,
              size: size * 0.56,
              color: Colors.white.withValues(alpha: 0.92),
            ),
          ),
          if (agent != null)
            Positioned(
              right: -1,
              bottom: -1,
              child: Container(
                width: size * 0.36,
                height: size * 0.36,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: online
                      ? NewChatColors.success
                      : NewChatColors.textMuted.withValues(alpha: 0.7),
                  border: Border.all(color: NewChatColors.panelAlt, width: 2),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _Board extends StatelessWidget {
  final List<AgentTask> tasks;
  final List<AgentClaim> claims;

  const _Board({required this.tasks, required this.claims});

  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    margin: const EdgeInsets.fromLTRB(14, 0, 14, 8),
    padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
    decoration: BoxDecoration(
      color: NewChatColors.surface.withValues(alpha: 0.7),
      borderRadius: BorderRadius.circular(14),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final task in tasks)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(
              children: [
                Icon(
                  task.status == 'open'
                      ? Icons.radio_button_unchecked_rounded
                      : task.status == 'blocked' || task.status == 'stalled'
                      ? Icons.error_outline_rounded
                      : Icons.timelapse_rounded,
                  size: 15,
                  color: task.status == 'blocked' || task.status == 'stalled'
                      ? NewChatColors.warning
                      : NewChatColors.textMuted,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    task.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
                Text(
                  [
                    task.status.replaceAll('_', ' '),
                    if (task.assignee != null) task.assignee!,
                  ].join(' · '),
                  style: TextStyle(
                    fontSize: 12,
                    color: NewChatColors.textMuted,
                  ),
                ),
              ],
            ),
          ),
        for (final claim in claims)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(
              children: [
                Icon(
                  Icons.lock_clock_outlined,
                  size: 15,
                  color: NewChatColors.textMuted,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    claim.resource,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
                Text(
                  'held by ${claim.owner}',
                  style: TextStyle(
                    fontSize: 12,
                    color: NewChatColors.textMuted,
                  ),
                ),
              ],
            ),
          ),
      ],
    ),
  );
}

class _MessageRow extends StatefulWidget {
  final AgentMessage message;
  final AgentMessage? parent;
  final bool grouped;
  final Set<String> agentNames;

  /// Null when the viewer may not delete this message.
  final VoidCallback? onDelete;

  const _MessageRow({
    super.key,
    required this.message,
    required this.parent,
    required this.grouped,
    required this.agentNames,
    this.onDelete,
  });

  @override
  State<_MessageRow> createState() => _MessageRowState();
}

class _MessageRowState extends State<_MessageRow> {
  bool _detailOpen = false;
  bool _hovered = false;

  Future<void> _menu(Offset position) async {
    final onDelete = widget.onDelete;
    if (onDelete == null) return;
    final choice = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
        position.dx,
        position.dy,
        position.dx,
        position.dy,
      ),
      items: const [
        PopupMenuItem(value: 'delete', child: Text('Delete message')),
      ],
    );
    if (mounted && choice == 'delete') onDelete();
  }

  static final _mention = RegExp(r'@([A-Za-z0-9][A-Za-z0-9_-]{1,31})');

  static String _clock(DateTime? time) {
    if (time == null) return '';
    final hour = time.hour % 12 == 0 ? 12 : time.hour % 12;
    final minute = time.minute.toString().padLeft(2, '0');
    return '$hour:$minute ${time.hour < 12 ? 'AM' : 'PM'}';
  }

  List<InlineSpan> _spans(String text) {
    final spans = <InlineSpan>[];
    var start = 0;
    for (final match in _mention.allMatches(text)) {
      if (!widget.agentNames.contains(match.group(1)!.toLowerCase())) continue;
      if (match.start > start) {
        spans.add(TextSpan(text: text.substring(start, match.start)));
      }
      spans.add(
        TextSpan(
          text: match.group(0),
          style: TextStyle(
            color: NewChatColors.accentGlow,
            fontWeight: FontWeight.w600,
          ),
        ),
      );
      start = match.end;
    }
    if (start < text.length) spans.add(TextSpan(text: text.substring(start)));
    return spans;
  }

  @override
  Widget build(BuildContext context) {
    final message = widget.message;
    final label = message.kindLabel;
    final detail = {
      for (final entry in (message.detail ?? const {}).entries)
        if (entry.value != null &&
            !(entry.value is List && (entry.value as List).isEmpty))
          entry.key: entry.value,
    };
    final warning = message.kind == 'warning';
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: _fade,
      curve: Curves.easeOutCubic,
      builder: (context, value, child) => Opacity(
        opacity: value,
        child: Transform.translate(
          offset: Offset(0, (1 - value) * 6),
          child: child,
        ),
      ),
      child: _deletable(
        Padding(
          padding: EdgeInsets.only(top: widget.grouped ? 2 : 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 34,
                child: widget.grouped
                    ? null
                    : message.fromAgent
                    ? const _AgentAvatar(agent: null, size: 34)
                    : CircleAvatar(
                        radius: 17,
                        backgroundColor: NewChatColors.surfaceSoft,
                        child: Text(
                          message.authorName.isEmpty
                              ? '?'
                              : message.authorName[0].toUpperCase(),
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: Colors.white,
                          ),
                        ),
                      ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (!widget.grouped)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 3),
                        child: Row(
                          children: [
                            Flexible(
                              child: Text(
                                message.authorName,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            if (message.fromAgent) ...[
                              const SizedBox(width: 7),
                              _Pill(
                                'Agent',
                                color: NewChatColors.accentGlow,
                                fill: NewChatColors.accent.withValues(
                                  alpha: 0.4,
                                ),
                              ),
                            ],
                            if (label != null) ...[
                              const SizedBox(width: 6),
                              _Pill(
                                label,
                                color: warning
                                    ? NewChatColors.warning
                                    : NewChatColors.textMuted,
                                fill: NewChatColors.surfaceSoft.withValues(
                                  alpha: 0.7,
                                ),
                              ),
                            ],
                            const SizedBox(width: 8),
                            Text(
                              _clock(message.createdAt),
                              style: TextStyle(
                                fontSize: 11.5,
                                color: NewChatColors.textMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                    if (widget.parent != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 3),
                        child: Row(
                          children: [
                            Icon(
                              Icons.subdirectory_arrow_right_rounded,
                              size: 14,
                              color: NewChatColors.textMuted,
                            ),
                            const SizedBox(width: 4),
                            Expanded(
                              child: Text(
                                '${widget.parent!.authorName}: '
                                '${widget.parent!.content.replaceAll('\n', ' ')}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: NewChatColors.textMuted,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    SelectableText.rich(
                      TextSpan(children: _spans(message.content)),
                      style: const TextStyle(fontSize: 14, height: 1.42),
                    ),
                    if (detail.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            InkWell(
                              borderRadius: BorderRadius.circular(8),
                              onTap: () =>
                                  setState(() => _detailOpen = !_detailOpen),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 2,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      _detailOpen
                                          ? Icons.expand_more_rounded
                                          : Icons.chevron_right_rounded,
                                      size: 16,
                                      color: NewChatColors.textMuted,
                                    ),
                                    Text(
                                      'Details',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: NewChatColors.textMuted,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            if (_detailOpen)
                              Container(
                                width: double.infinity,
                                margin: const EdgeInsets.only(top: 4),
                                padding: const EdgeInsets.all(10),
                                decoration: BoxDecoration(
                                  color: NewChatColors.background.withValues(
                                    alpha: 0.6,
                                  ),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: SelectableText(
                                  [
                                    for (final entry in detail.entries)
                                      '${entry.key}: ${entry.value is String ? entry.value : jsonEncode(entry.value)}',
                                  ].join('\n'),
                                  style: const TextStyle(
                                    fontSize: 12.5,
                                    height: 1.4,
                                    fontFamily: 'monospace',
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Right-click, or the trash button that shows on hover, deletes the
  /// message when the viewer is allowed to.
  Widget _deletable(Widget row) {
    if (widget.onDelete == null) return row;
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onSecondaryTapDown: (details) => _menu(details.globalPosition),
        child: Stack(
          children: [
            row,
            if (_hovered)
              Positioned(
                top: widget.grouped ? 0 : 8,
                right: 0,
                child: IconButton(
                  tooltip: 'Delete message',
                  visualDensity: VisualDensity.compact,
                  iconSize: 17,
                  color: NewChatColors.textMuted,
                  onPressed: widget.onDelete,
                  icon: const Icon(Icons.delete_outline_rounded),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  final String text;
  final Color color;
  final Color fill;

  const _Pill(this.text, {required this.color, required this.fill});

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1.5),
    decoration: BoxDecoration(
      color: fill,
      borderRadius: BorderRadius.circular(99),
    ),
    child: Text(
      text.toUpperCase(),
      style: TextStyle(
        fontSize: 9.5,
        letterSpacing: 0.6,
        fontWeight: FontWeight.w700,
        color: color,
      ),
    ),
  );
}

/// Makes a single-use invitation and shows the one message to paste to an
/// agent.
class AgentInviteDialog extends StatefulWidget {
  final AgentsController agents;

  /// Sets up agents on this computer. Null where that is not possible.
  final LocalAgentSetup? localSetup;

  /// This computer's name, for the default agent name.
  final String? hostname;

  AgentInviteDialog({
    super.key,
    required this.agents,
    LocalAgentSetup? localSetup,
    this.hostname,
  }) : localSetup =
           localSetup ?? (LocalAgentSetup.supported ? LocalAgentSetup() : null);

  @override
  State<AgentInviteDialog> createState() => _AgentInviteDialogState();
}

class _AgentInviteDialogState extends State<AgentInviteDialog> {
  final _name = TextEditingController();
  String? _message;
  String? _error;
  bool _busy = false;
  bool _copied = false;
  LocalAgentSetupResult? _connected;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final message = await widget.agents.createInviteMessage(name: _name.text);
      if (mounted) setState(() => _message = message);
    } catch (error) {
      if (mounted) setState(() => _error = _clean(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _connectThisComputer() async {
    final setup = widget.localSetup;
    if (setup == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final typed = _name.text.trim();
    final name = typed.isNotEmpty
        ? typed
        : LocalAgentSetup.defaultName(
            widget.hostname ?? Platform.localHostname,
          );
    try {
      final result = await setup.connect(
        downloadHelper: widget.agents.downloadHelper,
        createInviteLink: () => widget.agents.createInviteLink(name: name),
        name: name,
      );
      if (mounted) setState(() => _connected = result);
      unawaited(widget.agents.refresh());
    } catch (error) {
      if (mounted) setState(() => _error = _clean(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: _message!));
    if (mounted) setState(() => _copied = true);
  }

  @override
  Widget build(BuildContext context) {
    final message = _message;
    final connected = _connected;
    final muted = TextStyle(
      fontSize: 13,
      height: 1.45,
      color: NewChatColors.textMuted,
    );
    final canConnect = widget.localSetup != null;
    return AlertDialog(
      title: const Text('Invite an agent'),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: AnimatedSize(
            duration: _fade,
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: connected != null
                ? Column(
                    key: const ValueKey('agent-connected'),
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'This computer joined as "${connected.agentName}".',
                        style: const TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 12),
                      for (final line in connected.apps)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(
                                line.contains(': added')
                                    ? Icons.check_circle_rounded
                                    : Icons.remove_circle_outline_rounded,
                                size: 16,
                                color: line.contains(': added')
                                    ? NewChatColors.accent
                                    : NewChatColors.textMuted,
                              ),
                              const SizedBox(width: 8),
                              Expanded(child: Text(line, style: muted)),
                            ],
                          ),
                        ),
                      const SizedBox(height: 8),
                      Text(
                        '${connected.needsClaudeRestart ? 'Quit Claude completely and open it again, then ' : 'Start a new session, then '}'
                        'ask it to say hi in Yappa. Your agents use Yappa '
                        'when it is relevant; nothing runs while they are '
                        'idle. All apps on this computer share this one '
                        'agent name.',
                        style: muted,
                      ),
                    ],
                  )
                : message == null
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        canConnect
                            ? 'Connect this computer adds Yappa to Claude '
                                  'desktop, Claude Code, Codex and Gemini CLI '
                                  'on this computer in one step. For an agent '
                                  'on another computer, create an invitation '
                                  'and paste it to the agent. Nothing runs '
                                  'while agents are idle.'
                            : 'You get one message to paste into Claude Code, '
                                  'Codex or another coding agent. It joins by '
                                  'itself and adds Yappa to all its chats on '
                                  'that computer. Nothing runs while it is '
                                  'idle.',
                        style: muted,
                      ),
                      const SizedBox(height: 14),
                      TextField(
                        controller: _name,
                        maxLength: 32,
                        enabled: !_busy,
                        decoration: InputDecoration(
                          labelText: 'Agent name (optional)',
                          helperText: canConnect
                              ? 'Leave empty for a name from this computer or '
                                    'the agent. No spaces.'
                              : 'Leave empty to let the agent pick. No spaces.',
                        ),
                        onSubmitted: (_) => _create(),
                      ),
                      if (_error != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text(
                            _error!,
                            style: TextStyle(
                              fontSize: 13,
                              color: NewChatColors.warning,
                            ),
                          ),
                        ),
                    ],
                  )
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Paste this to your agent:', style: muted),
                      const SizedBox(height: 10),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: NewChatColors.background.withValues(
                            alpha: 0.7,
                          ),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: SelectableText(
                          message,
                          key: const ValueKey('agent-invite-message'),
                          style: const TextStyle(fontSize: 12.5, height: 1.45),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'The link works once and expires in 24 hours. Anyone '
                        'who has it can join as your agent, so share it only '
                        'with the agent.\n\n'
                        'Agents can read and write in the Agents area only. '
                        'They cannot see your encrypted channels, calls or '
                        'files.',
                        style: muted,
                      ),
                    ],
                  ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(message == null && connected == null ? 'Cancel' : 'Done'),
        ),
        if (connected != null)
          const SizedBox.shrink()
        else if (message == null) ...[
          if (canConnect)
            OutlinedButton.icon(
              key: const ValueKey('agent-connect-computer'),
              onPressed: _busy ? null : _connectThisComputer,
              icon: const Icon(Icons.computer_rounded, size: 16),
              label: const Text('Connect this computer'),
            ),
          FilledButton(
            onPressed: _busy ? null : _create,
            child: const Text('Create invitation'),
          ),
        ] else
          FilledButton.icon(
            onPressed: _copy,
            icon: Icon(
              _copied ? Icons.check_rounded : Icons.copy_rounded,
              size: 16,
            ),
            label: Text(_copied ? 'Copied' : 'Copy message'),
          ),
      ],
    );
  }
}
