import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../data/tts_controller.dart';
import '../../models/member_model.dart';
import '../../models/tts_model.dart';
import '../settings/settings_shell.dart';

String formatVoiceSize(int bytes) {
  if (bytes <= 0) return '';
  final mb = bytes / (1024 * 1024);
  return mb >= 10 ? '${mb.round()} MB' : '${mb.toStringAsFixed(1)} MB';
}

String _clean(Object error) =>
    error.toString().replaceFirst(RegExp(r'^Exception: '), '');

/// Server Admin controls for text to speech: on or off, how messages are
/// read, the voices on the server, and people whose messages are not read.
class TtsAdminSection extends StatefulWidget {
  final TtsController tts;
  final List<Member> members;

  const TtsAdminSection({super.key, required this.tts, required this.members});

  factory TtsAdminSection.forAppState(AppState appState, {Key? key}) =>
      TtsAdminSection(
        key: key,
        tts: appState.tts,
        members: appState.selectedMembers,
      );

  @override
  State<TtsAdminSection> createState() => _TtsAdminSectionState();
}

class _TtsAdminSectionState extends State<TtsAdminSection> {
  bool _loading = true;
  bool _saving = false;
  String? _error;
  String? _previewing;
  final _maxCharsController = TextEditingController();

  TtsController get _tts => widget.tts;

  @override
  void initState() {
    super.initState();
    _tts.addListener(_changed);
    unawaited(_refresh());
  }

