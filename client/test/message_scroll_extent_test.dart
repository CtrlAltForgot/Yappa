import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/features/chat/message_list.dart';
import 'package:yappa/models/message_model.dart';

void main() {
  testWidgets('mixed-height messages keep a stable scroll extent', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(900, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final messages = List.generate(
      80,
      (index) => ChatMessage(
        id: '$index',
        channelId: 'general',
        author: 'Tester',
        authorId: '1',
        authorRole: 'owner',
        content: index.isEven
            ? 'short $index'
            : 'long $index ${'large variable-height text ' * 75}',
        sentAt: DateTime.utc(2026, 9, 29, 12, index),
        updatedAt: null,
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: MessageList(messages: messages)),
      ),
    );
    final scrollable = find.descendant(
      of: find.byKey(const ValueKey<String>('message-list-scroll')),
      matching: find.byType(Scrollable),
    );
    final position = tester.state<ScrollableState>(scrollable).position;
    final initialExtent = position.maxScrollExtent;
    position.jumpTo(initialExtent / 2);
    await tester.pump();
    final middleExtent = position.maxScrollExtent;
    position.jumpTo(middleExtent);
    await tester.pump();
    final endExtent = position.maxScrollExtent;
    expect(middleExtent, closeTo(initialExtent, 1));
    expect(endExtent, closeTo(initialExtent, 1));
  });
}
