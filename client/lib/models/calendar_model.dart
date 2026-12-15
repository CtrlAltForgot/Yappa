/// What this account may know about and do with a server's calendar.
class ServerCalendar {
  final bool enabled;

  /// The zone every date and time on this calendar is read in.
  final String timezone;

  /// `host` when the calendar follows the time zone of the machine that
  /// hosts the server, `custom` when the owner picked one. Only managers
  /// learn it, and servers from before 2026-12-15 do not send it.
  final String? timezoneMode;

  /// The server host's time zone, for managers.
  final String? hostTimezone;
  final List<String> viewRoles;
  final List<String> editRoles;
  final List<String> availableRoles;
  final bool canManage;
  final bool canView;
  final bool canEdit;

  /// Today's date on the calendar's own clock, when the server reported it.
  final CalendarDay? today;

  const ServerCalendar({
    required this.enabled,
    required this.timezone,
    this.timezoneMode,
    this.hostTimezone,
    this.today,
    required this.viewRoles,
    required this.editRoles,
    required this.availableRoles,
    required this.canManage,
    required this.canView,
    required this.canEdit,
  });

  /// A calendar that is off, hidden from this account, or not supported by
  /// the server.
  static const unavailable = ServerCalendar(
    enabled: false,
    timezone: 'UTC',
    viewRoles: <String>[],
    editRoles: <String>[],
    availableRoles: <String>[],
    canManage: false,
    canView: false,
    canEdit: false,
  );

  bool get followsHostTimezone => timezoneMode == 'host';

  factory ServerCalendar.fromJson(Map<String, dynamic> json) {
    List<String> roles(Object? value) => value is List
        ? value.map((role) => role.toString()).toList(growable: false)
        : const <String>[];
    final timezone = (json['timezone'] ?? '').toString();
    final mode = json['timezoneMode'];
    final host = (json['hostTimezone'] ?? '').toString();
    return ServerCalendar(
      enabled: json['enabled'] == true,
      timezone: timezone.isEmpty ? 'UTC' : timezone,
      timezoneMode: mode == 'host' || mode == 'custom' ? mode as String : null,
      hostTimezone: host.isEmpty ? null : host,
      viewRoles: roles(json['viewRoles']),
      editRoles: roles(json['editRoles']),
      availableRoles: roles(json['availableRoles']),
      canManage: json['canManage'] == true,
      canView: json['canView'] == true,
      canEdit: json['canEdit'] == true,
      today: CalendarDay.tryParse((json['today'] ?? '').toString()),
    );
  }
}

/// A calendar date with no time or time zone attached.
class CalendarDay implements Comparable<CalendarDay> {
  final int year;
  final int month;
  final int day;

  const CalendarDay(this.year, this.month, this.day);

  factory CalendarDay.fromDateTime(DateTime value) =>
      CalendarDay(value.year, value.month, value.day);

  /// Parses the leading `YYYY-MM-DD` of a date or wall-clock string.
  static CalendarDay? tryParse(String value) {
    final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(value);
    if (match == null) return null;
    final year = int.parse(match.group(1)!);
    final month = int.parse(match.group(2)!);
    final day = int.parse(match.group(3)!);
    final check = DateTime.utc(year, month, day);
    if (check.year != year || check.month != month || check.day != day) {
      return null;
    }
    return CalendarDay(year, month, day);
  }

  DateTime get _utc => DateTime.utc(year, month, day);

  /// Monday is 1 and Sunday is 7.
  int get weekday => _utc.weekday;

  CalendarDay addDays(int days) {
    final shifted = DateTime.utc(year, month, day + days);
    return CalendarDay(shifted.year, shifted.month, shifted.day);
  }

  CalendarDay get firstOfMonth => CalendarDay(year, month, 1);

  CalendarDay addMonths(int months) {
    final shifted = DateTime.utc(year, month + months, 1);
    return CalendarDay(shifted.year, shifted.month, 1);
  }

  int get daysInMonth => DateTime.utc(year, month + 1, 0).day;

  int daysUntil(CalendarDay other) => other._utc.difference(_utc).inDays;

  String toIso() =>
      '${year.toString().padLeft(4, '0')}-'
      '${month.toString().padLeft(2, '0')}-'
      '${day.toString().padLeft(2, '0')}';

  @override
  int compareTo(CalendarDay other) => _utc.compareTo(other._utc);

  @override
  bool operator ==(Object other) =>
      other is CalendarDay &&
      other.year == year &&
      other.month == month &&
      other.day == day;

  @override
  int get hashCode => Object.hash(year, month, day);

  @override
  String toString() => toIso();
}

/// A time of day on the calendar's own clock.
class CalendarClock {
  final int hour;
  final int minute;

