import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import 'theme.dart';

/// The window's backdrop: near-black, with the member's accent fading in from
/// the left edge and two faint pools of it drifting slowly around the window.
///
/// Kept cheap on purpose. It is one painted layer of three gradients with no
/// blur, it redraws at most [AmbientPace.full] times a second while moving,
/// and it stops entirely while the window is not in front, while animations
/// are turned off for the system, or when the member switches the movement
/// off in App Settings. Standing still it is drawn once and costs nothing.
///
/// It also watches what it costs. Each redraw makes the computer put the
/// whole window together again; with a graphics card that is nothing, without
/// one it is real work. When frames take too long (see [AmbientPace]) the
/// glow slows down and then stops by itself, until Yappa is next started.
class AmbientBackground extends StatefulWidget {
  /// Whether the glow drifts. When false the same picture stays still.
  final bool moving;

  /// How bright the glow is, 0 to 1 (see [YappaAppearance.glowLevel]).
  final double glow;

  const AmbientBackground({
    super.key,
    required this.moving,
    this.glow = YappaAppearance.defaultGlowLevel,
  });

  @override
  State<AmbientBackground> createState() => _AmbientBackgroundState();
}

class _AmbientBackgroundState extends State<AmbientBackground>
    with WidgetsBindingObserver {
  /// Redraws a second right now; 0 once the glow has been stopped for cost.
  int _pace = AmbientPace.full;

  /// Seconds of drift so far. Only ever grows while the glow is moving.
  final ValueNotifier<double> _seconds = ValueNotifier<double>(0);
  final List<int> _frameMicros = <int>[];
  int _slowWindows = 0;
  Timer? _timer;
  int _timerPace = 0;
  bool _watching = false;
  bool _foreground = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _updateMotion();
  }

  @override
  void didUpdateWidget(AmbientBackground oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.moving != widget.moving) _updateMotion();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _updateMotion();
  }

  void _updateMotion() {
    final shouldMove =
        widget.moving &&
        _pace > 0 &&
        _foreground &&
        !MediaQuery.disableAnimationsOf(context) &&
        TickerMode.valuesOf(context).enabled;
    if (!shouldMove) {
      _timer?.cancel();
      _timer = null;
      _timerPace = 0;
      _watch(false);
      return;
    }
    _watch(true);
    if (_timer != null && _timerPace == _pace) return;
    _timer?.cancel();
    _timerPace = _pace;
    final tick = Duration(milliseconds: 1000 ~/ _pace);
    _timer = Timer.periodic(tick, (_) {
      _seconds.value += tick.inMilliseconds / 1000;
    });
  }

  void _watch(bool on) {
    if (on == _watching) return;
    _watching = on;
    _frameMicros.clear();
    _slowWindows = 0;
    if (on) {
      SchedulerBinding.instance.addTimingsCallback(_onFrameTimings);
    } else {
      SchedulerBinding.instance.removeTimingsCallback(_onFrameTimings);
    }
  }

  void _onFrameTimings(List<FrameTiming> timings) {
    for (final timing in timings) {
      _frameMicros.add(
        timing.buildDuration.inMicroseconds +
            timing.rasterDuration.inMicroseconds,
      );
    }
    if (_frameMicros.length < AmbientPace.windowFrames) return;
    final slow = AmbientPace.isSlow(_frameMicros);
    _frameMicros.clear();
    _slowWindows = slow ? _slowWindows + 1 : 0;
    if (_slowWindows < AmbientPace.slowWindowsBeforeStepDown) return;
    _slowWindows = 0;
    if (!mounted) return;
    _pace = AmbientPace.stepDown(_pace);
    _updateMotion();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _watch(false);
    _seconds.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: CustomPaint(
        painter: AmbientBackgroundPainter(
          base: NewChatColors.background,
          // On white the dark shade turns muddy, so light mode glows in
          // the brighter middle shade.
          accent: AmbientBackgroundPainter.shade(
            NewChatColors.isLight
                ? NewChatColors.accentSoft
                : NewChatColors.accent,
            NewChatColors.accentLight,
            widget.glow,
          ),
          accentSoft: AmbientBackgroundPainter.shade(
            NewChatColors.accentSoft,
            NewChatColors.accentLight,
            widget.glow,
          ),
          strength: AmbientBackgroundPainter.strengthFor(widget.glow),
          seconds: _seconds,
        ),
        child: const SizedBox.expand(),
      ),
    );
  }
}

/// How often the moving background redraws, and when it backs off.
abstract final class AmbientPace {
  /// Redraws a second at full pace. Every redraw puts the whole window
  /// together again, so this is the main cost of the moving glow and is kept
  /// as low as still looks continuous. The glow is faint and has no edges:
  /// at its fastest and steepest a pixel changes by about ten of its 256
  /// brightness steps a second, so ten redraws a second already move it one
  /// step at a time and more would draw the same picture twice.
  static const int full = 10;

  /// Frames looked at together before deciding anything (three seconds at
  /// full pace).
  static const int windowFrames = 30;

  /// A typical frame slower than this means drawing the window is real work
  /// on this computer (no graphics card, or a very busy one).
  static const int slowFrameMicros = 8000;

