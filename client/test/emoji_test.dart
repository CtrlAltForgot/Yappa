import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yappa/app/theme.dart';
import 'package:yappa/features/chat/emoji_catalog.dart';
import 'package:yappa/features/chat/message_input.dart';
import 'package:yappa/models/channel_model.dart';

ChatChannel _channel() => const ChatChannel(
  id: '7',
  serverId: 's1',
  name: 'general',
  type: ChannelType.text,
);

Future<void> _loadRealFonts() async {
  Future<ByteData> bytes(String path) async =>
      ByteData.sublistView(await File(path).readAsBytes());
  final inter = FontLoader('YappaInter')
    ..addFont(bytes('assets/fonts/Inter-Regular.ttf'))
    ..addFont(bytes('assets/fonts/Inter-Bold.ttf'));
  await inter.load();
  const emojiFont = '/usr/share/fonts/truetype/noto/NotoColorEmoji.ttf';
  if (File(emojiFont).existsSync()) {
    final loader = FontLoader('Noto Color Emoji')..addFont(bytes(emojiFont));
    await loader.load();
  }
  final flutterRoot = Platform.environment['FLUTTER_ROOT'];
  if (flutterRoot != null) {
    final icons = File(
      '$flutterRoot/bin/cache/artifacts/material_fonts/'
      'MaterialIcons-Regular.otf',
    );
    if (icons.existsSync()) {
      final loader = FontLoader('MaterialIcons')..addFont(bytes(icons.path));
      await loader.load();
    }
  }
}

