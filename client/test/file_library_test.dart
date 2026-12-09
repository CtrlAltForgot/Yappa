import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:yappa/data/api_client.dart';
import 'package:yappa/models/channel_layout_model.dart';
import 'package:yappa/models/file_library_model.dart';

const _base = 'http://127.0.0.1:4100';

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

void main() {
  test('storage limits can be typed in MB or GB', () {
    const gib = 1024 * 1024 * 1024;
    expect(SizeUnit.forBytes(10 * gib), SizeUnit.gb);
    expect(SizeUnit.forBytes(512 * 1024 * 1024), SizeUnit.mb);
    expect(SizeUnit.forBytes(1536 * 1024 * 1024), SizeUnit.mb);
    expect(SizeUnit.gb.format(10 * gib), '10');
    expect(SizeUnit.mb.format(gib), '1024');
    expect(SizeUnit.gb.format(512 * 1024 * 1024), '0.5');
    expect(SizeUnit.mb.toBytes(512), 512 * 1024 * 1024);
    expect(SizeUnit.gb.toBytes(1.5), 1536 * 1024 * 1024);
  });

  test('files is a known sidebar app with its own title', () {
    expect(ServerAppIds.all, contains(ServerAppIds.files));
    expect(ServerAppIds.title(ServerAppIds.files), 'Files');
  });

  test('reads what this account may do with shared files', () async {
    final api = ApiClient(
      clientFactory: (_) => MockClient((request) async {
        expect(request.url.path, '/api/files');
        expect(request.headers['authorization'], 'Bearer t');
        return _json({
          'ok': true,
          'library': {
            'enabled': true,
            'canView': true,
            'canUpload': false,
            'canManage': false,
            'usedBytes': 2048,
            'maxTotalBytes': 4096,
            'maxFileBytes': 1024,
          },
        });
      }),
    );
    final library = await api.fetchFileLibrary(baseUrl: _base, token: 't');
    expect(library.canView, isTrue);
    expect(library.canUpload, isFalse);
    expect(library.freeBytes, 2048);
    expect(library.viewRoles, isEmpty);

    expect(ServerFileLibrary.unavailable.canView, isFalse);
  });

  test('lists a folder with its trail', () async {
    final api = ApiClient(
      clientFactory: (_) => MockClient((request) async {
        expect(request.url.path, '/api/files/list');
        expect(request.url.queryParameters['folderId'], '7');
        return _json({
          'ok': true,
          'folderId': '7',
          'trail': [
            {'id': '3', 'name': 'Docs'},
            {'id': '7', 'name': 'Inner'},
          ],
          'folders': [
            {'id': '9', 'parentId': '7', 'name': 'Deeper', 'canChange': true},
          ],
          'files': [
            {
              'id': '11',
              'folderId': '7',
              'name': 'map.zip',
              'sizeBytes': 1536,
              'mimeType': 'application/zip',
              'uploadedBy': {'id': '2', 'displayName': 'Sam'},
              'createdAt': '2026-12-09T12:00:00.000Z',
              'canChange': false,
            },
          ],
        });
      }),
    );
    final listing = await api.fetchSharedFolder(
      baseUrl: _base,
      token: 't',
      folderId: '7',
    );
    expect(listing.trail.map((crumb) => crumb.name), ['Docs', 'Inner']);
    expect(listing.folders.single.name, 'Deeper');
    expect(listing.files.single.uploadedBy?.displayName, 'Sam');
    expect(listing.files.single.canChange, isFalse);
    expect(formatSharedFileBytes(listing.files.single.sizeBytes), '1.5 KB');
  });

  test('moving to the top level sends a null folder', () async {
    late Map<String, dynamic> body;
    final api = ApiClient(
      clientFactory: (_) => MockClient((request) async {
        expect(request.method, 'PATCH');
        expect(request.url.path, '/api/files/items/11');
        body = jsonDecode(request.body) as Map<String, dynamic>;
        return _json({'ok': true});
      }),
    );
    await api.updateSharedFile(
      baseUrl: _base,
      token: 't',
      fileId: '11',
      move: true,
    );
    expect(body, {'folderId': null});
    await api.updateSharedFile(
      baseUrl: _base,
      token: 't',
      fileId: '11',
      name: 'new.zip',
    );
    expect(body, {'name': 'new.zip'});
  });

  test('uploads a file as multipart and reports progress', () async {
    final dir = await Directory.systemTemp.createTemp('yappa-files-test');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/notes.txt');
    await file.writeAsString('hello shared files');
    late http.BaseRequest captured;
    String? sentBody;
    final api = ApiClient(
      clientFactory: (_) => MockClient.streaming((request, stream) async {
        captured = request;
        sentBody = utf8.decode(
          await stream.fold<List<int>>([], (all, chunk) => all..addAll(chunk)),
          allowMalformed: true,
        );
        return http.StreamedResponse(
          Stream.value(
            utf8.encode(
              jsonEncode({
                'ok': true,
                'file': {
                  'id': '1',
                  'folderId': '3',
                  'name': 'notes.txt',
                  'sizeBytes': 18,
                },
              }),
            ),
          ),
          201,
        );
      }),
    );
    var lastProgress = 0;
    final uploaded = await api.uploadSharedFile(
      baseUrl: _base,
      token: 't',
      file: file,
      folderId: '3',
      onProgress: (sent, total) => lastProgress = sent,
    );
    expect(captured.url.path, '/api/files/upload');
    expect(captured.url.queryParameters['folderId'], '3');
    expect(sentBody, contains('filename="notes.txt"'));
    expect(sentBody, contains('hello shared files'));
    expect(lastProgress, 18);
    expect(uploaded.name, 'notes.txt');
  });

  test(
    'downloads into a file and removes it when the server refuses',
    () async {
      final dir = await Directory.systemTemp.createTemp('yappa-files-test');
      addTearDown(() => dir.delete(recursive: true));
      final api = ApiClient(
        clientFactory: (uri) => MockClient((request) async {
          if (request.url.path.endsWith('/1/content')) {
            return http.Response.bytes(List<int>.filled(5000, 7), 200);
          }
          return _json({
            'ok': false,
            'error': {
              'code': 'files_unavailable',
              'message':
                  'Shared files are not available to you on this server.',
            },
          }, 403);
        }),
      );
      final good = File('${dir.path}/good.bin');
      var received = 0;
      await api.downloadSharedFile(
        baseUrl: _base,
        token: 't',
        fileId: '1',
        destination: good,
        onProgress: (done, _) => received = done,
      );
      expect(await good.length(), 5000);
      expect(received, 5000);

      final bad = File('${dir.path}/bad.bin');
      await expectLater(
        api.downloadSharedFile(
          baseUrl: _base,
          token: 't',
          fileId: '2',
          destination: bad,
        ),
        throwsA(
          isA<ApiException>().having(
            (e) => e.code,
            'code',
            'files_unavailable',
          ),
        ),
      );
      expect(await bad.exists(), isFalse);
    },
  );
}