  /// Slow windows in a row before the glow slows down a step, so one busy
  /// moment in the app does not count.
  static const int slowWindowsBeforeStepDown = 3;

  /// Whether the typical (median) frame in [frameMicros] was slow.
  static bool isSlow(List<int> frameMicros) {
    if (frameMicros.isEmpty) return false;
    final sorted = [...frameMicros]..sort();
    return sorted[sorted.length ~/ 2] > slowFrameMicros;
  }

  /// The next slower pace after [pace]: 10, 5, then 0 (stopped).
  static int stepDown(int pace) => pace > 5 ? pace ~/ 2 : 0;
}

/// Paints the backdrop for a moment in time. Public so tests can paint it.
class AmbientBackgroundPainter extends CustomPainter {
  final Color base;
  final Color accent;
  final Color accentSoft;

  /// Multiplies every glow's strength; 1 is the default look.
  final double strength;
  final ValueListenable<double> seconds;

  AmbientBackgroundPainter({
    required this.base,
    required this.accent,
    required this.accentSoft,
    required this.seconds,
    this.strength = 1,
  }) : super(repaint: seconds);

  /// The glow's strength multiplier at brightness [glow] (0 to 1). Exactly 1
  /// at the default, about half at 0 and about double at 1.
  static double strengthFor(double glow) =>
      1 + (glow - YappaAppearance.defaultGlowLevel) * 1.45;

  /// The color a glow uses at brightness [glow]: its usual dark [shade] up to
  /// the default, then moving toward the accent's [lightest] shade, so a
  /// light accent can really look light.
  static Color shade(Color shade, Color lightest, double glow) {
    const start = YappaAppearance.defaultGlowLevel;
    final t = ((glow - start) / (1 - start)).clamp(0.0, 1.0);
    return Color.lerp(shade, lightest, t)!;
  }

  /// How strong each glow is at its center. Kept low: the color should be
  /// felt more than seen.
  static const double edgeStrength = 0.30;
  static const double softPoolStrength = 0.14;
  static const double deepPoolStrength = 0.19;

  /// Seconds for each pool to complete its path. Different lengths, so the
  /// two never repeat the same picture together.
  static const double softPoolLoop = 64;
  static const double deepPoolLoop = 82;

  // A bell-shaped falloff in several steps. A plain two-color gradient has an
  // edge the eye can find; this one has no place where the color stops.
  static const List<double> _falloff = [1, 0.82, 0.56, 0.33, 0.16, 0.06, 0];
  static const List<double> _falloffStops = [
    0,
    0.15,
    0.30,
    0.45,
    0.60,
    0.78,
    1,
  ];

  /// Where the two drifting pools are centered at [seconds], as fractions of
  /// the window (0,0 top left to 1,1 bottom right).
  static ({Offset soft, Offset deep}) poolCenters(double seconds) {
    final a = seconds / softPoolLoop * math.pi * 2;
    final b = seconds / deepPoolLoop * math.pi * 2;
    return (
      soft: Offset(
        0.34 + 0.32 * math.sin(a + 4.4),
        0.42 + 0.36 * math.sin(a * 2 + 3.9),
      ),
      deep: Offset(
        0.66 + 0.30 * math.cos(b + 0.4),
        0.55 + 0.36 * math.sin(b * 2 + 1.2),
      ),
    );
  }

  void _glow(
    Canvas canvas,
    Offset center,
    double radius,
    Color color,
    double strength,
  ) {
    final rect = Rect.fromCircle(center: center, radius: radius);
    canvas.drawRect(
      rect,
      Paint()
        ..shader = RadialGradient(
          colors: [
            for (final step in _falloff)
              color.withValues(alpha: (strength * step).clamp(0.0, 1.0)),
          ],
          stops: _falloffStops,
        ).createShader(rect),
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    canvas.clipRect(Offset.zero & size);
    canvas.drawRect(Offset.zero & size, Paint()..color = base);

    // The steady part: the accent along the left edge, behind the server
    // rail and channel list, gone well before the middle of the window.
    final edgeRadius = math.max(size.width * 0.62, size.height * 0.9);
    _glow(
      canvas,
      Offset(0, size.height * 0.35),
      edgeRadius,
      accent,
      edgeStrength * strength,
    );

    // The drifting part.
    final centers = poolCenters(seconds.value);
    final poolRadius = math.max(size.shortestSide * 0.66, size.width * 0.42);
    _glow(
      canvas,
      Offset(size.width * centers.soft.dx, size.height * centers.soft.dy),
      poolRadius,
      accentSoft,
      softPoolStrength * strength,
    );
    _glow(
      canvas,
      Offset(size.width * centers.deep.dx, size.height * centers.deep.dy),
      poolRadius,
      accent,
      deepPoolStrength * strength,
    );
  }

  @override
  bool shouldRepaint(AmbientBackgroundPainter oldDelegate) =>
      oldDelegate.base != base ||
      oldDelegate.accent != accent ||
      oldDelegate.accentSoft != accentSoft ||
      oldDelegate.strength != strength;
}