  @override
  void dispose() {
    _tts.removeListener(_changed);
    _maxCharsController.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _refresh() async {
    await _tts.refresh();
    if (!mounted) return;
    _maxCharsController.text = _tts.info.maxChars.toString();
    setState(() => _loading = false);
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await action();
    } catch (error) {
      _error = _clean(error);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _patch(Map<String, dynamic> patch) =>
      unawaited(_run(() => _tts.updateSettings(patch)));

  void _saveMaxChars() {
    final value = int.tryParse(_maxCharsController.text.trim());
    if (value == null || value < 50 || value > 2000) {
      setState(() => _error = 'Enter a length between 50 and 2,000.');
      return;
    }
    _patch({'maxChars': value});
  }

  Future<void> _preview(TtsVoice voice) async {
    if (_previewing != null) return;
    setState(() {
      _previewing = voice.key;
      _error = null;
    });
    try {
      await _tts.preview(voice.key);
    } catch (error) {
      _error = _clean(error);
    } finally {
      if (mounted) setState(() => _previewing = null);
    }
  }

  Future<void> _addVoice() async {
    final key = await showDialog<String>(
      context: context,
      builder: (context) => TtsCatalogDialog(tts: _tts),
    );
    if (key == null || !mounted) return;
    await _run(() => _tts.installVoice(key));
  }

  Future<void> _removeVoice(TtsVoice voice) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Remove ${voice.name}?'),
        content: const Text(
          'People using this voice go back to the server\'s default voice. '
          'You can add it again later.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _run(() => _tts.removeVoice(voice.key));
  }

  Widget _switchRow({
    required Key key,
    required bool value,
    required String title,
    required String detail,
    required ValueChanged<bool> onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Switch(key: key, value: value, onChanged: _saving ? null : onChanged),
          const SizedBox(width: 10),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  Text(
                    detail,
                    style: TextStyle(
                      color: NewChatColors.textMuted,
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _playRecording(TtsCustomVoice voice) async {
    if (_previewing != null) return;
    setState(() {
      _previewing = voice.id;
      _error = null;
    });
    try {
      await _tts.playCustomVoiceRecording(voice);
    } catch (error) {
      _error = _clean(error);
    } finally {
      if (mounted) setState(() => _previewing = null);
    }
  }

  Widget _customVoicesCard(ServerTts info) {
    final custom = info.custom;
    final muted = TextStyle(color: NewChatColors.textMuted, fontSize: 12);
    final requests = custom.voices
        .where((voice) => voice.shareRequested)
        .toList(growable: false);
    final IconData engineIcon;
    final Color engineColor;
    final String engineText;
    if (!custom.engineConfigured) {
      engineIcon = Icons.info_outline_rounded;
      engineColor = NewChatColors.warning;
      engineText =
          'No voice cloning engine is connected, so custom voices are read '
          'in the built-in voice. Cloning needs a graphics card: on the '
          'machine that runs Yappa, open the server folder and run '
          '"bash src/voice-worker/setup.sh" once.';
    } else if (custom.engineReady) {
      engineIcon = Icons.check_circle_rounded;
      engineColor = NewChatColors.success;
      final model = custom.engineModel.isEmpty
          ? ''
          : ' (${custom.engineModel})';
      final state = custom.engineWarm
          ? 'Loaded and ready.'
          : 'It loads when someone with a custom voice joins a call.';
      engineText = 'Voice cloning engine connected$model. $state';
    } else {
      engineIcon = Icons.error_outline_rounded;
      engineColor = NewChatColors.warning;
      final reason = custom.engineReason == null
          ? ''
          : ': ${custom.engineReason}';
      engineText =
          'The voice cloning engine is not ready$reason. Custom voices are '
          'read in the built-in voice meanwhile.';
    }
    return SettingsCard(
      title: 'Custom voices',
      subtitle:
          'Members record or upload a short clip of a voice and have their '
          'messages read in it. A voice belongs to whoever made it until '
          'you approve sharing it.',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _switchRow(
            key: const ValueKey('tts-custom-enabled'),
            value: custom.enabled,
            title: 'Let members make custom voices',
            detail: !custom.enabled
                ? 'Off'
                : info.voiceChoice
                ? 'On. A Voices tab appears in the channel list.'
                : 'On, but hidden while members cannot pick a voice.',
            onChanged: (value) => unawaited(
              _run(() => _tts.updateCustomSettings({'enabled': value})),
            ),
          ),
          Row(
            children: [
              const Expanded(child: Text('Voices each member can keep')),
              DropdownButton<int>(
                key: const ValueKey('tts-custom-limit'),
                value: custom.perMemberLimit.clamp(1, 10),
                onChanged: _saving
                    ? null
                    : (value) {
                        if (value == null) return;
                        unawaited(
                          _run(
                            () => _tts.updateCustomSettings({
                              'perMemberLimit': value,
                            }),
                          ),
                        );
                      },
                items: [
                  for (var count = 1; count <= 10; count += 1)
                    DropdownMenuItem(value: count, child: Text('$count')),
                ],
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            key: const ValueKey('tts-custom-engine'),
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(engineIcon, size: 18, color: engineColor),
              const SizedBox(width: 8),
              Expanded(child: Text(engineText, style: muted)),
            ],
          ),
          if (requests.isNotEmpty) ...[
            const SizedBox(height: 14),
            const Text(
              'Waiting for your approval',
              style: TextStyle(fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 4),
            for (final voice in requests)
              Padding(
                key: ValueKey('tts-custom-request-${voice.id}'),
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            voice.name,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                          Text(
                            '${voice.ownerName} wants everyone to be able '
                            'to use it',
                            overflow: TextOverflow.ellipsis,
                            style: muted,
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Play the recording',
                      onPressed: _previewing != null
                          ? null
                          : () => unawaited(_playRecording(voice)),
                      icon: const Icon(Icons.play_arrow_rounded),
                    ),
                    TextButton(
                      onPressed: _saving
                          ? null
                          : () => unawaited(
                              _run(
                                () =>
                                    _tts.setCustomVoiceShared(voice.id, false),
                              ),
                            ),
                      child: const Text('Decline'),
                    ),
                    FilledButton(
                      onPressed: _saving
                          ? null
                          : () => unawaited(
                              _run(
                                () => _tts.setCustomVoiceShared(voice.id, true),
                              ),
                            ),
                      child: const Text('Approve'),
                    ),
                  ],
                ),
              ),
          ],
          if (custom.voices.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              '${custom.voices.length} custom '
              '${custom.voices.length == 1 ? 'voice' : 'voices'} on this '
              'server. Rename, share or delete any of them in the Voices tab.',
              style: muted,
            ),
          ],
        ],
      ),
    );
  }

  Widget _voiceRow(ServerTts info, TtsVoice voice) {
    final isDefault = voice.key == info.defaultVoice;
    final details = [
      if (voice.languageName.isNotEmpty) voice.languageName,
      if (voice.qualityLabel.isNotEmpty) voice.qualityLabel,
      if (voice.speakers > 1) '${voice.speakers} speakers',
      if (voice.builtin) 'Built in' else formatVoiceSize(voice.sizeBytes),
    ].where((part) => part.isNotEmpty).join(' · ');
    return Padding(
      key: ValueKey('tts-voice-${voice.key}'),
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Switch(
            value: voice.enabled,
            onChanged: _saving
                ? null
                : (value) => unawaited(
                    _run(() => _tts.setVoiceEnabled(voice.key, value)),
                  ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        voice.name,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w800),
                      ),
                    ),
                    if (isDefault) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: NewChatColors.accentGlow.withValues(
                            alpha: 0.18,
                          ),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: const Text(
                          'Default',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                Text(
                  details,
                  style: TextStyle(
                    color: NewChatColors.textMuted,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Hear a sample',
            onPressed: _previewing != null || !info.toolsReady
                ? null
                : () => unawaited(_preview(voice)),
            icon: _previewing == voice.key
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.play_arrow_rounded),
          ),
          if (!isDefault && voice.enabled)
            TextButton(
              onPressed: _saving
                  ? null
                  : () => _patch({'defaultVoice': voice.key}),
              child: const Text('Make default'),
            ),
          if (!voice.builtin)
            IconButton(
              tooltip: 'Remove voice',
              onPressed: _saving ? null : () => unawaited(_removeVoice(voice)),
              icon: const Icon(Icons.delete_outline_rounded),
            ),
        ],
      ),
    );
  }

  Widget _installRow(TtsInstall install) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  install.failed
                      ? '${install.key}: ${install.error ?? 'The download failed.'}'
                      : 'Downloading ${install.key}…',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: install.failed ? NewChatColors.warning : null,
                  ),
                ),
                if (!install.failed) ...[
                  const SizedBox(height: 6),
                  LinearProgressIndicator(value: install.progress),
                ],
              ],
            ),
          ),
          if (install.failed)
            TextButton(
              onPressed: _saving
                  ? null
                  : () => unawaited(_run(() => _tts.removeVoice(install.key))),
              child: const Text('Dismiss'),
            ),
        ],
      ),
    );
  }

  Widget _mutedPeople(ServerTts info) {
    final byId = {for (final member in widget.members) member.id: member};
    final candidates = widget.members
        .where((member) => !info.ignoredUserIds.contains(member.id))
        .toList();
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final id in info.ignoredUserIds)
          InputChip(
            label: Text(byId[id]?.name ?? 'Former member'),
            onDeleted: _saving
                ? null
                : () => _patch({
                    'ignoredUserIds': [
                      for (final other in info.ignoredUserIds)
                        if (other != id) other,
                    ],
                  }),
          ),
        PopupMenuButton<String>(
          key: const ValueKey('tts-mute-add'),
          enabled: !_saving && candidates.isNotEmpty,
          tooltip: 'Stop reading someone\'s messages',
          onSelected: (id) => _patch({
            'ignoredUserIds': [...info.ignoredUserIds, id],
          }),
          itemBuilder: (context) => [
            for (final member in candidates)
              PopupMenuItem(value: member.id, child: Text(member.name)),
          ],
          child: const Chip(
            avatar: Icon(Icons.add_rounded, size: 18),
            label: Text('Add person'),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final info = _tts.info;
    if (_loading) {
      return const SettingsCard(
        title: 'Text to speech',
        child: LinearProgressIndicator(),
      );
    }
    final muted = TextStyle(color: NewChatColors.textMuted, fontSize: 12);
    return SingleChildScrollView(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingsCard(
            title: 'Text to speech',
            subtitle:
                'Reads what people type in a voice channel\'s chat out loud '
                'to everyone in that call. Made for friends without a mic.',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _switchRow(
                  key: const ValueKey('tts-enabled'),
                  value: info.enabled,
                  title: info.enabled ? 'On' : 'Off',
                  detail:
                      'People in a voice channel hear messages typed in its '
                      'chat. Each person can switch their own off.',
                  onChanged: (value) => _patch({'enabled': value}),
                ),
                if (!info.toolsReady)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Text(
                      'This server does not have its speech tools yet. Run '
                      'Server Updates to rebuild it with them.',
                      style: TextStyle(
                        color: NewChatColors.warning,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                _switchRow(
                  key: const ValueKey('tts-announce-names'),
                  value: info.announceNames,
                  title: 'Say who is talking',
                  detail:
                      '"Ajax says: …" whenever a different person starts '
                      'typing.',
                  onChanged: (value) => _patch({'announceNames': value}),
                ),
                _switchRow(
                  key: const ValueKey('tts-voice-choice'),
                  value: info.voiceChoice,
                  title: 'Let people pick their own voice',
                  detail: 'Off: everyone is read in the default voice.',
                  onChanged: (value) => _patch({'voiceChoice': value}),
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    SizedBox(
                      width: 240,
                      child: TextField(
                        key: const ValueKey('tts-max-chars'),
                        controller: _maxCharsController,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          labelText: 'Longest message read (characters)',
                        ),
                      ),
                    ),
                    OutlinedButton(
                      onPressed: _saving ? null : _saveMaxChars,
                      child: const Text('Save'),
                    ),
                  ],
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
            ),
          ),
          const SizedBox(height: 14),
          SettingsCard(
            title: 'Voices',
            subtitle:
                'Switch a voice off to hide it from members. The default '
                'reads anyone who has not picked a voice.',
            headerTrailing: FilledButton.icon(
              key: const ValueKey('tts-add-voice'),
              onPressed: _saving ? null : () => unawaited(_addVoice()),
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('Add a voice'),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (info.voices.isEmpty && info.installs.isEmpty)
                  Text(
                    'No voices yet. Add one to start using TTS.',
                    style: TextStyle(
                      color: NewChatColors.warning,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                for (final voice in info.voices) _voiceRow(info, voice),
                for (final install in info.installs) _installRow(install),
                const SizedBox(height: 8),
                Text(
                  'Voices are made on this server by Piper, the same engine '
                  'the Synopti bot uses. Nothing is sent to an outside '
                  'service. Added voices are downloaded once from Piper\'s '
                  'public voice library.',
                  style: muted,
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          _customVoicesCard(info),
          const SizedBox(height: 14),
          SettingsCard(
            title: 'Not read aloud',
            subtitle: 'TTS skips messages from these people.',
            child: _mutedPeople(info),
          ),
        ],
      ),
    );
  }
}

/// Piper's published voices, searchable, for the owner to add one.
class TtsCatalogDialog extends StatefulWidget {
  final TtsController tts;

  const TtsCatalogDialog({super.key, required this.tts});

  @override
  State<TtsCatalogDialog> createState() => _TtsCatalogDialogState();
}

class _TtsCatalogDialogState extends State<TtsCatalogDialog> {
  List<TtsCatalogVoice>? _voices;
  String? _error;
  String _query = '';

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final voices = await widget.tts.loadCatalog();
      if (!mounted) return;
      setState(() => _voices = voices);
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = _clean(error));
    }
  }

  @override
  Widget build(BuildContext context) {
    final words = _query
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((word) => word.isNotEmpty)
        .toList();
    final all = _voices ?? const <TtsCatalogVoice>[];
    final shown =
        all.where((entry) {
          final voice = entry.voice;
          final haystack =
              '${voice.name} ${voice.languageName} ${voice.language} ${voice.key}'
                  .toLowerCase();
          return words.every(haystack.contains);
        }).toList()..sort((a, b) {
          // English first, since that is what most servers want.
          final aEnglish = a.voice.language.startsWith('en') ? 0 : 1;
          final bEnglish = b.voice.language.startsWith('en') ? 0 : 1;
          if (aEnglish != bEnglish) return aEnglish - bEnglish;
          return a.voice.key.compareTo(b.voice.key);
        });
    Widget body;
    if (_error != null) {
      body = Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(_error!, style: TextStyle(color: NewChatColors.warning)),
          const SizedBox(height: 12),
          OutlinedButton(onPressed: _load, child: const Text('Try again')),
        ],
      );
    } else if (_voices == null) {
      body = const Padding(
        padding: EdgeInsets.all(24),
        child: Center(child: CircularProgressIndicator()),
      );
    } else if (shown.isEmpty) {
      body = Text(
        'No voice matches "$_query".',
        style: TextStyle(color: NewChatColors.textMuted),
      );
    } else {
      body = ListView.builder(
        itemCount: shown.length,
        itemBuilder: (context, index) {
          final entry = shown[index];
          final voice = entry.voice;
          final details = [
            voice.languageName.isNotEmpty ? voice.languageName : voice.language,
            voice.qualityLabel,
            if (voice.speakers > 1) '${voice.speakers} speakers',
            formatVoiceSize(voice.sizeBytes),
          ].where((part) => part.isNotEmpty).join(' · ');
          return ListTile(
            key: ValueKey('tts-catalog-${voice.key}'),
            dense: true,
            title: Text(
              voice.name,
              style: const TextStyle(fontWeight: FontWeight.w800),
            ),
            subtitle: Text(details),
            trailing: entry.installed
                ? Text(
                    'Added',
                    style: TextStyle(color: NewChatColors.textMuted),
                  )
                : FilledButton.tonal(
                    onPressed: () => Navigator.of(context).pop(voice.key),
                    child: const Text('Add'),
                  ),
          );
        },
      );
    }
    return AlertDialog(
      title: const Text('Add a voice'),
      content: SizedBox(
        width: 520,
        height: 460,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              key: const ValueKey('tts-catalog-search'),
              autofocus: true,
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search_rounded),
                hintText: 'Search by name or language',
              ),
              onChanged: (value) => setState(() => _query = value),
            ),
            const SizedBox(height: 8),
            Text(
              'Standard sounds good and is quick. High quality is slower to '
              'speak; Small is fastest.',
              style: TextStyle(color: NewChatColors.textMuted, fontSize: 12),
            ),
            const SizedBox(height: 8),
            Expanded(child: Center(child: body)),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Close'),
        ),
      ],
    );
  }
}
