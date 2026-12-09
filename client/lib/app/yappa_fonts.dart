/// Fonts bundled with Yappa. They are free to redistribute (SIL Open Font
/// License 1.1; see `assets/fonts/licenses`), load instantly, and look the
/// same on every computer, so a member's chosen profile font shows the same
/// way for everyone. Keep the ids in sync with `server/src/profile-fonts.js`.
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

  const YappaFont({
    required this.id,
    required this.label,
    required this.family,
    required this.style,
    this.forInterface = true,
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
    ),
    YappaFont(
      id: 'pacifico',
      label: 'Pacifico',
      family: 'YappaPacifico',
      style: 'Script',
      forInterface: false,
    ),
    YappaFont(
      id: 'press-start',
      label: 'Press Start',
      family: 'YappaPressStart',
      style: 'Pixel',
      forInterface: false,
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
  };

  static List<YappaFont> get forInterface =>
      all.where((font) => font.forInterface).toList(growable: false);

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
}
