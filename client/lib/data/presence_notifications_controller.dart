import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/channel_model.dart';
import '../models/member_model.dart';
import '../models/message_model.dart';
import '../models/notification_preferences.dart';
import '../models/server_model.dart';
import 'api_client.dart';
import 'desktop_notifications.dart';
import 'idle_monitor.dart';
import 'mls_delivery_models.dart';
import 'realtime_client.dart';

/// What the controller needs to know about the rest of the app.
class PresenceNotificationsHost {
  /// Signed-in servers and their session tokens.
  final List<({ChatServer server, String token})> Function() signedInServers;

  /// The server the app's main connection is on, if any.
  final String? Function() activeServerId;

  /// This account's user id on a server.
  final String? Function(String serverId) myUserId;

  /// Whether the person is looking at this channel right now (window in
  /// front and the channel open).
  final bool Function(String serverId, String channelId) channelInView;

  /// A channel of the active server, for names.
  final ChatChannel? Function(String serverId, String channelId) channel;

  /// Whether to reach a server over the home network.
  final bool Function(ChatServer server) useLanRoute;

  /// Opens a channel after a notification is clicked.
  final void Function(String serverId, String channelId) openChannel;

  const PresenceNotificationsHost({
    required this.signedInServers,
    required this.activeServerId,
    required this.myUserId,
    required this.channelInView,
    required this.channel,
    required this.useLanRoute,
    required this.openChannel,
  });
}

/// Member status (Online, Away, Do Not Disturb, Invisible), automatic Away,
/// and desktop notifications for new messages on every signed-in server.
///
/// The selected server's messages arrive on the app's main connection. For
/// each other signed-in server a light background connection listens for
/// new messages only, so notifications come from all of them, as in
/// Discord. Status and mute/persistent settings are stored per member on
/// each server; picking a status applies it on every signed-in server.
class PresenceNotificationsController extends ChangeNotifier {
  static const _notificationsKey = 'yappa_desktop_notifications';
  static const _autoAwayKey = 'yappa_auto_away';
  static const _statusKey = 'yappa_presence_status';

  /// Messages older than this when they arrive are history, not news.
  static const Duration freshness = Duration(minutes: 2);

  final ApiClient _api;
  final IdleMonitor idleMonitor;
  final DesktopNotifications notifier;
  final DateTime Function() _now;

  /// Shows a notification; replaced in tests.
  final Future<void> Function({
    required String title,
    required String body,
    required String serverId,
    required String channelId,
  })?
  _showOverride;

  PresenceNotificationsHost? _host;
  RealtimeClient? _activeRealtime;
  final Map<String, _BackgroundWatcher> _watchers = {};

  final Map<String, PresenceStatus> _statusByServer = {};
  final Map<String, ServerNotificationPreferences> _preferencesByServer = {};
  PresenceStatus _status = PresenceStatus.online;
  bool _notificationsEnabled = true;
  bool _autoAwayEnabled = true;
  bool _loaded = false;

  final Set<String> _notifiedIds = <String>{};
  final List<String> _notifiedOrder = <String>[];

  PresenceNotificationsController({
    required ApiClient api,
    IdleMonitor? idleMonitor,
    DesktopNotifications? notifier,
    DateTime Function()? now,
    Future<void> Function({
      required String title,
      required String body,
      required String serverId,
      required String channelId,
    })?
    show,
  }) : _api = api,
       idleMonitor = idleMonitor ?? IdleMonitor(),
       notifier = notifier ?? DesktopNotifications(),
       _now = now ?? DateTime.now,
       _showOverride = show {
    this.idleMonitor.idle.addListener(_pushIdle);
    this.notifier.onOpen = _open;
  }

  /// The status this member picked.
  PresenceStatus get status => _status;

  bool get notificationsEnabled => _notificationsEnabled;
  bool get autoAwayEnabled => _autoAwayEnabled;

  /// Whether automatic Away is in effect right now.
  bool get isAutoAway =>
      _autoAwayEnabled &&
      _status == PresenceStatus.online &&
      idleMonitor.idle.value;

