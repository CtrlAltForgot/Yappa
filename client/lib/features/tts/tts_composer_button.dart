import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../data/tts_controller.dart';
import '../../models/tts_model.dart';

/// The TTS button beside a voice channel's message box. It shows whether
/// this person's messages are being read aloud and opens their TTS choices.
class TtsComposerButton extends StatelessWidget {
  final TtsController tts;

  /// The voice channel whose chat this message box belongs to.
  final String channelId;

  /// The channel uses enhanced encryption, so its messages are never sent
  /// to the server to be read aloud.
  final bool enhancedEncryption;

  const TtsComposerButton({
    super.key,
    required this.tts,
    required this.channelId,
    this.enhancedEncryption = false,
  });

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: tts,
      builder: (context, _) {
        final info = tts.info;
        if (!info.enabled) return const SizedBox.shrink();
        final speaking = !enhancedEncryption && tts.willSpeakIn(channelId);
        final notice = tts.notice;
        final String tooltip;
        if (enhancedEncryption) {
          tooltip =
              'TTS is off here: this channel uses enhanced encryption, so '
              'messages are not sent to the server to be read aloud';
        } else if (notice != null) {
          tooltip = notice;
        } else if (!info.ready) {
          tooltip = 'TTS is not ready on this server yet';
        } else if (info.muted) {
          tooltip = 'The server owner switched TTS off for your messages';
        } else if (!info.speak) {
          tooltip = 'TTS is off for your messages. Click to change.';
        } else if (speaking) {
          tooltip = 'Your messages here are read aloud to the call';
        } else {
          tooltip = 'Join this voice channel to have your messages read aloud';
        }
        return Padding(
          padding: const EdgeInsets.only(right: 4),
          child: Tooltip(
            message: tooltip,
            child: InkWell(
              key: const ValueKey('tts-composer-button'),
              borderRadius: BorderRadius.circular(12),
              onTap: () {
                tts.clearNotice();
                unawaited(showTtsOptionsDialog(context, tts));
              },
              child: Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  color: speaking
                      ? NewChatColors.accentGlow.withValues(alpha: 0.18)
                      : Colors.transparent,
                  border: notice != null
                      ? Border.all(color: NewChatColors.warning)
                      : null,
                ),
                child: Icon(
                  info.speak && !info.muted && !enhancedEncryption
                      ? Icons.record_voice_over_rounded
                      : Icons.voice_over_off_rounded,
                  size: 20,
                  color: speaking
                      ? NewChatColors.accentGlow
                      : NewChatColors.textMuted,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

Future<void> showTtsOptionsDialog(BuildContext context, TtsController tts) {
  return showDialog<void>(
    context: context,
    builder: (context) => TtsOptionsDialog(tts: tts),
  );
}

/// One person's TTS choices: read my messages, my voice, and how loud TTS
/// is on this device.
class TtsOptionsDialog extends StatefulWidget {
  final TtsController tts;

  const TtsOptionsDialog({super.key, required this.tts});

  @override
  State<TtsOptionsDialog> createState() => _TtsOptionsDialogState();
}

class _TtsOptionsDialogState extends State<TtsOptionsDialog> {
  bool _busy = false;
  String? _error;
  String? _previewing;

  TtsController get _tts => widget.tts;

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (error) {
      _error = error.toString().replaceFirst(RegExp(r'^Exception: '), '');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _preview(TtsVoice voice, int? speaker) async {
    if (_previewing != null) return;
    setState(() {
      _previewing = voice.key;
      _error = null;
    });
    try {
      await _tts.preview(voice.key, speaker: speaker);
    } catch (error) {
      _error = error.toString().replaceFirst(RegExp(r'^Exception: '), '');
    } finally {
      if (mounted) setState(() => _previewing = null);
    }
  }

  Widget _heading(String text) => Padding(
    padding: const EdgeInsets.only(top: 16, bottom: 6),
    child: Text(text, style: const TextStyle(fontWeight: FontWeight.w800)),
  );

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _tts,
      builder: (context, _) {
        final info = _tts.info;
        final voices = info.usableVoices;
        final current = info.effectiveVoice;
        final usingDefault =
            !info.voiceChoice ||
            info.myVoiceKey == null ||
            info.voiceFor(info.myVoiceKey)?.enabled != true;
        final muted = TextStyle(color: NewChatColors.textMuted, fontSize: 12);
        return AlertDialog(
          title: const Text('Text to speech'),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SwitchListTile(
                    key: const ValueKey('tts-speak-switch'),
                    contentPadding: EdgeInsets.zero,
                    value: info.speak && !info.muted,
                    onChanged: _busy || info.muted
                        ? null
                        : (value) =>
                              unawaited(_run(() => _tts.setSpeak(value))),
                    title: const Text('Read my messages aloud'),
                    subtitle: Text(
                      info.muted
                          ? 'The server owner switched this off for you.'
                          : 'What you type in a voice channel\'s chat while '
                                'you are in that call is spoken to everyone '
                                'in it.',
                    ),
                  ),
                  _heading('My voice'),
                  if (!info.voiceChoice)
                    Text(
                      'This server reads everyone in the same voice'
                      '${current == null ? '' : ': ${current.name}'}.',
                      style: muted,
                    )
                  else ...[
                    if (info.effectiveCustomVoice != null) ...[
                      Text(
                        'Your messages are read in your custom voice, '
                        '${info.effectiveCustomVoice!.name}. Change it in '
                        'the Voices tab. The voice below is used when it '
                        'cannot speak.',
                        key: const ValueKey('tts-custom-voice-note'),
                        style: muted,
                      ),
                      const SizedBox(height: 8),
                    ] else if (info.custom.active) ...[
                      Text(
                        'Want to sound like yourself? Make a voice in the '
                        'Voices tab.',
                        style: muted,
                      ),
                      const SizedBox(height: 8),
                    ],
                    Row(
                      children: [
                        Expanded(
                          child: DropdownButtonFormField<String>(
                            key: const ValueKey('tts-voice-picker'),
                            isExpanded: true,
                            initialValue: usingDefault ? '' : info.myVoiceKey,
                            items: [
                              DropdownMenuItem(
                                value: '',
                                child: Text(
                                  'Server default'
                                  '${info.voiceFor(info.defaultVoice) == null ? '' : ' (${info.voiceFor(info.defaultVoice)!.name})'}',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              for (final voice in voices)
                                DropdownMenuItem(
                                  value: voice.key,
                                  child: Text(
                                    voice.label,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                            ],
                            onChanged: _busy
                                ? null
                                : (value) => unawaited(
                                    _run(
                                      () => _tts.setVoice(
                                        value == null || value.isEmpty
                                            ? null
                                            : value,
                                      ),
                                    ),
                                  ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        IconButton(
                          tooltip: 'Hear a sample',
                          onPressed: current == null || _previewing != null
                              ? null
                              : () => unawaited(
                                  _preview(
                                    current,
                                    usingDefault ? null : info.mySpeaker,
                                  ),
                                ),
                          icon: _previewing != null
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.play_arrow_rounded),
                        ),
                      ],
                    ),
                    if (!usingDefault &&
                        current != null &&
                        current.speakers > 1) ...[
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Text(
                            'Speaker ${(info.mySpeaker ?? 0) + 1} of '
                            '${current.speakers}',
                          ),
                          Expanded(
                            child: Slider(
                              min: 0,
                              max: (current.speakers - 1).toDouble(),
                              divisions: current.speakers - 1,
                              value: (info.mySpeaker ?? 0)
                                  .clamp(0, current.speakers - 1)
                                  .toDouble(),
                              onChanged: _busy ? null : (_) {},
                              onChangeEnd: (value) => unawaited(
                                _run(
                                  () => _tts.setVoice(
                                    current.key,
                                    speaker: value.round(),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                  _heading('Hearing other people\'s TTS'),
                  Text(
                    'How loud TTS plays on this device. To change one '
                    'person, right-click them in the call: their volume '
                    'there applies to their TTS too.',
                    key: const ValueKey('tts-volume-help'),
                    style: muted,
                  ),
                  Row(
                    children: [
                      const Icon(Icons.volume_up_rounded, size: 18),
                      Expanded(
                        child: Slider(
                          key: const ValueKey('tts-volume'),
                          value: _tts.volume,
                          onChanged: _tts.deafened
                              ? null
                              : (value) => unawaited(_tts.setVolume(value)),
                        ),
                      ),
                      SizedBox(
                        width: 42,
                        child: Text('${(_tts.volume * 100).round()}%'),
                      ),
                    ],
                  ),
                  SwitchListTile(
                    key: const ValueKey('tts-deafen-switch'),
                    contentPadding: EdgeInsets.zero,
                    value: _tts.deafened,
                    onChanged: (value) => unawaited(_tts.setDeafened(value)),
                    title: const Text('Don\'t play TTS for me'),
                    subtitle: const Text(
                      'Other people in the call still hear it.',
                    ),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 8),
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
          ),
          actions: [
            TextButton(
              onPressed: () => unawaited(_tts.stopForEveryone()),
              child: const Text('Stop reading now'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Done'),
            ),
          ],
        );
      },
    );
  }
}
