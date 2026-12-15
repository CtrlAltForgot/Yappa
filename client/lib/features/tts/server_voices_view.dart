import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../data/tts_controller.dart';
import '../../models/tts_model.dart';
import 'tts_add_voice_dialog.dart';

String _clean(Object error) =>
    error.toString().replaceFirst(RegExp(r'^Exception: '), '');

/// The Voices app: pick the voice your messages are read in, and make
/// voices of your own from a recording.
class ServerVoicesView extends StatefulWidget {
  final TtsController tts;

  /// Replaces the add-a-voice dialog in tests.
  final Future<String?> Function(BuildContext context)? addVoice;

  const ServerVoicesView({super.key, required this.tts, this.addVoice});

  @override
  State<ServerVoicesView> createState() => _ServerVoicesViewState();
}

class _ServerVoicesViewState extends State<ServerVoicesView> {
  bool _busy = false;
  String? _error;
  String? _playing;

  TtsController get _tts => widget.tts;

  @override
  void initState() {
    super.initState();
    unawaited(_tts.refresh());
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (error) {
      _error = _clean(error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Plays something and shows a spinner on the row it belongs to.
  Future<void> _play(String rowKey, Future<void> Function() action) async {
    if (_playing != null) return;
    setState(() {
      _playing = rowKey;
      _error = null;
    });
    try {
      await action();
    } catch (error) {
      _error = _clean(error);
    } finally {
      if (mounted) setState(() => _playing = null);
    }
  }

  Future<void> _add() async {
    final id = widget.addVoice != null
        ? await widget.addVoice!(context)
        : await showDialog<String>(
            context: context,
            barrierDismissible: false,
            builder: (context) => TtsAddVoiceDialog(tts: _tts),
          );
    if (id == null || id.isEmpty || !mounted) return;
    // A voice someone just made is the one they want to use.
    await _run(() => _tts.setCustomVoice(id));
  }

  Future<void> _rename(TtsCustomVoice voice) async {
    final controller = TextEditingController(text: voice.name);
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Rename voice'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 40,
          onSubmitted: (value) => Navigator.of(context).pop(value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text),
            child: const Text('Rename'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (name == null || name.trim().isEmpty || !mounted) return;
    await _run(() => _tts.renameCustomVoice(voice.id, name.trim()));
  }

  Future<void> _delete(TtsCustomVoice voice) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Delete ${voice.name}?'),
        content: const Text(
          'The voice and its recording are removed from the server. Anyone '
          'using it goes back to their other voice.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _run(() => _tts.removeCustomVoice(voice.id));
  }

  Widget _heading(String text, {String? detail}) => Padding(
    padding: const EdgeInsets.only(top: 22, bottom: 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          text,
          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
        ),
        if (detail != null)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              detail,
              style: TextStyle(color: NewChatColors.textMuted, fontSize: 12),
            ),
          ),
      ],
    ),
  );

