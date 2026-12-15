import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

part 'emoji_data.dart';

/// The groups the emoji picker shows, in order.
enum EmojiCategory {
  smileys('Smileys & Emotion'),
  people('People & Body'),
  nature('Animals & Nature'),
  food('Food & Drink'),
  activities('Activities'),
  travel('Travel & Places'),
  objects('Objects'),
  symbols('Symbols'),
  flags('Flags');

  final String label;

  const EmojiCategory(this.label);
}

/// One emoji with the `:shortcodes:` that type it and the words it can be
/// searched by.
class EmojiEntry {
  final String emoji;

  /// Names typed between colons, such as `sob` for 😭. The first is the main
  /// one shown in the picker.
  final List<String> shortcodes;

  /// Its plain name, such as "loudly crying face".
  final String name;

  /// A few related words, lower case.
  final String tags;

  final EmojiCategory category;

  const EmojiEntry(
    this.emoji,
    this.shortcodes,
    this.name,
    this.tags,
    this.category,
  );

  String get shortcode => shortcodes.isEmpty ? '' : shortcodes.first;

  /// Its name and related words, searched together.
  String get keywords => tags.isEmpty ? name : '$name $tags';
}

/// Every emoji Yappa offers, in picker order.
const List<EmojiEntry> emojiCatalog = _emojiEntries;

Map<String, EmojiEntry>? _byShortcode;
Map<String, EmojiEntry>? _byEmoji;

/// The emoji typed by `:code:`, or null when there is none.
EmojiEntry? emojiForShortcode(String code) {
  final map = _byShortcode ??= {
    for (final entry in emojiCatalog)
      for (final shortcode in entry.shortcodes) shortcode: entry,
  };
  return map[code.toLowerCase()];
}

/// The catalog entry for an emoji character, if Yappa knows it.
EmojiEntry? emojiEntryFor(String emoji) {
  final map = _byEmoji ??= {
    for (final entry in emojiCatalog) entry.emoji: entry,
  };
  return map[emoji];
}

/// Emojis that match [query], best match first. Shortcodes that start with
/// the query come before ones that only contain it, then matching words.
List<EmojiEntry> searchEmojis(String query, {int? limit}) {
  final wanted = query.trim().toLowerCase().replaceAll(' ', '_');
  if (wanted.isEmpty) return const [];
  final words = wanted.replaceAll('_', ' ');

  final buckets = List.generate(5, (_) => <EmojiEntry>[]);
  for (final entry in emojiCatalog) {
    var rank = -1;
    for (final code in entry.shortcodes) {
      if (code == wanted) {
        rank = 0;
        break;
      }
      if (code.startsWith(wanted)) {
        rank = rank == -1 || rank > 1 ? 1 : rank;
      } else if (code.contains('_$wanted')) {
        rank = rank == -1 || rank > 2 ? 2 : rank;
      } else if (code.contains(wanted)) {
        rank = rank == -1 || rank > 3 ? 3 : rank;
      }
    }
    if (rank == -1 &&
        (entry.keywords.startsWith(words) ||
            entry.keywords.contains(' $words'))) {
      rank = 4;
    }
    if (rank != -1) buckets[rank].add(entry);
  }

  final results = [for (final bucket in buckets) ...bucket];
  if (limit != null && results.length > limit) {
    return results.sublist(0, limit);
  }
  return results;
}

final RegExp _shortcodeChars = RegExp(r'^[a-z0-9_+\-]+$', caseSensitive: false);

/// Whether a `:` at [index] in [text] can open a shortcode: it starts the
/// text or follows a space or an opening bracket, so times like 10:30 and
/// links are left alone.
bool _opensShortcode(String text, int index) {
  if (index == 0) return true;
  final before = text[index - 1];
  return before.trim().isEmpty || before == '(' || before == '[';
}

/// A `:partial` shortcode being typed just before the cursor.
class ShortcodeQuery {
  /// Where the opening colon is.
  final int start;

  /// Where the cursor is; the query runs up to here.
  final int end;

  /// What is typed after the colon, such as `so` in `:so`.
  final String query;

  const ShortcodeQuery({
    required this.start,
    required this.end,
    required this.query,
  });
}

