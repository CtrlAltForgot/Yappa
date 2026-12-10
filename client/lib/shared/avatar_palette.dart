import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'network_asset_scope.dart';

/// Two colors taken from a profile picture, toned down far enough to sit
/// behind white text.
@immutable
class AvatarPalette {
  final Color primary;
  final Color secondary;

  const AvatarPalette(this.primary, this.secondary);

  @override
  bool operator ==(Object other) =>
      other is AvatarPalette &&
      other.primary == primary &&
      other.secondary == secondary;

  @override
  int get hashCode => Object.hash(primary, secondary);
}

/// Picks a card palette from raw RGBA pixels, or null when the picture has
/// nothing visible in it.
///
/// The most common color leads. The second color is the most common one that
/// is clearly different; a picture with only one color gets a deeper shade
/// of it so the card still has a gradient.
AvatarPalette? avatarPaletteFromRgba(Uint8List rgba) {
  final weights = <int, double>{};
  final sums = <int, List<double>>{};
  for (var i = 0; i + 3 < rgba.length; i += 4) {
    final a = rgba[i + 3];
    if (a < 128) continue;
    final r = rgba[i];
    final g = rgba[i + 1];
    final b = rgba[i + 2];
    final key = ((r >> 4) << 8) | ((g >> 4) << 4) | (b >> 4);
    final high = r > g ? (r > b ? r : b) : (g > b ? g : b);
    final low = r < g ? (r < b ? r : b) : (g < b ? g : b);
    // Colorful pixels count for more than grey ones, so a small bright
    // subject is not drowned out by a plain background.
    final weight = 1.0 + 2.0 * (high - low) / 255.0;
    weights[key] = (weights[key] ?? 0) + weight;
    final sum = sums.putIfAbsent(key, () => [0, 0, 0, 0]);
    sum[0] += r * weight;
    sum[1] += g * weight;
    sum[2] += b * weight;
    sum[3] += weight;
  }
  if (weights.isEmpty) return null;

  final ranked = weights.keys.toList()
    ..sort((a, b) => weights[b]!.compareTo(weights[a]!));
  Color colorOf(int key) {
    final sum = sums[key]!;
    return Color.fromARGB(
      255,
      (sum[0] / sum[3]).round().clamp(0, 255),
      (sum[1] / sum[3]).round().clamp(0, 255),
      (sum[2] / sum[3]).round().clamp(0, 255),
    );
  }

  final first = colorOf(ranked.first);
  Color? second;
  for (final key in ranked.skip(1).take(48)) {
    final candidate = colorOf(key);
    if (_distance(first, candidate) >= 0.22 &&
        weights[key]! >= weights[ranked.first]! * 0.04) {
      second = candidate;
      break;
    }
  }

  final primary = _cardTone(first);
  var secondary = second == null ? null : _cardTone(second);
  if (secondary == null || _distance(primary, secondary) < 0.05) {
    final hsl = HSLColor.fromColor(primary);
    secondary = hsl
        .withLightness((hsl.lightness * 0.45).clamp(0.05, 1.0))
        .toColor();
  }
  return AvatarPalette(primary, secondary);
}

double _distance(Color a, Color b) {
  final dr = a.r - b.r;
  final dg = a.g - b.g;
  final db = a.b - b.b;
  return math.sqrt((dr * dr + dg * dg + db * db) / 3);
}

/// Keeps the hue but holds brightness and saturation in the range of the
/// app's dark surfaces.
Color _cardTone(Color color) {
  final hsl = HSLColor.fromColor(color);
  return hsl
      .withSaturation(hsl.saturation.clamp(0.0, 0.62))
      .withLightness(hsl.lightness.clamp(0.13, 0.33))
      .toColor();
}

/// Works out and remembers the palette of each profile picture.
class AvatarPaletteCache {
  AvatarPaletteCache._();

  static const int _maxEntries = 256;
  static final LinkedHashMap<String, AvatarPalette> _known =
      LinkedHashMap<String, AvatarPalette>();
  static final Map<String, Future<AvatarPalette?>> _pending = {};

