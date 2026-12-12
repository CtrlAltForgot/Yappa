import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/data/attachment_links.dart';
import 'package:yappa/models/message_model.dart';

String _link(String id, int expires, {String tag = 'old'}) =>
    'http://node.test/api/attachments/$id/content'
    '?user=3&expires=$expires&signature=${tag.padRight(43, 'x')}';

ChatAttachment _attachment(String id, String url) => ChatAttachment(
  id: id,
  serverId: 's',
  channelId: '7',
  messageId: null,
  kind: 'image',
  name: 'pic.png',
  originalName: 'pic.png',
  storedName: '',
  mimeType: 'image/png',
  sizeBytes: 10,
  url: url,
  relativePath: '',
  createdAt: DateTime.utc(2026),
  expiresAt: null,
  deletedAt: null,
);

ChatMessage _message(int id, {String? attachmentUrl}) => ChatMessage(
  id: '$id',
  channelId: '7',
  author: 'a',
  authorId: '3',
  authorRole: 'member',
  content: 'm$id',
  sentAt: DateTime.utc(2026, 1, 1).add(Duration(minutes: id)),
  updatedAt: null,
  attachments: attachmentUrl == null
      ? const []
      : [_attachment('a$id', attachmentUrl)],
);

/// A channel on a fake server that pages exactly like the real one.
class _FakeChannel {
  _FakeChannel(this.ids, this.withPictures);

  final List<int> ids;
  final Set<int> withPictures;
  int requests = 0;

  ChatMessage _fresh(int id) => _message(
    id,
    attachmentUrl: withPictures.contains(id)
        ? _link('a$id', 9999999999, tag: 'new')
        : null,
  );

  Future<String> cursor({
    required String messageId,
    required String direction,
  }) async {
    requests++;
    final id = int.parse(messageId);
    if (!ids.contains(id)) throw StateError('anchor $id gone');
    return '$direction:$id';
  }

  Future<MessageHistoryPage> page({String? cursor, required int limit}) async {
    requests++;
    List<int> rows;
    String direction;
    if (cursor == null) {
      direction = 'before';
      rows = ids.reversed.take(limit + 1).toList();
    } else {
      final parts = cursor.split(':');
      direction = parts[0];
      final anchor = int.parse(parts[1]);
      rows = direction == 'before'
          ? ids
                .where((id) => id < anchor)
                .toList()
                .reversed
                .take(limit + 1)
                .toList()
          : ids.where((id) => id > anchor).take(limit + 1).toList();
    }
    final hasMore = rows.length > limit;
    if (hasMore) rows.removeLast();
    if (direction == 'before') rows = rows.reversed.toList();
    return MessageHistoryPage(
      messages: rows.map(_fresh).toList(),
      direction: direction,
      hasMore: hasMore,
      nextCursor: hasMore
          ? '$direction:${direction == 'before' ? rows.first : rows.last}'
          : null,
      forwardCursor: null,
      backwardCursor: null,
    );
  }
}

void main() {
  group('AttachmentLinks', () {
    test('reads the attachment id and expiry of a signed link', () {
      final url = _link('42', 1800000000);
      expect(AttachmentLinks.attachmentIdOf(url), '42');
      expect(
        AttachmentLinks.expiresAt(url),
        DateTime.fromMillisecondsSinceEpoch(1800000000000, isUtc: true),
      );
      expect(
        AttachmentLinks.attachmentIdOf(
          'http://node.test/uploads/s/avatars/x.png',
        ),
        isNull,
      );
    });

    test('spots links that expired or are about to', () {
      final now = DateTime.utc(2026, 12, 12, 3);
      final seconds = now.millisecondsSinceEpoch ~/ 1000;
      final stale = [_message(1, attachmentUrl: _link('1', seconds + 30))];
      final fine = [_message(1, attachmentUrl: _link('1', seconds + 600))];
      expect(AttachmentLinks.anyExpiring(stale, now: now), isTrue);
      expect(AttachmentLinks.anyExpiring(fine, now: now), isFalse);
      expect(AttachmentLinks.anyExpiring([_message(2)], now: now), isFalse);
    });
  });

  group('fetchFreshAttachments', () {
    Future<Map<String, List<ChatAttachment>>> run(
      _FakeChannel server,
      List<ChatMessage> cached,
    ) => fetchFreshAttachments(
      cached: cached,
      fetchPage: server.page,
      createCursor: server.cursor,
    );

    test('renews every picture in a cached window, oldest included', () async {
      final ids = List<int>.generate(300, (i) => i + 1);
      final pictures = {120, 150, 260, 299};
      final server = _FakeChannel(ids, pictures);
      final cached = [
        for (final id in ids.where((id) => id >= 100))
          _message(
            id,
            attachmentUrl: pictures.contains(id) ? _link('a$id', 1) : null,
          ),
      ];

      final fresh = await run(server, cached);

      expect(fresh.keys.toSet(), {'120', '150', '260', '299'});
      for (final attachments in fresh.values) {
        expect(attachments.single.url, contains('signature=new'));
      }
      expect(server.requests, lessThan(8));
    });

    test('handles the very first and the very last message', () async {
      final server = _FakeChannel([1, 2, 3], {1, 3});
      final cached = [
        _message(1, attachmentUrl: _link('a1', 1)),
        _message(2),
        _message(3, attachmentUrl: _link('a3', 1)),
      ];
      final fresh = await run(server, cached);
      expect(fresh.keys.toSet(), {'1', '3'});
    });

    test('handles a lone cached picture message', () async {
      final server = _FakeChannel([1, 2, 3], {2});
      final fresh = await run(server, [
        _message(2, attachmentUrl: _link('a2', 1)),
      ]);
      expect(fresh.keys.toSet(), {'2'});
    });

    test('a picture as the newest kept message', () async {
      final server = _FakeChannel([1, 2, 3, 4], {4});
      final fresh = await run(server, [
        _message(3),
        _message(4, attachmentUrl: _link('a4', 1)),
      ]);
      expect(fresh.keys.toSet(), {'4'});
    });

    test('ignores unsent messages and does nothing without pictures', () async {
      final server = _FakeChannel([1, 2], {});
      final fresh = await run(server, [_message(1), _message(2)]);
      expect(fresh, isEmpty);
      expect(server.requests, 0);
    });
  });

  test('AttachmentBytesCache drops the least recently used first', () {
    final cache = AttachmentBytesCache(maxBytes: 10, maxEntry: 10);
    cache.put('a', Uint8List(4));
    cache.put('b', Uint8List(4));
    expect(cache.get('a'), isNotNull);
    cache.put('c', Uint8List(4));
    expect(cache.get('b'), isNull);
    expect(cache.get('a'), isNotNull);
    expect(cache.get('c'), isNotNull);
    cache.put('huge', Uint8List(11));
    expect(cache.get('huge'), isNull);
  });
}
