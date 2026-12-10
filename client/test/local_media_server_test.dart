import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/data/local_media_server.dart';

Future<(int, HttpHeaders, List<int>)> _request(
  Uri uri, {
  String method = 'GET',
  Map<String, String> headers = const {},
}) async {
  final client = HttpClient();
  try {
    final request = await client.openUrl(method, uri);
    headers.forEach(request.headers.set);
    final response = await request.close();
    final body = <int>[];
    await for (final chunk in response) {
      body.addAll(chunk);
    }
    return (response.statusCode, response.headers, body);
  } finally {
    client.close(force: true);
  }
}

void main() {
  final video = Uint8List.fromList(List<int>.generate(1000, (i) => i % 251));

  test('serves the player page and the video with ranges', () async {
    final server = LocalMediaServer();
    final page = await server.publish(video, mimeType: 'video/webm');
    addTearDown(() => server.revoke(page));

    expect(page.host, '127.0.0.1');
    // 24 random bytes, so the address cannot be guessed.
    expect(page.pathSegments.first.length, 32);

    final (status, headers, body) = await _request(page);
    expect(status, 200);
    expect(headers.contentType?.mimeType, 'text/html');
    expect(headers.value('content-security-policy'), contains("'none'"));
    expect(utf8.decode(body), contains('<video src="media"'));

    final media = page.resolve('media');
    final (allStatus, allHeaders, all) = await _request(media);
    expect(allStatus, 200);
    expect(allHeaders.value('content-type'), 'video/webm');
    expect(allHeaders.value('accept-ranges'), 'bytes');
    expect(allHeaders.value('cache-control'), 'no-store');
    expect(all, video);

    final (partStatus, partHeaders, part) = await _request(
      media,
      headers: {'range': 'bytes=10-19'},
    );
    expect(partStatus, 206);
    expect(partHeaders.value('content-range'), 'bytes 10-19/1000');
    expect(part, video.sublist(10, 20));

    final (_, tailHeaders, tail) = await _request(
      media,
      headers: {'range': 'bytes=990-'},
    );
    expect(tailHeaders.value('content-range'), 'bytes 990-999/1000');
    expect(tail, video.sublist(990));

    final (_, _, suffix) = await _request(
      media,
      headers: {'range': 'bytes=-5'},
    );
    expect(suffix, video.sublist(995));

    final (pastStatus, _, _) = await _request(
      media,
      headers: {'range': 'bytes=5000-'},
    );
    expect(pastStatus, 416);

    final (headStatus, headHeaders, headBody) = await _request(
      media,
      method: 'HEAD',
    );
    expect(headStatus, 200);
    expect(headHeaders.contentLength, 1000);
    expect(headBody, isEmpty);
  });

  test('refuses guesses, other hosts and writes', () async {
    final server = LocalMediaServer();
    final page = await server.publish(video, mimeType: 'application/x-evil');
    addTearDown(() => server.revoke(page));
    final media = page.resolve('media');

    // An unknown type is never passed on as it was given.
    final (_, headers, _) = await _request(media);
    expect(headers.value('content-type'), 'video/mp4');

    final guess = page.replace(pathSegments: ['A' * 32, 'media']);
    expect((await _request(guess)).$1, 404);
    expect((await _request(page.replace(path: '/'))).$1, 404);
    expect((await _request(page.resolve('other'))).$1, 404);

    // A web page that reached the port through a DNS name is turned away.
    expect(
      (await _request(
        media,
        headers: {'host': 'evil.example:${page.port}'},
      )).$1,
      403,
    );
    expect((await _request(media, method: 'POST')).$1, 405);
  });

  test(
    'a revoked video is gone and the listener closes with the last',
    () async {
      final server = LocalMediaServer();
      final first = await server.publish(video, mimeType: 'video/mp4');
      final second = await server.publish(video, mimeType: 'video/mp4');
      expect(first.pathSegments.first, isNot(second.pathSegments.first));

      await server.revoke(first);
      expect((await _request(first.resolve('media'))).$1, 404);
      expect((await _request(second.resolve('media'))).$1, 200);

      await server.revoke(second);
      expect(server.publishedCount, 0);
      await expectLater(
        _request(second.resolve('media')),
        throwsA(isA<SocketException>()),
      );

      // It starts again for the next video.
      final third = await server.publish(video, mimeType: 'video/mp4');
      addTearDown(() => server.revoke(third));
      expect((await _request(third.resolve('media'))).$1, 200);
    },
  );

  test('only the player page and its video count as the same player', () {
    final page = Uri.parse('http://127.0.0.1:4000/token/player.html');
    expect(LocalMediaServer.isSamePlayer(page, page.toString()), isTrue);
    expect(
      LocalMediaServer.isSamePlayer(page, 'http://127.0.0.1:4000/token/media'),
      isTrue,
    );
    expect(LocalMediaServer.isSamePlayer(page, 'about:blank'), isTrue);
    expect(
      LocalMediaServer.isSamePlayer(page, 'http://127.0.0.1:4000/other/media'),
      isFalse,
    );
    expect(
      LocalMediaServer.isSamePlayer(page, 'https://example.com/'),
      isFalse,
    );
  });
}
