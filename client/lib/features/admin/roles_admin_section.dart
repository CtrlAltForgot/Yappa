import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../models/member_model.dart';
import '../settings/settings_shell.dart';

/// Server Admin page that lists every member with their role. The owner can
/// make a member an admin, or an admin a member again; admins see the same
/// list without the controls.
class RolesAdminSection extends StatefulWidget {
  final AppState appState;

  const RolesAdminSection({super.key, required this.appState});

  @override
  State<RolesAdminSection> createState() => _RolesAdminSectionState();
}

class _RolesAdminSectionState extends State<RolesAdminSection> {
  String? _busyMemberId;
  String? _error;
  String? _message;

  static int _rank(Member member) => member.isOwner
      ? 0
      : member.isAdmin
      ? 1
      : 2;

  String _clean(Object error) =>
      error.toString().replaceFirst(RegExp(r'^Exception: '), '');

  Future<void> _setRole(Member member, String role) async {
    if (_busyMemberId != null || member.role == role) return;
    setState(() {
      _busyMemberId = member.id;
      _error = null;
      _message = null;
    });
    try {
      await widget.appState.setMemberRoleOnSelectedServer(member, role);
      if (!mounted) return;
      setState(() {
        _message = role == 'admin'
            ? '${member.name} is now an admin.'
            : '${member.name} is a member again.';
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = _clean(error));
    } finally {
      if (mounted) setState(() => _busyMemberId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.appState,
      builder: (context, _) {
        final canChange =
            widget.appState.selectedServerPermissions.canManageRoles;
        final members = [...widget.appState.selectedMembers]
          ..sort((a, b) {
            final byRank = _rank(a).compareTo(_rank(b));
            if (byRank != 0) return byRank;
            return a.name.toLowerCase().compareTo(b.name.toLowerCase());
          });
        return ListView(
          padding: const EdgeInsets.only(bottom: 8),
          children: [
            SettingsCard(
              title: 'What each role can do',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const _RoleSummary(
                    emoji: '👑',
                    name: 'Owner',
                    text:
                        'Everything. Only the owner can change roles, '
                        'install server updates, and kick or ban admins.',
                  ),
                  const SizedBox(height: 10),
                  const _RoleSummary(
                    emoji: '🛡️',
                    name: 'Admin',
                    text:
                        'Server Admin settings, channels and categories, '
                        'kicking and banning members, /clear, and running '
                        'the calendar, files and DJ.',
                  ),
                  const SizedBox(height: 10),
                  const _RoleSummary(
                    emoji: '💬',
                    name: 'Member',
                    text: 'Chat, voice, and whatever the server shares.',
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            SettingsCard(
              title: 'Members',
              subtitle: canChange
                  ? 'Pick a role for each person. Changes apply right away, '
                        'without them signing in again.'
                  : 'Only the server owner can change roles.',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_message != null) ...[
                    Text(_message!, key: const ValueKey('roles-message')),
                    const SizedBox(height: 4),
                  ],
                  if (_error != null) ...[
                    Text(
                      _error!,
                      key: const ValueKey('roles-error'),
                      style: const TextStyle(
                        color: Color(0xFFFFB4BF),
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                  ],
                  for (final member in members)
                    _MemberRoleRow(
                      key: ValueKey('role-row-${member.id}'),
                      member: member,
                      busy: _busyMemberId == member.id,
                      onChanged:
                          canChange && !member.isOwner && _busyMemberId == null
                          ? (role) => _setRole(member, role)
                          : null,
                    ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

class _RoleSummary extends StatelessWidget {
  final String emoji;
  final String name;
  final String text;

  const _RoleSummary({
    required this.emoji,
    required this.name,
    required this.text,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 28,
          child: Text(emoji, style: yappaEmojiTextStyle(16, height: 1.2)),
        ),
        SizedBox(
          width: 76,
          child: Text(
            name,
            style: const TextStyle(fontWeight: FontWeight.w800),
          ),
        ),
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              color: NewChatColors.textMuted,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }
}

class _MemberRoleRow extends StatelessWidget {
  final Member member;
  final bool busy;
  final ValueChanged<String>? onChanged;

  const _MemberRoleRow({
    super.key,
    required this.member,
    required this.busy,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final showUsername =
        member.username.isNotEmpty && member.username != member.name;
    return Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: NewChatColors.panelAlt,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: NewChatColors.outline),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  member.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
                if (showUsername)
                  Text(
                    member.username,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: NewChatColors.textMuted,
                      fontSize: 12,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          if (busy)
            const Padding(
              padding: EdgeInsets.only(right: 12),
              child: SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          if (member.isOwner || onChanged == null && !busy)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
              child: Text(
                member.roleLabel,
                key: ValueKey('role-label-${member.id}'),
                style: TextStyle(
                  color: member.isOwner
                      ? NewChatColors.warning
                      : member.isAdmin
                      ? NewChatColors.info
                      : NewChatColors.textMuted,
                  fontWeight: FontWeight.w800,
                ),
              ),
            )
          else
            SegmentedButton<String>(
              key: ValueKey('role-picker-${member.id}'),
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: 'member', label: Text('Member')),
                ButtonSegment(value: 'admin', label: Text('Admin')),
              ],
              selected: {member.isAdmin ? 'admin' : 'member'},
              onSelectionChanged: onChanged == null
                  ? null
                  : (selection) => onChanged!(selection.first),
            ),
        ],
      ),
    );
  }
}