  const CalendarClock(this.hour, this.minute);

  /// Parses the `HH:mm` that follows the `T` in a wall-clock string.
  static CalendarClock? tryParse(String value) {
    final match = RegExp(r'T(\d{2}):(\d{2})').firstMatch(value);
    if (match == null) return null;
    final hour = int.parse(match.group(1)!);
    final minute = int.parse(match.group(2)!);
    if (hour > 23 || minute > 59) return null;
    return CalendarClock(hour, minute);
  }

  String toIso() =>
      '${hour.toString().padLeft(2, '0')}:${minute.toString().padLeft(2, '0')}';

  /// For example `8:00 PM`.
  String format() {
    final period = hour < 12 ? 'AM' : 'PM';
    final twelve = hour % 12 == 0 ? 12 : hour % 12;
    return '$twelve:${minute.toString().padLeft(2, '0')} $period';
  }
}

/// A file or picture attached to a calendar event.
class CalendarAttachment {
  final String id;
  final String kind;
  final String name;
  final String mimeType;
  final int sizeBytes;

  /// A short-lived signed link to the file, made absolute by the API client.
  final String url;

  const CalendarAttachment({
    required this.id,
    required this.kind,
    required this.name,
    required this.mimeType,
    required this.sizeBytes,
    required this.url,
  });

  factory CalendarAttachment.fromJson(Map<String, dynamic> json) {
    final size = json['sizeBytes'];
    return CalendarAttachment(
      id: (json['id'] ?? '').toString(),
      kind: (json['kind'] ?? 'file').toString(),
      name: (json['name'] ?? 'file').toString(),
      mimeType: (json['mimeType'] ?? 'application/octet-stream').toString(),
      sizeBytes: size is num ? size.toInt() : 0,
      url: (json['url'] ?? '').toString(),
    );
  }

  bool get isImage => kind == 'image' || mimeType.startsWith('image/');

  /// The same attachment with a server-relative [url] made absolute.
  CalendarAttachment resolvedAgainst(String baseUrl) {
    final raw = url.trim();
    if (raw.isEmpty ||
        raw.startsWith('http://') ||
        raw.startsWith('https://')) {
      return this;
    }
    final base = baseUrl.replaceFirst(RegExp(r'/*$'), '');
    return CalendarAttachment(
      id: id,
      kind: kind,
      name: name,
      mimeType: mimeType,
      sizeBytes: sizeBytes,
      url: '$base${raw.startsWith('/') ? raw : '/$raw'}',
    );
  }

