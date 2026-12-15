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

/// Opens the status menu under [anchor] (global coordinates), using
/// [context]'s overlay, and applies the pick.
Future<void> showPresenceStatusMenu({
  required BuildContext context,
  required PresenceNotificationsController controller,
  required Rect anchor,
}) async {
  final overlay = Overlay.of(context).context.findRenderObject() as RenderBox?;
  if (overlay == null) return;
  final origin = overlay.globalToLocal(anchor.bottomLeft + const Offset(0, 6));
  final selected = await showMenu<PresenceStatus>(
    context: context,
    color: NewChatColors.panel,
    position: RelativeRect.fromRect(
      origin & const Size(1, 1),
      Offset.zero & overlay.size,
    ),
    items: [
      for (final status in PresenceStatus.values)
        PopupMenuItem<PresenceStatus>(
          key: ValueKey('presence-status-${status.wireName}'),
          value: status,
          child: _StatusMenuRow(
            status: status,
            selected: status == controller.status,
          ),
        ),
    ],
  );
  if (selected == null) return;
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

/// The status picker: shows this member's status and opens a menu of
/// Online, Away, Do Not Disturb and Invisible.
///
/// In the window's title bar, which sits outside the app's navigator,
/// [onOpenMenu] opens the menu from the main screen instead.
class PresenceStatusButton extends StatelessWidget {
  final PresenceNotificationsController controller;
  final Future<void> Function(Rect anchor)? onOpenMenu;
  final bool compact;

  const PresenceStatusButton({
    super.key,
    required this.controller,
    this.onOpenMenu,
    this.compact = false,
  });

  void _open(BuildContext context) {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null) return;
    final anchor = box.localToGlobal(Offset.zero) & box.size;
    final open = onOpenMenu;
    if (open != null) {
      open(anchor);
    } else {
      showPresenceStatusMenu(
        context: context,
        controller: controller,
        anchor: anchor,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final shown = controller.shownStatus;
    final label = controller.isAutoAway ? 'Away (idle)' : shown.label;
    final fill = NewChatColors.hover;
    return Tooltip(
      message: 'Set your status',
      child: InkWell(
        key: const ValueKey('presence-status-button'),
        onTap: () => _open(context),
        mouseCursor: SystemMouseCursors.click,
        borderRadius: BorderRadius.circular(compact ? 10 : 14),
        child: Container(
          height: compact ? 30 : 42,
          padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 12),
          decoration: BoxDecoration(
            color: fill,
            borderRadius: BorderRadius.circular(compact ? 10 : 14),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              PresenceDot.status(shown, size: 12, borderColor: fill),
              const SizedBox(width: 7),
              Text(
                label,
                style: TextStyle(
                  color: NewChatColors.textMuted,
                  fontWeight: FontWeight.w700,
                  fontSize: 12.5,
                ),
              ),
              Icon(
                Icons.arrow_drop_down_rounded,
                size: 18,
                color: NewChatColors.textMuted,
              ),
            ],
          ),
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
