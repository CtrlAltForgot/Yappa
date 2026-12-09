import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../models/calendar_model.dart';

/// Opens the event editor. Completes with true when an event was saved or
/// deleted.
Future<bool> showCalendarEventEditor({
  required BuildContext context,
  required String timezone,
  required CalendarDay initialDay,
  required Future<void> Function(Map<String, dynamic> event) onSave,
  Future<void> Function()? onDelete,
  CalendarEvent? existing,
}) async {
  final changed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => Dialog(
      insetPadding: const EdgeInsets.all(24),
      backgroundColor: NewChatColors.panel,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: CalendarEventEditor(
          timezone: timezone,
          initialDay: initialDay,
          existing: existing,
          onSave: onSave,
          onDelete: onDelete,
          onDone: (changed) => Navigator.of(dialogContext).pop(changed),
        ),
      ),
    ),
  );
  return changed == true;
}

class CalendarEventEditor extends StatefulWidget {
  final String timezone;
  final CalendarDay initialDay;
  final CalendarEvent? existing;
  final Future<void> Function(Map<String, dynamic> event) onSave;
  final Future<void> Function()? onDelete;
  final ValueChanged<bool> onDone;

  const CalendarEventEditor({
    super.key,
    required this.timezone,
    required this.initialDay,
    required this.onSave,
    required this.onDone,
    this.existing,
    this.onDelete,
  });

  @override
  State<CalendarEventEditor> createState() => _CalendarEventEditorState();
}

