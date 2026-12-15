import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'yappa_fonts.dart';

enum YappaAccentPreset { crimson, violet, ocean, emerald, amber, custom }

/// Whether the window is your accent with black (dark) or with white (light).
enum YappaThemeMode { dark, light }

class NewChatColors {
  // The neutrals. The only color in the app is the member's accent, which
  // fades into these (see [AmbientBackground]). Dark is near-black; light is
  // near-white. [YappaAppearance] swaps them with the theme mode.
  static Color background = const Color(0xFF040405);
  static Color panel = const Color(0xFF0C0C0F);
  static Color panelAlt = const Color(0xFF121216);
  static Color surface = const Color(0xFF17171C);
  static Color surfaceSoft = const Color(0xFF202027);
  static Color outline = const Color(0xFF24242B);
  static Color textMuted = const Color(0xFFA39FAB);

  /// Text and icons on the neutrals: white in dark mode, near-black in light
  /// mode. Text on an accent fill, a picture or video stays white.
  static Color foreground = const Color(0xFFFFFFFF);

  /// Whether the light neutrals are in use.
  static bool get isLight => foreground.computeLuminance() < 0.5;

  /// Fill of the main window's fixed parts (server rail, channel list, top
  /// bar, member list, chat). Clear, so the ambient background shows through
  /// and the parts read as one surface. Menus and dialogs use [panel].
  static const Color chrome = Color(0x00000000);

  /// [foreground] at [alpha]: a faint veil that lifts a part off the
  /// background in either mode (white on dark, black on light).
  static Color veil(double alpha) => foreground.withValues(alpha: alpha);

  /// A barely visible line, for the few places that still need a divider.
  static Color get hairline =>
      isLight ? const Color(0x14000000) : const Color(0x0DFFFFFF);

  /// Hover fill for rows and icon buttons.
  static Color get hover =>
      isLight ? const Color(0x0D000000) : const Color(0x10FFFFFF);

  /// A surface with a touch of the accent, for selected chips and cards.
  static Color get accentTint =>
      Color.lerp(surface, accent, isLight ? 0.14 : 0.10)!;

  static Color accent = const Color(0xFF7B1424);
  static Color accentSoft = const Color(0xFFB02D41);
  static Color accentGlow = const Color(0xFFDA5368);

  /// The accent's lightest shade. Same as [accentGlow] in dark mode; in
  /// light mode [accentGlow] is darkened to read on white and this keeps the
  /// light one for the background glow.
  static Color accentLight = const Color(0xFFDA5368);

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
  // In light mode the fill stays fully colored (white text sits on it) and
  // brightens toward the corner instead of sinking into black.
  return LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: NewChatColors.isLight
        ? [
            Color.lerp(NewChatColors.accentSoft, Colors.white, 0.18)!,
            NewChatColors.accentSoft,
            NewChatColors.accent,
          ]
        : [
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
    // Light mode: mostly white panels, so the accent glow shows around them.
    gradient: LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: NewChatColors.isLight
          ? const [Color(0xD9FFFFFF), Color(0xB3FFFFFF)]
          : const [Color(0x13FFFFFF), Color(0x09FFFFFF)],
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
  static const _themeModeKey = 'yappa_theme_mode';
  // Earlier font settings, read once to carry a choice over.
  static const _legacyFontPresetKey = 'yappa_font_preset';
  static const _legacyFontFamilyKey = 'yappa_font_family';

  static final ValueNotifier<int> notifier = ValueNotifier<int>(0);

  static YappaAccentPreset accentPreset = YappaAccentPreset.crimson;

  /// Dark (accent with black, the default) or light (accent with white).
  /// Local to this computer, like the accent.
  static YappaThemeMode themeMode = YappaThemeMode.dark;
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
    themeMode = YappaThemeMode.values.firstWhere(
      (value) => value.name == prefs.getString(_themeModeKey),
      orElse: () => YappaThemeMode.dark,
    );

    _applyThemeMode(themeMode);
    _applyAccentPreset(accentPreset);
  }

  static Future<void> setThemeMode(YappaThemeMode mode) async {
    themeMode = mode;
    _applyThemeMode(mode);
    _applyAccentPreset(accentPreset);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_themeModeKey, mode.name);
    notifier.value = notifier.value + 1;
  }

  static void _applyThemeMode(YappaThemeMode mode) {
    switch (mode) {
      case YappaThemeMode.dark:
        NewChatColors.background = const Color(0xFF040405);
        NewChatColors.panel = const Color(0xFF0C0C0F);
        NewChatColors.panelAlt = const Color(0xFF121216);
        NewChatColors.surface = const Color(0xFF17171C);
        NewChatColors.surfaceSoft = const Color(0xFF202027);
        NewChatColors.outline = const Color(0xFF24242B);
        NewChatColors.textMuted = const Color(0xFFA39FAB);
        NewChatColors.foreground = const Color(0xFFFFFFFF);
      case YappaThemeMode.light:
        NewChatColors.background = const Color(0xFFF6F6F8);
        NewChatColors.panel = const Color(0xFFFFFFFF);
        NewChatColors.panelAlt = const Color(0xFFF7F7F9);
        NewChatColors.surface = const Color(0xFFF0F0F3);
        NewChatColors.surfaceSoft = const Color(0xFFE6E6EB);
        NewChatColors.outline = const Color(0xFFDCDCE2);
        NewChatColors.textMuted = const Color(0xFF5F5B67);
        NewChatColors.foreground = const Color(0xFF16161A);
    }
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
    _applyAccentPreset(YappaAccentPreset.custom);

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
    _applyPresetShades(preset);
    NewChatColors.accentLight = NewChatColors.accentGlow;
    if (NewChatColors.isLight) {
      // On white, the glow shade is read as text, icons and focus rings, so
      // it takes the stronger middle shade; the light glow would be too pale.
      NewChatColors.accentGlow = _readableOnWhite(NewChatColors.accentSoft);
    }
  }

  /// [color] darkened until it reads on white (contrast about 3.5:1).
  static Color _readableOnWhite(Color color) {
    var hsl = HSLColor.fromColor(color);
    while (hsl.lightness > 0.15 && hsl.toColor().computeLuminance() > 0.25) {
      hsl = hsl.withLightness(hsl.lightness - 0.02);
    }
    return hsl.toColor();
  }

  static void _applyPresetShades(YappaAccentPreset preset) {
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
  final light = NewChatColors.isLight;
  final colorScheme = light
      ? ColorScheme.light(
          primary: NewChatColors.accentGlow,
          secondary: NewChatColors.warning,
          surface: NewChatColors.surface,
          onSurface: NewChatColors.foreground,
          error: const Color(0xFFC62828),
        )
      : ColorScheme.dark(
          primary: NewChatColors.accentGlow,
          secondary: NewChatColors.warning,
          surface: NewChatColors.surface,
          error: const Color(0xFFF17878),
        );

  return ThemeData(
    useMaterial3: true,
    brightness: light ? Brightness.light : Brightness.dark,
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
        foregroundColor: NewChatColors.foreground,
        side: BorderSide(color: NewChatColors.outline),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      ),
    ),
    navigationRailTheme: NavigationRailThemeData(
      selectedIconTheme: IconThemeData(color: NewChatColors.accentGlow),
      selectedLabelTextStyle: TextStyle(
        color: NewChatColors.foreground,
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
