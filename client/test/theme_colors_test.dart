import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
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
}
