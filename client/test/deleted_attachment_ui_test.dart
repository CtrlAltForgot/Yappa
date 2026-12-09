import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/features/chat/message_list.dart';
import 'package:yappa/models/message_model.dart';

void main() {
  testWidgets('expired image remains visible as an unavailable attachment', (
    tester,
  ) async {
    final now = DateTime.utc(2026, 9, 29);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MessageList(
            messages: [
              ChatMessage(
                id: 'message-1',
                channelId: 'general',
                author: 'Tester',
                authorId: '1',
                authorRole: 'owner',
                content: '',
                sentAt: now,
                updatedAt: null,
                attachments: [
                  ChatAttachment(
                    id: 'attachment-1',
                    serverId: 'server',
                    channelId: 'general',
                    messageId: 'message-1',
                    kind: 'image',
                    name: 'old.png',
                    originalName: 'old.png',
                    storedName: 'old.png',
                    mimeType: 'image/png',
                    sizeBytes: 4,
                    url: '',
                    relativePath: '',
                    createdAt: now,
                    expiresAt: now,
                    deletedAt: now,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );

    expect(find.text('old.png · No longer available'), findsOneWidget);
    expect(find.byIcon(Icons.hide_image_outlined), findsOneWidget);
  });
}
