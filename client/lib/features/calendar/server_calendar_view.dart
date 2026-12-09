import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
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

  /// Width of the selected day's column, which takes the member list's place.
  final double? dayPanelWidth;
  final ValueChanged<double>? onResizeDayPanel;

  const ServerCalendarView({
    super.key,
    required this.appState,
    this.dayPanelWidth,
    this.onResizeDayPanel,
  });

  @override
  State<ServerCalendarView> createState() => _ServerCalendarViewState();
}

class _ServerCalendarViewState extends State<ServerCalendarView> {
  late CalendarDay _month;
  late CalendarDay _selectedDay;
  List<CalendarEvent> _events = const [];

  /// Events by month, so flipping back and forth shows them at once instead
  /// of an empty grid that fills in. Cleared whenever the calendar changes.
  final Map<CalendarDay, List<CalendarEvent>> _cache = {};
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

  Future<List<CalendarEvent>> _fetchMonth(CalendarDay month) {
    final start = CalendarMonthPanel.gridStart(month);
    return widget.appState.fetchSelectedCalendarEvents(
      from: start,
      to: start.addDays(CalendarMonthPanel.gridDays - 1),
    );
  }

  /// Quietly loads the months either side so the next flip is instant.
  Future<void> _prefetchNeighbours(int revision) async {
    for (final month in [_month.addMonths(1), _month.addMonths(-1)]) {
      if (_cache.containsKey(month)) continue;
      try {
        final events = await _fetchMonth(month);
        if (!mounted || revision != widget.appState.calendarRevision) return;
        _cache[month] = events;
      } catch (_) {
        // A prefetch failing only means that month loads when shown.
      }
    }
  }

  Future<void> _load({bool initial = false}) async {
    final request = ++_requestNumber;
    final revision = widget.appState.calendarRevision;
    if (revision != _loadedRevision) _cache.clear();
    _loadedRevision = revision;
    final month = _month;
    if (!initial) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final events = await _fetchMonth(month);
      if (!mounted || request != _requestNumber) return;
      _cache[month] = events;
      setState(() {
        _events = events;
        _loading = false;
      });
      unawaited(_prefetchNeighbours(revision));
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
      _events = _cache[_month] ?? const [];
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
      onAttach: _pickAndUpload,
    );
  }

  Future<List<CalendarAttachment>> _pickAndUpload() async {
    final picked = await FilePicker.platform.pickFiles(allowMultiple: true);
    final paths = picked?.files
        .map((file) => file.path)
        .whereType<String>()
        .toList(growable: false);
    if (paths == null || paths.isEmpty) return const [];
    final uploaded = <CalendarAttachment>[];
    for (final path in paths.take(CalendarEventEditor.maxAttachments)) {
      uploaded.add(
        await widget.appState.uploadSelectedCalendarAttachment(File(path)),
      );
    }
    return uploaded;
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
      onDoubleTapDay: calendar.canEdit
          ? (day) {
              setState(() => _selectedDay = day);
              _edit(null);
            }
          : null,
      onRetry: () => unawaited(_load()),
      dayPanelWidth: widget.dayPanelWidth,
      onResizeDayPanel: widget.onResizeDayPanel,
    );
  }
}
