import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../data/api_client.dart';

/// Server Admin page for member rules. For now it holds the shortest display
/// name this server accepts (1 to 32 characters, 2 by default).
class MembersAdminSection extends StatefulWidget {
  final AppState appState;

  const MembersAdminSection({super.key, required this.appState});

  @override
  State<MembersAdminSection> createState() => _MembersAdminSectionState();
}

class _MembersAdminSectionState extends State<MembersAdminSection> {
  ServerSettings? _settings;
  bool _loading = true;
  bool _saving = false;
  int? _draft;
  String? _error;
  String? _message;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  String _clean(Object error) =>
      error.toString().replaceFirst(RegExp(r'^Exception: '), '');

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final settings = await widget.appState.refreshSelectedServerSettings();
      if (!mounted) return;
      setState(() {
        _settings = settings;
        _draft = settings.displayNameMinLength;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = _clean(error));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _save() async {
    final value = _draft;
    if (value == null || _saving) return;
    setState(() {
      _saving = true;
      _error = null;
      _message = null;
    });
    try {
      final updated = await widget.appState.updateSelectedServerSettings(
        patch: {'displayNameMinLength': value},
      );
      if (!mounted) return;
      setState(() {
        _settings = updated;
        _draft = updated.displayNameMinLength;
        _message = value == 1
            ? 'Members can now use one character names.'
            : 'Display names must now be at least $value characters.';
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = _clean(error));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final maxLength = widget.appState.selectedServer.displayNameMaxLength;
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: NewChatColors.surface,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: NewChatColors.outline),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Display names',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'Choose the shortest name members can use on this server. '
                'Names that are already set stay as they are.',
                style: TextStyle(
                  color: NewChatColors.textMuted,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 18),
              if (_loading)
                const LinearProgressIndicator()
              else if (_settings != null &&
                  _settings!.displayNameMinLength == null)
                Text(
                  'Update the server from Server Updates before changing '
                  'this setting.',
                  key: const ValueKey('display-name-min-update-required'),
                  style: TextStyle(color: NewChatColors.warning),
                )
              else if (_settings != null)
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    SizedBox(
                      width: 220,
                      child: DropdownButtonFormField<int>(
                        key: const ValueKey('display-name-min-length'),
                        initialValue: _draft,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Minimum length',
                          isDense: true,
                        ),
                        items: [
                          for (var i = 1; i <= maxLength; i++)
                            DropdownMenuItem(
                              value: i,
                              child: Text(
                                i == 1
                                    ? '1 character'
                                    : '$i characters${i == 2 ? ' (default)' : ''}',
                              ),
                            ),
                        ],
                        onChanged: _saving
                            ? null
                            : (value) => setState(() {
                                _draft = value;
                                _message = null;
                              }),
                      ),
                    ),
                    FilledButton(
                      key: const ValueKey('save-display-name-min-length'),
                      onPressed:
                          _saving || _draft == _settings!.displayNameMinLength
                          ? null
                          : _save,
                      child: Text(_saving ? 'Saving…' : 'Save'),
                    ),
                  ],
                ),
              if (_message != null) ...[
                const SizedBox(height: 12),
                Text(_message!),
              ],
              if (_error != null) ...[
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        _error!,
                        style: const TextStyle(
                          color: Color(0xFFFFB4BF),
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (_settings == null)
                      TextButton(
                        onPressed: () => unawaited(_load()),
                        child: const Text('Try again'),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 16),
        Text(
          'A member list with roles and moderation shortcuts will live here '
          'later.',
          style: TextStyle(color: NewChatColors.textMuted, fontSize: 12),
        ),
      ],
    );
  }
}
