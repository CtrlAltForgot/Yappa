import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/features/chat/message_list.dart';
import 'package:yappa/models/message_model.dart';
import 'package:yappa/shared/network_asset_scope.dart';

// A 1x1 transparent PNG.
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
);

ChatMessage _message({required String kind, required String mimeType}) {
  final now = DateTime.utc(2026, 12, 9);
  return ChatMessage(
    id: 'message-1',
    channelId: 'general',
    author: 'Tester',
    authorId: '1',
    authorRole: 'member',
    content: '',
    sentAt: now,
    updatedAt: null,
    attachments: [
      ChatAttachment(
        id: 'attachment-1',
        serverId: 'server',
        channelId: 'general',
        messageId: 'message-1',
        kind: kind,
        name: 'shared.bin',
        originalName: 'shared.bin',
        storedName: 'shared.bin',
        mimeType: mimeType,
        sizeBytes: 4,
        url: 'https://chat.example/files/shared.bin',
        relativePath: 'shared.bin',
        createdAt: now,
        expiresAt: null,
        deletedAt: null,
      ),
    ],
  );
}

void main() {
  // Image bytes load and decode on real async work, which the fake test
  // clock does not advance on its own.
  Future<void> settleImages(WidgetTester tester) async {
    for (var round = 0; round < 5; round += 1) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }
  }

  Future<void> rightClick(WidgetTester tester, Finder target) async {
    final gesture = await tester.startGesture(
      tester.getCenter(target),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await gesture.up();
    await tester.pumpAndSettle();
  }

  for (final (label, kind, mimeType) in const [
    ('an image', 'image', 'image/png'),
    ('a file', 'file', 'application/pdf'),
  ]) {
    testWidgets('right-clicking $label offers Delete for your own message', (
      tester,
    ) async {
      final deleted = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) =>
              NetworkAssetScope(loader: (url) async => _png, child: child!),
          home: Scaffold(
            body: MessageList(
              messages: [_message(kind: kind, mimeType: mimeType)],
              currentUserId: '1',
              onEditMessage: (_) {},
              onDeleteMessage: (message) => deleted.add(message.id),
            ),
          ),
        ),
      );
      await settleImages(tester);

      final target = kind == 'image'
          ? find.byKey(const ValueKey('image-attachment-attachment-1'))
          : find.text('shared.bin').first;
      await rightClick(tester, target);

      expect(find.text('Download File'), findsOneWidget);
      expect(find.text('Edit'), findsOneWidget);
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(deleted, ['message-1']);
    });

    testWidgets("right-clicking $label on someone else's message only "
        'offers Download', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) =>
              NetworkAssetScope(loader: (url) async => _png, child: child!),
          home: Scaffold(
            body: MessageList(
              messages: [_message(kind: kind, mimeType: mimeType)],
              currentUserId: '2',
              onEditMessage: (_) {},
              onDeleteMessage: (_) {},
            ),
          ),
        ),
      );
      await settleImages(tester);

      final target = kind == 'image'
          ? find.byKey(const ValueKey('image-attachment-attachment-1'))
          : find.text('shared.bin').first;
      await rightClick(tester, target);

      expect(find.text('Download File'), findsOneWidget);
      expect(find.text('Edit'), findsNothing);
      expect(find.text('Delete'), findsNothing);
    });
  }
}
