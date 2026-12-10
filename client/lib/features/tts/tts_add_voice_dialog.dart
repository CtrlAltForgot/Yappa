import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../data/tts_controller.dart';
import 'tts_voice_recorder.dart';

/// Picks an audio file; returns its name and bytes, or null when cancelled.
typedef TtsVoiceFilePicker = Future<(String name, Uint8List bytes)?> Function();

const _minSeconds = 6;
const _maxSeconds = 20;
const _maxUploadBytes = 24 * 1024 * 1024;

const _script =
    'The quick brown fox jumps over the lazy dog while I tell you about my '
    'day. First I made some coffee, then I checked my messages, and now I '
    'am reading this out loud so my friends can hear me even when I type. '
    'Is that not a strange and wonderful thing?';

Future<(String, Uint8List)?> _pickAudioFile() async {
  final result = await FilePicker.platform.pickFiles(
    allowMultiple: false,
    withData: false,
    lockParentWindow: true,
    type: FileType.custom,
    allowedExtensions: const [
      'wav',
      'mp3',
      'ogg',
      'opus',
      'flac',
      'm4a',
      'aac',
      'webm',
    ],
  );
  final picked = result?.files.firstOrNull;
  final path = picked?.path;
  if (picked == null || path == null) return null;
  return (picked.name, await File(path).readAsBytes());
}

/// Makes a custom voice: record yourself or upload a clip, name it, and
/// confirm whose voice it is. Pops with the new voice's id.
class TtsAddVoiceDialog extends StatefulWidget {
  final TtsController tts;

  /// Replaced in tests.
  final TtsVoiceRecorder Function() createRecorder;
  final TtsVoiceFilePicker pickFile;

  const TtsAddVoiceDialog({
    super.key,
    required this.tts,
    this.createRecorder = _defaultRecorder,
    this.pickFile = _pickAudioFile,
  });

  static TtsVoiceRecorder _defaultRecorder() => MicTtsVoiceRecorder();

  @override
  State<TtsAddVoiceDialog> createState() => _TtsAddVoiceDialogState();
}

class _TtsAddVoiceDialogState extends State<TtsAddVoiceDialog> {
  final _name = TextEditingController();
  bool _upload = false;
  bool _confirmed = false;
  bool _saving = false;
  String? _error;

  // Recording.
  TtsVoiceRecorder? _recorder;
  StreamSubscription<Uint8List>? _capture;
  BytesBuilder _pcm = BytesBuilder(copy: false);
  bool _recording = false;
  double _level = 0;
  double _seconds = 0;
  Uint8List? _recorded;

  // Upload.
  String? _fileName;
  Uint8List? _fileBytes;

  Uint8List? get _audio => _upload ? _fileBytes : _recorded;

  @override
  void dispose() {
    unawaited(_capture?.cancel());
    final recorder = _recorder;
    if (recorder != null) {
      unawaited(recorder.stop().then((_) => recorder.dispose()));
    }
    unawaited(widget.tts.stopPreview());
    _name.dispose();
    super.dispose();
  }

  Future<void> _startRecording() async {
    if (_recording || _saving) return;
    setState(() {
      _error = null;
      _recorded = null;
      _seconds = 0;
      _level = 0;
    });
    final recorder = _recorder ??= widget.createRecorder();
    try {
      final stream = await recorder.start();
      _pcm = BytesBuilder(copy: false);
      final bytesPerSecond = recorder.sampleRate * 2;
      _capture = stream.listen(
        (chunk) {
          if (!_recording) return;
          _pcm.add(chunk);
          final seconds = _pcm.length / bytesPerSecond;
          if (mounted) {
            setState(() {
              _seconds = seconds;
              _level = pcm16Level(chunk);
            });
          }
          if (seconds >= _maxSeconds) unawaited(_stopRecording());
        },
        onError: (Object _) {
          unawaited(_stopRecording(failed: true));
        },
      );
      if (mounted) setState(() => _recording = true);
    } catch (error) {
      if (!mounted) return;
      setState(
        () => _error =
            'The microphone could not be opened. Check that one is plugged '
            'in and that Yappa may use it.',
      );
    }
  }

  Future<void> _stopRecording({bool failed = false}) async {
    if (!_recording) return;
    _recording = false;
    final recorder = _recorder;
    await _capture?.cancel();
    _capture = null;
    await recorder?.stop();
    if (!mounted || recorder == null) return;
    final pcm = _pcm.takeBytes();
    setState(() {
      _level = 0;
      if (failed) {
        _error = 'The recording stopped unexpectedly. Try again.';
      } else if (_seconds < _minSeconds) {
        _error = 'Keep talking for at least $_minSeconds seconds.';
      } else {
        _recorded = wavFromPcm16(pcm, recorder.sampleRate);
      }
    });
  }

  Future<void> _pick() async {
    setState(() => _error = null);
    try {
      final picked = await widget.pickFile();
      if (picked == null || !mounted) return;
      if (picked.$2.length > _maxUploadBytes) {
        setState(() => _error = 'That file is too large. Use one under 24 MB.');
        return;
      }
      setState(() {
        _fileName = picked.$1;
        _fileBytes = picked.$2;
        if (_name.text.trim().isEmpty) {
          final dot = picked.$1.lastIndexOf('.');
          final base = dot > 0 ? picked.$1.substring(0, dot) : picked.$1;
          _name.text = base.length > 40 ? base.substring(0, 40) : base;
        }
      });
    } catch (_) {
      if (mounted) setState(() => _error = 'That file could not be opened.');
    }
  }