  Widget _playButton(String rowKey, String tooltip, VoidCallback onPressed) {
    return IconButton(
      tooltip: tooltip,
      onPressed: _playing != null ? null : onPressed,
      icon: _playing == rowKey
          ? const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.play_arrow_rounded),
    );
  }

  Widget _row({
    required Key key,
    required bool selected,
    required IconData icon,
    required String title,
    required String detail,
    required VoidCallback? onSelect,
    Widget? badge,
    List<Widget> actions = const [],
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        key: key,
        color: selected
            ? NewChatColors.accentGlow.withValues(alpha: 0.12)
            : NewChatColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(
            color: selected ? NewChatColors.accentGlow : NewChatColors.outline,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: selected || _busy ? null : onSelect,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 8, 6, 8),
            child: Row(
              children: [
                Icon(
                  selected ? Icons.check_circle_rounded : icon,
                  size: 22,
                  color: selected
                      ? NewChatColors.accentGlow
                      : NewChatColors.textMuted,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              title,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          if (badge != null) ...[
                            const SizedBox(width: 8),
                            badge,
                          ],
                        ],
                      ),
                      if (detail.isNotEmpty)
                        Text(
                          detail,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: NewChatColors.textMuted,
                            fontSize: 12,
                          ),
                        ),
                    ],
                  ),
                ),
                ...actions,
                if (actions.isEmpty) const SizedBox(height: 40),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _badge(String text, Color color) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.16),
      borderRadius: BorderRadius.circular(999),
    ),
    child: Text(
      text,
      style: TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.w800),
    ),
  );

  Widget _customRow(ServerTts info, TtsCustomVoice voice) {
    final selected = info.effectiveCustomVoice?.id == voice.id;
    final seconds = '${voice.seconds.round()} second recording';
    final canEdit = voice.mine || info.canManage;
    return _row(
      key: ValueKey('voices-custom-${voice.id}'),
      selected: selected,
      icon: Icons.graphic_eq_rounded,
      title: voice.name,
      detail: voice.mine ? seconds : 'By ${voice.ownerName} · $seconds',
      badge: voice.shared
          ? _badge('Shared', NewChatColors.success)
          : voice.shareRequested
          ? _badge('Waiting for approval', NewChatColors.warning)
          : null,
      onSelect: voice.mine || voice.shared
          ? () => unawaited(_run(() => _tts.setCustomVoice(voice.id)))
          : null,
      actions: [
        if (info.custom.engineReady && (voice.mine || voice.shared))
          _playButton(
            'sample-${voice.id}',
            'Hear this voice',
            () => unawaited(
              _play(
                'sample-${voice.id}',
                () => _tts.previewCustomVoice(voice.id),
              ),
            ),
          ),
        if (canEdit)
          PopupMenuButton<String>(
            key: ValueKey('voices-menu-${voice.id}'),
            tooltip: 'More',
            enabled: !_busy,
            onSelected: (action) {
              switch (action) {
                case 'recording':
                  unawaited(
                    _play(
                      'recording-${voice.id}',
                      () => _tts.playCustomVoiceRecording(voice),
                    ),
                  );
                case 'share':
                  unawaited(
                    _run(() => _tts.setCustomVoiceShared(voice.id, true)),
                  );
                case 'unshare':
                  unawaited(
                    _run(() => _tts.setCustomVoiceShared(voice.id, false)),
                  );
                case 'rename':
                  unawaited(_rename(voice));
                case 'delete':
                  unawaited(_delete(voice));
              }
            },
            itemBuilder: (context) => [
              const PopupMenuItem(
                value: 'recording',
                child: Text('Play the recording'),
              ),
              if (voice.shareState == 'private')
                PopupMenuItem(
                  value: 'share',
                  child: Text(
                    info.canManage
                        ? 'Share with the server'
                        : 'Ask to share with the server',
                  ),
                ),
              if (voice.shareRequested && info.canManage)
                const PopupMenuItem(
                  value: 'share',
                  child: Text('Approve sharing'),
                ),
              if (voice.shareState != 'private')
                PopupMenuItem(
                  value: 'unshare',
                  child: Text(
                    voice.shared ? 'Stop sharing' : 'Cancel the request',
                  ),
                ),
              const PopupMenuItem(value: 'rename', child: Text('Rename')),
              const PopupMenuItem(value: 'delete', child: Text('Delete')),
            ],
          ),
      ],
    );
  }

  /// Why custom voices are read in the built-in voice right now.
  String _engineNotice(ServerTts info) {
    final custom = info.custom;
    final using = info.effectiveCustomVoice;
    final fallback = info.effectiveVoice?.name;
    final readIn = fallback == null || fallback.isEmpty
        ? 'the built-in voice'
        : 'the built-in voice ($fallback)';
    if (!custom.engineConfigured &&
        (info.canManage || custom.engineReason == 'Not set up')) {
      return info.canManage
          ? 'This server has no voice cloning engine yet, so custom voices '
                'are read in $readIn. Server Admin > TTS explains how to set '
                'one up.'
          : 'This server has no voice cloning engine yet, so custom voices '
                'are read in $readIn. Ask the server owner to set one up.';
    }
    final reason = custom.engineReason;
    final why = reason == null || reason.isEmpty ? '' : ' ($reason)';
    final who = using == null
        ? 'custom voices are'
        : 'your messages are read in $readIn instead of ${using.name}';
    return 'The server\'s voice cloning engine cannot speak right now$why. '
        'Until it can, ${using == null ? '$who read in $readIn' : who}.';
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _tts,
      builder: (context, _) {
        final info = _tts.info;
        final custom = info.custom;
        final muted = TextStyle(color: NewChatColors.textMuted, height: 1.35);
        if (!custom.active) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Text(
                'Custom voices are switched off on this server.',
                style: muted,
              ),
            ),
          );
        }
        final usingCustom = info.effectiveCustomVoice;
        final builtInKey =
            info.myVoiceKey != null &&
                info.voiceFor(info.myVoiceKey)?.enabled == true
            ? info.myVoiceKey
            : null;
        final defaultVoice = info.voiceFor(info.defaultVoice);
        final mine = custom.voices.where((voice) => voice.mine).toList();
        final shared = custom.voices
            .where((voice) => !voice.mine && voice.shared)
            .toList();
        final others = custom.voices
            .where((voice) => !voice.mine && !voice.shared)
            .toList();
        final atLimit = !info.canManage && mine.length >= custom.perMemberLimit;

        return Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(28, 24, 28, 32),
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.record_voice_over_rounded,
                      size: 30,
                      color: NewChatColors.accentGlow,
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Voices',
                            style: TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Choose the voice that reads what you type in a '
                            'voice channel, or make one from a recording.',
                            style: muted,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    Tooltip(
                      message: atLimit
                          ? 'You can keep ${custom.perMemberLimit} voices '
                                'here. Delete one first.'
                          : '',
                      child: FilledButton.icon(
                        key: const ValueKey('voices-add'),
                        onPressed: atLimit || _busy
                            ? null
                            : () => unawaited(_add()),
                        icon: const Icon(Icons.add_rounded, size: 18),
                        label: const Text('Add a voice'),
                      ),
                    ),
                  ],
                ),
                if (!custom.engineReady) ...[
                  const SizedBox(height: 16),
                  Container(
                    key: const ValueKey('voices-engine-notice'),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: NewChatColors.warning.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: NewChatColors.warning.withValues(alpha: 0.5),
                      ),
                    ),
                    child: Text(_engineNotice(info)),
                  ),
                ],
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _error!,
                    key: const ValueKey('voices-error'),
                    style: const TextStyle(
                      color: Color(0xFFFFB4BF),
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
                _heading(
                  'My voices',
                  detail:
                      '${mine.length} of ${custom.perMemberLimit}. Only you '
                      'can use a voice unless it is shared.',
                ),
                if (mine.isEmpty)
                  Text(
                    'You have not made a voice yet. Add one and read a few '
                    'sentences out loud; it takes about 15 seconds.',
                    key: const ValueKey('voices-empty'),
                    style: muted,
                  ),
                for (final voice in mine) _customRow(info, voice),
                if (shared.isNotEmpty) ...[
                  _heading('Shared with the server'),
                  for (final voice in shared) _customRow(info, voice),
                ],
                if (others.isNotEmpty) ...[
                  _heading(
                    'Other members\' voices',
                    detail:
                        'You see these because you manage TTS. Approve a '
                        'request to let everyone use that voice.',
                  ),
                  for (final voice in others) _customRow(info, voice),
                ],
                _heading(
                  'Built-in voices',
                  detail: usingCustom == null
                      ? null
                      : 'Used when your custom voice cannot speak.',
                ),
                _row(
                  key: const ValueKey('voices-builtin-default'),
                  selected: usingCustom == null && builtInKey == null,
                  icon: Icons.speaker_notes_rounded,
                  title: 'Server default',
                  detail: defaultVoice?.label ?? '',
                  onSelect: () => unawaited(_run(() => _tts.setVoice(null))),
                  actions: [
                    if (defaultVoice != null)
                      _playButton(
                        'builtin-default',
                        'Hear a sample',
                        () => unawaited(
                          _play(
                            'builtin-default',
                            () => _tts.preview(defaultVoice.key),
                          ),
                        ),
                      ),
                  ],
                ),
                for (final voice in info.usableVoices)
                  _row(
                    key: ValueKey('voices-builtin-${voice.key}'),
                    selected: usingCustom == null && builtInKey == voice.key,
                    icon: Icons.speaker_notes_rounded,
                    title: voice.name,
                    detail: [
                      if (voice.languageName.isNotEmpty) voice.languageName,
                      if (voice.qualityLabel.isNotEmpty) voice.qualityLabel,
                    ].join(' · '),
                    onSelect: () =>
                        unawaited(_run(() => _tts.setVoice(voice.key))),
                    actions: [
                      _playButton(
                        'builtin-${voice.key}',
                        'Hear a sample',
                        () => unawaited(
                          _play(
                            'builtin-${voice.key}',
                            () => _tts.preview(voice.key),
                          ),
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}
