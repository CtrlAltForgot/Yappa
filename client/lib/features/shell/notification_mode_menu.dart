import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../data/api_client.dart';
import '../../data/presence_notifications_controller.dart';
import '../../models/notification_preferences.dart';

/// Menu entries for muting a server or channel, or turning on persistent
/// notifications for it, shared by the server rail and the channel list.
enum NotificationMenuAction { mute, unmute, persistent, stopPersistent }

/// The two (or one) notification entries for a context menu.
List<PopupMenuEntry<NotificationMenuAction>> notificationMenuItems({
  required NotificationPreference? current,
  required String noun,
}) {
  final now = DateTime.now();
  final muted = current?.mode == NotificationMode.mute;
  final persistent = current?.mode == NotificationMode.persistent;
  return [
    PopupMenuItem<NotificationMenuAction>(
      key: ValueKey('notification-menu-${muted ? 'unmute' : 'mute'}'),
      value: muted
          ? NotificationMenuAction.unmute
          : NotificationMenuAction.mute,
      child: _MenuLabel(
        title: muted ? 'Unmute $noun' : 'Mute $noun…',
        detail: muted
            ? 'Muted ${describeNotificationUntil(current!.until, now)}'
            : null,
      ),
    ),
    PopupMenuItem<NotificationMenuAction>(
      key: ValueKey(
        'notification-menu-${persistent ? 'stop-persistent' : 'persistent'}',
      ),
      value: persistent
          ? NotificationMenuAction.stopPersistent
          : NotificationMenuAction.persistent,
      child: _MenuLabel(
        title: persistent
            ? 'Turn Off Persistent Notifications'
            : 'Persistent Notifications…',
        detail: persistent
            ? 'On ${describeNotificationUntil(current!.until, now)}'
            : null,
      ),
    ),
  ];
}

/// Carries out a chosen [NotificationMenuAction], asking how long first.
Future<void> runNotificationMenuAction({
  required BuildContext context,
  required PresenceNotificationsController controller,
  required NotificationMenuAction action,
  required String serverId,
  String? channelId,
  required String name,
}) async {
  NotificationMode? mode;
  var duration = NotificationDuration.forever;
  switch (action) {
    case NotificationMenuAction.unmute:
    case NotificationMenuAction.stopPersistent:
      mode = null;
    case NotificationMenuAction.mute:
    case NotificationMenuAction.persistent:
      mode = action == NotificationMenuAction.mute
          ? NotificationMode.mute
          : NotificationMode.persistent;
      final picked = await showNotificationDurationDialog(
        context: context,
        mode: mode,
        name: name,
      );
      if (picked == null) return;
      duration = picked;
  }
  try {
    await controller.setNotificationMode(
      serverId: serverId,
      channelId: channelId,
      mode: mode,
      duration: duration,
    );
  } catch (error) {
    if (!context.mounted) return;
    final tooOld =
        error is ApiException &&
        error.statusCode == 404 &&
        error.code != 'channel_not_found';
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(
          tooOld
              ? 'This server needs a Yappa server update for notification settings.'
              : 'Could not save that: $error',
        ),
      ),
    );
  }
}

/// Asks how long to mute (or keep persistent notifications on).
Future<NotificationDuration?> showNotificationDurationDialog({
  required BuildContext context,
  required NotificationMode mode,
  required String name,
}) {
  final muting = mode == NotificationMode.mute;
  return showDialog<NotificationDuration>(
    context: context,
    builder: (context) => AlertDialog(
      backgroundColor: NewChatColors.panel,
      title: Text(muting ? 'Mute $name' : 'Persistent notifications for $name'),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              muting
                  ? 'No notifications from here while muted.'
                  : 'Notifications from here still come through, even in '
                        'Do Not Disturb.',
              style: TextStyle(color: NewChatColors.textMuted, height: 1.4),
            ),
            const SizedBox(height: 16),
            for (final duration in NotificationDuration.values)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: SizedBox(
                  width: double.infinity,
                  child: OutlinedButton(
                    key: ValueKey('notification-duration-${duration.name}'),
                    onPressed: () => Navigator.of(context).pop(duration),
                    child: Text(
                      duration == NotificationDuration.forever
                          ? 'Until I turn it off'
                          : 'For ${duration.label}',
                    ),
                  ),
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
      ],
    ),
  );
}

class _MenuLabel extends StatelessWidget {
  final String title;
  final String? detail;

  const _MenuLabel({required this.title, this.detail});

  @override
  Widget build(BuildContext context) {
    if (detail == null) return Text(title);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(title),
        Text(
          detail!,
          style: TextStyle(color: NewChatColors.textMuted, fontSize: 11.5),
        ),
      ],
    );
  }
}
