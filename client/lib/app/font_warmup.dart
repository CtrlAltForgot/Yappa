import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/scheduler.dart';

import 'yappa_fonts.dart';

/// Loads and draws every bundled font once, quietly, shortly after Yappa
/// starts.
///
/// Flutter reads a bundled font file only the first time text needs it, and
/// draws each letter only the first time it appears at a size. App Settings
/// (Appearance), User Settings (Fonts) and Server Admin (Branding) each show
/// every bundled font at once, so without this the first open of any of them
/// paid for reading 15 font files and drawing all their letters in a single
/// frame: a visible hitch (measured in a Linux profile build: the opening
/// frame took about 145 ms to build and 330 ms to draw, against 6 ms and
/// 40 ms once the fonts were loaded).
///
/// The work is split into one small piece per font style, each run when the
/// app is idle and spaced apart, so it never causes a hitch of its own.
class FontWarmup {
  FontWarmup._();

  static bool _started = false;

  /// Every letter, digit and sign on a keyboard, so whatever the settings
  /// pages show in these fonts is already drawn.
  static const String _sample =
      ' !"#\$%&\'()*+,-./0123456789:;<=>?@ABCDEFGHIJKLMNOPQRSTUVWXYZ'
      '[\\]^_`abcdefghijklmnopqrstuvwxyz{|}~’';

  /// The text styles the settings pages draw the bundled fonts in.
  @visibleForTesting
  static List<TextStyle> stylesToWarm([TextStyle? base]) {
    final styles = <TextStyle>[
      // The interface font in every weight the settings frames use: each
      // weight is its own lookup.
      for (final weight in const [
        FontWeight.w400,
        FontWeight.w500,
        FontWeight.w600,
        FontWeight.w700,
        FontWeight.w800,
        FontWeight.w900,
      ])
        TextStyle(fontSize: 14, fontWeight: weight),
    ];
    for (final font in YappaFonts.all) {
      // Font tiles (App Settings, User Settings) and name previews.
      styles.add(
        TextStyle(
          fontFamily: font.family,
          fontSize: 14,
          fontWeight: FontWeight.w700,
        ),
      );
      styles.add(
        TextStyle(
          fontFamily: font.family,
          fontSize: 14,
          fontWeight: FontWeight.w400,
        ),
      );
      // Server Admin's name-font pills draw the server-name style.
      final brand = YappaFonts.brandStyle(
        const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
        font.id,
      );
      if (brand.fontSize != 14 || brand.fontWeight != FontWeight.w700) {
        styles.add(brand);
      }
    }
    if (base == null) return styles;
    return [for (final style in styles) base.merge(style)];
  }

  /// Starts warming the fonts [delay] after now. Safe to call more than
  /// once; only the first call does anything.
  ///
  /// [base] is the text style the settings pages' text inherits, normally
  /// the theme's `bodyMedium`. It matters on Linux: there Flutter's default
  /// text styles carry a list of desktop fallback fonts (Ubuntu, Cantarell,
  /// DejaVu Sans and more), and the engine looks every one of them up the
  /// first time it meets each new bundled font with that list, about 10 ms
  /// per font. Warming with the same list does that lookup now.
  static void start({
    TextStyle? base,
    Duration delay = const Duration(seconds: 2),
  }) {
    if (_started) return;
    _started = true;
    unawaited(
      Future<void>.delayed(delay, () => _run(base)).catchError((Object error) {
        debugPrint('[Yappa] Font warm-up stopped: $error');
      }),
    );
  }

  static Future<void> _run(TextStyle? base) async {
    for (final style in stylesToWarm(base)) {
      await SchedulerBinding.instance.scheduleTask<Future<void>>(
        () => warm(style),
        Priority.idle,
      );
      // Leave frames free between pieces.
      await Future<void>.delayed(const Duration(milliseconds: 30));
    }
  }

  /// Lays out and draws [_sample] in [style] off screen, which makes the
  /// engine load the font file and keep the drawn letters.
  @visibleForTesting
  static Future<void> warm(TextStyle style) async {
    final painter = TextPainter(
      text: TextSpan(text: _sample, style: style),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    painter.paint(canvas, Offset.zero);
    final picture = recorder.endRecording();
    final width = painter.width.ceil().clamp(1, 4096);
    final height = painter.height.ceil().clamp(1, 512);
    painter.dispose();
    try {
      final image = await picture.toImage(width, height);
      image.dispose();
    } finally {
      picture.dispose();
    }
  }
}
