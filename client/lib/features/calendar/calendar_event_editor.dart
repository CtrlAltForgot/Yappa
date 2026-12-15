import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../models/calendar_model.dart';
import 'calendar_attachment_views.dart';
import 'calendar_color_picker.dart';
import 'calendar_rich_text.dart';

/// Opens the event editor. Completes with true when an event was saved or
/// deleted.
Future<bool> showCalendarEventEditor({
  required BuildContext context,
  required String timezone,
  required CalendarDay initialDay,
  required Future<void> Function(Map<String, dynamic> event) onSave,
  Future<void> Function()? onDelete,
  Future<List<CalendarAttachment>> Function()? onAttach,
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
          onAttach: onAttach,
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

  /// Lets the person choose files and uploads them. Hidden when null.
  final Future<List<CalendarAttachment>> Function()? onAttach;
  final ValueChanged<bool> onDone;

  const CalendarEventEditor({
    super.key,
    required this.timezone,
    required this.initialDay,
    required this.onSave,
    required this.onDone,
    this.existing,
    this.onDelete,
    this.onAttach,
  });

  /// Most files one event can carry; the server enforces the same limit.
  static const maxAttachments = 10;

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
  late String _color;
  late List<CalendarAttachment> _attachments;
  bool _busy = false;
  bool _uploading = false;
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
    _color = existing?.color ?? '';
    _attachments = [...?existing?.attachments];
    _description.addListener(_handleDescriptionChanged);
  }

  bool _showPreview = false;

  void _handleDescriptionChanged() {
    final formatted = calendarTextHasFormatting(_description.text);
    if (formatted != _showPreview) setState(() => _showPreview = formatted);
  }

  /// Wraps the selected details text in [marker], or inserts an empty pair
  /// with the cursor between them.
  void _wrapSelection(String marker) {
    final value = _description.value;
    final text = value.text;
    var selection = value.selection;
    if (!selection.isValid) {
      selection = TextSelection.collapsed(offset: text.length);
    }
    final selected = selection.textInside(text);
    final replaced = '$marker$selected$marker';
    final updated = text.replaceRange(selection.start, selection.end, replaced);
    _description.value = TextEditingValue(
      text: updated,
      selection: selected.isEmpty
          ? TextSelection.collapsed(offset: selection.start + marker.length)
          : TextSelection(
              baseOffset: selection.start,
              extentOffset: selection.start + replaced.length,
            ),
    );
  }

  Future<void> _insertLink() async {
    final value = _description.value;
    var selection = value.selection;
    if (!selection.isValid) {
      selection = TextSelection.collapsed(offset: value.text.length);
    }
    final selected = selection.textInside(value.text);
    final link = await showDialog<({String label, String url})>(
      context: context,
      builder: (_) => _LinkDialog(initialLabel: selected),
    );
    if (link == null || !mounted) return;
    final markup = '[${link.label}](${link.url})';
    final text = _description.text;
    final start = selection.start.clamp(0, text.length);
    final end = selection.end.clamp(start, text.length);
    _description.value = TextEditingValue(
      text: text.replaceRange(start, end, markup),
      selection: TextSelection.collapsed(offset: start + markup.length),
    );
  }

  Future<void> _attach() async {
    final onAttach = widget.onAttach;
    if (onAttach == null || _busy || _uploading) return;
    setState(() {
      _uploading = true;
      _error = null;
    });
    try {
      final added = await onAttach();
      if (!mounted) return;
      setState(() {
        _uploading = false;
        final room = CalendarEventEditor.maxAttachments - _attachments.length;
        _attachments = [..._attachments, ...added.take(room < 0 ? 0 : room)];
        if (added.length > room) {
          _error =
              'An event can have at most ${CalendarEventEditor.maxAttachments} files.';
        }
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _uploading = false;
        _error = _clean(error);
      });
    }
  }

  @override
  void dispose() {
    _description.removeListener(_handleDescriptionChanged);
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
      'color': _color,
      'attachmentIds': [for (final attachment in _attachments) attachment.id],
      'allDay': _allDay,
      'start': _allDay ? _startDay.toIso() : wall(_startDay, _startClock),
      'end': _allDay ? _endDay.toIso() : wall(_endDay, _endClock),
    };
  }

  String _clean(Object error) =>
      error.toString().replaceFirst(RegExp(r'^Exception: '), '');

  Future<void> _save() async {
    if (_busy || _uploading) return;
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

  bool get _isCustomColor =>
      _color.isNotEmpty &&
      !CalendarEventColor.presets.any((preset) => preset.hex == _color);

  Future<void> _pickCustomColor() async {
    final picked = await showCalendarColorPicker(
      context: context,
      initial: _color.isEmpty ? '#3b82f6' : _color,
    );
    if (picked == null || !mounted) return;
    setState(() => _color = picked);
  }

  Widget _colorRow() {
    return Row(
      children: [
        SizedBox(
          width: 56,
          child: Text(
            'Colour',
            style: TextStyle(
              color: NewChatColors.textMuted,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        Expanded(
          child: Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final preset in CalendarEventColor.presets)
                _ColorSwatch(
                  key: ValueKey('calendar-color-${preset.label.toLowerCase()}'),
                  label: preset.label,
                  color: calendarEventColor(preset.hex),
                  selected: _color == preset.hex,
                  onTap: _busy
                      ? null
                      : () => setState(() => _color = preset.hex),
                ),
              _CustomColorSwatch(
                key: const ValueKey('calendar-color-custom'),
                // A colour that is not a preset is a custom one.
                custom: _isCustomColor ? calendarEventColor(_color) : null,
                onTap: _busy ? null : _pickCustomColor,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _formatBar() {
    Widget button({
      required String tooltip,
      required IconData icon,
      required VoidCallback onPressed,
      Key? key,
    }) => IconButton(
      key: key,
      tooltip: tooltip,
      onPressed: _busy ? null : onPressed,
      visualDensity: VisualDensity.compact,
      iconSize: 18,
      color: NewChatColors.textMuted,
      icon: Icon(icon),
    );
    return Row(
      children: [
        button(
          key: const ValueKey('calendar-format-bold'),
          tooltip: 'Bold',
          icon: Icons.format_bold_rounded,
          onPressed: () => _wrapSelection('**'),
        ),
        button(
          key: const ValueKey('calendar-format-italic'),
          tooltip: 'Italic',
          icon: Icons.format_italic_rounded,
          onPressed: () => _wrapSelection('*'),
        ),
        button(
          key: const ValueKey('calendar-format-link'),
          tooltip: 'Add link',
          icon: Icons.link_rounded,
          onPressed: _insertLink,
        ),
      ],
    );
  }

  Widget _attachmentsSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_attachments.isNotEmpty)
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final attachment in _attachments)
                CalendarAttachmentChip(
                  key: ValueKey('calendar-attachment-${attachment.id}'),
                  attachment: attachment,
                  onRemove: _busy
                      ? null
                      : () => setState(
                          () => _attachments = [
                            for (final item in _attachments)
                              if (item.id != attachment.id) item,
                          ],
                        ),
                ),
            ],
          ),
        if (widget.onAttach != null &&
            _attachments.length < CalendarEventEditor.maxAttachments) ...[
          if (_attachments.isNotEmpty) const SizedBox(height: 8),
          OutlinedButton.icon(
            key: const ValueKey('calendar-event-attach'),
            onPressed: _busy || _uploading ? null : _attach,
            icon: _uploading
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.attach_file_rounded, size: 18),
            label: Text(_uploading ? 'Uploading…' : 'Attach files'),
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
      padding: const EdgeInsets.all(20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            editing ? 'Edit event' : 'New event',
            style: TextStyle(
              color: NewChatColors.foreground,
              fontSize: 20,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 14),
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
                  'Times in ${widget.timezone.replaceAll('_', ' ')}',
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
          const SizedBox(height: 12),
          _colorRow(),
          const SizedBox(height: 12),
          _formatBar(),
          const SizedBox(height: 6),
          TextField(
            key: const ValueKey('calendar-event-details'),
            controller: _description,
            maxLength: 2000,
            minLines: 3,
            maxLines: 6,
            decoration: const InputDecoration(
              labelText: 'Details',
              hintText: '**bold**, *italic*, [link text](https://…)',
              alignLabelWithHint: true,
              counterText: '',
            ),
          ),
          if (_showPreview) ...[
            const SizedBox(height: 8),
            Container(
              key: const ValueKey('calendar-event-preview'),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: NewChatColors.panelAlt,
                borderRadius: BorderRadius.circular(10),
              ),
              child: CalendarRichText(_description.text),
            ),
          ],
          if (widget.onAttach != null || _attachments.isNotEmpty) ...[
            const SizedBox(height: 12),
            _attachmentsSection(),
          ],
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
                onPressed: _busy || _uploading ? null : _save,
                child: Text(editing ? 'Save' : 'Add event'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ColorSwatch extends StatelessWidget {
  final String label;
  final Color color;
  final bool selected;
  final VoidCallback? onTap;

  const _ColorSwatch({
    super.key,
    required this.label,
    required this.color,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: label,
      child: Semantics(
        button: true,
        selected: selected,
        label: '$label colour',
        child: InkWell(
          onTap: onTap,
          customBorder: const CircleBorder(),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            width: 24,
            height: 24,
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
              border: Border.all(
                color: selected ? Colors.white : Colors.transparent,
                width: 2,
              ),
            ),
            child: selected
                ? const Icon(Icons.check_rounded, size: 14, color: Colors.white)
                : null,
          ),
        ),
      ),
    );
  }
}

/// Opens the colour wheel. Shows the chosen colour once one is picked.
class _CustomColorSwatch extends StatelessWidget {
  final Color? custom;
  final VoidCallback? onTap;

  const _CustomColorSwatch({super.key, required this.custom, this.onTap});

  @override
  Widget build(BuildContext context) {
    final selected = custom != null;
    return Tooltip(
      message: 'Custom colour',
      child: Semantics(
        button: true,
        selected: selected,
        label: 'Custom colour',
        child: InkWell(
          onTap: onTap,
          customBorder: const CircleBorder(),
          child: Container(
            width: 24,
            height: 24,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: custom,
              gradient: custom == null
                  ? const SweepGradient(
                      colors: [
                        Color(0xFFFF0000),
                        Color(0xFFFFFF00),
                        Color(0xFF00FF00),
                        Color(0xFF00FFFF),
                        Color(0xFF0000FF),
                        Color(0xFFFF00FF),
                        Color(0xFFFF0000),
                      ],
                    )
                  : null,
              border: Border.all(
                color: selected ? Colors.white : Colors.transparent,
                width: 2,
              ),
            ),
            child: Icon(
              selected ? Icons.colorize_rounded : Icons.add_rounded,
              size: 14,
              color: Colors.white,
              shadows: const [Shadow(blurRadius: 3)],
            ),
          ),
        ),
      ),
    );
  }
}

class _LinkDialog extends StatefulWidget {
  final String initialLabel;

  const _LinkDialog({required this.initialLabel});

  @override
  State<_LinkDialog> createState() => _LinkDialogState();
}

class _LinkDialogState extends State<_LinkDialog> {
  late final TextEditingController _label = TextEditingController(
    text: widget.initialLabel,
  );
  final TextEditingController _url = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _label.dispose();
    _url.dispose();
    super.dispose();
  }

  void _submit() {
    var raw = _url.text.trim();
    if (raw.isNotEmpty &&
        !raw.contains('://') &&
        !raw.toLowerCase().startsWith('mailto:')) {
      raw = 'https://$raw';
    }
    final url = safeCalendarLink(raw);
    if (url == null || url.contains(')') || url.contains(' ')) {
      setState(() => _error = 'Enter a web address, such as example.com.');
      return;
    }
    final label = _label.text.trim().replaceAll(RegExp(r'[\[\]\n]'), ' ');
    Navigator.of(context).pop((label: label.isEmpty ? url : label, url: url));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: NewChatColors.panel,
      title: const Text('Add link'),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              key: const ValueKey('calendar-link-label'),
              controller: _label,
              decoration: const InputDecoration(labelText: 'Text to show'),
            ),
            const SizedBox(height: 10),
            TextField(
              key: const ValueKey('calendar-link-url'),
              controller: _url,
              autofocus: true,
              decoration: InputDecoration(
                labelText: 'Link',
                hintText: 'https://example.com',
                errorText: _error,
              ),
              onSubmitted: (_) => _submit(),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('calendar-link-save'),
          onPressed: _submit,
          child: const Text('Add link'),
        ),
      ],
    );
  }
}
