import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/data/decrypted_attachment_cache.dart';
import 'package:yappa/data/decrypted_attachment_preview.dart';
import 'package:yappa/models/message_model.dart';

ChatAttachment _attachment({String kind = 'image', String url = ''}) {
  return ChatAttachment(
    id: 'eatt_${'a' * 22}',
    serverId: 'server',
    channelId: '1',
    messageId: 'event',
    kind: kind,
    name: kind == 'image' ? 'private.png' : 'private.txt',
    originalName: kind == 'image' ? 'private.png' : 'private.txt',
    storedName: '',
    mimeType: kind == 'image' ? 'image/png' : 'text/plain',
    sizeBytes: 4,
    url: url,
    relativePath: '',
    createdAt: DateTime.utc(2026, 7, 24),
    expiresAt: null,
    deletedAt: null,
  );
}

void main() {
  test('decrypted preview is private and recursively erased', () async {
    final preview = await DecryptedAttachmentPreview.create(_attachment());
    addTearDown(preview.dispose);
    final directoryPath = preview.directory.path;
    await preview.file.writeAsBytes([1, 2, 3, 4], flush: true);
    await preview.protect();

    expect(await preview.file.exists(), true);
    if (Platform.isLinux) {
      final directoryMode = await Process.run('stat', [
        '-c',
        '%a',
        preview.directory.path,
      ]);
      final fileMode = await Process.run('stat', [
        '-c',
        '%a',
        preview.file.path,
      ]);
      expect(directoryMode.stdout.toString().trim(), '700');
      expect(fileMode.stdout.toString().trim(), '600');
    }

    await preview.dispose();
    expect(await Directory(directoryPath).exists(), false);
    await preview.dispose();
  });

  test('preview rejects attachments that are not encrypted', () async {
    await expectLater(
      DecryptedAttachmentPreview.create(
        _attachment(url: 'https://example.test/plain.png'),
      ),
      throwsFormatException,
    );
  });

  test(
    'cache decrypts once, erases the file and keeps bytes in memory',
    () async {
      final cache = DecryptedAttachmentCache();
      final attachment = _attachment();
      var decrypts = 0;
      String? usedPath;
      Future<void> decrypt(ChatAttachment value, String outputPath) async {
        decrypts += 1;
        usedPath = outputPath;
        await File(outputPath).writeAsBytes([1, 2, 3, 4], flush: true);
      }

      expect(cache.peek(attachment), isNull);
      final results = await Future.wait([
        cache.bytesFor(attachment, decrypt),
        cache.bytesFor(attachment, decrypt),
      ]);
      expect(results[0], [1, 2, 3, 4]);
      expect(results[1], [1, 2, 3, 4]);
      expect(await cache.bytesFor(attachment, decrypt), [1, 2, 3, 4]);
      expect(decrypts, 1);
      expect(await File(usedPath!).exists(), isFalse);
      expect(await File(usedPath!).parent.exists(), isFalse);
      expect(cache.peek(attachment), [1, 2, 3, 4]);

      cache.clear();
      expect(cache.peek(attachment), isNull);
    },
  );

  test('a failed decrypt leaves nothing behind and can be retried', () async {
    final cache = DecryptedAttachmentCache();
    final attachment = _attachment();
    String? usedPath;
    await expectLater(
      cache.bytesFor(attachment, (value, outputPath) async {
        usedPath = outputPath;
        await File(outputPath).writeAsBytes([9], flush: true);
        throw const FormatException('bad tag');
      }),
      throwsFormatException,
    );
    expect(await File(usedPath!).parent.exists(), isFalse);
    expect(cache.peek(attachment), isNull);
    expect(
      await cache.bytesFor(attachment, (value, outputPath) async {
        await File(outputPath).writeAsBytes([5], flush: true);
      }),
      [5],
    );
  });

  test(
    'cache forgets the least recently used preview past its limit',
    () async {
      final cache = DecryptedAttachmentCache(maxBytes: 6);
      ChatAttachment named(String letter) =>
          _attachment().copyWith(id: 'eatt_${letter * 22}');
      Future<void> decrypt(ChatAttachment value, String outputPath) =>
          File(outputPath).writeAsBytes([1, 2, 3, 4], flush: true);

      await cache.bytesFor(named('a'), decrypt);
      await cache.bytesFor(named('b'), decrypt);
      expect(cache.peek(named('a')), isNull);
      expect(cache.peek(named('b')), isNotNull);
    },
  );

  test('only modest encrypted pictures and text preview on their own', () {
    expect(DecryptedAttachmentCache.canPreviewImage(_attachment()), isTrue);
    expect(
      DecryptedAttachmentCache.canPreviewImage(
        _attachment().copyWith(
          sizeBytes: DecryptedAttachmentCache.maxImagePreviewBytes + 1,
        ),
      ),
      isFalse,
    );
    expect(
      DecryptedAttachmentCache.canPreviewImage(
        _attachment(url: 'https://example.test/plain.png'),
      ),
      isFalse,
    );
    expect(
      DecryptedAttachmentCache.canPreviewImage(_attachment(kind: 'file')),
      isFalse,
    );
  });
}
