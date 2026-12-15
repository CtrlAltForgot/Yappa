import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

/// System notifications for new messages: a toast on Windows and a desktop
/// notification (freedesktop, over D-Bus) on Linux.
///
/// Clicking one calls [onOpen] with the server and channel it came from.
class DesktopNotifications {
  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();

  /// Called when a notification is clicked.
  void Function(String serverId, String channelId)? onOpen;

  Future<bool>? _ready;
  int _nextId = 1;

  static bool get supported =>
      !kIsWeb && (Platform.isLinux || Platform.isWindows);

  Future<bool> _initialize() {
    return _ready ??= () async {
      if (!supported) return false;
      try {
        final ok = await _plugin.initialize(
          settings: const InitializationSettings(
            linux: LinuxInitializationSettings(defaultActionName: 'Open'),
            windows: WindowsInitializationSettings(
              appName: 'Yappa',
              appUserModelId: 'CtrlAltForgot.Yappa',
              guid: '6a3c1f0e-5b7d-4b6e-9c3a-2f8e4d1b7a90',
              groupName: 'Yappa messages',
            ),
          ),
          onDidReceiveNotificationResponse: _handleResponse,
        );
        return ok ?? true;
      } catch (_) {
        return false;
      }
    }();
  }

  void _handleResponse(NotificationResponse response) {
    final payload = response.payload;
    if (payload == null || payload.isEmpty) return;
    try {
      final map = jsonDecode(payload);
      if (map is! Map) return;
      final serverId = map['serverId']?.toString() ?? '';
      final channelId = map['channelId']?.toString() ?? '';
      if (serverId.isEmpty || channelId.isEmpty) return;
      onOpen?.call(serverId, channelId);
    } catch (_) {}
  }

  /// Shows one notification. Never throws: a desktop without a
  /// notification service simply shows nothing.
  Future<void> show({
    required String title,
    required String body,
    required String serverId,
    required String channelId,
  }) async {
    if (!await _initialize()) return;
    final id = _nextId;
    _nextId = _nextId >= 100000 ? 1 : _nextId + 1;
    try {
      await _plugin.show(
        id: id,
        title: title,
        body: body,
        notificationDetails: const NotificationDetails(
          linux: LinuxNotificationDetails(
            category: LinuxNotificationCategory.imReceived,
            urgency: LinuxNotificationUrgency.normal,
          ),
          windows: WindowsNotificationDetails(),
        ),
        payload: jsonEncode({'serverId': serverId, 'channelId': channelId}),
      );
    } catch (_) {}
  }
}
