import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/features/chat/message_list.dart';
import 'package:yappa/models/message_model.dart';

ChatMessage _message(
  String id, {
  MessageDeliveryState state = MessageDeliveryState.sent,
  bool canDiscard = false,
}) => ChatMessage(
  id: id,
  channelId: 'general',
  author: 'ajax',
  authorId: '1',
  authorRole: 'member',
  content: 'text of $id',
  sentAt: DateTime.utc(2026, 12, 10, 2, 0),
  updatedAt: null,
  deliveryState: state,
  canDiscard: canDiscard,
);

double _opacityOf(WidgetTester tester, String id) => tester
    .widget<AnimatedOpacity>(
      find.byKey(ValueKey<String>('message-delivery-$id')),
    )
    .opacity;

void main() {
  testWidgets('a message on its way is shown greyed, then normal once sent', (
    tester,
  ) async {
    Widget list(MessageDeliveryState state) => MaterialApp(
      home: Scaffold(
        body: MessageList(
          currentUserId: '1',
          messages: [
            _message('confirmed'),
            _message('mine', state: state),
          ],
        ),
      ),
    );

    await tester.pumpWidget(list(MessageDeliveryState.sending));
    expect(find.text('text of mine'), findsOneWidget);
    expect(_opacityOf(tester, 'mine'), lessThan(1));
    expect(_opacityOf(tester, 'confirmed'), 1);
    expect(find.text('Not sent'), findsNothing);

    await tester.pumpWidget(list(MessageDeliveryState.sent));
    await tester.pumpAndSettle();
    expect(_opacityOf(tester, 'mine'), 1);
  });

  testWidgets('a failed message offers Retry, and Delete only when allowed', (
    tester,
  ) async {
    final retried = <String>[];
    final discarded = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MessageList(
            currentUserId: '1',
            onRetryUnsentMessage: (message) => retried.add(message.id),
            onDiscardUnsentMessage: (message) => discarded.add(message.id),
            onEditMessage: (_) {},
            onDeleteMessage: (_) {},
            messages: [
              _message(
                'neverleft',
                state: MessageDeliveryState.failed,
                canDiscard: true,
              ),
              _message('encrypted', state: MessageDeliveryState.failed),
            ],
          ),
        ),
      ),
    );

    expect(find.text('Not sent'), findsNWidgets(2));
    expect(
      find.byKey(const ValueKey<String>('unsent-delete-neverleft')),
      findsOneWidget,
    );
    // Its encrypted form may already be on the server, so it can only be
    // tried again.
    expect(
      find.byKey(const ValueKey<String>('unsent-delete-encrypted')),
      findsNothing,
    );

    await tester.tap(
      find.byKey(const ValueKey<String>('unsent-retry-encrypted')),
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('unsent-delete-neverleft')),
    );
    expect(retried, ['encrypted']);
    expect(discarded, ['neverleft']);
  });
}
