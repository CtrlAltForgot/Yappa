import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../app/yappa_fonts.dart';
import '../../models/member_model.dart';
import '../../shared/avatar_image.dart';

enum _MemberAction { kick, ban }

class MemberSidebar extends StatelessWidget {
  final List<Member> members;

  /// The signed-in account, which can never moderate itself.
  final String? currentUserId;

  /// Signs a member out everywhere. Null when this account may not kick.
  final Future<void> Function(Member member)? onKickMember;

  /// Bans a member with an optional reason. Null when this account may not
  /// ban.
  final Future<void> Function(Member member, String reason)? onBanMember;

  /// Whether this account may kick or ban admins too (the owner). Admins
  /// may only act on plain members.
  final bool canModerateAdmins;

  const MemberSidebar({
    super.key,
    required this.members,
    this.currentUserId,
    this.canModerateAdmins = false,
    this.onKickMember,
    this.onBanMember,
  });

  bool _canModerate(Member member) =>
      (onKickMember != null || onBanMember != null) &&
      !member.isOwner &&
      (canModerateAdmins || !member.isAdmin) &&
      member.id != currentUserId;

  void _notify(BuildContext context, String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  String _clean(Object error) =>
      error.toString().replaceFirst(RegExp(r'^Exception: '), '');

  Future<void> _showMemberMenu(
    BuildContext context,
    Member member,
    Offset position,
  ) async {
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final action = await showMenu<_MemberAction>(
      context: context,
      color: NewChatColors.panel,
      position: RelativeRect.fromRect(
        Rect.fromPoints(position, position),
        Offset.zero & overlay.size,
      ),
      items: [
        if (onKickMember != null)
          PopupMenuItem<_MemberAction>(
            value: _MemberAction.kick,
            child: Text('Kick ${member.name}'),
          ),
        if (onBanMember != null)
          PopupMenuItem<_MemberAction>(
            value: _MemberAction.ban,
            child: Text('Ban ${member.name}'),
          ),
      ],
    );
    if (action == null || !context.mounted) return;
    switch (action) {
      case _MemberAction.kick:
        await _kick(context, member);
      case _MemberAction.ban:
        await _ban(context, member);
    }
  }

  Future<void> _kick(BuildContext context, Member member) async {
    final kick = onKickMember;
    if (kick == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: NewChatColors.panel,
        title: Text('Kick ${member.name}?'),
        content: Text(
          '${member.name} is signed out on every device and can sign back in.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const ValueKey('member-kick-confirm'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Kick'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await kick(member);
      if (context.mounted) _notify(context, '${member.name} was kicked.');
    } catch (error) {
      if (context.mounted) _notify(context, _clean(error));
    }
  }

  Future<void> _ban(BuildContext context, Member member) async {
    final ban = onBanMember;
    if (ban == null) return;
    final reason = await showDialog<String>(
      context: context,
      builder: (_) => _BanMemberDialog(memberName: member.name),
    );
    if (reason == null) return;
    try {
      await ban(member, reason);
      if (context.mounted) _notify(context, '${member.name} was banned.');
    } catch (error) {
      if (context.mounted) _notify(context, _clean(error));
    }
  }

  @override
  Widget build(BuildContext context) {
    final sortedMembers = [...members]
      ..sort((a, b) {
        final aRank = _sortRank(a);
        final bRank = _sortRank(b);
        if (aRank != bRank) {
          return aRank.compareTo(bRank);
        }
        return a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });

    final onlineMembers = sortedMembers
        .where((member) => member.isOnline)
        .toList();
    final offlineMembers = sortedMembers
        .where((member) => !member.isOnline)
        .toList();

    final items = <_SidebarListItem>[
      _SidebarListItem.header('ONLINE — ${onlineMembers.length}'),
      if (onlineMembers.isEmpty)
        const _SidebarListItem.empty('No one online right now.')
      else
        ...onlineMembers.map(_SidebarListItem.member),
      const _SidebarListItem.spacer(),
      _SidebarListItem.header('OFFLINE — ${offlineMembers.length}'),
      if (offlineMembers.isEmpty)
        const _SidebarListItem.empty('Everybody is online.')
      else
        ...offlineMembers.map(_SidebarListItem.member),
    ];

    return Container(
      width: 280,
      decoration: BoxDecoration(
        color: NewChatColors.panel,
        border: Border(left: BorderSide(color: NewChatColors.outline)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            height: 58,
            padding: const EdgeInsets.symmetric(horizontal: 18),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: NewChatColors.outline)),
            ),
            alignment: Alignment.centerLeft,
            child: Text(
              'Members • ${members.length}',
              style: Theme.of(
                context,
              ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
            ),
          ),
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.fromLTRB(10, 12, 10, 14),
              itemCount: items.length,
              itemBuilder: (context, index) {
                final item = items[index];
                switch (item.kind) {
                  case _SidebarListItemKind.header:
                    return _SectionHeader(label: item.label!);
                  case _SidebarListItemKind.empty:
                    return _EmptyHint(text: item.label!);
                  case _SidebarListItemKind.spacer:
                    return const SizedBox(height: 12);
                  case _SidebarListItemKind.member:
                    final member = item.member!;
                    if (!_canModerate(member)) {
                      return _MemberTile(member: member);
                    }
                    return GestureDetector(
                      key: ValueKey('member-menu-${member.id}'),
                      behavior: HitTestBehavior.opaque,
                      onSecondaryTapDown: (details) => unawaited(
                        _showMemberMenu(
                          context,
                          member,
                          details.globalPosition,
                        ),
                      ),
                      child: _MemberTile(member: member),
                    );
                }
              },
            ),
          ),
        ],
      ),
    );
  }

  int _sortRank(Member member) {
    if (member.isInVoiceDeck) return 0;
    if (member.isOnline) return 1;
    return 2;
  }
}

