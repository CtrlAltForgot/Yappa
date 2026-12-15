import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app/theme.dart';

/// Event details use a small formatting language, stored as plain text so
/// older clients still show something readable:
///
/// - `**bold**`
/// - `*italic*` or `_italic_`
/// - `[link text](https://example.com)`
/// - bare `https://` links are linked automatically
///
/// Only http, https and mailto links are ever opened; anything else is shown
/// as plain text.
class CalendarRichSegment {
  final String text;
  final bool bold;
  final bool italic;

  /// The link to open, or null for plain text.
  final String? url;

  const CalendarRichSegment(
    this.text, {
    this.bold = false,
    this.italic = false,
    this.url,
  });

  @override
  bool operator ==(Object other) =>
      other is CalendarRichSegment &&
      other.text == text &&
      other.bold == bold &&
      other.italic == italic &&
      other.url == url;

  @override
  int get hashCode => Object.hash(text, bold, italic, url);

  @override
  String toString() =>
      'CalendarRichSegment($text, bold: $bold, italic: $italic, url: $url)';
}

final RegExp _richTokens = RegExp(
  // 1, 2: [label](url)
  r'\[([^\]\n]+)\]\(([^)\s]+)\)'
  // 3: **bold**
  r'|\*\*(?!\s)(.+?)(?<!\s)\*\*'
  // 4: *italic*
  r'|(?<![\w*])\*(?![\s*])(.+?)(?<![\s*])\*(?![\w*])'
  // 5: _italic_
  r'|(?<![\w_])_(?![\s_])(.+?)(?<![\s_])_(?![\w_])'
  // 6: a bare link
  r'|((?:https?://|www\.)[^\s<>\[\]]+)',
);

/// The link to open for [raw], or null when it is not a safe web or mail
/// link. `www.` links get `https://`.
String? safeCalendarLink(String raw) {
  var value = raw.trim();
  if (value.isEmpty) return null;
  if (value.toLowerCase().startsWith('www.')) value = 'https://$value';
  final uri = Uri.tryParse(value);
  if (uri == null) return null;
  final scheme = uri.scheme.toLowerCase();
  if (scheme == 'mailto') return uri.path.contains('@') ? value : null;
  if ((scheme == 'http' || scheme == 'https') && uri.host.isNotEmpty) {
    return value;
  }
  return null;
}

String _trimTrailingPunctuation(String url) {
  var end = url.length;
  while (end > 0 && '.,;:!?\'")'.contains(url[end - 1])) {
    // Keep a closing bracket that belongs to the link, as in Wikipedia URLs.
    if (url[end - 1] == ')' &&
        '('.allMatches(url.substring(0, end)).length >=
            ')'.allMatches(url.substring(0, end)).length) {
      break;
    }
    end -= 1;
  }
  return url.substring(0, end);
}

/// Splits formatted details into styled pieces.
List<CalendarRichSegment> parseCalendarRichText(String source) {
  final segments = <CalendarRichSegment>[];
  _parseInto(segments, source, bold: false, italic: false);
  // Merge neighbours with the same style so callers see tidy runs.
  final merged = <CalendarRichSegment>[];
  for (final segment in segments) {
    if (segment.text.isEmpty) continue;
    final last = merged.isEmpty ? null : merged.last;
    if (last != null &&
        last.url == null &&
        segment.url == null &&
        last.bold == segment.bold &&
        last.italic == segment.italic) {
      merged[merged.length - 1] = CalendarRichSegment(
        last.text + segment.text,
        bold: last.bold,
        italic: last.italic,
      );
    } else {
      merged.add(segment);
    }
  }
  return merged;
}

void _parseInto(
  List<CalendarRichSegment> out,
  String text, {
  required bool bold,
  required bool italic,
}) {
  var cursor = 0;
  for (final match in _richTokens.allMatches(text)) {
    if (match.start < cursor) continue;
    if (match.start > cursor) {
      out.add(
        CalendarRichSegment(
          text.substring(cursor, match.start),
          bold: bold,
          italic: italic,
        ),
      );
    }
    cursor = match.end;
    final label = match.group(1);
    final bare = match.group(6);
    if (label != null) {
      final url = safeCalendarLink(match.group(2)!);
      out.add(
        url == null
            ? CalendarRichSegment(match.group(0)!, bold: bold, italic: italic)
            : CalendarRichSegment(label, bold: bold, italic: italic, url: url),
      );
    } else if (match.group(3) != null) {
      _parseInto(out, match.group(3)!, bold: true, italic: italic);
    } else if (match.group(4) != null || match.group(5) != null) {
      _parseInto(
        out,
        (match.group(4) ?? match.group(5))!,
        bold: bold,
        italic: true,
      );
    } else if (bare != null) {
      final trimmed = _trimTrailingPunctuation(bare);
      final url = safeCalendarLink(trimmed);
      out.add(
        CalendarRichSegment(trimmed, bold: bold, italic: italic, url: url),
      );
      // Punctuation after a link stays as text.
      cursor = match.start + trimmed.length;
    }
  }
  if (cursor < text.length) {
    out.add(
      CalendarRichSegment(text.substring(cursor), bold: bold, italic: italic),
    );
  }
}

/// True when [source] uses any formatting, so the editor can offer a preview.
bool calendarTextHasFormatting(String source) => parseCalendarRichText(
  source,
).any((segment) => segment.bold || segment.italic || segment.url != null);

Future<void> _openExternally(String url) async {
  final uri = Uri.tryParse(url);
  if (uri == null) return;
  await launchUrl(uri, mode: LaunchMode.externalApplication);
}

/// Shows formatted event details with working links.
class CalendarRichText extends StatefulWidget {
  final String text;
  final TextStyle? style;

  /// Opens a link. Defaults to the system browser or mail app.
  final ValueChanged<String>? onOpenLink;

  const CalendarRichText(this.text, {super.key, this.style, this.onOpenLink});

  @override
  State<CalendarRichText> createState() => _CalendarRichTextState();
}

class _CalendarRichTextState extends State<CalendarRichText> {
  final List<TapGestureRecognizer> _recognizers = [];

  void _clearRecognizers() {
    for (final recognizer in _recognizers) {
      recognizer.dispose();
    }
    _recognizers.clear();
  }

  @override
  void dispose() {
    _clearRecognizers();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _clearRecognizers();
    final linkColor = Colors.lightBlueAccent.shade100;
    final spans = <InlineSpan>[];
    for (final segment in parseCalendarRichText(widget.text)) {
      final style = TextStyle(
        fontWeight: segment.bold ? FontWeight.w800 : null,
        fontStyle: segment.italic ? FontStyle.italic : null,
      );
      final url = segment.url;
      if (url == null) {
        spans.add(TextSpan(text: segment.text, style: style));
        continue;
      }
      final recognizer = TapGestureRecognizer()
        ..onTap = () {
          final open = widget.onOpenLink;
          if (open != null) {
            open(url);
          } else {
            _openExternally(url);
          }
        };
      _recognizers.add(recognizer);
      spans.add(
        TextSpan(
          text: segment.text,
          style: style.copyWith(
            color: linkColor,
            decoration: TextDecoration.underline,
            decorationColor: linkColor,
          ),
          recognizer: recognizer,
          mouseCursor: SystemMouseCursors.click,
        ),
      );
    }
    return Text.rich(
      TextSpan(children: spans),
      style:
          widget.style ??
          TextStyle(height: 1.35, color: NewChatColors.foreground),
    );
  }
}