/// Finds a shortcode being typed just before [cursor], such as `:so`, so
/// matching emojis can be suggested. Needs two characters after the colon,
/// so a plain smiley like `:D` does not open suggestions.
ShortcodeQuery? activeShortcodeQuery(String text, int cursor) {
  if (cursor < 1 || cursor > text.length) return null;
  final colon = text.lastIndexOf(':', cursor - 1);
  if (colon < 0) return null;
  final query = text.substring(colon + 1, cursor);
  if (query.length < 2 || !_shortcodeChars.hasMatch(query)) return null;
  if (!_opensShortcode(text, colon)) return null;
  return ShortcodeQuery(start: colon, end: cursor, query: query);
}

/// Text after a change, and where the cursor goes.
class EmojiTextEdit {
  final String text;
  final int cursor;

  const EmojiTextEdit(this.text, this.cursor);
}

/// Puts [emoji] in place of the shortcode [query] in [text].
EmojiTextEdit completeShortcode(
  String text,
  ShortcodeQuery query,
  String emoji,
) {
  // A closing colon typed already belongs to the shortcode too.
  var end = query.end;
  if (end < text.length && text[end] == ':') end += 1;
  final next = text.replaceRange(query.start, end, emoji);
  return EmojiTextEdit(next, query.start + emoji.length);
}

/// Turns a finished `:code:` right before [cursor] into its emoji, as the
/// closing colon is typed. Null when there is nothing to turn.
EmojiTextEdit? convertClosedShortcode(String text, int cursor) {
  if (cursor < 3 || cursor > text.length || text[cursor - 1] != ':') {
    return null;
  }
  final open = text.lastIndexOf(':', cursor - 2);
  if (open < 0) return null;
  final code = text.substring(open + 1, cursor - 1);
  if (code.isEmpty || !_shortcodeChars.hasMatch(code)) return null;
  if (!_opensShortcode(text, open)) return null;
  final entry = emojiForShortcode(code);
  if (entry == null) return null;
  final next = text.replaceRange(open, cursor, entry.emoji);
  return EmojiTextEdit(next, open + entry.emoji.length);
}

/// Turns a `:shortcode:` into its emoji as its closing colon is typed.
class ShortcodeEmojiFormatter extends TextInputFormatter {
  const ShortcodeEmojiFormatter();

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final selection = newValue.selection;
    if (!selection.isValid ||
        !selection.isCollapsed ||
        newValue.composing.isValid ||
        newValue.text.length != oldValue.text.length + 1) {
      return newValue;
    }
    final converted = convertClosedShortcode(
      newValue.text,
      selection.baseOffset,
    );
    if (converted == null) return newValue;
    return TextEditingValue(
      text: converted.text,
      selection: TextSelection.collapsed(offset: converted.cursor),
    );
  }
}

final RegExp _anyShortcode = RegExp(r':([a-z0-9_+\-]+):', caseSensitive: false);

/// Turns every known `:code:` in [text] into its emoji, for text that was
/// pasted or sent before it was turned while typing.
String replaceShortcodes(String text) {
  if (!text.contains(':')) return text;
  final buffer = StringBuffer();
  var last = 0;
  var searchFrom = 0;
  while (true) {
    final match = _anyShortcode.firstMatch(text.substring(searchFrom));
    if (match == null) break;
    final start = searchFrom + match.start;
    final end = searchFrom + match.end;
    final entry = emojiForShortcode(match.group(1)!);
    if (entry != null && start >= last && _opensShortcode(text, start)) {
      buffer
        ..write(text.substring(last, start))
        ..write(entry.emoji);
      last = end;
      searchFrom = end;
    } else {
      // The closing colon may open the next shortcode.
      searchFrom = end - 1;
    }
  }
  if (last == 0) return text;
  buffer.write(text.substring(last));
  return buffer.toString();
}

/// Emojis this computer picked lately, newest first. Kept on this computer
/// only, like other picker state.
class EmojiRecents {
  static const String _key = 'yappa_recent_emojis';
  static const int maxCount = 24;

  static List<String> _cache = const [];
  static bool _loaded = false;

  static List<String> get current => _cache;

  static Future<List<String>> load() async {
    if (_loaded) return _cache;
    try {
      final prefs = await SharedPreferences.getInstance();
      _cache = List.unmodifiable(prefs.getStringList(_key) ?? const []);
    } catch (_) {
      _cache = const [];
    }
    _loaded = true;
    return _cache;
  }

  static Future<void> record(String emoji) async {
    final next = [emoji, ..._cache.where((item) => item != emoji)];
    _cache = List.unmodifiable(next.take(maxCount));
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_key, _cache);
    } catch (_) {}
  }

  /// Forgets the cached list, for tests.
  static void resetForTest() {
    _cache = const [];
    _loaded = false;
  }
}
