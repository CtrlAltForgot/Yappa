import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/data/local_media_server.dart';
import 'package:yappa/features/chat/attachment_players.dart';
import 'package:yappa/features/chat/message_list.dart';
import 'package:yappa/models/message_model.dart';
import 'package:yappa/shared/network_asset_scope.dart';

ChatAttachment _attachment({
  required String kind,
  required String name,
  required String mimeType,
  int sizeBytes = 4096,
  String url = 'https://example.test/file',
}) {
  return ChatAttachment(
    id: 'attachment-$name',
    serverId: 'server',
    channelId: 'channel',
    messageId: 'message',
    kind: kind,
    name: name,
    originalName: name,
    storedName: name,
    mimeType: mimeType,
    sizeBytes: sizeBytes,
    url: url,
    relativePath: '',
    createdAt: DateTime.utc(2026, 12, 10),
    expiresAt: null,
    deletedAt: null,
  );
}

final _video = _attachment(
  kind: 'video',
  name: 'clip.mp4',
  mimeType: 'video/mp4',
);
final _song = _attachment(
  kind: 'audio',
  name: 'song.mp3',
  mimeType: 'audio/mpeg',
);

void main() {
  test('videos and sounds play inline up to a size, other files never', () {
    expect(InlineMediaLimits.playsInline(_video), isTrue);
    expect(InlineMediaLimits.playsInline(_song), isTrue);
    expect(
      InlineMediaLimits.playsInline(
        _video.copyWith(sizeBytes: InlineMediaLimits.maxVideoBytes + 1),
      ),
      isFalse,
    );
    expect(
      InlineMediaLimits.playsInline(
        _song.copyWith(sizeBytes: InlineMediaLimits.maxAudioBytes + 1),
      ),
      isFalse,
    );
    expect(
      InlineMediaLimits.playsInline(
        _attachment(kind: 'file', name: 'a.zip', mimeType: 'application/zip'),
      ),
      isFalse,
    );
    expect(
      InlineMediaLimits.playsInline(
        _attachment(kind: 'image', name: 'a.png', mimeType: 'image/png'),
      ),
      isFalse,
    );
  });

  Widget chat(List<ChatAttachment> attachments, List<String> fetched) {
    return MaterialApp(
      builder: (context, child) => NetworkAssetScope(
        loader: (url) async {
          fetched.add(url);
          return Uint8List.fromList([1, 2, 3]);
        },
        child: child!,
      ),
      home: Scaffold(
        body: MessageList(
          messages: [
            ChatMessage(
              id: 'message',
              channelId: 'channel',
              author: 'Ajax',
              authorId: '2',
              authorRole: 'member',
              content: '',
              sentAt: DateTime.utc(2026, 12, 10),
              updatedAt: null,
              attachments: attachments,
            ),
          ],
          currentUserId: '1',
        ),
      ),
    );
  }

  testWidgets('a video and a sound get a player in the chat, a zip does not', (
    tester,
  ) async {
    final fetched = <String>[];
    await tester.pumpWidget(
      chat([
        _video,
        _song,
        _attachment(kind: 'file', name: 'a.zip', mimeType: 'application/zip'),
      ], fetched),
    );
    await tester.pump();

    expect(find.byType(VideoAttachmentPlayer), findsOneWidget);
    expect(find.byType(AudioAttachmentPlayer), findsOneWidget);
    expect(find.byTooltip('Play video'), findsOneWidget);
    expect(find.byTooltip('Play'), findsOneWidget);
    // The file cards stay, so the name, size and download are still there.
    expect(find.text('clip.mp4'), findsOneWidget);
    expect(find.text('song.mp3'), findsOneWidget);
    expect(find.text('a.zip'), findsOneWidget);
    // Nothing is downloaded until someone presses play.
    expect(fetched, isEmpty);
  });

  testWidgets(
    'a video in an encrypted chat without a key keeps its card only',
    (tester) async {
      await tester.pumpWidget(chat([_video.copyWith(url: '')], []));
      await tester.pump();
      expect(find.text('clip.mp4'), findsOneWidget);
      expect(find.byType(VideoAttachmentPlayer), findsNothing);
    },
  );

  testWidgets('pressing play fetches the sound once and reports a failure', (
    tester,
  ) async {
    var loads = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AudioAttachmentPlayer(
            attachment: _song,
            loadBytes: () async {
              loads += 1;
              throw Exception('offline');
            },
          ),
        ),
      ),
    );
    expect(loads, 0);
    await tester.tap(find.byTooltip('Play'));
    await tester.pumpAndSettle();
    expect(loads, 1);
    expect(find.textContaining('Could not load this file'), findsOneWidget);
  });

  testWidgets('a video that cannot start says so and stops being served', (
    tester,
  ) async {
    var loads = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VideoAttachmentPlayer(
            attachment: _video,
            loadBytes: () async {
              loads += 1;
              return Uint8List.fromList([1, 2, 3]);
            },
          ),
        ),
      ),
    );
    expect(loads, 0);
    // The test host has no web view, so the player cannot open.
    await tester.runAsync(() async {
      await tester.tap(find.byTooltip('Play video'));
      for (var i = 0; i < 100; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
        if (find.byTooltip('Try again').evaluate().isNotEmpty) break;
      }
    });
    expect(loads, 1);
    expect(find.textContaining('could not be played'), findsOneWidget);
    expect(LocalMediaServer.instance.publishedCount, 0);
  });
}
