import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/app/theme.dart';
import 'package:yappa/features/calendar/calendar_event_editor.dart';
import 'package:yappa/features/calendar/calendar_month_panel.dart';
import 'package:yappa/features/calendar/calendar_rich_text.dart';
import 'package:yappa/models/calendar_model.dart';
import 'package:yappa/shared/network_asset_scope.dart';

CalendarEvent _timed({
  required String id,
  required String title,
  required String start,
  required String end,
  String startsAt = '2026-12-13T02:00:00.000Z',
  String endsAt = '2026-12-13T05:30:00.000Z',
  String description = '',
  String location = '',
  String color = '',
  List<Map<String, dynamic>> attachments = const [],
}) {
  return CalendarEvent.fromJson({
    'id': id,
    'title': title,
    'description': description,
    'location': location,
    'color': color,
    'attachments': attachments,
    'allDay': false,
    'startsAt': startsAt,
    'endsAt': endsAt,
    'startLocal': start,
    'endLocal': end,
    'createdBy': {'id': '1', 'name': 'Tristan'},
  });
}

CalendarEvent _allDay({
  required String id,
  required String title,
  required String start,
  required String end,
}) {
  return CalendarEvent.fromJson({
    'id': id,
    'title': title,
    'description': '',
    'location': '',
    'allDay': true,
    'startsAt': null,
    'endsAt': null,
    'startLocal': start,
    'endLocal': end,
    'createdBy': null,
  });
}

