import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'yappa_fonts.dart';

enum YappaAccentPreset { crimson, violet, ocean, emerald, amber, custom }

class NewChatColors {
  // Near-black neutrals. The only color in the app is the member's accent,
  // which fades into these (see [AmbientBackground]).
  static Color background = const Color(0xFF040405);
  static Color panel = const Color(0xFF0C0C0F);
  static Color panelAlt = const Color(0xFF121216);
  static Color surface = const Color(0xFF17171C);
  static Color surfaceSoft = const Color(0xFF202027);
  static Color outline = const Color(0xFF24242B);
  static Color textMuted = const Color(0xFFA39FAB);

  /// Fill of the main window's fixed parts (server rail, channel list, top
  /// bar, member list, chat). Clear, so the ambient background shows through
  /// and the parts read as one surface. Menus and dialogs use [panel].
  static const Color chrome = Color(0x00000000);

  /// A barely visible line, for the few places that still need a divider.
  static const Color hairline = Color(0x0DFFFFFF);

  /// Hover fill for rows and icon buttons.
  static const Color hover = Color(0x10FFFFFF);

  static Color accent = const Color(0xFF7B1424);
  static Color accentSoft = const Color(0xFFB02D41);
  static Color accentGlow = const Color(0xFFDA5368);

  static Color success = const Color(0xFF43C083);
  static Color warning = const Color(0xFFD0A146);
  static Color info = const Color(0xFF58A6FF);
}

/// Corner sizes used across the app, so shapes stay consistent.
abstract final class YappaRadii {
  static const double row = 12;
  static const double control = 16;
  static const double card = 22;
  static const double sheet = 28;
}

/// One short motion vocabulary: actions happen at once, only the look eases.
abstract final class YappaMotion {
  static const Duration feedback = Duration(milliseconds: 120);
  static const Duration enter = Duration(milliseconds: 220);
  static const Curve curve = Curves.easeOutCubic;
}

/// The accent fading into black: the filled look of selected servers and
/// primary buttons.
LinearGradient yappaAccentGradient() {
  return LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [
      NewChatColors.accentSoft,
      NewChatColors.accent,
      Color.lerp(NewChatColors.accent, Colors.black, 0.55)!,
    ],
    stops: const [0, 0.6, 1],
  );
}

/// A floating part of the window, such as the channel list or member list: a
/// soft rounded shape a little lighter than the background, fading toward the
/// bottom. It sets the part apart from its neighbors without drawing a line.
BoxDecoration yappaPanelDecoration({double radius = YappaRadii.card}) {
  return BoxDecoration(
    borderRadius: BorderRadius.circular(radius),
    gradient: const LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [Color(0x13FFFFFF), Color(0x09FFFFFF)],
    ),
  );
}

/// Space left around a [yappaPanelDecoration] part so the background shows
/// between it and its neighbors.
const double yappaPanelGap = 8;

/// The look of a row in a list: clear at rest, a faint lift on hover, and the
/// accent fading out to the right when selected. No outline in any state.
BoxDecoration yappaRowDecoration({
  required bool selected,
  bool hovering = false,
  double radius = YappaRadii.row,
}) {
  final borderRadius = BorderRadius.circular(radius);
  if (selected) {
    final tint = NewChatColors.accentSoft;
    return BoxDecoration(
      borderRadius: borderRadius,
      gradient: LinearGradient(
        colors: [
          tint.withValues(alpha: 0.30),
          tint.withValues(alpha: 0.10),
          tint.withValues(alpha: 0),
        ],
        stops: const [0, 0.6, 1],
      ),
    );
  }
  return BoxDecoration(
    borderRadius: borderRadius,
    color: hovering ? NewChatColors.hover : const Color(0x00FFFFFF),
  );
}

TextStyle yappaEmojiTextStyle(double fontSize, {double? height}) {
  return TextStyle(
    fontSize: fontSize,
    height: height,
    fontFamily: 'Noto Color Emoji',
    fontFamilyFallback: const [
      'Segoe UI Emoji',
      'Apple Color Emoji',
      'Noto Emoji',
    ],
  );
}

class YappaAppearance {
  static const _accentKey = 'yappa_accent_preset';
  static const _customAccentKey = 'yappa_custom_accent_hex';
  static const _interfaceFontKey = 'yappa_interface_font';
  static const _movingBackgroundKey = 'yappa_moving_background';
  static const _glowLevelKey = 'yappa_glow_level';
  // Earlier font settings, read once to carry a choice over.
  static const _legacyFontPresetKey = 'yappa_font_preset';
  static const _legacyFontFamilyKey = 'yappa_font_family';

  static final ValueNotifier<int> notifier = ValueNotifier<int>(0);

  static YappaAccentPreset accentPreset = YappaAccentPreset.crimson;
  static Color customAccentGlow = const Color(0xFFDA5368);

  /// The bundled font used for the whole interface, by [YappaFont.id], or
  /// null for the computer's default font. Members' own profile fonts still
  /// win for their names and messages.
  static String? interfaceFontId;

