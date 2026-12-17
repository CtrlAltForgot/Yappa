import 'dart:convert';
import 'dart:typed_data';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/data/api_client.dart';
import 'package:yappa/models/server_model.dart';

void main() {
  group('ApiClient transport normalization', () {
    final api = ApiClient();

    test('allows HTTP for loopback and private LAN hosts', () {
      expect(api.normalizeBaseUrl('127.0.0.1'), 'http://127.0.0.1:4100');
      expect(
        api.normalizeBaseUrl('192.168.1.254'),
        'http://192.168.1.254:4100',
      );
      expect(api.normalizeBaseUrl('server.local'), 'http://server.local:4100');
      expect(api.normalizeBaseUrl('yappa-node'), 'http://yappa-node:4100');
      expect(api.normalizeBaseUrl('[::1]'), 'http://[::1]:4100');
    });

    test('defaults public hosts to HTTPS and its standard port', () {
      expect(
        api.normalizeBaseUrl('chat.example.com'),
        'https://chat.example.com',
      );
      expect(
        api.normalizeBaseUrl('https://chat.example.com:4443'),
        'https://chat.example.com:4443',
      );
      expect(api.normalizeBaseUrl('172.32.0.1'), 'https://172.32.0.1');
      expect(
        api.normalizeBaseUrl('https://203.0.113.10:8443'),
        'https://203.0.113.10:8443',
      );
    });

    test('upgrades a retired LAN backend route from signed discovery', () {
      expect(
        api.secureBaseUrlForDiscoveredRoute(
          savedBaseUrl: 'http://192.168.1.254:4100',
          advertisedAddress: '70.112.26.136',
        ),
        'https://70.112.26.136',
      );
      expect(
        () => api.secureBaseUrlForDiscoveredRoute(
          savedBaseUrl: 'http://192.168.1.254:4100',
          advertisedAddress: '192.168.1.254',
        ),
        throwsA(
          isA<ApiException>().having(
            (error) => error.code,
            'code',
            'invalid_lan_route',
          ),
        ),
      );
    });

    test('rejects explicit insecure public transport', () {
      expect(
        () => api.normalizeBaseUrl('http://chat.example.com'),
        throwsA(
          isA<ApiException>()
              .having((error) => error.code, 'code', 'insecure_transport')
              .having(
                (error) => error.message,
                'message',
                contains('must use HTTPS'),
              ),
        ),
      );
    });

    test('rejects paths, credentials, queries, and unsupported schemes', () {
      for (final input in [
        'https://chat.example.com/api',
        'https://user@chat.example.com',
        'https://chat.example.com?token=value',
        'ftp://chat.example.com',
      ]) {
        expect(
          () => api.normalizeBaseUrl(input),
          throwsA(isA<ApiException>()),
          reason: input,
        );
      }
    });
  });

  test('server cards show their configured direct address', () {
    const custom = ChatServer(
      id: 'server-2',
      name: 'Yappa',
      shortName: 'Y',
      tagline: '',
      description: '',
      address: 'https://chat.example.com',
    );

    expect(custom.joinAddress, 'https://chat.example.com');
  });

  test('probing the public address directly keeps the LAN route', () async {
    // Find a port nothing listens on, so the direct probe is refused at once,
    // like a home router refusing its own public address from inside.
    final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final closedPort = probe.port;
    await probe.close();
    final publicBaseUrl = 'https://127.0.0.1:$closedPort';

    final api = ApiClient();
    api.setLanRoute(
      publicBaseUrl: publicBaseUrl,
      lanHost: '192.168.1.254',
      lanTlsPort: 4443,
    );

    await expectLater(
      api.verifyServerIdentity(
        baseUrl: publicBaseUrl,
        expectedServerId: 'srv',
        direct: true,
      ),
      throwsA(anything),
    );
    expect(api.hasLanRoute(publicBaseUrl), isTrue);
  });

  test('network assets use the API client transport', () async {
    late Uri requestedUri;
    final api = ApiClient(
      clientFactory: (_) => MockClient((request) async {
        requestedUri = request.url;
        return http.Response.bytes(<int>[1, 2, 3, 4], 200);
      }),
    );

    final bytes = await api.downloadNetworkAsset(
      'https://203.0.113.10/api/attachments/7?grant=signed',
    );

    expect(requestedUri.host, '203.0.113.10');
    expect(requestedUri.queryParameters['grant'], 'signed');
    expect(bytes, <int>[1, 2, 3, 4]);
  });

  test('a profile picture is uploaded as a file, not inside JSON', () async {
    late http.BaseRequest sent;
    late List<int> body;
    final api = ApiClient(
      clientFactory: (_) => MockClient.streaming((request, stream) async {
        sent = request;
        body = await stream.toBytes();
        return http.StreamedResponse(
          Stream.value(
            utf8.encode(
              jsonEncode({
                'ok': true,
                'user': {
                  'id': '7',
                  'username': 'ajax',
                  'displayName': 'Ajax',
                  'avatarUrl': '/uploads/srv_1/avatars/u7_1_av_abc.gif',
                },
              }),
            ),
          ),
          201,
        );
      }),
    );

    // Far larger than the server's 256 KB JSON limit.
    final picture = Uint8List(3 * 1024 * 1024)..setAll(0, 'GIF89a'.codeUnits);
    final member = await api.uploadCurrentUserAvatar(
      baseUrl: 'https://chat.example.com',
      token: 'token-1',
      bytes: picture,
      fileName: 'party.gif',
    );

    expect(sent.method, 'POST');
    expect(sent.url.toString(), 'https://chat.example.com/api/users/me/avatar');
    expect(sent.headers['Authorization'], 'Bearer token-1');
    expect(sent.headers['content-type'], startsWith('multipart/form-data'));
    expect(body.length, greaterThan(picture.length));
    expect(
      latin1.decode(body.sublist(0, 400)),
      allOf(contains('name="file"'), contains('filename="party.gif"')),
    );
    expect(member.avatarUrl, '/uploads/srv_1/avatars/u7_1_av_abc.gif');
  });

  test('a server too old for picture uploads answers with its 404', () async {
    final api = ApiClient(
      clientFactory: (_) => MockClient((request) async {
        return http.Response('Cannot POST /api/users/me/avatar', 404);
      }),
    );
    await expectLater(
      api.uploadCurrentUserAvatar(
        baseUrl: 'https://chat.example.com',
        token: 'token-1',
        bytes: Uint8List.fromList([1]),
        fileName: 'a.png',
      ),
      throwsA(
        isA<ApiException>().having((e) => e.statusCode, 'statusCode', 404),
      ),
    );
  });

  test('requests to one server reuse a kept-open connection', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final clientPorts = <int>{};
    server.listen((request) {
      clientPorts.add(request.connectionInfo!.remotePort);
      request.response
        ..add(<int>[1, 2, 3])
        ..close();
    });
    final api = ApiClient();
    addTearDown(() async {
      api.closeIdleConnections();
      await server.close(force: true);
    });

    for (var index = 0; index < 4; index += 1) {
      final bytes = await api.downloadNetworkAsset(
        'http://127.0.0.1:${server.port}/asset/$index',
      );
      expect(bytes, <int>[1, 2, 3]);
    }

    expect(clientPorts, hasLength(1));
  });
}
