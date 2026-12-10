import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yappa/app/ambient_background.dart';
import 'package:yappa/app/theme.dart';

void main() {
  test('the drifting pools stay inside the window and keep moving', () {
    Offset? last;
    for (var second = 0.0; second < 400; second += 0.5) {
      final centers = AmbientBackgroundPainter.poolCenters(second);
      for (final center in [centers.soft, centers.deep]) {
        expect(center.dx, inInclusiveRange(0, 1));
        expect(center.dy, inInclusiveRange(0, 1.01));
      }
      if (last != null) {
        final step = (centers.soft - last).distance;
        // Slow: never more than a few percent of the window per half second.
        expect(step, lessThan(0.05));
      }
      last = centers.soft;
    }
    final start = AmbientBackgroundPainter.poolCenters(0).soft;
    final later = AmbientBackgroundPainter.poolCenters(16).soft;
    expect((later - start).distance, greaterThan(0.2));
  });

  test('backs off when frames are slow, in steps, then stops', () {
    expect(AmbientPace.isSlow(List.filled(60, 2000)), isFalse);
    expect(AmbientPace.isSlow(List.filled(60, 20000)), isTrue);
    // A few heavy frames among quick ones are the app being busy, not the glow.
    expect(
      AmbientPace.isSlow([...List.filled(50, 2000), ...List.filled(10, 90000)]),
      isFalse,
    );
    expect(AmbientPace.stepDown(AmbientPace.full), 10);
    expect(AmbientPace.stepDown(10), 5);
    expect(AmbientPace.stepDown(5), 0);
    expect(AmbientPace.stepDown(0), 0);
  });

  test('the glow is faint', () {
    expect(AmbientBackgroundPainter.edgeStrength, lessThan(0.4));
    expect(AmbientBackgroundPainter.softPoolStrength, lessThan(0.3));
    expect(AmbientBackgroundPainter.deepPoolStrength, lessThan(0.3));
  });

  testWidgets('moves only while switched on', (tester) async {
    final seconds = <double>[];
    Future<void> pump(bool moving) => tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: AmbientBackground(moving: moving),
      ),
    );

    double read() {
      final paint = tester.widget<CustomPaint>(
        find.descendant(
          of: find.byType(AmbientBackground),
          matching: find.byType(CustomPaint),
        ),
      );
      return (paint.painter! as AmbientBackgroundPainter).seconds.value;
    }

    await pump(true);
    seconds.add(read());
    await tester.pump(const Duration(seconds: 2));
    seconds.add(read());
    expect(seconds[1], closeTo(seconds[0] + 2, 0.11));

    await pump(false);
    final stopped = read();
    await tester.pump(const Duration(seconds: 5));
    expect(read(), stopped);

    await pump(true);
    await tester.pump(const Duration(seconds: 1));
    expect(read(), greaterThan(stopped));

    // Leaves no timer running behind.
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('stays still when the system asks for no animations', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MediaQuery(
        data: MediaQueryData(disableAnimations: true),
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: AmbientBackground(moving: true),
        ),
      ),
    );
    final paint = tester.widget<CustomPaint>(
      find.descendant(
        of: find.byType(AmbientBackground),
        matching: find.byType(CustomPaint),
      ),
    );
    final seconds = (paint.painter! as AmbientBackgroundPainter).seconds;
    await tester.pump(const Duration(seconds: 3));
    expect(seconds.value, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('paints without error at odd sizes', (tester) async {
    for (final size in const [
      Size(1440, 900),
      Size(320, 900),
      Size(2560, 400),
    ]) {
      await tester.pumpWidget(
        Center(
          child: SizedBox.fromSize(
            size: size,
            child: const Directionality(
              textDirection: TextDirection.ltr,
              child: AmbientBackground(moving: false),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
    }
  });

  test('the moving background choice is remembered', () async {
    SharedPreferences.setMockInitialValues({});
    await YappaAppearance.load();
    expect(YappaAppearance.movingBackground, isTrue);
    await YappaAppearance.setMovingBackground(false);
    expect(YappaAppearance.movingBackground, isFalse);
    await YappaAppearance.load();
    expect(YappaAppearance.movingBackground, isFalse);
    await YappaAppearance.setMovingBackground(true);
  });

  test('the glow slider leaves the default look alone and can go light', () {
    const dark = Color(0xFF7B1424);
    const light = Color(0xFFDA5368);
    const standard = YappaAppearance.defaultGlowLevel;
    expect(AmbientBackgroundPainter.strengthFor(standard), 1);
    expect(AmbientBackgroundPainter.shade(dark, light, standard), dark);
    expect(AmbientBackgroundPainter.shade(dark, light, 0), dark);
    expect(AmbientBackgroundPainter.shade(dark, light, 1), light);
    expect(AmbientBackgroundPainter.strengthFor(0), inInclusiveRange(0.4, 0.6));
    expect(AmbientBackgroundPainter.strengthFor(1), inInclusiveRange(1.8, 2.1));
  });

  test('the glow level is remembered and stays in range', () async {
    SharedPreferences.setMockInitialValues({});
    await YappaAppearance.load();
    expect(YappaAppearance.glowLevel, YappaAppearance.defaultGlowLevel);
    await YappaAppearance.setGlowLevel(3);
    expect(YappaAppearance.glowLevel, 1);
    await YappaAppearance.setGlowLevel(0.8, save: false);
    await YappaAppearance.load();
    expect(YappaAppearance.glowLevel, 1);
    await YappaAppearance.setGlowLevel(YappaAppearance.defaultGlowLevel);
  });

  test('a selected row has no outline and fades out to the right', () {
    final decoration = yappaRowDecoration(selected: true);
    expect(decoration.border, isNull);
    final gradient = decoration.gradient! as LinearGradient;
    expect(gradient.colors.last.a, 0);
    expect(yappaRowDecoration(selected: false).border, isNull);
  });
}