  Future<void> _listen() async {
    final recorded = _recorded;
    if (recorded == null) return;
    try {
      await widget.tts.playLocalRecording(recorded, seconds: _seconds);
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'The recording could not be played.');
      }
    }
  }

  Future<void> _save() async {
    final audio = _audio;
    final name = _name.text.trim();
    if (audio == null || _saving) return;
    if (name.isEmpty) {
      setState(() => _error = 'Give the voice a name.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final id = await widget.tts.addCustomVoice(name: name, audio: audio);
      if (mounted) Navigator.of(context).pop(id);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = error.toString().replaceFirst(RegExp(r'^Exception: '), '');
      });
    }
  }

  Widget _recordPane() {
    final muted = TextStyle(color: NewChatColors.textMuted, fontSize: 12);
    final recorded = _recorded != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Read this out loud in your normal voice, somewhere quiet. '
          '10 to 15 seconds is plenty.',
          style: muted,
        ),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: NewChatColors.panelAlt,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: NewChatColors.outline),
          ),
          child: const Text(_script, style: TextStyle(height: 1.4)),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            FilledButton.icon(
              key: const ValueKey('tts-record-button'),
              onPressed: _saving
                  ? null
                  : _recording
                  ? () => unawaited(_stopRecording())
                  : () => unawaited(_startRecording()),
              icon: Icon(
                _recording ? Icons.stop_rounded : Icons.mic_rounded,
                size: 18,
              ),
              label: Text(
                _recording
                    ? 'Stop'
                    : recorded
                    ? 'Record again'
                    : 'Start recording',
              ),
            ),
            const SizedBox(width: 12),
            if (_recording || recorded)
              Text(
                '${_seconds.toStringAsFixed(1)} s',
                key: const ValueKey('tts-record-seconds'),
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
            const Spacer(),
            if (recorded && !_recording)
              TextButton.icon(
                key: const ValueKey('tts-record-listen'),
                onPressed: () => unawaited(_listen()),
                icon: const Icon(Icons.play_arrow_rounded, size: 18),
                label: const Text('Listen'),
              ),
          ],
        ),
        if (_recording) ...[
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: _level,
              minHeight: 6,
              backgroundColor: NewChatColors.panelAlt,
              color: NewChatColors.accentGlow,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            _seconds < _minSeconds
                ? 'Keep going, at least $_minSeconds seconds.'
                : 'That is enough. Stop whenever you like; it stops by '
                      'itself at $_maxSeconds seconds.',
            style: muted,
          ),
        ],
      ],
    );
  }

  Widget _uploadPane() {
    final muted = TextStyle(color: NewChatColors.textMuted, fontSize: 12);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Choose a recording of one person talking, with no music or other '
          'voices, at least $_minSeconds seconds long. The first 15 seconds '
          'of speech are used.',
          style: muted,
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            OutlinedButton.icon(
              key: const ValueKey('tts-upload-pick'),
              onPressed: _saving ? null : () => unawaited(_pick()),
              icon: const Icon(Icons.upload_file_rounded, size: 18),
              label: Text(
                _fileName == null ? 'Choose a file' : 'Choose another',
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                _fileName ?? 'WAV, MP3, OGG, FLAC or M4A',
                overflow: TextOverflow.ellipsis,
                style: _fileName == null
                    ? muted
                    : const TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final ready = _audio != null && _confirmed && !_recording && !_saving;
    return AlertDialog(
      title: const Text('Add a voice'),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(
                    value: false,
                    icon: Icon(Icons.mic_rounded, size: 18),
                    label: Text('Record'),
                  ),
                  ButtonSegment(
                    value: true,
                    icon: Icon(Icons.upload_file_rounded, size: 18),
                    label: Text('Upload'),
                  ),
                ],
                selected: {_upload},
                onSelectionChanged: _saving || _recording
                    ? null
                    : (value) => setState(() {
                        _upload = value.first;
                        _error = null;
                      }),
              ),
              const SizedBox(height: 14),
              _upload ? _uploadPane() : _recordPane(),
              const SizedBox(height: 16),
              TextField(
                key: const ValueKey('tts-voice-name'),
                controller: _name,
                maxLength: 40,
                enabled: !_saving,
                decoration: const InputDecoration(
                  labelText: 'Name',
                  hintText: 'My voice',
                ),
              ),
              CheckboxListTile(
                key: const ValueKey('tts-voice-consent'),
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                value: _confirmed,
                onChanged: _saving
                    ? null
                    : (value) => setState(() => _confirmed = value ?? false),
                title: const Text(
                  'This is my own voice, or I have this person\'s permission '
                  'to use theirs.',
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 6),
                Text(
                  _error!,
                  key: const ValueKey('tts-add-voice-error'),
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
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('tts-voice-create'),
          onPressed: ready ? () => unawaited(_save()) : null,
          child: _saving
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Create voice'),
        ),
      ],
    );
  }
}
