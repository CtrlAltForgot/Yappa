import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:record/record.dart';

import 'audio_preferences.dart';
import 'voice_activity_gate.dart';

class MicInputSnapshot {
  final bool hasPermission;
  final bool isCapturing;
  final double level;
  final double peak;

  /// Whether the voice gate currently hears someone talking.
  final bool voiceDetected;

  /// The level the voice gate opens at right now.
  final double threshold;
  final String? error;

  const MicInputSnapshot({
    required this.hasPermission,
    required this.isCapturing,
    required this.level,
    required this.peak,
    this.voiceDetected = false,
    this.threshold = VoiceActivityGate.minAutomaticThreshold,
    this.error,
  });

  const MicInputSnapshot.idle()
      : hasPermission = false,
        isCapturing = false,
        level = 0,
        peak = 0,
        voiceDetected = false,
        threshold = VoiceActivityGate.minAutomaticThreshold,
        error = null;

  MicInputSnapshot copyWith({
    bool? hasPermission,
    bool? isCapturing,
    double? level,
    double? peak,
    bool? voiceDetected,
    double? threshold,
    String? error,
    bool clearError = false,
  }) {
    return MicInputSnapshot(
      hasPermission: hasPermission ?? this.hasPermission,
      isCapturing: isCapturing ?? this.isCapturing,
      level: level ?? this.level,
      peak: peak ?? this.peak,
      voiceDetected: voiceDetected ?? this.voiceDetected,
      threshold: threshold ?? this.threshold,
      error: clearError ? null : (error ?? this.error),
    );
  }
}

class MicInputService extends ChangeNotifier {
  final AudioRecorder _recorder = AudioRecorder();

  StreamSubscription<Amplitude>? _amplitudeSubscription;
  StreamSubscription<Uint8List>? _audioStreamSubscription;
  Timer? _peakDecayTimer;
  final VoiceActivityGate _gate = VoiceActivityGate();

  MicInputSnapshot _snapshot = const MicInputSnapshot.idle();
  final _MeterNotifier _meter = _MeterNotifier();

  /// Fires for every microphone reading: the level, its peak and the gate's
  /// threshold, many times a second while the microphone is on. Only a level
  /// meter should listen here.
  ///
  /// The service itself notifies its listeners only when something the rest
  /// of the app shows has changed (permission, capturing, talking or not, an
  /// error), so a call does not redraw the window for every reading.
  Listenable get meter => _meter;

  MicInputSnapshot get snapshot => _snapshot;
  bool get hasPermission => _snapshot.hasPermission;
  bool get isCapturing => _snapshot.isCapturing;
  double get level => _snapshot.level;
  double get peak => _snapshot.peak;
  bool get voiceDetected => _snapshot.voiceDetected;
  double get threshold => _snapshot.threshold;
  String? get error => _snapshot.error;

  Future<bool> ensurePermission() async {
    try {
      final granted = await _recorder.hasPermission();
      _updateSnapshot(
        _snapshot.copyWith(
          hasPermission: granted,
          clearError: granted,
          error: granted ? null : 'Microphone permission was denied.',
        ),
      );
      return granted;
    } catch (e) {
      _updateSnapshot(
        _snapshot.copyWith(
          hasPermission: false,
          error: 'Could not check microphone permission: $e',
        ),
      );
      return false;
    }
  }

  Future<void> startCapture() async {
    if (_snapshot.isCapturing) return;

    await YappaAudioPreferences.load();

    final granted = await ensurePermission();
    if (!granted) return;

    try {
      final config = RecordConfig(
        encoder: AudioEncoder.pcm16bits,
        sampleRate: 48000,
        numChannels: 1,
        bitRate: 128000,
        autoGain: YappaAudioPreferences.autoGainControl,
        echoCancel: YappaAudioPreferences.echoCancellation,
        noiseSuppress: YappaAudioPreferences.noiseSuppression,
      );

      final stream = await _recorder.startStream(config);

      await _safeCancelAudioStreamSubscription();
      _audioStreamSubscription = stream.listen(
        (_) {},
        onError: (Object e, StackTrace stackTrace) {
          _updateSnapshot(
            _snapshot.copyWith(
              error: 'Microphone stream error: $e',
            ),
          );
        },
        cancelOnError: false,
      );

      await _safeCancelAmplitudeSubscription();
      _amplitudeSubscription = _recorder
          .onAmplitudeChanged(const Duration(milliseconds: 40))
          .listen(_handleAmplitude);

      _peakDecayTimer?.cancel();
      _peakDecayTimer = Timer.periodic(
        const Duration(milliseconds: 90),
        (_) => _decayPeak(),
      );

      _gate.reset();
      _updateSnapshot(
        _snapshot.copyWith(
          hasPermission: true,
          isCapturing: true,
          level: 0,
          peak: 0,
          voiceDetected: false,
          threshold: _gate.openThreshold,
          clearError: true,
        ),
      );
    } catch (e) {
      _updateSnapshot(
        _snapshot.copyWith(
          isCapturing: false,
          level: 0,
          peak: 0,
          error: 'Could not start microphone capture: $e',
        ),
      );
    }
  }

