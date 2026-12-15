/// The status a member picks for themself. Stored on each server they are
/// signed in to, so every device of theirs shows the same one.
enum PresenceStatus {
  online('Online', 'online'),
  away('Away', 'away'),
  dnd('Do Not Disturb', 'dnd'),
  invisible('Invisible', 'invisible');

  final String label;
  final String wireName;

  const PresenceStatus(this.label, this.wireName);

  String get description => switch (this) {
    PresenceStatus.online => 'Shown as online.',
    PresenceStatus.away => 'Shown as away.',
    PresenceStatus.dnd => 'Blocks all notifications.',
    PresenceStatus.invisible => 'Shown as offline, but you can use Yappa.',
  };

  static PresenceStatus parse(Object? value) {
    final text = value?.toString().trim().toLowerCase();
    for (final status in PresenceStatus.values) {
      if (status.wireName == text) return status;
    }
    return PresenceStatus.online;
  }
}

/// Mute silences a server or channel. Persistent always notifies, even in
/// Do Not Disturb.
enum NotificationMode {
  mute('mute'),
  persistent('persistent');

  final String wireName;

  const NotificationMode(this.wireName);

  static NotificationMode? parse(Object? value) {
    for (final mode in NotificationMode.values) {
      if (mode.wireName == value) return mode;
    }
    return null;
  }
}

/// How long a mute or persistent setting lasts.
enum NotificationDuration {
  hour('1 hour', 60),
  day('24 hours', 1440),
  forever('Forever', null);

  final String label;
  final int? minutes;

  const NotificationDuration(this.label, this.minutes);
}

/// One mute or persistent setting, for a whole server (no [channelId]) or
/// one channel.
class NotificationPreference {
  final String? channelId;
  final NotificationMode mode;

  /// When it ends; null is forever.
  final DateTime? until;

  const NotificationPreference({
    required this.channelId,
    required this.mode,
    required this.until,
  });

  bool isActiveAt(DateTime now) => until == null || until!.isAfter(now);

  static NotificationPreference? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final mode = NotificationMode.parse(raw['mode']);
    if (mode == null) return null;
    final isChannel = raw['scope'] == 'channel';
    final channelId = raw['channelId']?.toString();
    if (isChannel && (channelId == null || channelId.isEmpty)) return null;
    final until = raw['until'] == null
        ? null
        : DateTime.tryParse(raw['until'].toString());
    return NotificationPreference(
      channelId: isChannel ? channelId : null,
      mode: mode,
      until: until,
    );
  }
}

/// A member's notification settings on one server.
class ServerNotificationPreferences {
  final List<NotificationPreference> preferences;

  const ServerNotificationPreferences(this.preferences);

  static const empty = ServerNotificationPreferences([]);

  static ServerNotificationPreferences fromJson(Object? raw) {
    if (raw is! List) return empty;
    return ServerNotificationPreferences(
      raw
          .map(NotificationPreference.fromJson)
          .whereType<NotificationPreference>()
          .toList(growable: false),
    );
  }

  NotificationPreference? forServer(DateTime now) => _find(null, now);

  NotificationPreference? forChannel(String channelId, DateTime now) =>
      _find(channelId, now);

  NotificationPreference? _find(String? channelId, DateTime now) {
    for (final preference in preferences) {
      if (preference.channelId == channelId && preference.isActiveAt(now)) {
        return preference;
      }
    }
    return null;
  }
}

/// Whether a new message should raise a desktop notification.
///
/// The most specific setting wins: a channel setting beats the server
/// setting. Persistent notifies even in Do Not Disturb; mute never notifies.
/// With neither, Do Not Disturb blocks notifications.
bool shouldNotifyForMessage({
  required bool notificationsEnabled,
  required PresenceStatus status,
  required ServerNotificationPreferences preferences,
  required String channelId,
  required bool fromMe,
  required bool channelInView,
  required DateTime now,
}) {
  if (!notificationsEnabled || fromMe || channelInView) return false;
  final specific =
      preferences.forChannel(channelId, now) ?? preferences.forServer(now);
  if (specific != null) {
    return specific.mode == NotificationMode.persistent;
  }
  return status != PresenceStatus.dnd;
}

/// Short text for a setting's remaining time, e.g. "until 3:40 PM".
String describeNotificationUntil(DateTime? until, DateTime now) {
  if (until == null) return 'until you turn it off';
  final local = until.toLocal();
  final hour = local.hour % 12 == 0 ? 12 : local.hour % 12;
  final minute = local.minute.toString().padLeft(2, '0');
  final suffix = local.hour < 12 ? 'AM' : 'PM';
  final sameDay =
      local.year == now.year &&
      local.month == now.month &&
      local.day == now.day;
  const weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  final day = sameDay ? '' : '${weekdays[local.weekday - 1]} ';
  return 'until $day$hour:$minute $suffix';
}