Future<void> _setWindow(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

void main() {
  group('calendar rich text', () {
    test('parses bold, italics and links', () {
      expect(
        parseCalendarRichText(
          'Go **now** to _the_ *park*: [map](https://maps.example/x) '
          'or https://example.com/a_b_c.',
        ),
        const [
          CalendarRichSegment('Go '),
          CalendarRichSegment('now', bold: true),
          CalendarRichSegment(' to '),
          CalendarRichSegment('the', italic: true),
          CalendarRichSegment(' '),
          CalendarRichSegment('park', italic: true),
          CalendarRichSegment(': '),
          CalendarRichSegment('map', url: 'https://maps.example/x'),
          CalendarRichSegment(' or '),
          CalendarRichSegment(
            'https://example.com/a_b_c',
            url: 'https://example.com/a_b_c',
          ),
          CalendarRichSegment('.'),
        ],
      );
    });

    test('links inside bold keep both', () {
      expect(parseCalendarRichText('**see [it](https://a.example)**'), const [
        CalendarRichSegment('see ', bold: true),
        CalendarRichSegment('it', bold: true, url: 'https://a.example'),
      ]);
    });

    test('only web and mail links open', () {
      expect(
        parseCalendarRichText('[x](javascript:alert(1)) [f](file:///etc)'),
        const [
          CalendarRichSegment('[x](javascript:alert(1)) [f](file:///etc)'),
        ],
      );
      expect(safeCalendarLink('www.example.com'), 'https://www.example.com');
      expect(safeCalendarLink('mailto:a@b.example'), 'mailto:a@b.example');
      expect(safeCalendarLink('https://'), isNull);
      expect(calendarTextHasFormatting('plain 2*3*4 text'), isFalse);
      expect(calendarTextHasFormatting('a snake_case_name'), isFalse);
    });
  });

  group('calendar models', () {
    test('events read colours and attachments', () {
      final event = _timed(
        id: '1',
        title: 'x',
        start: '2026-12-12T20:00',
        end: '2026-12-12T21:00',
        color: '#ABCDEF',
        attachments: const [
          {
            'id': '9',
            'kind': 'image',
            'name': 'a.png',
            'mimeType': 'image/png',
            'sizeBytes': 3145728,
            'url': '/api/calendar/attachments/9/content?user=1',
          },
        ],
      ).resolvedAgainst('https://chat.example/');
      expect(event.color, '#abcdef');
      expect(event.attachments.single.isImage, isTrue);
      expect(event.attachments.single.sizeLabel, '3.0 MB');
      expect(
        event.attachments.single.url,
        'https://chat.example/api/calendar/attachments/9/content?user=1',
      );
      expect(CalendarEventColor.argbOf('#ff0000'), 0xFFFF0000);
      expect(CalendarEventColor.argbOf('red'), isNull);
      final odd = _timed(
        id: '2',
        title: 'y',
        start: '2026-12-12T20:00',
        end: '2026-12-12T21:00',
        color: 'javascript',
      );
      expect(odd.color, '');
      expect(odd.attachments, isEmpty);
    });

    test('calendar days do month and weekday arithmetic', () {
      const day = CalendarDay(2026, 12, 31);
      expect(day.addDays(1), const CalendarDay(2027, 1, 1));
      expect(day.firstOfMonth, const CalendarDay(2026, 12, 1));
      expect(day.addMonths(1), const CalendarDay(2027, 1, 1));
      expect(day.addMonths(-12), const CalendarDay(2025, 12, 1));
      expect(const CalendarDay(2028, 2, 1).daysInMonth, 29);
      expect(const CalendarDay(2026, 12, 12).weekday, DateTime.saturday);
      expect(day.toIso(), '2026-12-31');
      expect(
        CalendarDay.tryParse('2026-12-12T20:00'),
        const CalendarDay(2026, 12, 12),
      );
      expect(CalendarDay.tryParse('2026-02-30'), isNull);
      expect(CalendarDay.tryParse('tomorrow'), isNull);
      expect(
        const CalendarDay(
          2026,
          12,
          30,
        ).daysUntil(const CalendarDay(2027, 1, 2)),
        3,
      );
    });

    test('the month grid starts on the Sunday before the first', () {
      expect(
        CalendarMonthPanel.gridStart(const CalendarDay(2026, 12, 1)),
        const CalendarDay(2026, 11, 29),
      );
      // A month that begins on a Sunday starts on that day.
      expect(
        CalendarMonthPanel.gridStart(const CalendarDay(2026, 11, 1)),
        const CalendarDay(2026, 11, 1),
      );
    });

    test('timed events keep the calendar clock and the exact instant', () {
      final event = _timed(
        id: '7',
        title: 'Game night',
        start: '2026-12-12T20:00',
        end: '2026-12-12T23:30',
      );
      expect(event.startDay, const CalendarDay(2026, 12, 12));
      expect(event.startClock!.format(), '8:00 PM');
      expect(event.endClock!.format(), '11:30 PM');
      expect(event.startsAt, DateTime.utc(2026, 12, 13, 2));
      expect(event.occursOn(const CalendarDay(2026, 12, 12)), isTrue);
      expect(event.occursOn(const CalendarDay(2026, 12, 13)), isFalse);
      expect(
        event.timeLabelOn(const CalendarDay(2026, 12, 12)),
        '8:00 PM – 11:30 PM',
      );
      expect(const CalendarClock(0, 5).format(), '12:05 AM');
      expect(const CalendarClock(12, 0).format(), '12:00 PM');
    });

    test('all-day and overnight events label each day they touch', () {
      final trip = _allDay(
        id: '8',
        title: 'Trip',
        start: '2026-12-30',
        end: '2027-01-02',
      );
      expect(trip.startsAt, isNull);
      expect(trip.occursOn(const CalendarDay(2027, 1, 1)), isTrue);
      expect(trip.occursOn(const CalendarDay(2027, 1, 3)), isFalse);
      expect(trip.timeLabelOn(const CalendarDay(2026, 12, 31)), 'All day');
      expect(trip.localStartHint(), isNull);

      final late = _timed(
        id: '9',
        title: 'Late stream',
        start: '2026-12-12T22:00',
        end: '2026-12-13T02:00',
      );
      expect(
        late.timeLabelOn(const CalendarDay(2026, 12, 12)),
        'Starts 10:00 PM',
      );
      expect(late.timeLabelOn(const CalendarDay(2026, 12, 13)), 'Ends 2:00 AM');
    });

    test('malformed events are rejected', () {
      expect(
        () => CalendarEvent.fromJson({
          'id': '1',
          'title': 'Broken',
          'allDay': false,
          'startLocal': '2026-12-12',
          'endLocal': '2026-12-12',
        }),
        throwsFormatException,
      );
    });

    test('server calendar access parses with safe defaults', () {
      final calendar = ServerCalendar.fromJson({
        'enabled': true,
        'timezone': 'America/Chicago',
        'today': '2026-12-09',
        'viewRoles': ['owner', 'member'],
        'editRoles': ['owner'],
        'availableRoles': ['owner', 'member'],
        'canManage': true,
        'canView': true,
        'canEdit': true,
      });
      expect(calendar.today, const CalendarDay(2026, 12, 9));
      expect(calendar.viewRoles, ['owner', 'member']);

      final hidden = ServerCalendar.fromJson({'enabled': false});
      expect(hidden.canView, isFalse);
      expect(hidden.timezone, 'UTC');
      expect(hidden.today, isNull);
    });

    test('server calendar reads whether it follows the host time zone', () {
      final followsHost = ServerCalendar.fromJson({
        'enabled': true,
        'timezone': 'Europe/Berlin',
        'timezoneMode': 'host',
        'hostTimezone': 'Europe/Berlin',
        'canManage': true,
      });
      expect(followsHost.followsHostTimezone, isTrue);
      expect(followsHost.hostTimezone, 'Europe/Berlin');

      final picked = ServerCalendar.fromJson({
        'timezone': 'America/Chicago',
        'timezoneMode': 'custom',
        'hostTimezone': 'Europe/Berlin',
      });
      expect(picked.followsHostTimezone, isFalse);
      expect(picked.timezone, 'America/Chicago');

      // Older servers and non-managers send neither field.
      final older = ServerCalendar.fromJson({
        'timezone': 'UTC',
        'timezoneMode': 'sometimes',
      });
      expect(older.timezoneMode, isNull);
      expect(older.hostTimezone, isNull);
      expect(older.followsHostTimezone, isFalse);
    });
  });

  group('calendar month panel', () {
    final events = <CalendarEvent>[
      _timed(
        id: '1',
        title: 'Game night with a very long title that must be cut off',
        start: '2026-12-12T20:00',
        end: '2026-12-12T23:30',
        description:
            'Bring **snacks**.\nTickets: [here](https://example.com/t)',
        location: 'Gaming deck',
        color: '#3B82F6',
        attachments: const [
          {
            'id': '5',
            'kind': 'image',
            'name': 'poster.png',
            'mimeType': 'image/png',
            'sizeBytes': 10,
            'url':
                'https://chat.example/api/calendar/attachments/5/content?s=1',
          },
          {
            'id': '6',
            'kind': 'file',
            'name': 'seating.pdf',
            'mimeType': 'application/pdf',
            'sizeBytes': 2048,
            'url':
                'https://chat.example/api/calendar/attachments/6/content?s=1',
          },
        ],
      ),
      for (var index = 2; index <= 7; index += 1)
        _timed(
          id: '$index',
          title: 'Extra $index',
          start: '2026-12-12T21:0$index',
          end: '2026-12-12T22:00',
        ),
      _allDay(id: '20', title: 'Trip', start: '2026-12-30', end: '2027-01-02'),
    ];

    Future<List<String>> pumpPanel(
      WidgetTester tester, {
      required Size size,
      bool canEdit = true,
      bool loading = false,
      String? error,
      CalendarDay month = const CalendarDay(2026, 12, 1),
      Duration settle = const Duration(milliseconds: 300),
    }) async {
      await _setWindow(tester, size);
      final log = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: buildYappaTheme(),
          builder: (context, child) => NetworkAssetScope(
            loader: (url) async => Uint8List(0),
            child: child!,
          ),
          home: Scaffold(
            body: Dialog(
              insetPadding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: 1180,
                  maxHeight: 820,
                ),
                child: CalendarMonthPanel(
                  serverName: 'Night Wire',
                  timezone: 'America/Argentina/ComodRivadavia',
                  month: month,
                  selectedDay: const CalendarDay(2026, 12, 12),
                  today: const CalendarDay(2026, 12, 9),
                  events: events,
                  canEdit: canEdit,
                  loading: loading,
                  error: error,
                  onPreviousMonth: () => log.add('previous'),
                  onNextMonth: () => log.add('next'),
                  onToday: () => log.add('today'),
                  onSelectDay: (day) => log.add('select ${day.toIso()}'),
                  onNewEvent: () => log.add('new'),
                  onOpenEvent: (event) => log.add('open ${event.id}'),
                  onRetry: () => log.add('retry'),
                  onClose: () => log.add('close'),
                  onDoubleTapDay: (day) => log.add('double ${day.toIso()}'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump(settle);
      return log;
    }

    for (final size in const [
      Size(1920, 1080),
      Size(1280, 720),
      Size(1024, 640),
      Size(800, 560),
      Size(700, 480),
    ]) {
      testWidgets('lays out without overflow at ${size.width}x${size.height}', (
        tester,
      ) async {
        await pumpPanel(tester, size: size, error: 'Could not load events.');
        expect(tester.takeException(), isNull);
        expect(find.text('December 2026'), findsOneWidget);
        expect(find.text('New event'), findsOneWidget);
        expect(
          tester.getSize(find.byType(CalendarMonthPanel)).width < 900 ||
              find.text('December 2026').evaluate().isNotEmpty,
          isTrue,
        );
      });
    }

    testWidgets('the header lines up with the member list heading', (
      tester,
    ) async {
      await pumpPanel(tester, size: const Size(1920, 1080));
      final panelTop = tester.getTopLeft(find.byType(CalendarMonthPanel)).dy;
      final dividerBottom = tester.getBottomLeft(find.byType(Divider).first).dy;
      expect(dividerBottom - panelTop, 58);
      // The month name has room for itself at a normal window width.
      final title = tester.renderObject<RenderParagraph>(
        find.text('December 2026'),
      );
      expect(title.didExceedMaxLines, isFalse);
    });

    testWidgets('shows the selected day and reports interactions', (
      tester,
    ) async {
      final log = await pumpPanel(tester, size: const Size(1280, 800));

      expect(find.text('Saturday, December 12'), findsOneWidget);
      expect(find.text('8:00 PM – 11:30 PM'), findsOneWidget);
      expect(find.text('Gaming deck'), findsOneWidget);
      expect(find.text('Added by Tristan'), findsWidgets);
      expect(find.textContaining('more'), findsWidgets);

      await tester.tap(find.byKey(const ValueKey('calendar-day-2026-12-30')));
      await tester.tap(find.text('Today'));
      await tester.tap(find.byTooltip('Next month'));
      await tester.tap(find.byTooltip('Previous month'));
      await tester.tap(find.text('New event'));
      await tester.tap(find.text('Gaming deck'));
      await tester.tap(find.byTooltip('Close'));
      expect(log, [
        'select 2026-12-30',
        'today',
        'next',
        'previous',
        'new',
        'open 1',
        'close',
      ]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('shows colours, formatted details and attachments', (
      tester,
    ) async {
      await pumpPanel(tester, size: const Size(1280, 800));
      expect(find.text('poster.png'), findsNothing); // thumbnail, not a row
      expect(find.byTooltip('poster.png'), findsOneWidget);
      expect(find.text('seating.pdf'), findsOneWidget);
      expect(find.text('2.0 KB'), findsOneWidget);
      final rich = tester.widget<Text>(
        find.byWidgetPredicate(
          (widget) =>
              widget is Text &&
              widget.textSpan?.toPlainText().contains('Tickets') == true,
        ),
      );
      final spans = <TextSpan>[];
      rich.textSpan!.visitChildren((span) {
        if (span is TextSpan) spans.add(span);
        return true;
      });
      expect(
        spans.any((span) => span.text == 'here' && span.recognizer != null),
        isTrue,
      );
      expect(
        spans.any(
          (span) =>
              span.text == 'snacks' &&
              span.style?.fontWeight == FontWeight.w800,
        ),
        isTrue,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('changing month slides the grid without errors', (
      tester,
    ) async {
      await pumpPanel(tester, size: const Size(1280, 800));
      await pumpPanel(
        tester,
        size: const Size(1280, 800),
        month: const CalendarDay(2027, 1, 1),
        settle: const Duration(milliseconds: 100),
      );
      // Mid-transition both months are on screen.
      expect(
        find.byKey(const ValueKey('calendar-day-2026-12-01')),
        findsWidgets,
      );
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(find.text('January 2027'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('calendar-day-2026-12-01')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('double-clicking a day asks for a new event there', (
      tester,
    ) async {
      final log = await pumpPanel(tester, size: const Size(1280, 800));
      final day = find.byKey(const ValueKey('calendar-day-2026-12-15'));
      await tester.tap(day);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(day);
      await tester.pump();
      expect(log, ['select 2026-12-15', 'double 2026-12-15']);
    });

    testWidgets('view-only members get no editing controls', (tester) async {
      final log = await pumpPanel(
        tester,
        size: const Size(1280, 800),
        canEdit: false,
      );
      expect(find.text('New event'), findsNothing);
      await tester.tap(find.text('Gaming deck'));
      expect(log, isEmpty);
    });
  });

  group('calendar event editor', () {
    Future<void> pumpEditor(
      WidgetTester tester, {
      required Future<void> Function(Map<String, dynamic>) onSave,
      Future<void> Function()? onDelete,
      Future<List<CalendarAttachment>> Function()? onAttach,
      CalendarEvent? existing,
      required List<bool> done,
    }) async {
      await _setWindow(tester, const Size(900, 900));
      await tester.pumpWidget(
        MaterialApp(
          theme: buildYappaTheme(),
          home: Scaffold(
            body: Dialog(
              insetPadding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 520),
                child: CalendarEventEditor(
                  timezone: 'America/Chicago',
                  initialDay: const CalendarDay(2026, 12, 12),
                  existing: existing,
                  onSave: onSave,
                  onDelete: onDelete,
                  onAttach: onAttach,
                  onDone: done.add,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets('requires a title and sends calendar-clock times', (
      tester,
    ) async {
      final saved = <Map<String, dynamic>>[];
      final done = <bool>[];
      await pumpEditor(
        tester,
        onSave: (event) async => saved.add(event),
        done: done,
      );

      await tester.tap(find.byKey(const ValueKey('calendar-event-save')));
      await tester.pump();
      expect(find.text('Give the event a title.'), findsOneWidget);
      expect(saved, isEmpty);

      await tester.enterText(
        find.byKey(const ValueKey('calendar-event-title')),
        '  Game night ',
      );
      await tester.tap(find.byKey(const ValueKey('calendar-event-save')));
      await tester.pumpAndSettle();

      expect(saved.single, {
        'title': 'Game night',
        'description': '',
        'location': '',
        'color': '',
        'attachmentIds': <String>[],
        'allDay': false,
        'start': '2026-12-12T19:00',
        'end': '2026-12-12T20:00',
      });
      expect(done, [true]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('sends colour, formatting and attached files', (tester) async {
      final saved = <Map<String, dynamic>>[];
      await pumpEditor(
        tester,
        onSave: (event) async => saved.add(event),
        onAttach: () async => const [
          CalendarAttachment(
            id: '41',
            kind: 'file',
            name: 'rules.txt',
            mimeType: 'text/plain',
            sizeBytes: 12,
            url: '',
          ),
          CalendarAttachment(
            id: '42',
            kind: 'image',
            name: 'map.png',
            mimeType: 'image/png',
            sizeBytes: 12,
            url: '',
          ),
        ],
        done: <bool>[],
      );
      await tester.enterText(
        find.byKey(const ValueKey('calendar-event-title')),
        'Raid',
      );
      await tester.tap(find.byKey(const ValueKey('calendar-color-green')));
      await tester.pump();

      final details = find.byKey(const ValueKey('calendar-event-details'));
      await tester.enterText(details, 'meet');
      final field = tester.widget<TextField>(details);
      field.controller!.selection = const TextSelection(
        baseOffset: 0,
        extentOffset: 4,
      );
      await tester.tap(find.byKey(const ValueKey('calendar-format-bold')));
      await tester.pump();
      expect(field.controller!.text, '**meet**');
      expect(
        find.byKey(const ValueKey('calendar-event-preview')),
        findsOneWidget,
      );

      field.controller!.selection = TextSelection.collapsed(
        offset: field.controller!.text.length,
      );
      await tester.tap(find.byKey(const ValueKey('calendar-format-link')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('calendar-link-label')),
        ' signup',
      );
      await tester.enterText(
        find.byKey(const ValueKey('calendar-link-url')),
        'javascript:alert(1)',
      );
      await tester.tap(find.byKey(const ValueKey('calendar-link-save')));
      await tester.pump();
      expect(find.textContaining('Enter a web address'), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('calendar-link-url')),
        'example.com/raid',
      );
      await tester.tap(find.byKey(const ValueKey('calendar-link-save')));
      await tester.pumpAndSettle();
      expect(
        field.controller!.text,
        '**meet**[signup](https://example.com/raid)',
      );

      await tester.tap(find.byKey(const ValueKey('calendar-event-attach')));
      await tester.pumpAndSettle();
      expect(find.text('rules.txt'), findsOneWidget);
      expect(find.text('map.png'), findsOneWidget);
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('calendar-attachment-41')),
          matching: find.byTooltip('Remove'),
        ),
      );
      await tester.pump();
      expect(find.text('rules.txt'), findsNothing);

      await tester.ensureVisible(
        find.byKey(const ValueKey('calendar-event-save')),
      );
      await tester.tap(find.byKey(const ValueKey('calendar-event-save')));
      await tester.pumpAndSettle();
      expect(saved.single['color'], '#22c55e');
      expect(saved.single['attachmentIds'], ['42']);
      expect(
        saved.single['description'],
        '**meet**[signup](https://example.com/raid)',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('a custom colour comes from the colour wheel', (tester) async {
      final saved = <Map<String, dynamic>>[];
      await pumpEditor(
        tester,
        onSave: (event) async => saved.add(event),
        done: <bool>[],
      );
      await tester.enterText(
        find.byKey(const ValueKey('calendar-event-title')),
        'Custom',
      );
      await tester.tap(find.byKey(const ValueKey('calendar-color-custom')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('calendar-color-wheel')),
        findsOneWidget,
      );
      await tester.enterText(
        find.byKey(const ValueKey('calendar-color-hex')),
        '#12AB34',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('calendar-color-use')));
      await tester.pumpAndSettle();

      await tester.ensureVisible(
        find.byKey(const ValueKey('calendar-event-save')),
      );
      await tester.tap(find.byKey(const ValueKey('calendar-event-save')));
      await tester.pumpAndSettle();
      expect(saved.single['color'], '#12ab34');
      expect(tester.takeException(), isNull);
    });

    testWidgets('all-day events send dates and errors stay on screen', (
      tester,
    ) async {
      final attempts = <Map<String, dynamic>>[];
      final done = <bool>[];
      await pumpEditor(
        tester,
        onSave: (event) async {
          attempts.add(event);
          throw Exception('This calendar is full.');
        },
        done: done,
      );

      await tester.enterText(
        find.byKey(const ValueKey('calendar-event-title')),
        'Trip',
      );
      await tester.tap(find.byType(Switch));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('calendar-event-save')));
      await tester.pumpAndSettle();

      expect(attempts.single['allDay'], isTrue);
      expect(attempts.single['start'], '2026-12-12');
      expect(attempts.single['end'], '2026-12-12');
      expect(find.text('This calendar is full.'), findsOneWidget);
      expect(done, isEmpty);
    });

    testWidgets('deleting asks twice', (tester) async {
      var deletes = 0;
      final done = <bool>[];
      await pumpEditor(
        tester,
        existing: _timed(
          id: '1',
          title: 'Game night',
          start: '2026-12-12T20:00',
          end: '2026-12-12T23:30',
        ),
        onSave: (_) async {},
        onDelete: () async => deletes += 1,
        done: done,
      );

      expect(find.text('Edit event'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('calendar-event-delete')));
      await tester.pump();
      expect(deletes, 0);
      expect(find.text('Really delete?'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('calendar-event-delete')));
      await tester.pumpAndSettle();
      expect(deletes, 1);
      expect(done, [true]);
    });
  });
}
