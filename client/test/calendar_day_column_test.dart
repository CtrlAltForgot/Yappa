import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/app/theme.dart';
import 'package:yappa/features/calendar/calendar_month_panel.dart';
import 'package:yappa/models/calendar_model.dart';

void main() {
  Widget panel({double? dayPanelWidth, ValueChanged<double>? onResize}) {
    return MaterialApp(
      theme: buildYappaTheme(),
      home: Scaffold(
        body: CalendarMonthPanel(
          serverName: 'Night Wire',
          timezone: 'UTC',
          month: const CalendarDay(2026, 12, 1),
          selectedDay: const CalendarDay(2026, 12, 9),
          today: const CalendarDay(2026, 12, 9),
          events: const [],
          canEdit: true,
          loading: false,
          error: null,
          onPreviousMonth: () {},
          onNextMonth: () {},
          onToday: () {},
          onSelectDay: (_) {},
          onNewEvent: () {},
          onOpenEvent: (_) {},
          onRetry: () {},
          dayPanelWidth: dayPanelWidth,
          onResizeDayPanel: onResize,
        ),
      ),
    );
  }

  final column = find.byKey(const ValueKey('calendar-day-column'));

  testWidgets('the selected day fills a full-height column on the right', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1600, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final deltas = <double>[];
    await tester.pumpWidget(panel(dayPanelWidth: 340, onResize: deltas.add));
    await tester.pumpAndSettle();

    final rect = tester.getRect(column);
    expect(rect.width, 340);
    expect(rect.right, 1600);
    expect(rect.top, 0);
    expect(rect.bottom, 900);
    expect(find.text('Wednesday, December 9'), findsOneWidget);
    expect(find.text('Nothing planned'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.dragFrom(Offset(rect.left, 450), const Offset(-100, 0));
    await tester.pumpAndSettle();
    expect(deltas.reduce((a, b) => a + b), lessThan(-50));
  });

  testWidgets('without a width the day sits beside the grid as before', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1600, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(panel());
    await tester.pumpAndSettle();
    expect(column, findsNothing);
    expect(find.text('Wednesday, December 9'), findsOneWidget);
  });
}
