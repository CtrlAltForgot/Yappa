import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../models/calendar_model.dart';
import '../settings/settings_shell.dart';

/// Server Admin controls for the server calendar: on or off, its time zone,
/// and which roles can view and edit it.
class CalendarAdminSection extends StatefulWidget {
  final AppState appState;

  const CalendarAdminSection({super.key, required this.appState});

  @override
  State<CalendarAdminSection> createState() => _CalendarAdminSectionState();
}

class _CalendarAdminSectionState extends State<CalendarAdminSection> {
  bool _loading = true;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    widget.appState.addListener(_handleAppStateChanged);
    unawaited(_refresh());
  }

  @override
  void dispose() {
    widget.appState.removeListener(_handleAppStateChanged);
    super.dispose();
  }

  void _handleAppStateChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _refresh() async {
    await widget.appState.refreshSelectedServerCalendar();
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _apply(Map<String, dynamic> patch) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.appState.updateSelectedCalendarSettings(patch);
    } catch (error) {
      if (!mounted) return;
      _error = error.toString().replaceFirst(RegExp(r'^Exception: '), '');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _chooseTimezone(ServerCalendar calendar) async {
    List<String> zones;
    try {
      zones = await widget.appState.fetchSelectedCalendarTimezones();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.toString().replaceFirst(RegExp(r'^Exception: '), '');
      });
      return;
    }
    if (!mounted) return;
    final picked = await showDialog<String>(
      context: context,
      builder: (_) =>
          _TimezonePickerDialog(zones: zones, current: calendar.timezone),
    );
    // Picking a zone, even the host's own, stops following the host.
    if (picked != null &&
        (calendar.followsHostTimezone || picked != calendar.timezone)) {
      await _apply({'timezone': picked});
    }
  }

  String _roleLabel(String role) {
    switch (role) {
      case 'owner':
        return 'Owner';
      case 'member':
        return 'Members';
      default:
        return role.isEmpty
            ? role
            : '${role[0].toUpperCase()}${role.substring(1)}';
    }
  }

  Widget _card({required String title, required Widget child}) {
    return SettingsCard(title: title, child: child);
  }

  Widget _roleChips({
    required ServerCalendar calendar,
    required List<String> selected,
    required String field,
    List<String>? limitedTo,
  }) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final role in calendar.availableRoles)
          FilterChip(
            label: Text(_roleLabel(role)),
            selected: selected.contains(role),
            onSelected:
                role == 'owner' ||
                    _saving ||
                    (limitedTo != null && !limitedTo.contains(role))
                ? null
                : (value) {
                    final next = [
                      for (final item in calendar.availableRoles)
                        if (item == role ? value : selected.contains(item))
                          item,
                    ];
                    unawaited(_apply({field: next}));
                  },
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    final calendar = widget.appState.selectedServerCalendar;
    if (!calendar.canManage) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Text(
            'Update this server\'s backend to use the calendar.',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: NewChatColors.textMuted,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      );
    }
    final error = _error;

    return SingleChildScrollView(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _card(
            title: 'Server calendar',
            child: Row(
              children: [
                Switch(
                  key: const ValueKey('calendar-enabled'),
                  value: calendar.enabled,
                  onChanged: _saving
                      ? null
                      : (value) => unawaited(_apply({'enabled': value})),
                ),
                const SizedBox(width: 10),
                Text(
                  calendar.enabled ? 'On' : 'Off',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          _card(
            title: 'Time zone',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (calendar.timezoneMode != null) ...[
                  Row(
                    children: [
                      Switch(
                        key: const ValueKey('calendar-follow-host-timezone'),
                        value: calendar.followsHostTimezone,
                        onChanged: _saving
                            ? null
                            : (value) => unawaited(
                                _apply({
                                  'timezoneMode': value ? 'host' : 'custom',
                                }),
                              ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Use the server\'s local time',
                              style: TextStyle(fontWeight: FontWeight.w700),
                            ),
                            Text(
                              calendar.hostTimezone == null
                                  ? 'Follows the clock of the computer hosting this server.'
                                  : 'The server is in ${calendar.hostTimezone!.replaceAll('_', ' ')}.',
                              style: TextStyle(
                                color: NewChatColors.textMuted,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                ],
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        calendar.timezone.replaceAll('_', ' '),
                        key: const ValueKey('calendar-timezone-label'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    OutlinedButton(
                      onPressed: _saving
                          ? null
                          : () => unawaited(_chooseTimezone(calendar)),
                      child: Text(
                        calendar.followsHostTimezone
                            ? 'Pick another'
                            : 'Change',
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          _card(
            title: 'Who can see it',
            child: _roleChips(
              calendar: calendar,
              selected: calendar.viewRoles,
              field: 'viewRoles',
            ),
          ),
          const SizedBox(height: 16),
          _card(
            title: 'Who can add and edit events',
            child: _roleChips(
              calendar: calendar,
              selected: calendar.editRoles,
              field: 'editRoles',
              limitedTo: calendar.viewRoles,
            ),
          ),
          if (error != null) ...[
            const SizedBox(height: 16),
            Text(
              error,
              style: const TextStyle(
                color: Color(0xFFFFB4BF),
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _TimezonePickerDialog extends StatefulWidget {
  final List<String> zones;
  final String current;

  const _TimezonePickerDialog({required this.zones, required this.current});

  @override
  State<_TimezonePickerDialog> createState() => _TimezonePickerDialogState();
}

class _TimezonePickerDialogState extends State<_TimezonePickerDialog> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final needle = _query.trim().toLowerCase().replaceAll(' ', '_');
    final matches = needle.isEmpty
        ? widget.zones
        : widget.zones
              .where((zone) => zone.toLowerCase().contains(needle))
              .toList(growable: false);

    return Dialog(
      insetPadding: const EdgeInsets.all(24),
      backgroundColor: NewChatColors.panel,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440, maxHeight: 560),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 18, 18, 10),
              child: TextField(
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'Search time zones',
                  prefixIcon: Icon(Icons.search_rounded),
                ),
                onChanged: (value) => setState(() => _query = value),
              ),
            ),
            Expanded(
              child: matches.isEmpty
                  ? Center(
                      child: Text(
                        'No matching time zone',
                        style: TextStyle(
                          color: NewChatColors.textMuted,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    )
                  : ListView.builder(
                      itemCount: matches.length,
                      itemExtent: 44,
                      itemBuilder: (context, index) {
                        final zone = matches[index];
                        final selected = zone == widget.current;
                        return ListTile(
                          dense: true,
                          selected: selected,
                          title: Text(
                            zone.replaceAll('_', ' '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          trailing: selected
                              ? const Icon(Icons.check_rounded, size: 18)
                              : null,
                          onTap: () => Navigator.of(context).pop(zone),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
