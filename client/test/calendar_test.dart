import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/app/theme.dart';
import 'package:yappa/features/calendar/calendar_event_editor.dart';
import 'package:yappa/features/calendar/calendar_month_panel.dart';
import 'package:yappa/models/calendar_model.dart';

CalendarEvent _timed({
  required String id,
  required String title,
  required String start,
  required String end,
  String startsAt = '2026-12-13T02:00:00.000Z',
  String endsAt = '2026-12-13T05:30:00.000Z',
  String description = '',
  String location = '',
}) {
  return CalendarEvent.fromJson({
    'id': id,
    'title': title,
    'description': description,
    'location': location,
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
  group('calendar models', () {
    test('calendar days do month and weekday arithmetic', () {
      const day = CalendarDay(2026, 12, 31);
      expect(day.addDays(1), const CalendarDay(2027, 1, 1));
      expect(day.firstOfMonth, const CalendarDay(2026, 12, 1));
      expect(day.addMonths(1), const CalendarDay(2027, 1, 1));
      expect(day.addMonths(-12), const CalendarDay(2025, 12, 1));
      expect(const CalendarDay(2028, 2, 1).daysInMonth, 29);
      expect(const CalendarDay(2026, 12, 12).weekday, DateTime.saturday);
      expect(day.toIso(), '2026-12-31');
      expect(CalendarDay.tryParse('2026-12-12T20:00'), const CalendarDay(2026, 12, 12));
      expect(CalendarDay.tryParse('2026-02-30'), isNull);
      expect(CalendarDay.tryParse('tomorrow'), isNull);
      expect(
        const CalendarDay(2026, 12, 30).daysUntil(const CalendarDay(2027, 1, 2)),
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
      expect(late.timeLabelOn(const CalendarDay(2026, 12, 12)), 'Starts 10:00 PM');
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
  });

  group('calendar month panel', () {
    final events = <CalendarEvent>[
      _timed(
        id: '1',
        title: 'Game night with a very long title that must be cut off',
        start: '2026-12-12T20:00',
        end: '2026-12-12T23:30',
        description: 'Bring snacks.\nVoice deck: Gaming',
        location: 'Gaming deck',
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
    }) async {
      await _setWindow(tester, size);
      final log = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: buildYappaTheme(),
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
                  month: const CalendarDay(2026, 12, 1),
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
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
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
      });
    }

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
        'allDay': false,
        'start': '2026-12-12T19:00',
        'end': '2026-12-12T20:00',
      });
      expect(done, [true]);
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
