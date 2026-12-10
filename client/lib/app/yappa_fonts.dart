import 'package:flutter/painting.dart';

/// Fonts bundled with Yappa. They are free to redistribute (SIL Open Font
/// License 1.1; see `assets/fonts/licenses`), load instantly, and look the
/// same on every computer, so a member's chosen profile font shows the same
/// way for everyone, and a server's chosen name font does too. Keep the ids in
/// sync with `server/src/profile-fonts.js`.
class YappaFont {
  /// Stable id stored in preferences and on the server.
  final String id;

  /// Name shown to people.
  final String label;

  /// The family name declared in `pubspec.yaml`.
  final String family;

  /// A one or two word description, such as "Rounded".
  final String style;

  /// Readable enough for the whole interface. Display fonts (handwriting,
  /// script, pixel) are offered for names and messages only.
  final bool forInterface;

  /// Offered for a server's name only, not for members' names and messages.
  final bool brandOnly;

  /// Whether a Bold file ships with it. Faking bold smears ornate faces, so
  /// a server name in a font without one is drawn at its regular weight.
  final bool hasBold;

  /// How much larger a server name is drawn in this font, for faces whose
  /// letters run small or narrow next to the interface font.
  final double brandScale;

  const YappaFont({
    required this.id,
    required this.label,
    required this.family,
    required this.style,
    this.forInterface = true,
    this.brandOnly = false,
    this.hasBold = true,
    this.brandScale = 1.0,
  });
}

class YappaFonts {
  YappaFonts._();

  static const List<YappaFont> all = [
    YappaFont(
      id: 'inter',
      label: 'Inter',
      family: 'YappaInter',
      style: 'Clean',
    ),
    YappaFont(
      id: 'nunito',
      label: 'Nunito',
      family: 'YappaNunito',
      style: 'Rounded',
    ),
    YappaFont(
      id: 'lexend',
      label: 'Lexend',
      family: 'YappaLexend',
      style: 'Easy reading',
    ),
    YappaFont(
      id: 'atkinson',
      label: 'Atkinson',
      family: 'YappaAtkinson',
      style: 'Extra legible',
    ),
    YappaFont(
      id: 'space-grotesk',
      label: 'Space Grotesk',
      family: 'YappaSpaceGrotesk',
      style: 'Techy',
    ),
    YappaFont(id: 'lora', label: 'Lora', family: 'YappaLora', style: 'Serif'),
    YappaFont(
      id: 'jetbrains-mono',
      label: 'JetBrains Mono',
      family: 'YappaJetBrainsMono',
      style: 'Monospace',
    ),
    YappaFont(
      id: 'comfortaa',
      label: 'Comfortaa',
      family: 'YappaComfortaa',
      style: 'Friendly',
    ),
    YappaFont(
      id: 'caveat',
      label: 'Caveat',
      family: 'YappaCaveat',
      style: 'Handwritten',
      forInterface: false,
      brandScale: 1.2,
    ),
    YappaFont(
      id: 'pacifico',
      label: 'Pacifico',
      family: 'YappaPacifico',
      style: 'Script',
      forInterface: false,
      hasBold: false,
    ),
    YappaFont(
      id: 'press-start',
      label: 'Press Start',
      family: 'YappaPressStart',
      style: 'Pixel',
      forInterface: false,
      hasBold: false,
      brandScale: 0.72,
    ),
    YappaFont(
      id: 'unifraktur',
      label: 'Unifraktur',
      family: 'YappaUnifraktur',
      style: 'Gothic',
      forInterface: false,
      brandOnly: true,
      hasBold: false,
      brandScale: 1.25,
    ),
    YappaFont(
      id: 'pirata-one',
      label: 'Pirata One',
      family: 'YappaPirataOne',
      style: 'Gothic',
      forInterface: false,
      brandOnly: true,
      hasBold: false,
      brandScale: 1.25,
    ),
    YappaFont(
      id: 'grenze-gotisch',
      label: 'Grenze Gotisch',
      family: 'YappaGrenzeGotisch',
      style: 'Modern gothic',
      forInterface: false,
      brandOnly: true,
      brandScale: 1.2,
    ),
    YappaFont(
      id: 'cinzel',
      label: 'Cinzel',
      family: 'YappaCinzel',
      style: 'Engraved',
      forInterface: false,
      brandOnly: true,
    ),
  ];

  /// License file (under `assets/fonts/licenses`) for each bundled font.
  static const Map<String, String> licenseFiles = {
    'Inter font': 'inter-OFL.txt',
    'Nunito font': 'nunito-OFL.txt',
    'Lexend font': 'lexend-OFL.txt',
    'Atkinson Hyperlegible font': 'atkinsonhyperlegible-OFL.txt',
    'Space Grotesk font': 'spacegrotesk-OFL.txt',
    'Lora font': 'lora-OFL.txt',
    'JetBrains Mono font': 'jetbrainsmono-OFL.txt',
    'Comfortaa font': 'comfortaa-OFL.txt',
    'Caveat font': 'caveat-OFL.txt',
    'Pacifico font': 'pacifico-OFL.txt',
    'Press Start 2P font': 'pressstart2p-OFL.txt',
    'UnifrakturMaguntia font': 'unifrakturmaguntia-OFL.txt',
    'Pirata One font': 'pirataone-OFL.txt',
    'Grenze Gotisch font': 'grenzegotisch-OFL.txt',
    'Cinzel font': 'cinzel-OFL.txt',
  };

  static List<YappaFont> get forInterface =>
      all.where((font) => font.forInterface).toList(growable: false);

  /// Fonts a member can pick for their own name and messages.
  static List<YappaFont> get forProfiles =>
      all.where((font) => !font.brandOnly).toList(growable: false);

  /// The font with [id], or null for null, blank or unknown ids (for example
  /// one added by a newer Yappa).
  static YappaFont? byId(String? id) {
    final key = id?.trim().toLowerCase();
    if (key == null || key.isEmpty) return null;
    for (final font in all) {
      if (font.id == key) return font;
    }
    return null;
  }

  /// The Flutter font family for [id], or null to use the surrounding font.
  static String? familyFor(String? id) => byId(id)?.family;

  /// [base] restyled for a server's name in the server's chosen font [id].
  /// Returns [base] untouched for no font or one this Yappa does not know.
  static TextStyle brandStyle(TextStyle base, String? id) {
    final font = byId(id);
    if (font == null) return base;
    final size = base.fontSize;
    return base.copyWith(
      fontFamily: font.family,
      fontWeight: font.hasBold ? base.fontWeight : FontWeight.w400,
      fontSize: size == null ? null : size * font.brandScale,
      letterSpacing: 0,
    );
  }
}
