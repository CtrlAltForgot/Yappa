/// Decides, from a stream of microphone level samples, whether someone is
/// talking.
///
/// Levels run from 0 (silence, -60 dB or quieter) to 1 (full scale), so 0.1
/// is 6 dB. In automatic mode the gate follows the room's background noise
/// and opens a fixed step above it; in manual mode it opens at the level the
/// person picked. Either way it closes a little lower than it opens, so a
/// voice hovering around the line does not chatter on and off.
class VoiceActivityGate {
  /// How far above the background noise speech has to be, in automatic mode.
  static const double automaticMargin = 0.12;

  /// The quietest and loudest opening levels automatic mode will choose.
  static const double minAutomaticThreshold = 0.10;
  static const double maxAutomaticThreshold = 0.70;

  /// How far below the opening level the gate closes again.
  static const double automaticHysteresis = 0.05;
  static const double manualHysteresis = 0.03;

  // How quickly the noise estimate follows the level, per sample: at once
  // when the room gets quieter, slowly when it gets louder, and very slowly
  // while the gate is open so that speech does not pass for noise but a new
  // constant noise (a fan switching on) is still learned within a while.
  static const double _fallRate = 0.5;
  static const double _riseRateClosed = 0.06;
  static const double _riseRateOpen = 0.004;

  double _noiseFloor = 0;
  bool _primed = false;
  bool _open = false;
  double _openThreshold = minAutomaticThreshold;
  double _closeThreshold = minAutomaticThreshold - automaticHysteresis;

  bool get isOpen => _open;

  /// The current estimate of the room's background noise.
  double get noiseFloor => _noiseFloor;

  /// The level speech has to reach right now for the gate to open.
  double get openThreshold => _openThreshold;

  /// The level the gate closes at once it is open.
  double get closeThreshold => _closeThreshold;

  void reset() {
    _noiseFloor = 0;
    _primed = false;
    _open = false;
    _openThreshold = minAutomaticThreshold;
    _closeThreshold = minAutomaticThreshold - automaticHysteresis;
  }

  /// Takes one level sample and returns whether the gate is open after it.
  bool update(
    double level, {
    required bool automatic,
    required double manualThreshold,
  }) {
    final sample = level.isNaN ? 0.0 : level.clamp(0.0, 1.0).toDouble();

    if (!_primed) {
      // Start from the first thing heard, but never assume a loud first
      // moment is the room's normal noise.
      _noiseFloor = sample < 0.3 ? sample : 0.3;
      _primed = true;
    } else if (sample < _noiseFloor) {
      _noiseFloor += (sample - _noiseFloor) * _fallRate;
    } else {
      final rate = _open ? _riseRateOpen : _riseRateClosed;
      _noiseFloor += (sample - _noiseFloor) * rate;
    }

    if (automatic) {
      _openThreshold = (_noiseFloor + automaticMargin)
          .clamp(minAutomaticThreshold, maxAutomaticThreshold)
          .toDouble();
      _closeThreshold = _openThreshold - automaticHysteresis;
    } else {
      _openThreshold = manualThreshold.clamp(0.0, 0.95).toDouble();
      _closeThreshold = (_openThreshold - manualHysteresis)
          .clamp(0.0, _openThreshold)
          .toDouble();
    }

    if (_open) {
      if (sample <= _closeThreshold) _open = false;
    } else if (sample >= _openThreshold && sample > 0) {
      _open = true;
    }
    return _open;
  }
}
