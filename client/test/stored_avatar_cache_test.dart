import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/data/stored_avatar_cache.dart';

void main() {
  late Directory folder;

  setUp(() {
    folder = Directory.systemTemp.createTempSync('yappa-avatar-cache-test-');
  });
  tearDown(() async {
    // Copies are written in the background, and Windows refuses to delete a
    // folder while one of them is still open, so wait for the writes to end.
    for (var attempt = 0; folder.existsSync(); attempt++) {
      try {
        folder.deleteSync(recursive: true);
      } on FileSystemException {
        if (attempt >= 50) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }
  });

  const url = 'https://chat.example/uploads/srv_1/avatars/u7_1_av_abc.gif';

  test('recognizes only stored profile pictures', () {
    expect(StoredAvatarCache.storedName(url), 'u7_1_av_abc.gif');
    expect(StoredAvatarCache.storedServerId(url), 'srv_1');
    expect(
      StoredAvatarCache.storedName('/uploads/srv_1/avatars/u7_1_av_abc.gif'),
      'u7_1_av_abc.gif',
    );
    for (final other in [
      'https://chat.example/uploads/srv_1/branding/icon/a.png',
      'https://chat.example/uploads/srv_1/avatars/',
      'https://chat.example/uploads/srv_1/avatars/a/b.png',
      'https://chat.example/uploads/srv_1/avatars/.hidden',
      'https://example.com/cat.gif',
    ]) {
      expect(StoredAvatarCache.storedName(other), isNull, reason: other);
      expect(StoredAvatarCache.storedServerId(other), isNull, reason: other);
    }
  });

  test('a picture is downloaded once, however many places show it', () async {
    final cache = StoredAvatarCache(directory: () async => folder);
    var downloads = 0;
    Future<Uint8List> download() async {
      downloads += 1;
      await Future<void>.delayed(const Duration(milliseconds: 10));
      return Uint8List.fromList([1, 2, 3]);
    }

    final results = await Future.wait([
      cache.load(url, download),
      cache.load(url, download),
      cache.load(url, download),
    ]);
    final again = await cache.load(url, download);
    expect(downloads, 1);
    expect(results.every((bytes) => identical(bytes, again)), isTrue);
  });

  test('a kept copy survives a restart', () async {
    var downloads = 0;
    Future<Uint8List> download() async {
      downloads += 1;
      return Uint8List.fromList([9, 8, 7]);
    }

    await StoredAvatarCache(directory: () async => folder).load(url, download);
    // The copy is written in the background.
    for (var i = 0; i < 50; i++) {
      if (File('${folder.path}/u7_1_av_abc.gif').existsSync()) break;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    final restarted = StoredAvatarCache(directory: () async => folder);
    expect(await restarted.load(url, download), [9, 8, 7]);
    expect(downloads, 1);
  });

  test('other pictures are fetched every time', () async {
    final cache = StoredAvatarCache(directory: () async => folder);
    var downloads = 0;
    Future<Uint8List> download() async {
      downloads += 1;
      return Uint8List.fromList([downloads]);
    }

    const other = 'https://chat.example/uploads/srv_1/branding/icon/a.png';
    await cache.load(other, download);
    await cache.load(other, download);
    expect(downloads, 2);
    expect(folder.listSync(), isEmpty);
  });

  test('a failed download is not remembered', () async {
    final cache = StoredAvatarCache(directory: () async => folder);
    await expectLater(
      cache.load(url, () async => throw StateError('offline')),
      throwsStateError,
    );
    expect(await cache.load(url, () async => Uint8List.fromList([5])), [5]);
  });

  test('works without a folder and trims the kept copies', () async {
    final noDisk = StoredAvatarCache(directory: () async => null);
    expect(await noDisk.load(url, () async => Uint8List.fromList([4])), [4]);

    final old = File('${folder.path}/old.png')
      ..writeAsBytesSync(List.filled(600, 1));
    old.setLastModifiedSync(DateTime.now().subtract(const Duration(days: 3)));
    File('${folder.path}/new.png').writeAsBytesSync(List.filled(600, 1));
    File('${folder.path}/broken.png.part').writeAsBytesSync([1]);
    final small = StoredAvatarCache(
      directory: () async => folder,
      maxDiskBytes: 1000,
    );
    await small.load(url, () async => Uint8List.fromList([4]));
    for (var i = 0; i < 50; i++) {
      if (!old.existsSync()) break;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(old.existsSync(), isFalse);
    expect(File('${folder.path}/new.png').existsSync(), isTrue);
    expect(File('${folder.path}/broken.png.part').existsSync(), isFalse);
  });
}