  /// The palette for [source] if it has been worked out already.
  static AvatarPalette? peek(String source) => _known[source];

  static Future<AvatarPalette?> resolve(
    String source,
    NetworkAssetLoader loader,
  ) {
    final known = _known[source];
    if (known != null) return Future<AvatarPalette?>.value(known);
    return _pending[source] ??= _compute(source, loader)
        .then((palette) {
          // A picture that could not be read is tried again next time.
          if (palette == null) return null;
          _known[source] = palette;
          while (_known.length > _maxEntries) {
            _known.remove(_known.keys.first);
          }
          return palette;
        })
        .whenComplete(() {
          // A block body on purpose: returning the removed future from here
          // would make this future wait on itself.
          _pending.remove(source);
        });
  }

  static Future<AvatarPalette?> _compute(
    String source,
    NetworkAssetLoader loader,
  ) async {
    try {
      final Uint8List bytes;
      if (source.startsWith('data:image/')) {
        final comma = source.indexOf(',');
        if (comma < 0) return null;
        bytes = base64Decode(source.substring(comma + 1));
      } else {
        bytes = await loader(source);
      }
      // A tiny copy of the first frame is plenty to judge colors by.
      final codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: 24,
        targetHeight: 24,
      );
      try {
        final frame = await codec.getNextFrame();
        try {
          final data = await frame.image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          if (data == null) return null;
          return avatarPaletteFromRgba(data.buffer.asUint8List());
        } finally {
          frame.image.dispose();
        }
      } finally {
        codec.dispose();
      }
    } catch (_) {
      return null;
    }
  }

  @visibleForTesting
  static void clear() {
    _known.clear();
    _pending.clear();
  }
}

/// Fills its box with a gradient in the colors of a profile picture, the way
/// a user card takes on the look of its owner. Shows [fallbackColor] until
/// the colors are known, and for people without a picture.
class AvatarGradient extends StatefulWidget {
  final String? source;
  final Color fallbackColor;
  final Widget? child;

  const AvatarGradient({
    super.key,
    required this.source,
    required this.fallbackColor,
    this.child,
  });

  @override
  State<AvatarGradient> createState() => _AvatarGradientState();
}

class _AvatarGradientState extends State<AvatarGradient> {
  AvatarPalette? _palette;
  String _source = '';
  NetworkAssetLoader? _loader;

  @override
  void initState() {
    super.initState();
    NetworkAssetRetry.signal.addListener(_retry);
  }

  @override
  void dispose() {
    NetworkAssetRetry.signal.removeListener(_retry);
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // A card with no way to download pictures simply keeps its plain color.
    final loader = NetworkAssetScope.maybeOf(context);
    final gainedLoader = _loader == null && loader != null;
    _loader = loader;
    _resolve(force: gainedLoader);
  }

  @override
  void didUpdateWidget(covariant AvatarGradient oldWidget) {
    super.didUpdateWidget(oldWidget);
    if ((oldWidget.source?.trim() ?? '') != (widget.source?.trim() ?? '')) {
      _resolve();
    }
  }

  void _retry() {
    if (mounted && _palette == null && _source.isNotEmpty) {
      _resolve(force: true);
    }
  }

  void _resolve({bool force = false}) {
    final source = widget.source?.trim() ?? '';
    if (source == _source && !force) return;
    _source = source;
    if (source.isEmpty || _loader == null) {
      _palette = null;
      return;
    }
    final known = AvatarPaletteCache.peek(source);
    if (known != null) {
      _palette = known;
      return;
    }
    // Keep the previous colors on screen while the new picture is read.
    AvatarPaletteCache.resolve(source, _loader!).then((palette) {
      if (!mounted || _source != source) return;
      setState(() => _palette = palette);
    });
  }

  @override
  Widget build(BuildContext context) {
    final palette = (widget.source?.trim() ?? '').isEmpty ? null : _palette;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOut,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: palette == null
              ? [widget.fallbackColor, widget.fallbackColor]
              : [palette.primary, palette.secondary],
        ),
      ),
      child: widget.child,
    );
  }
}
