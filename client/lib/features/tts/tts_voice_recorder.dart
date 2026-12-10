import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:record/record.dart';

/// Captures the microphone as 16-bit mono samples for a custom voice.
abstract class TtsVoiceRecorder {
  int get sampleRate;

  /// Starts capturing; the stream carries raw little-endian 16-bit samples.
  Future<Stream<Uint8List>> start();
  Future<void> stop();
  Future<void> dispose();
}

/// The real microphone, opened the same way the voice level meter opens it.
class MicTtsVoiceRecorder implements TtsVoiceRecorder {
  final AudioRecorder _recorder = AudioRecorder();

  @override
  int get sampleRate => 48000;

  @override
  Future<Stream<Uint8List>> start() async {
    if (!await _recorder.hasPermission()) {
      throw StateError('Yappa is not allowed to use the microphone.');
    }
    return _recorder.startStream(
      RecordConfig(
        encoder: AudioEncoder.pcm16bits,
        sampleRate: sampleRate,
        numChannels: 1,
        // A voice is learned best from the plain recording.
        autoGain: false,
        echoCancel: false,
        noiseSuppress: false,
      ),
    );
  }

  @override
  Future<void> stop() async {
    try {
      await _recorder.stop();
    } catch (_) {}
  }

  @override
  Future<void> dispose() async {
    try {
      await _recorder.dispose();
    } catch (_) {}
  }
}

/// Wraps 16-bit mono samples in a WAV file.
Uint8List wavFromPcm16(Uint8List pcm, int sampleRate) {
  final length = pcm.length - (pcm.length % 2);
  final out = ByteData(44 + length);
  void ascii(int offset, String text) {
    for (var i = 0; i < text.length; i += 1) {
      out.setUint8(offset + i, text.codeUnitAt(i));
    }
  }

  ascii(0, 'RIFF');
  out.setUint32(4, 36 + length, Endian.little);
  ascii(8, 'WAVE');
  ascii(12, 'fmt ');
  out.setUint32(16, 16, Endian.little);
  out.setUint16(20, 1, Endian.little);
  out.setUint16(22, 1, Endian.little);
  out.setUint32(24, sampleRate, Endian.little);
  out.setUint32(28, sampleRate * 2, Endian.little);
  out.setUint16(32, 2, Endian.little);
  out.setUint16(34, 16, Endian.little);
  ascii(36, 'data');
  out.setUint32(40, length, Endian.little);
  final bytes = out.buffer.asUint8List();
  bytes.setRange(44, 44 + length, pcm);
  return bytes;
}

/// How loud a chunk of 16-bit samples is, from 0 to 1.
double pcm16Level(Uint8List chunk) {
  final samples = chunk.length ~/ 2;
  if (samples == 0) return 0;
  final data = ByteData.sublistView(chunk);
  var sum = 0.0;
  for (var i = 0; i < samples; i += 1) {
    final value = data.getInt16(i * 2, Endian.little) / 32768.0;
    sum += value * value;
  }
  final rms = math.sqrt(sum / samples);
  if (rms <= 0) return 0;
  // -50 dB and quieter reads as empty, -6 dB as full.
  final db = 20 * math.log(rms) / math.ln10;
  return ((db + 50) / 44).clamp(0.0, 1.0);
}
