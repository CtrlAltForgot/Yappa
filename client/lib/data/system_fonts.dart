import 'dart:convert';
import 'dart:io';

/// Lists the font families installed on this computer so the person can pick
/// one for Yappa's interface. Flutter's desktop engines resolve system fonts by
/// family name (fontconfig on Linux, DirectWrite on Windows), so the names
/// returned here can be used directly as a `fontFamily`.
class SystemFonts {
  SystemFonts._();

  static Future<List<String>>? _cached;

  /// Installed family names, sorted and de-duplicated. Empty when the platform
  /// is unsupported or the lookup fails. The result is cached for the life of
  /// the process; pass [refresh] to look again.
  static Future<List<String>> installedFamilies({bool refresh = false}) {
    if (refresh || _cached == null) {
      _cached = _load();
    }
    return _cached!;
  }

  static Future<List<String>> _load() async {
    try {
      if (Platform.isLinux) return await _linuxFamilies();
      if (Platform.isWindows) return await _windowsFamilies();
    } catch (_) {}
    return const [];
  }

  static Future<List<String>> _linuxFamilies() async {
    final result = await Process.run('fc-list', const [
      ':',
      'family',
    ], stdoutEncoding: utf8).timeout(const Duration(seconds: 10));
    if (result.exitCode != 0) return const [];
    return parseFontconfigFamilies(result.stdout as String);
  }

  static Future<List<String>> _windowsFamilies() async {
    final root = Platform.environment['SystemRoot'] ?? r'C:\Windows';
    final powershell =
        '$root\\System32\\WindowsPowerShell\\v1.0\\powershell.exe';
    try {
      final result = await Process.run(powershell, const [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        '[Console]::OutputEncoding = [Text.Encoding]::UTF8; '
            'Add-Type -AssemblyName System.Drawing; '
            '(New-Object System.Drawing.Text.InstalledFontCollection).Families '
            '| ForEach-Object { \$_.Name }',
      ], stdoutEncoding: utf8).timeout(const Duration(seconds: 20));
      if (result.exitCode == 0) {
        final families = normalizeFamilies(
          LineSplitter.split(result.stdout as String),
        );
        if (families.isNotEmpty) return families;
      }
    } catch (_) {}

    // Fall back to the font registrations in the registry.
    final reg = '$root\\System32\\reg.exe';
    final lines = <String>[];
    for (final key in const [
      r'HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts',
      r'HKCU\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts',
    ]) {
      try {
        final result = await Process.run(reg, [
          'query',
          key,
        ]).timeout(const Duration(seconds: 10));
        if (result.exitCode == 0) {
          lines.addAll(LineSplitter.split(result.stdout as String));
        }
      } catch (_) {}
    }
    return parseWindowsRegistryFonts(lines.join('\n'));
  }

  /// Parses `fc-list : family` output. Each line lists one face's family
  /// names separated by commas (the first is the primary name); escaped
  /// characters use backslashes.
  static List<String> parseFontconfigFamilies(String output) {
    final names = <String>[];
    for (final line in LineSplitter.split(output)) {
      final primary = line.split(',').first.replaceAll(r'\', '').trim();
      names.add(primary);
    }
    return normalizeFamilies(names);
  }

  static final RegExp _registryLine = RegExp(
    r'^\s*(.+?)\s+REG_(?:SZ|EXPAND_SZ)\s+',
  );
  static final RegExp _fontTypeSuffix = RegExp(
    r'\s*\((?:TrueType|OpenType|Type 1|VGA res|All res)[^)]*\)\s*$',
    caseSensitive: false,
  );
  static final RegExp _styleSuffix = RegExp(
    r'(\s+(Regular|Bold|Italic|Oblique|Light|Thin|Medium|Black|Heavy|'
    r'Semibold|SemiBold|Demibold|ExtraBold|Extrabold|UltraBold|ExtraLight|'
    r'UltraLight|Semilight|SemiLight|Condensed|Cond|Narrow|BoldItalic|'
    r'Bold Italic))+$',
    caseSensitive: false,
  );

  /// Parses `reg query ...\Fonts` output into family names, dropping the
  /// font type and style words (for example "Arial Bold Italic (TrueType)"
  /// becomes "Arial"). Collections such as "Cambria & Cambria Math" yield
  /// each family.
  static List<String> parseWindowsRegistryFonts(String output) {
    final names = <String>[];
    for (final line in LineSplitter.split(output)) {
      final match = _registryLine.firstMatch(line);
      if (match == null) continue;
      final value = match.group(1)!.replaceFirst(_fontTypeSuffix, '');
      for (final part in value.split('&')) {
        names.add(part.trim().replaceFirst(_styleSuffix, '').trim());
      }
    }
    return normalizeFamilies(names);
  }

  /// Trims, drops hidden and empty names, de-duplicates case-insensitively
  /// and sorts alphabetically.
  static List<String> normalizeFamilies(Iterable<String> names) {
    final byKey = <String, String>{};
    for (final raw in names) {
      final name = raw.trim();
      if (name.isEmpty || name.startsWith('.') || name.startsWith('@')) {
        continue;
      }
      byKey.putIfAbsent(name.toLowerCase(), () => name);
    }
    final sorted = byKey.values.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return sorted;
  }
}
