import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/app/font_warmup.dart';
import 'package:yappa/app/yappa_fonts.dart';

void main() {
  test('warms every bundled font in regular and bold', () {
    final styles = FontWarmup.stylesToWarm();
    for (final font in YappaFonts.all) {
      final mine = styles.where((s) => s.fontFamily == font.family);
      expect(
        mine.map((s) => s.fontWeight),
        containsAll(<FontWeight>[FontWeight.w400, FontWeight.w700]),
        reason: font.id,
      );
    }
  });

  test('warms server-name sizes for fonts drawn larger or smaller', () {
    final styles = FontWarmup.stylesToWarm();
    for (final font in YappaFonts.all.where((f) => f.brandScale != 1.0)) {
      expect(
        styles.any(
          (s) =>
              s.fontFamily == font.family && s.fontSize == 14 * font.brandScale,
        ),
        isTrue,
        reason: font.id,
      );
    }
  });

  test('keeps the fallback fonts of the base style', () {
    const base = TextStyle(
      fontFamily: 'Roboto',
      fontFamilyFallback: ['Ubuntu', 'Cantarell'],
    );
    final styles = FontWarmup.stylesToWarm(base);
    expect(styles, isNotEmpty);
    for (final style in styles) {
      expect(style.fontFamilyFallback, ['Ubuntu', 'Cantarell']);
    }
    // Bundled fonts keep their own family; the interface weights use the
    // base family.
    expect(styles.where((s) => s.fontFamily == 'YappaLora'), isNotEmpty);
    expect(styles.where((s) => s.fontFamily == 'Roboto'), hasLength(6));
  });

  testWidgets('drawing a style off screen completes', (tester) async {
    await tester.runAsync(
      () => FontWarmup.warm(
        const TextStyle(fontFamily: 'YappaInter', fontSize: 14),
      ),
    );
  });
}
