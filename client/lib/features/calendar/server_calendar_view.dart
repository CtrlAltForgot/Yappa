import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../models/calendar_model.dart';
import 'calendar_event_editor.dart';
import 'calendar_month_panel.dart';

/// The selected server's calendar, shown in the main area when its entry in
/// the channel sidebar is selected.
class ServerCalendarView extends StatefulWidget {
  final AppState appState;

  const ServerCalendarView({super.key, required this.appState});

  @override
  State<ServerCalendarView> createState() => _ServerCalendarViewState();
}

class _ServerCalendarViewState extends State<ServerCalendarView> {
  late CalendarDay _month;
  late CalendarDay _selectedDay;
  List<CalendarEvent> _events = const [];
  bool _loading = false;
  String? _error;
  int _loadedRevision = -1;
  int _requestNumber = 0;

  CalendarDay get _today =>
      widget.appState.selectedServerCalendar.today ??
      CalendarDay.fromDateTime(DateTime.now());

  @override
  void initState() {
    super.initState();
    _selectedDay = _today;
    _month = _selectedDay.firstOfMonth;
    _loading = true;
    widget.appState.addListener(_handleAppStateChanged);
    unawaited(_load(initial: true));
  }

  @override
  void dispose() {
    widget.appState.removeListener(_handleAppStateChanged);
    super.dispose();
  }

  void _handleAppStateChanged() {
    if (!mounted) return;
    if (widget.appState.calendarRevision != _loadedRevision &&
        widget.appState.selectedServerCalendar.canView) {
      unawaited(_load());
    } else {
      setState(() {});
    }
  }

  Future<void> _load({bool initial = false}) async {
    final request = ++_requestNumber;
    _loadedRevision = widget.appState.calendarRevision;
    if (!initial) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    final start = CalendarMonthPanel.gridStart(_month);
    try {
      final events = await widget.appState.fetchSelectedCalendarEvents(
        from: start,
        to: start.addDays(CalendarMonthPanel.gridDays - 1),
      );
      if (!mounted || request != _requestNumber) return;
      setState(() {
        _events = events;
        _loading = false;
      });
    } catch (error) {
      if (!mounted || request != _requestNumber) return;
      setState(() {
        _loading = false;
        _error = error.toString().replaceFirst(RegExp(r'^Exception: '), '');
      });
    }
  }

  void _showMonth(CalendarDay month, {CalendarDay? select}) {
    setState(() {
      _month = month.firstOfMonth;
      if (select != null) {
        _selectedDay = select;
      } else if (_selectedDay.year != _month.year ||
          _selectedDay.month != _month.month) {
        _selectedDay = _month;
      }
    });
    unawaited(_load());
  }

  void _selectDay(CalendarDay day) {
    if (day.year != _month.year || day.month != _month.month) {
      _showMonth(day, select: day);
      return;
    }
    setState(() => _selectedDay = day);
  }

  Future<void> _edit(CalendarEvent? existing) async {
    final calendar = widget.appState.selectedServerCalendar;
    if (!calendar.canEdit) return;
    await showCalendarEventEditor(
      context: context,
      timezone: calendar.timezone,
      initialDay: _selectedDay,
      existing: existing,
      onSave: (event) async {
        await widget.appState.saveSelectedCalendarEvent(
          event: event,
          eventId: existing?.id,
        );
      },
      onDelete: existing == null
          ? null
          : () => widget.appState.deleteSelectedCalendarEvent(existing.id),
    );
  }

  @override
  Widget build(BuildContext context) {
    final calendar = widget.appState.selectedServerCalendar;
    if (!calendar.canView) {
      return SizedBox(
        height: 260,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'This calendar is not available right now.',
                style: TextStyle(
                  color: NewChatColors.textMuted,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return CalendarMonthPanel(
      serverName: widget.appState.selectedServer.name,
      timezone: calendar.timezone,
      month: _month,
      selectedDay: _selectedDay,
      today: _today,
      events: _events,
      canEdit: calendar.canEdit,
      loading: _loading,
      error: _error,
      onPreviousMonth: () => _showMonth(_month.addMonths(-1)),
      onNextMonth: () => _showMonth(_month.addMonths(1)),
      onToday: () => _showMonth(_today, select: _today),
      onSelectDay: _selectDay,
      onNewEvent: () => _edit(null),
      onOpenEvent: _edit,
      onRetry: () => unawaited(_load()),
    );
  }
}
