import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/shared/avatar_palette.dart';
import 'package:yappa/shared/network_asset_scope.dart';

Uint8List _pixels(List<(Color, int)> runs) {
  final out = BytesBuilder();
  for (final (color, count) in runs) {
    for (var i = 0; i < count; i++) {
      out.add([
        (color.r * 255).round(),
        (color.g * 255).round(),
        (color.b * 255).round(),
        (color.a * 255).round(),
      ]);
    }
  }
  return out.toBytes();
}

void main() {
  setUp(AvatarPaletteCache.clear);

  test('a picture with nothing visible has no palette', () {
    expect(avatarPaletteFromRgba(Uint8List(0)), isNull);
    expect(
      avatarPaletteFromRgba(_pixels([(const Color(0x00FF0000), 64)])),
      isNull,
    );
  });

  test('the two main colors lead, toned down for white text', () {
    final palette = avatarPaletteFromRgba(
      _pixels([
        (const Color(0xFFFF2020), 300),
        (const Color(0xFF2040FF), 200),
        (const Color(0xFF00FF00), 3),
      ]),
    )!;
    final first = HSLColor.fromColor(palette.primary);
    final second = HSLColor.fromColor(palette.secondary);
    expect(first.hue, anyOf(lessThan(15), greaterThan(345)), reason: 'red');
    expect(second.hue, inInclusiveRange(215, 245), reason: 'blue');
    for (final tone in [first, second]) {
      expect(tone.lightness, lessThanOrEqualTo(0.34));
      expect(tone.lightness, greaterThanOrEqualTo(0.12));
      expect(tone.saturation, lessThanOrEqualTo(0.63));
    }
  });

  test('a small colorful subject beats a slightly larger grey backdrop', () {
    final palette = avatarPaletteFromRgba(
      _pixels([(const Color(0xFF808080), 120), (const Color(0xFFE01010), 100)]),
    )!;
    final hue = HSLColor.fromColor(palette.primary).hue;
    expect(hue, anyOf(lessThan(15), greaterThan(345)));
  });

  test('a single-color picture still gets a gradient', () {
    final palette = avatarPaletteFromRgba(
      _pixels([(const Color(0xFF3060C0), 400)]),
    )!;
    expect(palette.secondary, isNot(palette.primary));
    expect(
      HSLColor.fromColor(palette.secondary).lightness,
      lessThan(HSLColor.fromColor(palette.primary).lightness),
    );
  });

  testWidgets('a card with no way to download keeps its plain color', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: AvatarGradient(
          source: '/uploads/srv/avatars/u1_1_av_a.png',
          fallbackColor: Color(0xFF101010),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final box = tester.widget<AnimatedContainer>(
      find.byType(AnimatedContainer),
    );
    expect(
      ((box.decoration! as BoxDecoration).gradient! as LinearGradient).colors,
      everyElement(const Color(0xFF101010)),
    );
  });

  testWidgets('a card shows the fallback, then the picture colors', (
    tester,
  ) async {
    // A 2x2 solid orange PNG.
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAEElEQVR4nGP40CAARAwQCgAtjgYBCW90hgAAAABJRU5ErkJggg==',
    );
    var downloads = 0;
    Widget card(String? source) => MaterialApp(
      home: NetworkAssetScope(
        loader: (_) async {
          downloads += 1;
          return png;
        },
        child: AvatarGradient(
          source: source,
          fallbackColor: const Color(0xFF101010),
        ),
      ),
    );
    List<Color> colors() {
      final box = tester.widget<AnimatedContainer>(
        find.byType(AnimatedContainer),
      );
      return ((box.decoration! as BoxDecoration).gradient! as LinearGradient)
          .colors;
    }

    await tester.pumpWidget(card(null));
    expect(colors(), everyElement(const Color(0xFF101010)));
    expect(downloads, 0);

    // Reading the picture is real work outside the test's fake clock, so
    // give both clocks turns until the card has its answer.
    await tester.pumpWidget(card('/uploads/srv/avatars/u1_1_av_a.png'));
    for (var i = 0; i < 50 && colors().first == const Color(0xFF101010); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    final shown = colors();
    expect(shown.first, isNot(const Color(0xFF101010)));
    expect(
      HSLColor.fromColor(shown.first).hue,
      inInclusiveRange(15, 45),
      reason: 'orange',
    );

    // A second card for the same picture reuses the answer.
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(card('/uploads/srv/avatars/u1_1_av_a.png'));
    expect(colors().first, shown.first);
    expect(downloads, 1);
  });
}
