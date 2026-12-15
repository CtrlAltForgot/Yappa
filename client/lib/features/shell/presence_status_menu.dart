import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../data/presence_notifications_controller.dart';
import '../../models/notification_preferences.dart';

/// Colors for each status, shared by the member list and the status menu.
class PresenceColors {
  static const Color online = Color(0xFF54D17A);
  static const Color away = Color(0xFFF2B84B);
  static const Color dnd = Color(0xFFE5484D);

  static Color forPresence(String presence) => switch (presence) {
    'online' => online,
    'away' => away,
    'dnd' => dnd,
    _ => NewChatColors.textMuted,
  };

  static Color forStatus(PresenceStatus status) => switch (status) {
    PresenceStatus.online => online,
    PresenceStatus.away => away,
    PresenceStatus.dnd => dnd,
    PresenceStatus.invisible => NewChatColors.textMuted,
  };
}

/// A round status dot: filled for Online, a crescent for Away, a bar for
/// Do Not Disturb and a ring for Invisible or offline, so the shape tells
/// the status apart as well as the color.
class PresenceDot extends StatelessWidget {
  /// `online`, `away`, `dnd`, `invisible` or `offline`.
  final String presence;
  final double size;
  final Color? borderColor;

  const PresenceDot({
    super.key,
    required this.presence,
    this.size = 12,
    this.borderColor,
  });

  factory PresenceDot.status(
    PresenceStatus status, {
    Key? key,
    double size = 12,
    Color? borderColor,
  }) => PresenceDot(
    key: key,
    presence: status.wireName,
    size: size,
    borderColor: borderColor,
  );

  @override
  Widget build(BuildContext context) {
    final color = PresenceColors.forPresence(presence);
    final border = borderColor ?? NewChatColors.panel;
    final inner = size - 4;
    Widget? mark;
    switch (presence) {
      case 'away':
        mark = Align(
          alignment: const Alignment(-0.9, -0.9),
          child: Container(
            width: inner * 0.55,
            height: inner * 0.55,
            decoration: BoxDecoration(color: border, shape: BoxShape.circle),
          ),
        );
      case 'dnd':
        mark = Center(
          child: Container(
            width: inner * 0.6,
            height: (inner * 0.2).clamp(1.5, 3).toDouble(),
            decoration: BoxDecoration(
              color: border,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        );
      case 'online':
        mark = null;
      default:
        mark = Center(
          child: Container(
            width: inner * 0.45,
            height: inner * 0.45,
            decoration: BoxDecoration(color: border, shape: BoxShape.circle),
          ),
        );
    }
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
        border: Border.all(color: border, width: 2),
      ),
      child: mark,
    );
  }
}

/// A profile picture with this member's status dot over its bottom-right
/// corner, like Discord.
class AvatarWithPresence extends StatelessWidget {
  final Widget avatar;
  final String presence;
  final double dotSize;

  /// Ring around the dot, matching what is behind the avatar.
  final Color? ringColor;

  const AvatarWithPresence({
    super.key,
    required this.avatar,
    required this.presence,
    this.dotSize = 11,
    this.ringColor,
  });

  @override
  Widget build(BuildContext context) {
    final overhang = dotSize * 0.3;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        avatar,
        Positioned(
          right: -overhang,
          bottom: -overhang,
          child: PresenceDot(
            key: ValueKey('avatar-presence-$presence'),
            presence: presence,
            size: dotSize,
            borderColor: ringColor ?? NewChatColors.chrome,
          ),
        ),
      ],
    );
  }
}

class _ProfileSettingsChoice {
  const _ProfileSettingsChoice();
}

/// Opens the profile menu under [anchor] (global coordinates), using
/// [context]'s overlay: Online, Away, Do Not Disturb and Invisible, a
/// divider, then Profile Settings.
Future<void> showPresenceStatusMenu({
  required BuildContext context,
  required PresenceNotificationsController controller,
  required Rect anchor,
  VoidCallback? onProfileSettings,
}) async {
  final overlay = Overlay.of(context).context.findRenderObject() as RenderBox?;
  if (overlay == null) return;
  final origin = overlay.globalToLocal(anchor.bottomLeft + const Offset(0, 6));
  final selected = await showMenu<Object>(
    context: context,
    color: NewChatColors.panel,
    position: RelativeRect.fromRect(
      origin & const Size(1, 1),
      Offset.zero & overlay.size,
    ),
    items: [
      for (final status in PresenceStatus.values)
        PopupMenuItem<Object>(
          key: ValueKey('presence-status-${status.wireName}'),
          value: status,
          child: _StatusMenuRow(
            status: status,
            selected: status == controller.status,
          ),
        ),
      if (onProfileSettings != null) ...[
        const PopupMenuDivider(),
        PopupMenuItem<Object>(
          key: const ValueKey('profile-settings-item'),
          value: const _ProfileSettingsChoice(),
          child: const Row(
            children: [
              Icon(Icons.manage_accounts_rounded, size: 18),
              SizedBox(width: 12),
              Text(
                'Profile Settings',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
            ],
          ),
        ),
      ],
    ],
  );
  if (selected is _ProfileSettingsChoice) {
    onProfileSettings?.call();
    return;
  }
  if (selected is! PresenceStatus) return;
  final failed = await controller.setStatus(selected);
  if (failed.isNotEmpty && context.mounted) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(
          'Could not reach ${failed.join(', ')}. Your status there '
          'updates when you change it again.',
        ),
      ),
    );
  }
}

class _StatusMenuRow extends StatelessWidget {
  final PresenceStatus status;
  final bool selected;

  const _StatusMenuRow({required this.status, required this.selected});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 260,
      child: Row(
        children: [
          PresenceDot.status(status, size: 14),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  status.label,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                Text(
                  status.description,
                  style: TextStyle(
                    color: NewChatColors.textMuted,
                    fontSize: 11.5,
                  ),
                ),
              ],
            ),
          ),
          if (selected)
            Icon(
              Icons.check_rounded,
              size: 18,
              color: NewChatColors.accentGlow,
            ),
        ],
      ),
    );
  }
}