  /// For example `2.4 MB`.
  String get sizeLabel {
    if (sizeBytes < 1024) return '$sizeBytes B';
    if (sizeBytes < 1024 * 1024) {
      return '${(sizeBytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(sizeBytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}

/// The colours an event can have. An empty value is the default accent.
class CalendarEventColor {
  final String label;
  final String hex;

  const CalendarEventColor(this.label, this.hex);

  static const presets = <CalendarEventColor>[
    CalendarEventColor('Default', ''),
    CalendarEventColor('Orange', '#f97316'),
    CalendarEventColor('Yellow', '#eab308'),
    CalendarEventColor('Green', '#22c55e'),
    CalendarEventColor('Teal', '#14b8a6'),
    CalendarEventColor('Blue', '#3b82f6'),
    CalendarEventColor('Indigo', '#6366f1'),
    CalendarEventColor('Purple', '#a855f7'),
    CalendarEventColor('Pink', '#ec4899'),
    CalendarEventColor('Gray', '#64748b'),
  ];

  /// The ARGB value of a `#rrggbb` colour, or null for the default.
  static int? argbOf(String hex) {
    final match = RegExp(r'^#([0-9a-fA-F]{6})$').firstMatch(hex.trim());
    if (match == null) return null;
    return 0xFF000000 | int.parse(match.group(1)!, radix: 16);
  }
}

class CalendarEvent {
  final String id;
  final String title;

  /// Details, written in the small formatting language described in
  /// `calendar_rich_text.dart` (bold, italics and links).
  final String description;
  final String location;

  /// `#rrggbb`, or empty for the default colour.
  final String color;
  final List<CalendarAttachment> attachments;
  final bool allDay;

  /// The exact instants of a timed event. Null for all-day events.
  final DateTime? startsAt;
  final DateTime? endsAt;

  /// The event's days on the calendar's own clock. For an all-day event the
  /// end day is the last day it covers.
  final CalendarDay startDay;
  final CalendarDay endDay;

  /// The times of a timed event on the calendar's own clock.
  final CalendarClock? startClock;
  final CalendarClock? endClock;
  final String? createdByName;

  const CalendarEvent({
    required this.id,
    required this.title,
    required this.description,
    required this.location,
    this.color = '',
    this.attachments = const <CalendarAttachment>[],
    required this.allDay,
    required this.startsAt,
    required this.endsAt,
    required this.startDay,
    required this.endDay,
    required this.startClock,
    required this.endClock,
    required this.createdByName,
  });

  factory CalendarEvent.fromJson(Map<String, dynamic> json) {
    final allDay = json['allDay'] == true;
    final startLocal = (json['startLocal'] ?? '').toString();
    final endLocal = (json['endLocal'] ?? '').toString();
    final startDay = CalendarDay.tryParse(startLocal);
    final endDay = CalendarDay.tryParse(endLocal);
    final startClock = CalendarClock.tryParse(startLocal);
    final endClock = CalendarClock.tryParse(endLocal);
    if (startDay == null ||
        endDay == null ||
        (!allDay && (startClock == null || endClock == null))) {
      throw const FormatException('Invalid calendar event time.');
    }
    final createdBy = json['createdBy'];
    final color = (json['color'] ?? '').toString();
    final attachments = json['attachments'];
    return CalendarEvent(
      id: (json['id'] ?? '').toString(),
      title: (json['title'] ?? '').toString(),
      description: (json['description'] ?? '').toString(),
      location: (json['location'] ?? '').toString(),
      color: CalendarEventColor.argbOf(color) == null
          ? ''
          : color.toLowerCase(),
      attachments: attachments is List
          ? attachments
                .whereType<Map>()
                .map(
                  (item) => CalendarAttachment.fromJson(
                    Map<String, dynamic>.from(item),
                  ),
                )
                .toList(growable: false)
          : const <CalendarAttachment>[],
      allDay: allDay,
      startsAt: allDay
          ? null
          : DateTime.tryParse((json['startsAt'] ?? '').toString())?.toUtc(),
      endsAt: allDay
          ? null
          : DateTime.tryParse((json['endsAt'] ?? '').toString())?.toUtc(),
      startDay: startDay,
      endDay: endDay.compareTo(startDay) < 0 ? startDay : endDay,
      startClock: allDay ? null : startClock,
      endClock: allDay ? null : endClock,
      createdByName: createdBy is Map
          ? (createdBy['name'] ?? '').toString()
          : null,
    );
  }

  /// The same event with its attachment links made absolute.
  CalendarEvent resolvedAgainst(String baseUrl) => CalendarEvent(
    id: id,
    title: title,
    description: description,
    location: location,
    color: color,
    attachments: attachments
        .map((attachment) => attachment.resolvedAgainst(baseUrl))
        .toList(growable: false),
    allDay: allDay,
    startsAt: startsAt,
    endsAt: endsAt,
    startDay: startDay,
    endDay: endDay,
    startClock: startClock,
    endClock: endClock,
    createdByName: createdByName,
  );

  bool occursOn(CalendarDay day) =>
      startDay.compareTo(day) <= 0 && endDay.compareTo(day) >= 0;

  bool get spansSeveralDays => startDay != endDay;

  /// A short time label for [day], such as `8:00 PM`, `All day` or `Ends
  /// 2:00 AM`.
  String timeLabelOn(CalendarDay day) {
    if (allDay) return 'All day';
    final start = startClock!.format();
    final end = endClock!.format();
    if (!spansSeveralDays) return '$start – $end';
    if (day == startDay) return 'Starts $start';
    if (day == endDay) return 'Ends $end';
    return 'All day';
  }

  /// The start time on this computer's clock when it differs from the
  /// calendar's clock, for people in another time zone.
  String? localStartHint() {
    final instant = startsAt;
    final clock = startClock;
    if (allDay || instant == null || clock == null) return null;
    final local = instant.toLocal();
    if (local.year == startDay.year &&
        local.month == startDay.month &&
        local.day == startDay.day &&
        local.hour == clock.hour &&
        local.minute == clock.minute) {
      return null;
    }
    final time = CalendarClock(local.hour, local.minute).format();
    final sameDay =
        local.year == startDay.year &&
        local.month == startDay.month &&
        local.day == startDay.day;
    return sameDay
        ? '$time your time'
        : '$time on ${calendarMonthNames[local.month - 1]} ${local.day} your time';
  }
}

const calendarMonthNames = <String>[
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];

const calendarWeekdayNames = <String>[
  'Monday',
  'Tuesday',
  'Wednesday',
  'Thursday',
  'Friday',
  'Saturday',
  'Sunday',
];

/// For example `Saturday, December 12`.
String formatCalendarDay(CalendarDay day) =>
    '${calendarWeekdayNames[day.weekday - 1]}, '
    '${calendarMonthNames[day.month - 1]} ${day.day}';
