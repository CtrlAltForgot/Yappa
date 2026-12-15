import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yappa/app/theme.dart';

void main() {
  group('YappaAppearance colors', () {
    test('parses hex codes', () {
      expect(YappaAppearance.parseColorHex('#ff0000'), const Color(0xFFFF0000));
      expect(YappaAppearance.parseColorHex('0f0'), const Color(0xFF00FF00));
      expect(
        YappaAppearance.parseColorHex('#800000FF'),
        const Color(0xFF0000FF),
      );
      expect(YappaAppearance.parseColorHex('#12345'), isNull);
      expect(YappaAppearance.parseColorHex('zzzzzz'), isNull);
    });

    test('formats hex codes', () {
      expect(YappaAppearance.colorToRgbHex(const Color(0xFF1A2B3C)), '#1A2B3C');
    });
  });

  group('Light mode', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));
    tearDown(() async {
      await YappaAppearance.setThemeMode(YappaThemeMode.dark);
      await YappaAppearance.setAccentPreset(YappaAccentPreset.crimson);
    });

    test('defaults to dark and remembers light', () async {
      await YappaAppearance.load();
      expect(YappaAppearance.themeMode, YappaThemeMode.dark);
      expect(NewChatColors.isLight, isFalse);
      expect(buildYappaTheme().brightness, Brightness.dark);

      await YappaAppearance.setThemeMode(YappaThemeMode.light);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('yappa_theme_mode'), 'light');

      YappaAppearance.themeMode = YappaThemeMode.dark;
      await YappaAppearance.load();
      expect(YappaAppearance.themeMode, YappaThemeMode.light);
      expect(NewChatColors.isLight, isTrue);
      expect(buildYappaTheme().brightness, Brightness.light);
      expect(NewChatColors.background.computeLuminance(), greaterThan(0.85));
      expect(NewChatColors.foreground.computeLuminance(), lessThan(0.05));
    });

    test('accent text stays readable on white for every preset', () async {
      await YappaAppearance.setThemeMode(YappaThemeMode.light);
      for (final preset in YappaAccentPreset.values) {
        if (preset == YappaAccentPreset.custom) continue;
        await YappaAppearance.setAccentPreset(preset);
        expect(
          NewChatColors.accentGlow.computeLuminance(),
          lessThanOrEqualTo(0.25),
          reason: preset.name,
        );
      }
      // A very light custom color too.
      await YappaAppearance.setCustomAccentColor(const Color(0xFFFFF59D));
      expect(
        NewChatColors.accentGlow.computeLuminance(),
        lessThanOrEqualTo(0.25),
      );
    });

    test('switching back restores the dark look', () async {
      await YappaAppearance.setThemeMode(YappaThemeMode.light);
      await YappaAppearance.setThemeMode(YappaThemeMode.dark);
      expect(NewChatColors.background, const Color(0xFF040405));
      expect(NewChatColors.foreground, const Color(0xFFFFFFFF));
      expect(NewChatColors.accentGlow, const Color(0xFFDA5368));
    });
  });
}