class _BanMemberDialog extends StatefulWidget {
  final String memberName;

  const _BanMemberDialog({required this.memberName});

  @override
  State<_BanMemberDialog> createState() => _BanMemberDialogState();
}

class _BanMemberDialogState extends State<_BanMemberDialog> {
  final TextEditingController _reason = TextEditingController();

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: NewChatColors.panel,
      title: Text('Ban ${widget.memberName}?'),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${widget.memberName} is signed out and cannot sign back in '
              'until the ban is lifted.',
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _reason,
              maxLength: 200,
              decoration: const InputDecoration(
                labelText: 'Reason',
                counterText: '',
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('member-ban-confirm'),
          onPressed: () => Navigator.of(context).pop(_reason.text.trim()),
          child: const Text('Ban'),
        ),
      ],
    );
  }
}

enum _SidebarListItemKind { header, empty, spacer, member }

class _SidebarListItem {
  final _SidebarListItemKind kind;
  final String? label;
  final Member? member;

  const _SidebarListItem._(this.kind, {this.label, this.member});

  factory _SidebarListItem.header(String label) {
    return _SidebarListItem._(_SidebarListItemKind.header, label: label);
  }

  const _SidebarListItem.empty(String label)
    : this._(_SidebarListItemKind.empty, label: label);

  const _SidebarListItem.spacer() : this._(_SidebarListItemKind.spacer);

  factory _SidebarListItem.member(Member member) {
    return _SidebarListItem._(_SidebarListItemKind.member, member: member);
  }
}

class _SectionHeader extends StatelessWidget {
  final String label;

  const _SectionHeader({required this.label});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 0, 6, 6),
      child: Text(
        label,
        style: TextStyle(
          color: NewChatColors.textMuted,
          fontSize: 11,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.9,
        ),
      ),
    );
  }
}

class _EmptyHint extends StatelessWidget {
  final String text;

  const _EmptyHint({required this.text});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 2, 6, 8),
      child: Text(
        text,
        style: TextStyle(color: NewChatColors.textMuted, fontSize: 12),
      ),
    );
  }
}

class _MemberTile extends StatelessWidget {
  final Member member;

  const _MemberTile({required this.member});

  String _subtitleForMember(Member member) {
    if (member.isInVoiceDeck) {
      return 'In a voice deck';
    }
    if (member.isOnline) {
      if (member.isOwner) return 'Owner';
      return member.isAdmin ? 'Admin' : 'Online';
    }
    return 'Offline';
  }

  @override
  Widget build(BuildContext context) {
    final initial =
        (member.name.isNotEmpty ? member.name.characters.first : '?')
            .toUpperCase();

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
      decoration: BoxDecoration(
        color: member.isInVoiceDeck
            ? const Color(0xFF171C24)
            : NewChatColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: member.isInVoiceDeck
              ? const Color(0xFF324052)
              : NewChatColors.outline,
        ),
      ),
      child: Row(
        children: [
          Stack(
            clipBehavior: Clip.none,
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: Colors.transparent,
                  borderRadius: BorderRadius.circular(12),
                ),
                clipBehavior: Clip.antiAlias,
                alignment: Alignment.center,
                child: _MemberAvatarImage(
                  source: member.avatarUrl,
                  fallbackInitial: initial,
                ),
              ),
              if (member.isOwner)
                Positioned(
                  left: -4,
                  top: -10,
                  child: Transform.rotate(
                    angle: -0.42,
                    alignment: Alignment.bottomRight,
                    child: Text(
                      '👑',
                      style: yappaEmojiTextStyle(13, height: 1),
                    ),
                  ),
                ),
              if (member.isAdmin)
                Positioned(
                  left: -5,
                  top: -8,
                  child: Text(
                    '🛡️',
                    key: ValueKey('admin-badge-${member.id}'),
                    style: yappaEmojiTextStyle(12, height: 1),
                  ),
                ),
              Positioned(
                right: -2,
                bottom: -2,
                child: _PresenceIndicator(member: member),
              ),
            ],
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  member.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: YappaFonts.familyFor(member.nameFont),
                    fontWeight: FontWeight.w800,
                    fontSize: 13,
                    height: 1.1,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  _subtitleForMember(member),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: NewChatColors.textMuted,
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                    height: 1.1,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _MemberAvatarImage extends StatelessWidget {
  final String? source;
  final String fallbackInitial;

  const _MemberAvatarImage({
    required this.source,
    required this.fallbackInitial,
  });

  @override
  Widget build(BuildContext context) {
    return AvatarImage(
      source: source,
      fallbackInitial: fallbackInitial,
      size: 38,
      animate: true,
    );
  }
}

class _PresenceIndicator extends StatelessWidget {
  final Member member;

  const _PresenceIndicator({required this.member});

  @override
  Widget build(BuildContext context) {
    if (member.isInVoiceDeck) {
      return const Icon(Icons.call_rounded, size: 15, color: Color(0xFF54D17A));
    }

    return Container(
      width: 12,
      height: 12,
      decoration: BoxDecoration(
        color: member.isOnline
            ? const Color(0xFF54D17A)
            : NewChatColors.textMuted,
        shape: BoxShape.circle,
        border: Border.all(color: NewChatColors.panel, width: 2),
      ),
    );
  }
}
