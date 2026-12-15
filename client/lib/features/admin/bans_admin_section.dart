import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../models/ban_model.dart';

/// Server Admin list of banned accounts, each with a way to lift the ban.
class BansAdminSection extends StatefulWidget {
  final AppState appState;

  const BansAdminSection({super.key, required this.appState});

  @override
  State<BansAdminSection> createState() => _BansAdminSectionState();
}

class _BansAdminSectionState extends State<BansAdminSection> {
  List<ServerBan>? _bans;
  String? _error;
  String? _busyBanId;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  String _clean(Object error) =>
      error.toString().replaceFirst(RegExp(r'^Exception: '), '');

  Future<void> _load() async {
    try {
      final bans = await widget.appState.fetchSelectedServerBans();
      if (!mounted) return;
      setState(() {
        _bans = bans;
        _error = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = _clean(error));
    }
  }

  Future<void> _unban(ServerBan ban) async {
    if (_busyBanId != null) return;
    setState(() {
      _busyBanId = ban.id;
      _error = null;
    });
    try {
      final bans = await widget.appState.unbanOnSelectedServer(ban.id);
      if (!mounted) return;
      setState(() => _bans = bans);
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = _clean(error));
    } finally {
      if (mounted) setState(() => _busyBanId = null);
    }
  }

  String _date(DateTime? value) {
    if (value == null) return '';
    final local = value.toLocal();
    return '${local.year}-${local.month.toString().padLeft(2, '0')}-'
        '${local.day.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final bans = _bans;
    final error = _error;
    if (bans == null && error == null) {
      return const Center(child: CircularProgressIndicator());
    }

    return ListView(
      padding: const EdgeInsets.only(bottom: 8),
      children: [
        if (error != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    error,
                    style: const TextStyle(
                      color: Color(0xFFFFB4BF),
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: () => unawaited(_load()),
                  child: const Text('Try again'),
                ),
              ],
            ),
          ),
        if (bans != null && bans.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 48),
            child: Center(
              child: Text(
                'Nobody is banned',
                style: TextStyle(
                  color: NewChatColors.textMuted,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        if (bans != null)
          for (final ban in bans)
            Container(
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
              decoration: BoxDecoration(
                color: NewChatColors.surface,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: NewChatColors.outline),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          ban.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: NewChatColors.foreground,
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          [
                            if (_date(ban.createdAt).isNotEmpty)
                              'Banned ${_date(ban.createdAt)}',
                            if (ban.reason != null) ban.reason!,
                          ].join(' · '),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: NewChatColors.textMuted,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  OutlinedButton(
                    key: ValueKey('unban-${ban.id}'),
                    onPressed: _busyBanId == null ? () => _unban(ban) : null,
                    child: const Text('Unban'),
                  ),
                ],
              ),
            ),
      ],
    );
  }
}