  Future<void> restartCaptureIfRunning() async {
    if (!_snapshot.isCapturing) return;
    await stopCapture();
    await startCapture();
  }

  Future<void> stopCapture() async {
    _peakDecayTimer?.cancel();
    _peakDecayTimer = null;

    await _safeCancelAmplitudeSubscription();
    await _safeCancelAudioStreamSubscription();

    try {
      if (await _recorder.isRecording()) {
        await _recorder.stop();
      }
    } catch (_) {}

    _gate.reset();
    _updateSnapshot(
      _snapshot.copyWith(
        isCapturing: false,
        level: 0,
        peak: 0,
        voiceDetected: false,
      ),
    );
  }


  Future<void> _safeCancelAmplitudeSubscription() async {
    final subscription = _amplitudeSubscription;
    _amplitudeSubscription = null;
    if (subscription == null) return;
    try {
      await subscription.cancel();
    } on PlatformException catch (e) {
      if (!(e.code == 'error' &&
          (e.message?.contains('No active stream to cancel') ?? false))) {
        rethrow;
      }
    } catch (_) {}
  }

  Future<void> _safeCancelAudioStreamSubscription() async {
    final subscription = _audioStreamSubscription;
    _audioStreamSubscription = null;
    if (subscription == null) return;
    try {
      await subscription.cancel();
    } on PlatformException catch (e) {
      if (!(e.code == 'error' &&
          (e.message?.contains('No active stream to cancel') ?? false))) {
        rethrow;
      }
    } catch (_) {}
  }

  /// Feeds one microphone reading in, as the recorder would. For tests.
  @visibleForTesting
  void debugHandleAmplitude(Amplitude amplitude) => _handleAmplitude(amplitude);

  void _handleAmplitude(Amplitude amplitude) {
    // The level is reported as heard, after gain. The voice gate decides
    // separately whether it counts as talking, so the meter always shows
    // what the microphone is really picking up.
    final level = (_normalizeDb(amplitude.current) *
            YappaAudioPreferences.inputGain)
        .clamp(0.0, 1.0)
        .toDouble();
    final voiceDetected = _gate.update(
      level,
      automatic: YappaAudioPreferences.automaticSensitivity,
      manualThreshold: YappaAudioPreferences.manualSensitivity,
    );
    final nextPeak = level > _snapshot.peak ? level : _snapshot.peak;

    _updateSnapshot(
      _snapshot.copyWith(
        level: level,
        peak: nextPeak,
        voiceDetected: voiceDetected,
        threshold: _gate.openThreshold,
        clearError: true,
      ),
    );
  }

  void _decayPeak() {
    if (!_snapshot.isCapturing) return;

    final decayed = (_snapshot.peak - 0.035).clamp(0.0, 1.0);
    if ((decayed - _snapshot.peak).abs() < 0.0001) return;

    _updateSnapshot(
      _snapshot.copyWith(peak: decayed),
    );
  }

  double _normalizeDb(double db) {
    if (db.isNaN || db.isInfinite) return 0;
    if (db <= -60) return 0;
    if (db >= 0) return 1;

    final normalized = (db + 60) / 60;
    return normalized.clamp(0.0, 1.0);
  }

  void _updateSnapshot(MicInputSnapshot next) {
    final previous = _snapshot;
    _snapshot = next;
    final stateChanged = previous.hasPermission != next.hasPermission ||
        previous.isCapturing != next.isCapturing ||
        previous.voiceDetected != next.voiceDetected ||
        previous.error != next.error;
    if (stateChanged ||
        previous.level != next.level ||
        previous.peak != next.peak ||
        previous.threshold != next.threshold) {
      _meter.notify();
    }
    if (stateChanged) notifyListeners();
  }

  @override
  void dispose() {
    stopCapture().catchError((_) {});
    _recorder.dispose();
    _meter.dispose();
    super.dispose();
  }
}

class _MeterNotifier extends ChangeNotifier {
  void notify() => notifyListeners();
}