void main() {
  group('emoji catalog', () {
    test('knows common shortcodes', () {
      expect(emojiForShortcode('sob')?.emoji, '😭');
      expect(emojiForShortcode('SOB')?.emoji, '😭');
      expect(emojiForShortcode('+1')?.emoji, '👍');
      expect(emojiForShortcode('thumbsup')?.emoji, '👍');
      expect(emojiForShortcode('heart')?.emoji, '❤️');
      expect(emojiForShortcode('joy')?.emoji, '😂');
      expect(emojiForShortcode('skull')?.emoji, '💀');
      expect(emojiForShortcode('slight_smile')?.emoji, '🙂');
      expect(emojiForShortcode('not_an_emoji'), isNull);
    });

    test('every shortcode belongs to one emoji', () {
      final seen = <String>{};
      for (final entry in emojiCatalog) {
        expect(entry.shortcodes, isNotEmpty, reason: entry.emoji);
        for (final code in entry.shortcodes) {
          expect(seen.add(code), isTrue, reason: code);
        }
      }
      expect(emojiCatalog.length, greaterThan(1500));
    });

    test('search puts the closest shortcode first', () {
      expect(searchEmojis('sob').first.emoji, '😭');
      expect(searchEmojis('thumbs').map((e) => e.emoji), contains('👍'));
      // Found by a word, not only a shortcode.
      expect(searchEmojis('crying').map((e) => e.emoji), contains('😭'));
      expect(searchEmojis('', limit: 5), isEmpty);
      expect(searchEmojis('smile', limit: 3), hasLength(3));
    });

    test('a shortcode being typed is found only at a word start', () {
      expect(activeShortcodeQuery(':so', 3)?.query, 'so');
      expect(activeShortcodeQuery('hey :so', 7)?.query, 'so');
      expect(activeShortcodeQuery(':s', 2), isNull);
      expect(activeShortcodeQuery('at 10:30', 8), isNull);
      expect(activeShortcodeQuery('https://x', 9), isNull);
      expect(activeShortcodeQuery('', 0), isNull);
    });

    test('a closing colon turns a known shortcode into its emoji', () {
      final edit = convertClosedShortcode('why :sob:', 9)!;
      expect(edit.text, 'why 😭');
      expect(edit.cursor, 'why 😭'.length);
      expect(convertClosedShortcode('why :nope:', 10), isNull);
      expect(convertClosedShortcode('10:30:', 6), isNull);
    });

    test('sending turns any shortcodes left in the text', () {
      expect(replaceShortcodes('ok :sob: :joy:!'), 'ok 😭 😂!');
      expect(replaceShortcodes(':fire::fire:'), '🔥:fire:');
      expect(replaceShortcodes('time 10:30:00'), 'time 10:30:00');
      expect(replaceShortcodes('no :such_thing: here'), 'no :such_thing: here');
    });
  });

  group('message box', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      EmojiRecents.resetForTest();
      await YappaAppearance.load();
    });

    Widget host(Widget child, {String? fontFamily}) {
      var theme = buildYappaTheme();
      if (fontFamily != null) {
        theme = theme.copyWith(
          textTheme: theme.textTheme.apply(fontFamily: fontFamily),
        );
      }
      return MaterialApp(
        theme: theme,
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: SizedBox(width: 700, child: child),
          ),
        ),
      );
    }

    testWidgets('typing :sob: turns into the emoji', (tester) async {
      final sent = <String>[];
      await tester.pumpWidget(
        host(
          MessageInput(
            channel: _channel(),
            onSend: sent.add,
            dragHandlingEnabled: false,
          ),
        ),
      );
      await tester.enterText(find.byType(TextField), 'hi :sob');
      await tester.pump();
      // Suggestions are shown while it is typed.
      expect(find.byKey(const ValueKey('slash-command-panel')), findsOneWidget);
      expect(find.text(':sob:'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'hi :sob:');
      await tester.pump();
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.controller!.text, 'hi 😭');
      expect(find.byKey(const ValueKey('slash-command-panel')), findsNothing);
    });

    testWidgets('Enter takes the highlighted emoji suggestion', (tester) async {
      final sent = <String>[];
      await tester.pumpWidget(
        host(
          MessageInput(
            channel: _channel(),
            onSend: sent.add,
            dragHandlingEnabled: false,
          ),
        ),
      );
      await tester.enterText(find.byType(TextField), 'lol :jo');
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      final controller = tester
          .widget<TextField>(find.byType(TextField))
          .controller!;
      expect(controller.text, 'lol 😂');
      expect(sent, isEmpty);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(sent, ['lol 😂']);
    });

    testWidgets('pasted shortcodes are sent as emojis', (tester) async {
      final sent = <String>[];
      await tester.pumpWidget(
        host(
          MessageInput(
            channel: _channel(),
            onSend: sent.add,
            dragHandlingEnabled: false,
          ),
        ),
      );
      await tester.enterText(find.byType(TextField), 'gg :fire: :+1:');
      await tester.tap(find.byKey(const ValueKey('composer-send')));
      await tester.pump();
      expect(sent, ['gg 🔥 👍']);
    });

    testWidgets('the emoji button opens a picker that inserts emojis', (
      tester,
    ) async {
      final sent = <String>[];
      await tester.pumpWidget(
        host(
          MessageInput(
            channel: _channel(),
            onSend: sent.add,
            dragHandlingEnabled: false,
          ),
        ),
      );
      await tester.enterText(find.byType(TextField), 'nice ');
      await tester.tap(find.byKey(const ValueKey('composer-emoji')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('emoji-picker')), findsOneWidget);

      await tester.enterText(
        find.byKey(const ValueKey('emoji-picker-search')),
        'sob',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('emoji-sob')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('emoji-picker')), findsNothing);
      final controller = tester
          .widget<TextField>(find.byType(TextField))
          .controller!;
      expect(controller.text, 'nice 😭');
      expect(EmojiRecents.current, ['😭']);

      // Tapping outside closes it without picking.
      await tester.tap(find.byKey(const ValueKey('composer-emoji')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('emoji-picker')), findsOneWidget);
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('emoji-picker')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    // Renders preview images for design review. Only runs when asked:
    //   YAPPA_PREVIEW_DIR=/some/dir flutter test test/emoji_test.dart
    final previewDir = Platform.environment['YAPPA_PREVIEW_DIR'];
    testWidgets('renders preview images', (tester) async {
      await tester.runAsync(_loadRealFonts);
      autoUpdateGoldenFiles = true;
      addTearDown(tester.view.reset);
      try {
        tester.view.devicePixelRatio = 2;
        tester.view.physicalSize = const Size(1400, 1100);
        await tester.pumpWidget(
          host(
            MessageInput(
              channel: _channel(),
              onSend: (_) {},
              dragHandlingEnabled: false,
            ),
            fontFamily: 'YappaInter',
          ),
        );
        await tester.tap(find.byKey(const ValueKey('composer-emoji')));
        await tester.pumpAndSettle();
        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile('$previewDir/emoji-picker.png'),
        );
        await tester.tapAt(const Offset(5, 5));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byType(TextField).first,
          'that was so sad :so',
        );
        await tester.pumpAndSettle();
        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile('$previewDir/emoji-shortcode-suggestions.png'),
        );
      } finally {
        autoUpdateGoldenFiles = false;
      }
    }, skip: previewDir == null);
  });
}