  /// Whether the accent glow behind the window drifts slowly. Off keeps the
  /// same background perfectly still.
  static bool movingBackground = true;

  /// How bright the accent glow behind the window is, from 0 (barely there)
  /// to 1 (bright, in the lightest shade of the accent). [defaultGlowLevel]
  /// is the dark look Yappa ships with.
  static double glowLevel = defaultGlowLevel;
  static const double defaultGlowLevel = 0.35;

  static Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();

    final savedAccent = prefs.getString(_accentKey);
    final savedCustomAccent = prefs.getString(_customAccentKey);

    accentPreset = YappaAccentPreset.values.firstWhere(
      (value) => value.name == savedAccent,
      orElse: () => YappaAccentPreset.crimson,
    );

    customAccentGlow =
        _colorFromHex(savedCustomAccent) ?? const Color(0xFFDA5368);

    interfaceFontId = await _loadInterfaceFont(prefs);
    movingBackground = prefs.getBool(_movingBackgroundKey) ?? true;
    glowLevel = (prefs.getDouble(_glowLevelKey) ?? defaultGlowLevel)
        .clamp(0.0, 1.0)
        .toDouble();

    _applyAccentPreset(accentPreset);
  }

  static Future<void> setAccentPreset(YappaAccentPreset preset) async {
    accentPreset = preset;
    _applyAccentPreset(preset);

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_accentKey, preset.name);

    notifier.value = notifier.value + 1;
  }

  static Future<void> setCustomAccentColor(Color color) async {
    customAccentGlow = color;
    accentPreset = YappaAccentPreset.custom;
    _applyCustomAccentColor(color);

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_accentKey, YappaAccentPreset.custom.name);
    await prefs.setString(_customAccentKey, _colorToHex(color));

    notifier.value = notifier.value + 1;
  }

  static Future<void> setMovingBackground(bool value) async {
    movingBackground = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_movingBackgroundKey, value);
    notifier.value = notifier.value + 1;
  }

  /// Sets the glow brightness at once. Pass [save] false while a slider is
  /// still being dragged, and true when it is let go.
  static Future<void> setGlowLevel(double value, {bool save = true}) async {
    glowLevel = value.clamp(0.0, 1.0).toDouble();
    notifier.value = notifier.value + 1;
    if (!save) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_glowLevelKey, glowLevel);
  }

  static Future<String?> _loadInterfaceFont(SharedPreferences prefs) async {
    if (prefs.containsKey(_interfaceFontKey)) {
      final font = YappaFonts.byId(prefs.getString(_interfaceFontKey));
      return font != null && font.forInterface ? font.id : null;
    }
    // Carry over the old Serif and Monospace choices; installed system fonts
    // are no longer offered.
    final legacy = switch (prefs.getString(_legacyFontPresetKey)) {
      'serif' => 'lora',
      'monospace' => 'jetbrains-mono',
      _ => null,
    };
    await prefs.remove(_legacyFontPresetKey);
    await prefs.remove(_legacyFontFamilyKey);
    if (legacy != null) await prefs.setString(_interfaceFontKey, legacy);
    return legacy;
  }

  /// Uses the bundled font [id] for the interface, or the computer's default
  /// font when [id] is null or not an interface font.
  static Future<void> setInterfaceFont(String? id) async {
    final font = YappaFonts.byId(id);
    interfaceFontId = font != null && font.forInterface ? font.id : null;
    final prefs = await SharedPreferences.getInstance();
    if (interfaceFontId == null) {
      await prefs.setString(_interfaceFontKey, '');
    } else {
      await prefs.setString(_interfaceFontKey, interfaceFontId!);
    }
    notifier.value = notifier.value + 1;
  }

  /// Name of the interface font in use.
  static String get currentFontLabel =>
      YappaFonts.byId(interfaceFontId)?.label ?? 'Default';

  static String? get currentFontFamily => YappaFonts.familyFor(interfaceFontId);

  static void _applyAccentPreset(YappaAccentPreset preset) {
    switch (preset) {
      case YappaAccentPreset.crimson:
        NewChatColors.accent = const Color(0xFF7B1424);
        NewChatColors.accentSoft = const Color(0xFFB02D41);
        NewChatColors.accentGlow = const Color(0xFFDA5368);
        break;
      case YappaAccentPreset.violet:
        NewChatColors.accent = const Color(0xFF5B2A86);
        NewChatColors.accentSoft = const Color(0xFF7D4CB0);
        NewChatColors.accentGlow = const Color(0xFFB07DFF);
        break;
      case YappaAccentPreset.ocean:
        NewChatColors.accent = const Color(0xFF0E5A73);
        NewChatColors.accentSoft = const Color(0xFF1684A6);
        NewChatColors.accentGlow = const Color(0xFF54C7EC);
        break;
      case YappaAccentPreset.emerald:
        NewChatColors.accent = const Color(0xFF14663E);
        NewChatColors.accentSoft = const Color(0xFF1F935A);
        NewChatColors.accentGlow = const Color(0xFF55D28E);
        break;
      case YappaAccentPreset.amber:
        NewChatColors.accent = const Color(0xFF8A4E08);
        NewChatColors.accentSoft = const Color(0xFFB56A11);
        NewChatColors.accentGlow = const Color(0xFFFFB347);
        break;
      case YappaAccentPreset.custom:
        _applyCustomAccentColor(customAccentGlow);
        break;
    }
  }

  /// The glow, soft and dark accent shades Yappa derives from [color].
  static ({Color accent, Color accentSoft, Color accentGlow}) accentShades(
    Color color,
  ) {
    final hsl = HSLColor.fromColor(color);
    final accent = hsl
        .withSaturation((hsl.saturation * 0.88).clamp(0.35, 1.0))
        .withLightness((hsl.lightness * 0.46).clamp(0.16, 0.34))
        .toColor();
    final accentSoft = hsl
        .withSaturation((hsl.saturation * 0.94).clamp(0.40, 1.0))
        .withLightness((hsl.lightness * 0.72).clamp(0.26, 0.52))
        .toColor();
    final accentGlow = hsl
        .withSaturation(hsl.saturation.clamp(0.45, 1.0))
        .withLightness(hsl.lightness.clamp(0.42, 0.72))
        .toColor();

    return (accent: accent, accentSoft: accentSoft, accentGlow: accentGlow);
  }

  static void _applyCustomAccentColor(Color color) {
    final shades = accentShades(color);
    NewChatColors.accent = shades.accent;
    NewChatColors.accentSoft = shades.accentSoft;
    NewChatColors.accentGlow = shades.accentGlow;
  }

  /// `#RRGGBB` for [color].
  static String colorToRgbHex(Color color) {
    final rgb = color.toARGB32() & 0xFFFFFF;
    return '#${rgb.toRadixString(16).padLeft(6, '0').toUpperCase()}';
  }

  /// Parses `#RGB`, `#RRGGBB` or `#AARRGGBB` (the `#` is optional).
  static Color? parseColorHex(String input) {
    var hex = input.trim().replaceFirst('#', '');
    if (hex.length == 3) {
      hex = hex.split('').map((c) => '$c$c').join();
    }
    if (hex.length == 6) hex = 'FF$hex';
    if (hex.length != 8 || !RegExp(r'^[0-9a-fA-F]{8}$').hasMatch(hex)) {
      return null;
    }
    return Color(int.parse(hex, radix: 16)).withAlpha(0xFF);
  }

  static String _colorToHex(Color color) {
    final value = color.toARGB32();
    return value.toRadixString(16).padLeft(8, '0').toUpperCase();
  }

  static Color? _colorFromHex(String? hex) {
    if (hex == null || hex.trim().isEmpty) return null;
    final normalized = hex.replaceAll('#', '').trim();
    if (normalized.length != 8) return null;
    final value = int.tryParse(normalized, radix: 16);
    if (value == null) return null;
    return Color(value);
  }
}