class _CalendarEventEditorState extends State<CalendarEventEditor> {
  late final TextEditingController _title;
  late final TextEditingController _location;
  late final TextEditingController _description;
  late bool _allDay;
  late CalendarDay _startDay;
  late CalendarDay _endDay;
  late CalendarClock _startClock;
  late CalendarClock _endClock;
  bool _busy = false;
  bool _confirmingDelete = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    _title = TextEditingController(text: existing?.title ?? '');
    _location = TextEditingController(text: existing?.location ?? '');
    _description = TextEditingController(text: existing?.description ?? '');
    _allDay = existing?.allDay ?? false;
    _startDay = existing?.startDay ?? widget.initialDay;
    _endDay = existing?.endDay ?? widget.initialDay;
    _startClock = existing?.startClock ?? const CalendarClock(19, 0);
    _endClock = existing?.endClock ?? const CalendarClock(20, 0);
  }

  @override
  void dispose() {
    _title.dispose();
    _location.dispose();
    _description.dispose();
    super.dispose();
  }

  int _minutes(CalendarClock clock) => clock.hour * 60 + clock.minute;

  bool get _endsBeforeStart {
    final days = _endDay.compareTo(_startDay);
    if (days != 0) return days < 0;
    return !_allDay && _minutes(_endClock) < _minutes(_startClock);
  }

  /// Keeps the end at or after the start when the start moves.
  void _repairEnd() {
    if (!_endsBeforeStart) return;
    _endDay = _startDay;
    if (_allDay) return;
    final end = _minutes(_startClock) + 60;
    if (end >= 24 * 60) {
      _endDay = _startDay.addDays(1);
      _endClock = CalendarClock((end ~/ 60) - 24, end % 60);
    } else {
      _endClock = CalendarClock(end ~/ 60, end % 60);
    }
  }

  Future<void> _pickDay({required bool start}) async {
    final current = start ? _startDay : _endDay;
    final picked = await showDatePicker(
      context: context,
      initialDate: DateTime(current.year, current.month, current.day),
      firstDate: DateTime(1970),
      lastDate: DateTime(2200, 12, 31),
    );
    if (picked == null || !mounted) return;
    setState(() {
      final day = CalendarDay.fromDateTime(picked);
      if (start) {
        final length = _startDay.daysUntil(_endDay);
        _startDay = day;
        _endDay = day.addDays(length < 0 ? 0 : length);
      } else {
        _endDay = day;
      }
      _repairEnd();
      _error = null;
    });
  }

  Future<void> _pickClock({required bool start}) async {
    final current = start ? _startClock : _endClock;
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: current.hour, minute: current.minute),
    );
    if (picked == null || !mounted) return;
    setState(() {
      final clock = CalendarClock(picked.hour, picked.minute);
      if (start) {
        _startClock = clock;
      } else {
        _endClock = clock;
      }
      _repairEnd();
      _error = null;
    });
  }

  Map<String, dynamic> _body() {
    String wall(CalendarDay day, CalendarClock clock) =>
        '${day.toIso()}T${clock.toIso()}';
    return {
      'title': _title.text.trim(),
      'description': _description.text.trim(),
      'location': _location.text.trim(),
      'allDay': _allDay,
      'start': _allDay ? _startDay.toIso() : wall(_startDay, _startClock),
      'end': _allDay ? _endDay.toIso() : wall(_endDay, _endClock),
    };
  }

  String _clean(Object error) =>
      error.toString().replaceFirst(RegExp(r'^Exception: '), '');

  Future<void> _save() async {
    if (_busy) return;
    if (_title.text.trim().isEmpty) {
      setState(() => _error = 'Give the event a title.');
      return;
    }
    if (_endsBeforeStart) {
      setState(() => _error = 'The event cannot end before it starts.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.onSave(_body());
      if (mounted) widget.onDone(true);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = _clean(error);
      });
    }
  }

  Future<void> _delete() async {
    final onDelete = widget.onDelete;
    if (_busy || onDelete == null) return;
    if (!_confirmingDelete) {
      setState(() => _confirmingDelete = true);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await onDelete();
      if (mounted) widget.onDone(true);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _confirmingDelete = false;
        _error = _clean(error);
      });
    }
  }

  String _dayLabel(CalendarDay day) =>
      '${calendarWeekdayNames[day.weekday - 1].substring(0, 3)}, '
      '${calendarMonthNames[day.month - 1].substring(0, 3)} ${day.day}, '
      '${day.year}';

  Widget _whenRow({required String label, required bool start}) {
    final day = start ? _startDay : _endDay;
    final clock = start ? _startClock : _endClock;
    return Row(
      children: [
        SizedBox(
          width: 56,
          child: Text(
            label,
            style: TextStyle(
              color: NewChatColors.textMuted,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        Expanded(
          child: OutlinedButton(
            onPressed: _busy ? null : () => _pickDay(start: start),
            child: Text(
              _dayLabel(day),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
        if (!_allDay) ...[
          const SizedBox(width: 10),
          SizedBox(
            width: 130,
            child: OutlinedButton(
              onPressed: _busy ? null : () => _pickClock(start: start),
              child: Text(clock.format(), maxLines: 1),
            ),
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final editing = widget.existing != null;
    final error = _error;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            editing ? 'Edit event' : 'New event',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 20,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 16),
          TextField(
            key: const ValueKey('calendar-event-title'),
            controller: _title,
            autofocus: !editing,
            maxLength: 120,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(
              labelText: 'Title',
              counterText: '',
            ),
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
          ),
          const SizedBox(height: 14),
          _whenRow(label: 'Starts', start: true),
          const SizedBox(height: 10),
          _whenRow(label: 'Ends', start: false),
          const SizedBox(height: 4),
          Row(
            children: [
              Switch(
                value: _allDay,
                onChanged: _busy
                    ? null
                    : (value) => setState(() {
                        _allDay = value;
                        _repairEnd();
                        _error = null;
                      }),
              ),
              const SizedBox(width: 6),
              const Text(
                'All day',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              const Spacer(),
              Flexible(
                child: Text(
                  widget.timezone.replaceAll('_', ' '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: NewChatColors.textMuted,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _location,
            maxLength: 200,
            decoration: const InputDecoration(
              labelText: 'Where',
              counterText: '',
            ),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _description,
            maxLength: 2000,
            minLines: 3,
            maxLines: 6,
            decoration: const InputDecoration(
              labelText: 'Details',
              alignLabelWithHint: true,
              counterText: '',
            ),
          ),
          if (error != null) ...[
            const SizedBox(height: 12),
            Text(
              error,
              style: const TextStyle(
                color: Color(0xFFFFB4BF),
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
          const SizedBox(height: 18),
          Row(
            children: [
              if (editing && widget.onDelete != null)
                Flexible(
                  child: TextButton(
                    key: const ValueKey('calendar-event-delete'),
                    onPressed: _busy ? null : _delete,
                    style: TextButton.styleFrom(
                      foregroundColor: const Color(0xFFFFB4BF),
                    ),
                    child: Text(
                      _confirmingDelete ? 'Really delete?' : 'Delete',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              const Spacer(),
              TextButton(
                onPressed: _busy ? null : () => widget.onDone(false),
                child: const Text('Cancel'),
              ),
              const SizedBox(width: 8),
              FilledButton(
                key: const ValueKey('calendar-event-save'),
                onPressed: _busy ? null : _save,
                child: Text(editing ? 'Save' : 'Add event'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
