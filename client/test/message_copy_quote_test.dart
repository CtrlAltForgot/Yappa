import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/features/chat/message_input.dart';
import 'package:yappa/features/chat/message_list.dart';
import 'package:yappa/models/channel_model.dart';
import 'package:yappa/models/message_model.dart';

ChatMessage _message(String content, {String authorId = '2'}) => ChatMessage(
  id: 'message-1',
  channelId: 'general',
  author: 'Ajax',
  authorId: authorId,
  authorRole: 'member',
  content: content,
  sentAt: DateTime.utc(2026, 12, 15, 4),
  updatedAt: null,
);

void main() {
  late List<String> clipboard;

  setUp(() {
    clipboard = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            clipboard.add((call.arguments as Map)['text'] as String);
          }
          return null;
        });
  });

  Future<void> rightClick(WidgetTester tester, Finder target) async {
    final gesture = await tester.startGesture(
      tester.getCenter(target),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await gesture.up();
    await tester.pumpAndSettle();
  }

  Widget host(ChatMessage message, {ValueChanged<ChatMessage>? onQuote}) =>
      MaterialApp(
        home: Scaffold(
          body: MessageList(
            messages: [message],
            currentUserId: '1',
            onEditMessage: (_) {},
            onDeleteMessage: (_) {},
            onQuoteMessage: onQuote,
          ),
        ),
      );

  testWidgets("someone else's message offers Copy Text and Quote", (
    tester,
  ) async {
    final quoted = <String>[];
    await tester.pumpWidget(
      host(
        _message('my mic is still laggy'),
        onQuote: (m) => quoted.add(m.content),
      ),
    );

    await rightClick(tester, find.text('my mic is still laggy'));
    expect(find.text('Copy Text'), findsOneWidget);
    expect(find.text('Quote'), findsOneWidget);
    expect(find.text('Edit'), findsNothing);
    expect(find.text('Delete'), findsNothing);

    await tester.tap(find.text('Copy Text'));
    await tester.pumpAndSettle();
    expect(clipboard, ['my mic is still laggy']);

    await rightClick(tester, find.text('my mic is still laggy'));
    await tester.tap(find.text('Quote'));
    await tester.pumpAndSettle();
    expect(quoted, ['my mic is still laggy']);
  });

  testWidgets('your own message keeps Edit and Delete beside Copy Text', (
    tester,
  ) async {
    await tester.pumpWidget(host(_message('hello', authorId: '1')));
    await rightClick(tester, find.text('hello'));
    expect(find.text('Copy Text'), findsOneWidget);
    expect(find.text('Edit'), findsOneWidget);
    expect(find.text('Delete'), findsOneWidget);
    // No Quote without a message box to quote into.
    expect(find.text('Quote'), findsNothing);
  });

  testWidgets('message text can be selected', (tester) async {
    await tester.pumpWidget(host(_message('select me')));
    expect(
      find.ancestor(
        of: find.text('select me'),
        matching: find.byType(SelectionArea),
      ),
      findsOneWidget,
    );
  });

  testWidgets('"> " lines show as a quote block', (tester) async {
    await tester.pumpWidget(host(_message('> laggy mic\nsame here')));
    expect(find.byKey(const ValueKey('message-quote')), findsOneWidget);
    expect(find.text('laggy mic'), findsOneWidget);
    expect(find.text('same here'), findsOneWidget);
  });

  test('quoteMessageText prefixes every line', () {
    expect(quoteMessageText('one\n\ntwo\n'), '> one\n>\n> two');
  });

  test('splitMessageQuotes separates quoted and plain runs', () {
    final blocks = splitMessageQuotes('> a\n>b\nreply');
    expect(blocks.map((b) => (b.isQuote, b.text)).toList(), [
      (true, 'a\nb'),
      (false, 'reply'),
    ]);
  });

  testWidgets('Quote puts the quote on its own lines in the message box', (
    tester,
  ) async {
    final key = GlobalKey<MessageInputState>();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MessageInput(
            key: key,
            channel: ChatChannel(
              id: '7',
              serverId: 's1',
              name: 'general',
              type: ChannelType.text,
            ),
            onSend: (_) {},
            dragHandlingEnabled: false,
          ),
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), 'look:');
    key.currentState!.insertQuote(quoteMessageText('laggy\nmic'));
    await tester.pump();
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller!.text, 'look:\n> laggy\n> mic\n');
    expect(
      field.controller!.selection.baseOffset,
      field.controller!.text.length,
    );
  });
}
