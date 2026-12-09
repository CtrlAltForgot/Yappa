import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/app/theme.dart';
import 'package:yappa/data/system_fonts.dart';

void main() {
  group('SystemFonts', () {
    test('parses fontconfig family lists', () {
      const output = '''
DejaVu Sans,DejaVu Sans Condensed
Noto Sans CJK JP,Noto Sans CJK JP Regular
dejavu sans
.Hidden System Font
Inter
Font\\-With\\-Dashes

''';
      expect(SystemFonts.parseFontconfigFamilies(output), [
        'DejaVu Sans',
        'Font-With-Dashes',
        'Inter',
        'Noto Sans CJK JP',
      ]);
    });

    test('parses Windows registry font names into families', () {
      const output = r'''
HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts
    Arial (TrueType)    REG_SZ    arial.ttf
    Arial Bold Italic (TrueType)    REG_SZ    arialbi.ttf
    Cambria & Cambria Math (TrueType)    REG_SZ    cambria.ttc
    Segoe UI Semibold (TrueType)    REG_SZ    seguisb.ttf
    Courier 10,12,15    REG_SZ    COURE.FON
    Bahnschrift (TrueType)    REG_SZ    bahnschrift.ttf
''';
      expect(SystemFonts.parseWindowsRegistryFonts(output), [
        'Arial',
        'Bahnschrift',
        'Cambria',
        'Cambria Math',
        'Courier 10,12,15',
        'Segoe UI',
      ]);
    });

    test('normalizes names', () {
      expect(
        SystemFonts.normalizeFamilies([' b ', 'A', 'a', '', '@Vertical']),
        ['A', 'b'],
      );
    });
  });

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
}
