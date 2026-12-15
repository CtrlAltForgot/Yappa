import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:yappa/app/app_state.dart';
import 'package:yappa/data/api_client.dart';
import 'package:yappa/features/settings/notification_settings.dart';
import 'package:yappa/data/desktop_notifications.dart';
import 'package:yappa/data/idle_monitor.dart';
import 'package:yappa/data/presence_notifications_controller.dart';
import 'package:yappa/features/shell/presence_status_menu.dart';
import 'package:yappa/models/member_model.dart';
import 'package:yappa/models/message_model.dart';
import 'package:yappa/models/notification_preferences.dart';
import 'package:yappa/models/server_model.dart';

ServerNotificationPreferences prefs(List<Map<String, dynamic>> list) =>
    ServerNotificationPreferences.fromJson(list);

void main() {
  final now = DateTime.utc(2026, 12, 15, 12);

  group('shouldNotifyForMessage', () {
    bool decide({
      PresenceStatus status = PresenceStatus.online,
      ServerNotificationPreferences preferences =
          ServerNotificationPreferences.empty,
      bool enabled = true,
      bool fromMe = false,
      bool inView = false,
    }) => shouldNotifyForMessage(
      notificationsEnabled: enabled,
      status: status,
      preferences: preferences,
      channelId: '7',
      fromMe: fromMe,
      channelInView: inView,
      now: now,
    );

    test('notifies by default, never for own or visible messages', () {
      expect(decide(), isTrue);
      expect(decide(fromMe: true), isFalse);
      expect(decide(inView: true), isFalse);
      expect(decide(enabled: false), isFalse);
    });

    test('Do Not Disturb blocks unless persistent', () {
      expect(decide(status: PresenceStatus.dnd), isFalse);
      expect(
        decide(
          status: PresenceStatus.dnd,
          preferences: prefs([
            {'scope': 'channel', 'channelId': '7', 'mode': 'persistent'},
          ]),
        ),
        isTrue,
      );
      expect(
        decide(
          status: PresenceStatus.dnd,
          preferences: prefs([
            {'scope': 'server', 'mode': 'persistent'},
          ]),
        ),
        isTrue,
      );
      // Invisible and Away still get notifications.
      expect(decide(status: PresenceStatus.invisible), isTrue);
      expect(decide(status: PresenceStatus.away), isTrue);
    });

    test('mute silences; the channel setting beats the server one', () {
      expect(
        decide(
          preferences: prefs([
            {'scope': 'server', 'mode': 'mute'},
          ]),
        ),
        isFalse,
      );
      expect(
        decide(
          preferences: prefs([
            {'scope': 'server', 'mode': 'mute'},
            {'scope': 'channel', 'channelId': '7', 'mode': 'persistent'},
          ]),
        ),
        isTrue,
      );
      expect(
        decide(
          preferences: prefs([
            {'scope': 'server', 'mode': 'persistent'},
            {'scope': 'channel', 'channelId': '7', 'mode': 'mute'},
          ]),
        ),
        isFalse,
      );
      // Another channel's mute does not apply.
      expect(
        decide(
          preferences: prefs([
            {'scope': 'channel', 'channelId': '8', 'mode': 'mute'},
          ]),
        ),
        isTrue,
      );
    });

    test('an expired setting no longer applies', () {
      final expired = prefs([
        {
          'scope': 'server',
          'mode': 'mute',
          'until': now.subtract(const Duration(minutes: 1)).toIso8601String(),
        },
      ]);
      expect(decide(preferences: expired), isTrue);
      final active = prefs([
        {
          'scope': 'server',
          'mode': 'mute',
          'until': now.add(const Duration(minutes: 1)).toIso8601String(),
        },
      ]);
      expect(decide(preferences: active), isFalse);
    });
  });

  test('member presence falls back to isOnline for older servers', () {
    Member parse(Map<String, dynamic> extra) =>
        Member.fromJson({'id': '1', 'username': 'a', ...extra});
    expect(parse({'isOnline': true}).presence, 'online');
    expect(parse({'isOnline': false}).presence, 'offline');
    expect(parse({'isOnline': true, 'presence': 'dnd'}).isDoNotDisturb, isTrue);
    expect(parse({'isOnline': true, 'presence': 'away'}).isAway, isTrue);
    expect(parse({'isOnline': true, 'presence': 'weird'}).presence, 'online');
  });

  group('IdleMonitor', () {
    test('goes idle after 20 minutes of no input', () async {
      var clock = now;
      Duration? systemIdle = Duration.zero;
      final monitor = IdleMonitor(
        systemIdle: () async => systemIdle,
        now: () => clock,
      );
      await monitor.poll();
      expect(monitor.idle.value, isFalse);

      // In-app activity alone keeps someone active only if the system has
      // nothing newer; the smaller idle time wins.
      clock = clock.add(const Duration(minutes: 21));
      systemIdle = const Duration(minutes: 21);
      await monitor.poll();
      expect(monitor.idle.value, isTrue);

      systemIdle = const Duration(seconds: 3);
      await monitor.poll();
      expect(monitor.idle.value, isFalse);
      monitor.dispose();
    });

    test('falls back to input in the window without a system source', () async {
      var clock = now;
      final monitor = IdleMonitor(
        systemIdle: () async => null,
        now: () => clock,
      );
      clock = clock.add(const Duration(minutes: 10));
      monitor.noteActivity();
      clock = clock.add(const Duration(minutes: 19));
      await monitor.poll();
      expect(monitor.idle.value, isFalse);
      clock = clock.add(const Duration(minutes: 2));
      await monitor.poll();
      expect(monitor.idle.value, isTrue);
      monitor.dispose();
    });

    test('counts as idle after a sleep until the computer is used', () async {
      var clock = now;
      Duration systemIdle = Duration.zero;
      final monitor = IdleMonitor(
        systemIdle: () async => systemIdle,
        now: () => clock,
      );
      await monitor.poll();
      // The computer slept for an hour; the first check after waking sees
      // the clock jump. Input timers may have reset during the wake-up.
      clock = clock.add(const Duration(hours: 1));
      systemIdle = const Duration(minutes: 1);
      await monitor.poll();
      expect(monitor.idle.value, isTrue);
      clock = clock.add(const Duration(seconds: 15));
      systemIdle = const Duration(seconds: 2);
      await monitor.poll();
      expect(monitor.idle.value, isFalse);
      monitor.dispose();
    });
  });

  group('PresenceNotificationsController', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    PresenceNotificationsController build(
      List<Map<String, String>> shown, {
      bool inView = false,
    }) {
      final controller = PresenceNotificationsController(
        api: ApiClient(),
        idleMonitor: IdleMonitor(systemIdle: () async => null),
        notifier: DesktopNotifications(),
        now: () => now,
        show:
            ({
              required String title,
              required String body,
              required String serverId,
              required String channelId,
            }) async {
              shown.add({
                'title': title,
                'body': body,
                'serverId': serverId,
                'channelId': channelId,
              });
            },
      );
      controller.attachHost(
        PresenceNotificationsHost(
          signedInServers: () => const [],
          activeServerId: () => 's1',
          myUserId: (_) => 'me',
          channelInView: (_, _) => inView,
          channel: (_, _) => null,
          useLanRoute: (_) => false,
          openChannel: (_, _) {},
        ),
      );
      return controller;
    }

    ChatMessage message({
      String id = 'm1',
      String authorId = 'u2',
      String content = 'hello there',
      DateTime? sentAt,
    }) => ChatMessage(
      id: id,
      channelId: '7',
      author: 'Sam',
      authorId: authorId,
      authorRole: 'member',
      content: content,
      sentAt: sentAt ?? now,
      updatedAt: null,
    );

    test('shows a notification once, with author, channel and server', () {
      final shown = <Map<String, String>>[];
      final controller = build(shown);
      controller.handleIncomingMessage(
        serverId: 's1',
        message: message(),
        serverName: 'Night Wire',
        channelName: 'general',
      );
      controller.handleIncomingMessage(
        serverId: 's1',
        message: message(),
        serverName: 'Night Wire',
        channelName: 'general',
      );
      expect(shown, hasLength(1));
      expect(shown.single['title'], 'Sam (#general · Night Wire)');
      expect(shown.single['body'], 'hello there');
      expect(shown.single['channelId'], '7');
      controller.dispose();
    });

    test('skips own, old, and visible messages', () {
      final shown = <Map<String, String>>[];
      final controller = build(shown);
      controller.handleIncomingMessage(
        serverId: 's1',
        message: message(authorId: 'me'),
      );
      controller.handleIncomingMessage(
        serverId: 's1',
        message: message(
          id: 'old',
          sentAt: now.subtract(const Duration(minutes: 5)),
        ),
      );
      expect(shown, isEmpty);
      controller.dispose();

      final visible = build(shown, inView: true);
      visible.handleIncomingMessage(serverId: 's1', message: message());
      expect(shown, isEmpty);
      visible.dispose();
    });

    test('follows the status and settings the server sends', () {
      final shown = <Map<String, String>>[];
      final controller = build(shown);
      controller.applyServerPreferences('s1', {
        'presenceStatus': 'dnd',
        'notificationPreferences': [
          {'scope': 'channel', 'channelId': '9', 'mode': 'persistent'},
        ],
      });
      expect(controller.status, PresenceStatus.dnd);
      controller.handleIncomingMessage(serverId: 's1', message: message());
      expect(shown, isEmpty);
      controller.handleIncomingEvent(
        serverId: 's1',
        channelId: '9',
        eventId: 'e1',
        authorName: 'Sam',
        fromMe: false,
        sentAt: now,
        body: 'New encrypted message',
      );
      expect(shown, hasLength(1));
      expect(
        controller.preferenceFor('s1', channelId: '9')?.mode,
        NotificationMode.persistent,
      );
      controller.dispose();
    });
  });

  testWidgets('profile menu picks a status and opens Profile Settings', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final controller = PresenceNotificationsController(
      api: ApiClient(),
      idleMonitor: IdleMonitor(systemIdle: () async => null),
      notifier: DesktopNotifications(),
    );
    controller.attachHost(
      PresenceNotificationsHost(
        signedInServers: () => const <({ChatServer server, String token})>[],
        activeServerId: () => null,
        myUserId: (_) => null,
        channelInView: (_, _) => false,
        channel: (_, _) => null,
        useLanRoute: (_) => false,
        openChannel: (_, _) {},
      ),
    );
    var profileOpened = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: ListenableBuilder(
              listenable: controller,
              builder: (context, _) => Builder(
                builder: (buttonContext) => InkWell(
                  key: const ValueKey('profile-button'),
                  onTap: () {
                    final box = buttonContext.findRenderObject() as RenderBox;
                    showPresenceStatusMenu(
                      context: buttonContext,
                      controller: controller,
                      anchor: box.localToGlobal(Offset.zero) & box.size,
                      onProfileSettings: () => profileOpened += 1,
                    );
                  },
                  child: AvatarWithPresence(
                    presence: controller.shownStatus.wireName,
                    avatar: const SizedBox(width: 22, height: 22),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    expect(
      find.byKey(const ValueKey('avatar-presence-online')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('profile-button')));
    await tester.pumpAndSettle();
    for (final label in ['Online', 'Away', 'Do Not Disturb', 'Invisible']) {
      expect(find.text(label), findsOneWidget);
    }
    expect(find.text('Profile Settings'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('presence-status-dnd')));
    await tester.pumpAndSettle();
    expect(controller.status, PresenceStatus.dnd);
    expect(find.byKey(const ValueKey('avatar-presence-dnd')), findsOneWidget);
    expect(profileOpened, 0);

    await tester.tap(find.byKey(const ValueKey('profile-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('profile-settings-item')));
    await tester.pumpAndSettle();
    expect(profileOpened, 1);
    expect(controller.status, PresenceStatus.dnd);
    controller.dispose();
  });

  testWidgets('Notifications settings page lays out and toggles', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(900, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final appState = AppState.empty();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: NotificationSettingsPage(appState: appState)),
      ),
    );
    expect(find.text('Show notifications for new messages'), findsOneWidget);
    expect(find.text('Go Away automatically'), findsOneWidget);
    expect(find.text('Nothing muted or persistent here.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('auto-away-switch')));
    await tester.pump();
    expect(appState.presenceNotifications.autoAwayEnabled, isFalse);
    await tester.tap(
      find.byKey(const ValueKey('desktop-notifications-switch')),
    );
    await tester.pump();
    expect(appState.presenceNotifications.notificationsEnabled, isFalse);
  });
}
