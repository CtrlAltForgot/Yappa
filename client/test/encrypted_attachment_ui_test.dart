import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:yappa/data/decrypted_attachment_cache.dart';
import 'package:yappa/features/chat/message_list.dart';
import 'package:yappa/models/channel_model.dart';
import 'package:yappa/models/message_model.dart';

void main() {
  ChatAttachment attachmentOf({
    required String letter,
    String kind = 'image',
    String name = 'private.png',
    String mimeType = 'image/png',
    int sizeBytes = 2048,
  }) {
    return ChatAttachment(
      id: 'eatt_${letter * 22}',
      serverId: 'server',
      channelId: _channel.id,
      messageId: 'evt_${letter * 22}',
      kind: kind,
      name: name,
      originalName: name,
      storedName: '',
      mimeType: mimeType,
      sizeBytes: sizeBytes,
      url: '',
      relativePath: '',
      createdAt: DateTime.utc(2026),
      expiresAt: null,
      deletedAt: null,
    );
  }

  Widget chat(
    ChatAttachment attachment, {
    Future<void> Function(ChatAttachment)? onSave,
    Future<void> Function(ChatAttachment, String)? onDecrypt,
  }) {
    return MaterialApp(
      home: Scaffold(
        body: MessageList(
          messages: [
            ChatMessage(
              id: attachment.messageId!,
              channelId: _channel.id,
              author: 'mishka',
              authorId: '1',
              authorRole: 'owner',
              content: '',
              sentAt: DateTime.utc(2026),
              updatedAt: null,
              attachments: [attachment],
            ),
          ],
          currentUserId: '1',
          onEditMessage: (_) {},
          onDeleteMessage: (_) {},
          onDownloadEncryptedAttachment: onSave,
          onPreviewEncryptedAttachment: onDecrypt,
        ),
      ),
    );
  }

  setUp(DecryptedAttachmentCache.instance.clear);

  testWidgets('an encrypted picture previews inline like any other picture', (
    tester,
  ) async {
    final attachment = attachmentOf(letter: 'a');
    ChatAttachment? saved;
    var decrypts = 0;

    await tester.runAsync(() async {
      await tester.pumpWidget(
        chat(
          attachment,
          onSave: (value) async => saved = value,
          onDecrypt: (value, outputPath) async {
            decrypts += 1;
            await File(outputPath).writeAsBytes(_smallPng, flush: true);
          },
        ),
      );
      // The preview decrypts by itself: nobody has to ask for it.
      for (var i = 0; i < 100 && find.byType(Image).evaluate().isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
      }
    });

    expect(decrypts, 1);
    expect(find.byType(Image), findsOneWidget);
    expect(find.byIcon(Icons.lock_rounded), findsNothing);
    expect(find.textContaining('End-to-end encrypted'), findsNothing);
    expect(find.byTooltip('Decrypt local preview'), findsNothing);

    // Right-click offers the same menu as a picture in any other chat.
    for (var round = 0; round < 5; round += 1) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }
    final gesture = await tester.startGesture(
      tester.getCenter(
        find.byKey(ValueKey('image-attachment-${attachment.id}')),
      ),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.text('Delete'), findsOneWidget);
    await tester.tap(find.text('Download File'));
    await tester.pumpAndSettle();
    expect(saved, same(attachment));
  });

  testWidgets('a picture that cannot be decrypted says so and can retry', (
    tester,
  ) async {
    final attachment = attachmentOf(letter: 'f');
    var fail = true;

    await tester.runAsync(() async {
      await tester.pumpWidget(
        chat(
          attachment,
          onDecrypt: (value, outputPath) async {
            if (fail) {
              throw const FileSystemException(
                'Permission denied',
                '/home/mishka/secret/preview.png',
              );
            }
            await File(outputPath).writeAsBytes(_smallPng, flush: true);
          },
        ),
      );
      for (var i = 0; i < 100 && find.text('Retry').evaluate().isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
      }
      expect(find.textContaining('protected local preview'), findsOneWidget);
      expect(find.textContaining('/home/mishka'), findsNothing);

      fail = false;
      await tester.tap(find.text('Retry'));
      for (var i = 0; i < 100 && find.byType(Image).evaluate().isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
      }
    });
    expect(find.byType(Image), findsOneWidget);
  });

  testWidgets('an encrypted file shows the usual file card and saves on tap', (
    tester,
  ) async {
    final attachment = attachmentOf(
      letter: 'g',
      kind: 'file',
      name: 'archive.zip',
      mimeType: 'application/zip',
    );
    ChatAttachment? saved;
    var decrypts = 0;
    await tester.pumpWidget(
      chat(
        attachment,
        onSave: (value) async => saved = value,
        onDecrypt: (value, outputPath) async => decrypts += 1,
      ),
    );
    await tester.pump();

    expect(find.text('archive.zip'), findsOneWidget);
    expect(find.textContaining('File •'), findsOneWidget);
    expect(find.byIcon(Icons.lock_rounded), findsNothing);
    // Only pictures and small text files are decrypted without being asked.
    expect(decrypts, 0);

    await tester.tap(find.text('archive.zip'));
    // Your own messages also take a double click, so a single one waits.
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(saved, same(attachment));
  });

  testWidgets('an encrypted text file previews its text', (tester) async {
    final attachment = attachmentOf(
      letter: 'h',
      kind: 'file',
      name: 'notes.txt',
      mimeType: 'text/plain',
      sizeBytes: 11,
    );
    await tester.runAsync(() async {
      await tester.pumpWidget(
        chat(
          attachment,
          onDecrypt: (value, outputPath) =>
              File(outputPath).writeAsString('hello yappa', flush: true),
        ),
      );
      for (
        var i = 0;
        i < 100 && find.text('hello yappa').evaluate().isEmpty;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
      }
    });
    expect(find.text('hello yappa'), findsOneWidget);
  });

  testWidgets('encrypted attachment failure hides local filesystem details', (
    tester,
  ) async {
    final attachment = attachmentOf(
      letter: 'd',
      kind: 'file',
      name: 'private.bin',
      mimeType: 'application/octet-stream',
      sizeBytes: 64,
    );
    await tester.pumpWidget(
      chat(
        attachment,
        onSave: (_) async {
          throw const FileSystemException(
            'Permission denied',
            '/home/mishka/secret/export.txt',
          );
        },
      ),
    );

    await tester.tap(find.text('private.bin'));
    // Your own messages also take a double click, so a single one waits.
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.textContaining('selected save location'), findsOneWidget);
    expect(find.textContaining('/home/mishka'), findsNothing);
    expect(find.textContaining('export.txt'), findsNothing);
  });

  testWidgets(
    'authenticated reaction chips toggle through the encrypted path',
    (tester) async {
      String? toggled;
      final message = ChatMessage(
        id: 'evt_${'c' * 22}',
        channelId: _channel.id,
        author: 'mishka',
        authorId: '1',
        authorRole: 'owner',
        content: 'hello',
        sentAt: DateTime.utc(2026),
        updatedAt: null,
        reactions: const [
          ChatReaction(emoji: '👍', userIds: ['1', '2']),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MessageList(
              messages: [message],
              currentUserId: '1',
              onToggleReaction: (target, emoji) async {
                expect(target, same(message));
                toggled = emoji;
              },
            ),
          ),
        ),
      );

      expect(find.text('👍 2'), findsOneWidget);
      await tester.tap(find.text('👍 2'));
      await tester.pump();
      expect(toggled, '👍');
    },
  );
}

const _channel = ChatChannel(
  id: 'channel_abcdefghijklmnopqrstuv',
  serverId: 'server',
  name: 'secure',
  type: ChannelType.text,
  encryptionMode: ChannelEncryptionMode.e2ee,
  encryptionVersion: 1,
);

final _smallPng = img.encodePng(img.Image(width: 160, height: 120));