ThemeData buildYappaTheme() {
  final colorScheme = ColorScheme.dark(
    primary: NewChatColors.accentGlow,
    secondary: NewChatColors.warning,
    surface: NewChatColors.surface,
    error: const Color(0xFFF17878),
  );

  return ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: colorScheme,
    scaffoldBackgroundColor: NewChatColors.background,
    fontFamily: YappaAppearance.currentFontFamily,
    cardTheme: CardThemeData(
      color: NewChatColors.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: NewChatColors.panel,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(YappaRadii.sheet),
      ),
    ),
    textTheme: const TextTheme(
      headlineMedium: TextStyle(
        fontWeight: FontWeight.w800,
        letterSpacing: -0.4,
      ),
      titleLarge: TextStyle(fontWeight: FontWeight.w800, letterSpacing: 0.2),
      titleMedium: TextStyle(fontWeight: FontWeight.w700),
      bodyLarge: TextStyle(height: 1.45),
      bodyMedium: TextStyle(height: 1.45),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: NewChatColors.surface,
      labelStyle: TextStyle(color: NewChatColors.textMuted),
      hintStyle: TextStyle(color: NewChatColors.textMuted),
      prefixIconColor: NewChatColors.textMuted,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(18),
        borderSide: BorderSide(color: NewChatColors.outline),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(18),
        borderSide: BorderSide(color: NewChatColors.outline),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(18),
        borderSide: BorderSide(color: NewChatColors.accentGlow, width: 1.4),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: NewChatColors.accent,
        foregroundColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: Colors.white,
        side: BorderSide(color: NewChatColors.outline),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      ),
    ),
    navigationRailTheme: NavigationRailThemeData(
      selectedIconTheme: IconThemeData(color: NewChatColors.accentGlow),
      selectedLabelTextStyle: TextStyle(
        color: Colors.white,
        fontWeight: FontWeight.w700,
      ),
      unselectedIconTheme: IconThemeData(color: NewChatColors.textMuted),
      unselectedLabelTextStyle: TextStyle(color: NewChatColors.textMuted),
      backgroundColor: Colors.transparent,
      indicatorColor: NewChatColors.warning,
    ),
    dividerColor: NewChatColors.outline,
  );
}
