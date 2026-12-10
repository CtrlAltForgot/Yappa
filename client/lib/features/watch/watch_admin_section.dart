import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../data/watch_controller.dart';
import '../settings/settings_shell.dart';

/// Server Admin controls for the Watch app: on or off, and whether members
/// may control the video for everyone.
class WatchAdminSection extends StatefulWidget {
  final WatchController watch;

  const WatchAdminSection({super.key, required this.watch});

  @override
  State<WatchAdminSection> createState() => _WatchAdminSectionState();
}

class _WatchAdminSectionState extends State<WatchAdminSection> {
  bool _loading = true;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    widget.watch.addListener(_changed);
    unawaited(_refresh());
  }

  @override
  void dispose() {
    widget.watch.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _refresh() async {
    await widget.watch.refreshInfo();
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _apply(Map<String, dynamic> patch) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.watch.updateSettings(patch);
    } catch (error) {
      _error = error.toString().replaceFirst(RegExp(r'^Exception: '), '');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _switchRow({
    required Key key,
    required bool value,
    required String label,
    required String field,
    bool enabled = true,
  }) => Row(
    children: [
      Switch(
        key: key,
        value: value,
        onChanged: _saving || !enabled
            ? null
            : (next) => unawaited(_apply({field: next})),
      ),
      const SizedBox(width: 10),
      Expanded(
        child: Text(label, style: const TextStyle(fontWeight: FontWeight.w700)),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final info = widget.watch.info;
    Widget child;
    if (_loading) {
      child = const LinearProgressIndicator();
    } else if (!info.canManage) {
      child = Text(
        'Update this server\'s backend to use Watch.',
        style: TextStyle(
          color: NewChatColors.textMuted,
          fontWeight: FontWeight.w700,
        ),
      );
    } else {
      child = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _switchRow(
            key: const ValueKey('watch-enabled'),
            value: info.enabled,
            label: info.enabled
                ? 'On. Watch appears in the channel list.'
                : 'Off',
            field: 'enabled',
          ),
          const SizedBox(height: 8),
          _switchRow(
            key: const ValueKey('watch-member-control'),
            value: info.memberControl,
            label: info.memberControl
                ? 'Everyone can play, pause, seek and skip.'
                : 'Only admins control the video. Members can still add videos.',
            field: 'memberControl',
            enabled: info.enabled,
          ),
          const SizedBox(height: 14),
          Text(
            'Videos are played by YouTube\'s own player on each person\'s '
            'computer, so YouTube sees who watches. The server only keeps '
            'everyone at the same moment.',
            style: TextStyle(color: NewChatColors.textMuted, fontSize: 12),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(
              _error!,
              style: const TextStyle(
                color: Color(0xFFFFB4BF),
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ],
      );
    }
    return SingleChildScrollView(
      padding: const EdgeInsets.only(bottom: 8),
      child: SettingsCard(
        title: 'Watch',
        subtitle:
            'A room in the channel list where everyone watches the same '
            'YouTube video at the same moment, with a shared queue.',
        child: child,
      ),
    );
  }
}
