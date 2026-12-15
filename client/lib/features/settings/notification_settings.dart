import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../models/notification_preferences.dart';
import '../shell/presence_status_menu.dart';
import 'settings_shell.dart';

/// App Settings › Notifications: desktop notifications, status and
/// automatic Away, and the selected server's mute and persistent settings.
class NotificationSettingsPage extends StatelessWidget {
  final AppState appState;

  const NotificationSettingsPage({super.key, required this.appState});

  @override
  Widget build(BuildContext context) {
    final controller = appState.presenceNotifications;
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final server = appState.selectedServer;
        final now = DateTime.now();
        final preferences = controller.isSignedIn(server.id)
            ? controller
                  .preferencesFor(server.id)
                  .preferences
                  .where((item) => item.isActiveAt(now))
                  .toList()
            : const <NotificationPreference>[];
        final channelNames = {
          for (final channel in appState.channelsForSelectedServer)
            channel.id: channel.name,
        };

        return ListView(
          children: [
            SettingsCard(
              title: 'Desktop notifications',
              subtitle:
                  'A system notification when someone posts while Yappa is '
                  'in the background or another channel is open.',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SwitchListTile.adaptive(
                    key: const ValueKey('desktop-notifications-switch'),
                    value: controller.notificationsEnabled,
                    onChanged: controller.setNotificationsEnabled,
                    contentPadding: EdgeInsets.zero,
                    title: const Text(
                      'Show notifications for new messages',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                    subtitle: Text(
                      'Comes from every server you are signed in to. Do Not '
                      'Disturb and muted servers or channels stay quiet; '
                      'persistent notifications always come through.',
                      style: TextStyle(
                        color: NewChatColors.textMuted,
                        height: 1.35,
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    key: const ValueKey('test-notification-button'),
                    onPressed: controller.notificationsEnabled
                        ? controller.showTestNotification
                        : null,
                    icon: const Icon(Icons.notifications_rounded, size: 18),
                    label: const Text('Send a test notification'),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            SettingsCard(
              title: 'Status',
              subtitle: 'Others see this next to your name on every server.',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final status in PresenceStatus.values)
                        ChoiceChip(
                          key: ValueKey('settings-status-${status.wireName}'),
                          selected: controller.status == status,
                          onSelected: (_) => controller.setStatus(status),
                          avatar: PresenceDot.status(
                            status,
                            size: 12,
                            borderColor: NewChatColors.surface,
                          ),
                          label: Text(status.label),
                        ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    controller.status.description,
                    style: TextStyle(color: NewChatColors.textMuted),
                  ),
                  const SizedBox(height: 10),
                  SwitchListTile.adaptive(
                    key: const ValueKey('auto-away-switch'),
                    value: controller.autoAwayEnabled,
                    onChanged: controller.setAutoAwayEnabled,
                    contentPadding: EdgeInsets.zero,
                    title: const Text(
                      'Go Away automatically',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                    subtitle: Text(
                      'When you are set to Online, show Away after 20 minutes '
                      'without using your PC, or after it wakes from sleep, '
                      'until you use it again.',
                      style: TextStyle(
                        color: NewChatColors.textMuted,
                        height: 1.35,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            SettingsCard(
              title: 'Muted and persistent on ${server.name}',
              subtitle:
                  'Right-click a server or channel to mute it or turn on '
                  'persistent notifications for 1 hour, 24 hours or forever.',
              child: preferences.isEmpty
                  ? Text(
                      'Nothing muted or persistent here.',
                      style: TextStyle(color: NewChatColors.textMuted),
                    )
                  : Column(
                      children: [
                        for (final item in preferences)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(
                              item.mode == NotificationMode.mute
                                  ? Icons.notifications_off_rounded
                                  : Icons.notifications_active_rounded,
                              color: NewChatColors.textMuted,
                            ),
                            title: Text(
                              item.channelId == null
                                  ? 'Whole server'
                                  : '#${channelNames[item.channelId] ?? 'deleted channel'}',
                            ),
                            subtitle: Text(
                              '${item.mode == NotificationMode.mute ? 'Muted' : 'Persistent'} '
                              '${describeNotificationUntil(item.until, now)}',
                            ),
                            trailing: TextButton(
                              onPressed: () => controller.setNotificationMode(
                                serverId: server.id,
                                channelId: item.channelId,
                                mode: null,
                              ),
                              child: const Text('Turn off'),
                            ),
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