  /// The status to draw on this member's own avatar.
  PresenceStatus get shownStatus => isAutoAway ? PresenceStatus.away : _status;

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      _notificationsEnabled = prefs.getBool(_notificationsKey) ?? true;
      _autoAwayEnabled = prefs.getBool(_autoAwayKey) ?? true;
      _status = PresenceStatus.parse(prefs.getString(_statusKey));
    } catch (_) {}
    if (_autoAwayEnabled) idleMonitor.start();
    _listenForInput();
    notifyListeners();
  }

  bool _listeningForInput = false;

  /// Any pointer or key input in Yappa's window counts as using the
  /// computer, wherever it lands.
  void _listenForInput() {
    if (_listeningForInput) return;
    _listeningForInput = true;
    GestureBinding.instance.pointerRouter.addGlobalRoute(_handlePointer);
    HardwareKeyboard.instance.addHandler(_handleKey);
  }

  void _handlePointer(PointerEvent event) => noteActivity();

  bool _handleKey(KeyEvent event) {
    noteActivity();
    return false;
  }

  void attachHost(PresenceNotificationsHost host) {
    _host = host;
    notifier.onOpen = _open;
  }

  void _open(String serverId, String channelId) {
    _host?.openChannel(serverId, channelId);
  }

  // ---------------------------------------------------------------------
  // Settings

  Future<void> setNotificationsEnabled(bool value) async {
    _notificationsEnabled = value;
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_notificationsKey, value);
    } catch (_) {}
  }

  Future<void> setAutoAwayEnabled(bool value) async {
    _autoAwayEnabled = value;
    if (value) {
      idleMonitor.start();
    } else {
      idleMonitor.stop();
    }
    _pushIdle();
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_autoAwayKey, value);
    } catch (_) {}
  }

  /// Shows a sample notification, so the person can check that their
  /// desktop shows Yappa's notifications at all.
  Future<void> showTestNotification() {
    final show = _showOverride ?? notifier.show;
    return show(
      title: 'Yappa',
      body: 'Notifications are working.',
      serverId: '',
      channelId: '',
    );
  }

  /// Input inside Yappa's window counts as using the computer.
  void noteActivity() => idleMonitor.noteActivity();

  // ---------------------------------------------------------------------
  // Status

  /// Picks a status on every signed-in server. Returns the servers that
  /// could not be reached (they pick it up on the next change).
  Future<List<String>> setStatus(PresenceStatus status) async {
    _status = status;
    _pushIdle();
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_statusKey, status.wireName);
    } catch (_) {}

    final failed = <String>[];
    final servers = _host?.signedInServers() ?? const [];
    await Future.wait(
      servers.map((entry) async {
        try {
          final json = await _api.setPresenceStatus(
            baseUrl: entry.server.address,
            token: entry.token,
            status: status.wireName,
          );
          applyServerPreferences(entry.server.id, json, fromServer: false);
        } catch (_) {
          failed.add(entry.server.name);
        }
      }),
    );
    return failed;
  }

  /// A server said what this member's status and notification settings
  /// are (on connect, or after a change from one of their devices).
  void applyServerPreferences(
    String serverId,
    Map<String, dynamic> json, {
    bool fromServer = true,
  }) {
    if (json.containsKey('presenceStatus')) {
      final serverStatus = PresenceStatus.parse(json['presenceStatus']);
      _statusByServer[serverId] = serverStatus;
      // The selected server is the source of truth for what is shown.
      if (fromServer && serverId == _host?.activeServerId()) {
        _status = serverStatus;
        _pushIdle();
      }
    }
    if (json.containsKey('notificationPreferences')) {
      _preferencesByServer[serverId] = ServerNotificationPreferences.fromJson(
        json['notificationPreferences'],
      );
    }
    notifyListeners();
  }

  // ---------------------------------------------------------------------
  // Mute and persistent notifications

  /// Whether this account is signed in to a server.
  bool isSignedIn(String serverId) => (_host?.signedInServers() ?? const [])
      .any((entry) => entry.server.id == serverId);

  ServerNotificationPreferences preferencesFor(String serverId) =>
      _preferencesByServer[serverId] ?? ServerNotificationPreferences.empty;

  /// The active mute or persistent setting of a server (no [channelId]) or
  /// one channel.
  NotificationPreference? preferenceFor(String serverId, {String? channelId}) {
    final prefs = preferencesFor(serverId);
    final now = _now();
    return channelId == null
        ? prefs.forServer(now)
        : prefs.forChannel(channelId, now);
  }

  /// Sets or clears ([mode] null) a server or channel setting.
  Future<void> setNotificationMode({
    required String serverId,
    String? channelId,
    required NotificationMode? mode,
    NotificationDuration duration = NotificationDuration.forever,
  }) async {
    final entry = (_host?.signedInServers() ?? const []).where(
      (item) => item.server.id == serverId,
    );
    if (entry.isEmpty) {
      throw StateError('Sign in to this server first.');
    }
    final json = await _api.setNotificationPreference(
      baseUrl: entry.first.server.address,
      token: entry.first.token,
      channelId: channelId,
      mode: mode?.wireName,
      durationMinutes: mode == null ? null : duration.minutes,
    );
    applyServerPreferences(serverId, json, fromServer: false);
  }

  // ---------------------------------------------------------------------
  // Connections

  /// The app's main connection, for the selected server.
  void attachActiveRealtime(RealtimeClient? realtime) {
    _activeRealtime = realtime;
    realtime?.setIdle(_idleToReport);
    syncBackgroundConnections();
  }

  bool get _idleToReport => _autoAwayEnabled && idleMonitor.idle.value;

  void _pushIdle() {
    final idle = _idleToReport;
    _activeRealtime?.setIdle(idle);
    for (final watcher in _watchers.values) {
      watcher.realtime.setIdle(idle);
    }
    notifyListeners();
  }

  /// Opens a background connection for every signed-in server except the
  /// selected one, and closes the rest.
  void syncBackgroundConnections() {
    final host = _host;
    if (host == null) return;
    final activeId = host.activeServerId();
    final wanted = <String, ({ChatServer server, String token})>{
      for (final entry in host.signedInServers())
        if (entry.server.id != activeId) entry.server.id: entry,
    };
    for (final id in _watchers.keys.toList()) {
      final watcher = _watchers[id]!;
      final entry = wanted[id];
      if (entry == null || entry.token != watcher.token) {
        watcher.realtime.dispose();
        _watchers.remove(id);
      }
    }
    for (final entry in wanted.values) {
      if (_watchers.containsKey(entry.server.id)) continue;
      _watchers[entry.server.id] = _startWatcher(entry.server, entry.token);
    }
  }

  _BackgroundWatcher _startWatcher(ChatServer server, String token) {
    final serverId = server.id;
    late final _BackgroundWatcher watcher;
    final realtime = RealtimeClient(
      onHello: (helloServer, channels, members, voice, meVoiceState) {
        watcher.serverName = helloServer.name;
        watcher.setChannels(channels);
        watcher.setMembers(members);
      },
      onPresenceUpdate: (members, voice) => watcher.setMembers(members),
      onMessage: (message) {
        final channel = watcher.channels[message.channelId];
        handleIncomingMessage(
          serverId: serverId,
          serverName: watcher.serverName,
          channelName: channel?.name,
          message: message,
        );
      },
      onMessageUpdated: (_) {},
      onMessageDeleted: (_, _) {},
      onServerUpdated: (updated, channels, voice) {
        watcher.serverName = updated.name;
        watcher.setChannels(channels);
      },
      onError: (_) {},
      onMlsDelivery: (delivery) => _handleBackgroundEncrypted(
        watcher: watcher,
        serverId: serverId,
        delivery: delivery,
      ),
      onMePreferences: (json) {
        final id = json['id']?.toString();
        if (id != null && id.isNotEmpty) watcher.myUserId = id;
        applyServerPreferences(serverId, json);
      },
      onSessionEnded: (_, _) {
        _watchers.remove(serverId)?.realtime.dispose();
      },
    );
    watcher = _BackgroundWatcher(
      token: token,
      realtime: realtime,
      serverName: server.name,
    );
    realtime.setIdle(_idleToReport);
    realtime.connect(
      server: server,
      token: token,
      useLanRoute: _host?.useLanRoute(server) ?? false,
    );
    return watcher;
  }

  void _handleBackgroundEncrypted({
    required _BackgroundWatcher watcher,
    required String serverId,
    required MlsDeliveryMessage delivery,
  }) {
    if (delivery.messageClass != MlsDeliveryMessageClass.application) return;
    final event = delivery.event;
    if (event == null ||
        (event.kind != EncryptedApplicationEventKind.message &&
            event.kind != EncryptedApplicationEventKind.attachment)) {
      return;
    }
    final myId = _host?.myUserId(serverId) ?? watcher.myUserId;
    final author = watcher.memberNames[delivery.uploaderUserId] ?? 'Someone';
    handleIncomingEvent(
      serverId: serverId,
      serverName: watcher.serverName,
      channelId: delivery.channelId,
      channelName: watcher.channels[delivery.channelId]?.name,
      eventId: event.eventId,
      authorName: author,
      fromMe: myId != null && delivery.uploaderUserId == myId,
      sentAt: delivery.createdAt,
      body: 'New encrypted message',
    );
  }

  // ---------------------------------------------------------------------
  // Notifications

  /// A new message arrived on any connection. [encrypted] keeps its text
  /// out of the notification.
  void handleIncomingMessage({
    required String serverId,
    required ChatMessage message,
    String? serverName,
    String? channelName,
    bool encrypted = false,
  }) {
    final myId = _host?.myUserId(serverId) ?? _watchers[serverId]?.myUserId;
    final text = message.content.trim();
    handleIncomingEvent(
      serverId: serverId,
      serverName: serverName ?? _watchers[serverId]?.serverName,
      channelId: message.channelId,
      channelName:
          channelName ?? _host?.channel(serverId, message.channelId)?.name,
      eventId: message.id,
      authorName: message.author,
      fromMe: myId != null && message.authorId == myId,
      sentAt: message.sentAt,
      // Text from encrypted channels stays out of the system's notification
      // history, which Yappa cannot protect.
      body: encrypted
          ? 'New encrypted message'
          : text.isNotEmpty
          ? text
          : message.hasAttachments
          ? 'Sent an attachment'
          : 'New message',
    );
  }

  /// Decides on and shows one notification. Public for tests.
  @visibleForTesting
  void handleIncomingEvent({
    required String serverId,
    required String channelId,
    required String eventId,
    required String authorName,
    required bool fromMe,
    required DateTime sentAt,
    required String body,
    String? serverName,
    String? channelName,
  }) {
    final now = _now();
    if (now.difference(sentAt) > freshness) return;
    final key = '$serverId/$channelId/$eventId';
    if (_notifiedIds.contains(key)) return;
    final notify = shouldNotifyForMessage(
      notificationsEnabled: _notificationsEnabled,
      status: _status,
      preferences: preferencesFor(serverId),
      channelId: channelId,
      fromMe: fromMe,
      channelInView: _host?.channelInView(serverId, channelId) ?? false,
      now: now,
    );
    if (!notify) return;
    _remember(key);
    final where = [
      if (channelName != null && channelName.isNotEmpty) '#$channelName',
      if (serverName != null && serverName.isNotEmpty) serverName,
    ].join(' · ');
    final trimmed = body.length > 240 ? '${body.substring(0, 239)}…' : body;
    final show = _showOverride ?? notifier.show;
    unawaited(
      show(
        title: where.isEmpty ? authorName : '$authorName ($where)',
        body: trimmed,
        serverId: serverId,
        channelId: channelId,
      ).catchError((_) {}),
    );
  }

  void _remember(String key) {
    _notifiedIds.add(key);
    _notifiedOrder.add(key);
    if (_notifiedOrder.length > 500) {
      _notifiedIds.remove(_notifiedOrder.removeAt(0));
    }
  }

  @override
  void dispose() {
    if (_listeningForInput) {
      GestureBinding.instance.pointerRouter.removeGlobalRoute(_handlePointer);
      HardwareKeyboard.instance.removeHandler(_handleKey);
    }
    idleMonitor.idle.removeListener(_pushIdle);
    idleMonitor.dispose();
    for (final watcher in _watchers.values) {
      watcher.realtime.dispose();
    }
    _watchers.clear();
    super.dispose();
  }
}

class _BackgroundWatcher {
  final String token;
  final RealtimeClient realtime;
  String serverName;
  String? myUserId;
  Map<String, ChatChannel> channels = {};
  Map<String, String> memberNames = {};

  _BackgroundWatcher({
    required this.token,
    required this.realtime,
    required this.serverName,
  });

  void setChannels(List<ChatChannel> list) {
    channels = {for (final channel in list) channel.id: channel};
  }

  void setMembers(List<Member> members) {
    memberNames = {for (final member in members) member.id: member.name};
  }
}
