import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:yappa/data/web_drop.dart';

void main() {
  test('only distinct web addresses are taken from a drop', () {
    final links = WebLinkDrops.parseLinks([
      'https://example.com/a.png\r\nhttps://example.com/a.png\r\n',
      'file:///home/me/cat.png',
      'javascript:alert(1)',
      'not a link',
      'http://example.org/b.gif',
    ]);
    expect(links.map((link) => link.toString()), [
      'https://example.com/a.png',
      'http://example.org/b.gif',
    ]);
    expect(
      WebLinkDrops.parseLinks(
        List.generate(30, (i) => 'https://example.com/$i.png'),
      ),
      hasLength(10),
    );
  });

  test('a dropped picture is downloaded under a tidy name', () async {
    final client = MockClient((request) async {
      expect(request.method, 'GET');
      expect(
        request.url.toString(),
        'https://example.com/pics/My%20Cat.jpeg?w=9',
      );
      return http.Response.bytes(
        [1, 2, 3, 4],
        200,
        headers: {'content-type': 'image/jpeg; charset=binary'},
      );
    });
    final file = await fetchDroppedWebPicture(
      Uri.parse('https://example.com/pics/My%20Cat.jpeg?w=9'),
      client: client,
    );
    addTearDown(() => file.parent.delete(recursive: true));
    expect(file.uri.pathSegments.last, 'My Cat.jpg');
    expect(await file.readAsBytes(), [1, 2, 3, 4]);
  });

  test('a name that could escape the folder is replaced', () async {
    final client = MockClient(
      (request) async =>
          http.Response.bytes([1], 200, headers: {'content-type': 'image/png'}),
    );
    final file = await fetchDroppedWebPicture(
      Uri.parse('https://example.com/a/..%2F..%2Fevil'),
      client: client,
    );
    addTearDown(() => file.parent.delete(recursive: true));
    expect(file.uri.pathSegments.last, 'picture.png');
    expect(file.parent.path, startsWith(Directory.systemTemp.path));
  });

  Future<String> failure(MockClient client) async {
    try {
      final file = await fetchDroppedWebPicture(
        Uri.parse('https://example.com/x'),
        client: client,
        timeout: const Duration(milliseconds: 200),
      );
      await file.parent.delete(recursive: true);
      return 'no failure';
    } on WebDropException catch (error) {
      return error.message;
    }
  }

  test(
    'pages, errors, oversized and unreachable pictures are refused',
    () async {
      final before = Directory.systemTemp
          .listSync()
          .where((entry) => entry.path.contains('yappa-web-drop-'))
          .length;

      expect(
        await failure(
          MockClient(
            (request) async => http.Response(
              '<html></html>',
              200,
              headers: {'content-type': 'text/html'},
            ),
          ),
        ),
        contains('not a picture'),
      );
      expect(
        await failure(
          MockClient(
            (request) async => http.Response(
              '<svg/>',
              200,
              headers: {'content-type': 'image/svg+xml'},
            ),
          ),
        ),
        contains('not a picture'),
      );
      expect(
        await failure(MockClient((request) async => http.Response('', 403))),
        contains('would not hand over'),
      );
      expect(
        await failure(
          MockClient.streaming((request, body) async {
            final chunk = Uint8List(1024 * 1024);
            return http.StreamedResponse(
              Stream.fromIterable(List.filled(26, chunk)),
              200,
              headers: {'content-type': 'image/png'},
            );
          }),
        ),
        contains('too large'),
      );
      expect(
        await failure(
          MockClient((request) async => throw const SocketException('down')),
        ),
        contains('Could not download'),
      );
      expect(
        await failure(
          MockClient((request) => Completer<http.Response>().future),
        ),
        contains('Could not download'),
      );

      // No half-downloaded picture is left behind.
      final after = Directory.systemTemp
          .listSync()
          .where((entry) => entry.path.contains('yappa-web-drop-'))
          .length;
      expect(after, before);
    },
  );
}
