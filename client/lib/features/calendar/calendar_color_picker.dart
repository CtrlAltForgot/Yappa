import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/theme.dart';
import '../settings/yappa_settings_dialog.dart' show YappaColorWheel;

/// Lets the person pick any event colour on the same wheel the accent colour
/// uses. Completes with a lowercase `#rrggbb`, or null when cancelled.
Future<String?> showCalendarColorPicker({
  required BuildContext context,
  required String initial,
}) {
  return showDialog<String>(
    context: context,
    builder: (_) => CalendarColorPickerDialog(initial: initial),
  );
}

class CalendarColorPickerDialog extends StatefulWidget {
  final String initial;

  const CalendarColorPickerDialog({super.key, required this.initial});

  @override
  State<CalendarColorPickerDialog> createState() =>
      _CalendarColorPickerDialogState();
}

class _CalendarColorPickerDialogState extends State<CalendarColorPickerDialog> {
  late HSVColor _hsv;
  final TextEditingController _hex = TextEditingController();
  final FocusNode _hexFocus = FocusNode();

  @override
  void initState() {
    super.initState();
    final start =
        YappaAppearance.parseColorHex(widget.initial) ??
        const Color(0xFF3B82F6);
    _hsv = HSVColor.fromColor(start);
    _syncHex();
  }

  @override
  void dispose() {
    _hex.dispose();
    _hexFocus.dispose();
    super.dispose();
  }

  void _syncHex() {
    _hex.text = YappaAppearance.colorToRgbHex(_hsv.toColor());
  }

  void _pick(HSVColor next) {
    setState(() {
      _hsv = next;
      if (!_hexFocus.hasFocus) _syncHex();
    });
  }

  String get _result =>
      YappaAppearance.colorToRgbHex(_hsv.toColor()).toLowerCase();

  @override
  Widget build(BuildContext context) {
    final color = _hsv.toColor();
    return AlertDialog(
      backgroundColor: NewChatColors.panel,
      title: const Text('Custom colour'),
      content: SizedBox(
        width: 380,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            YappaColorWheel(
              key: const ValueKey('calendar-color-wheel'),
              color: _hsv,
              size: 180,
              onChanged: _pick,
              onChangeEnd: _pick,
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    key: const ValueKey('calendar-color-preview'),
                    height: 28,
                    alignment: Alignment.centerLeft,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: 0.25),
                      borderRadius: BorderRadius.circular(4),
                      border: Border(left: BorderSide(color: color, width: 3)),
                    ),
                    child: const Text(
                      'Event',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    'Brightness',
                    style: TextStyle(
                      color: NewChatColors.textMuted,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Slider(
                    key: const ValueKey('calendar-color-brightness'),
                    value: _hsv.value,
                    onChanged: (value) => _pick(_hsv.withValue(value)),
                  ),
                  const SizedBox(height: 6),
                  TextField(
                    key: const ValueKey('calendar-color-hex'),
                    controller: _hex,
                    focusNode: _hexFocus,
                    maxLength: 7,
                    inputFormatters: [
                      FilteringTextInputFormatter.allow(
                        RegExp(r'[#0-9a-fA-F]'),
                      ),
                    ],
                    decoration: const InputDecoration(
                      labelText: 'Hex code',
                      counterText: '',
                      isDense: true,
                    ),
                    onChanged: (text) {
                      final parsed = YappaAppearance.parseColorHex(text);
                      if (parsed != null &&
                          text.replaceFirst('#', '').length == 6) {
                        setState(() => _hsv = HSVColor.fromColor(parsed));
                      }
                    },
                    onTapOutside: (_) {
                      _hexFocus.unfocus();
                      setState(_syncHex);
                    },
                  ),
                ],
              ),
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
          key: const ValueKey('calendar-color-use'),
          onPressed: () => Navigator.of(context).pop(_result),
          child: const Text('Use colour'),
        ),
      ],
    );
  }
}
