import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yappa/data/api_client.dart';
import 'package:yappa/data/dj_controller.dart';
import 'package:yappa/features/dj/dj_mini_player.dart';
import 'package:yappa/models/channel_layout_model.dart';
import 'package:yappa/models/dj_model.dart';

const _base = 'http://127.0.0.1:4100';

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

Map<String, dynamic> _state({int? startedAt}) => {
  'status': 'playing',
  'serverTime': 1000000,
  'listeners': ['1', '2'],
  'skipNeeded': 1,
  'autoplayPlaylist': {'id': '3', 'name': 'Chill'},
  'current': {
    'playId': 'p1',
    'audioKey': 'a' * 32,
    'title': 'Super Soakers',
    'artist': 'Sauce Twinz',
    'artwork': null,
    'durationMs': 226000,
    'startedAt': startedAt ?? 990000,
    'queuedBy': {'id': '2', 'displayName': 'Member'},
    'autoplay': false,
    'likes': ['1'],
    'dislikes': <String>[],
    'skipVotes': ['2'],
  },
  'upNext': ['b' * 32],
  'queue': [
    {
      'id': '7',
      'title': 'Next song',
      'artist': 'Band',
      'duration': 187.4,
      'queuedBy': {'id': '1', 'displayName': 'Owner'},
      'ready': true,
    },
  ],
};

void main() {
  test('dj is a known sidebar app with its own title', () {
    expect(ServerAppIds.all, contains(ServerAppIds.dj));
    expect(ServerAppIds.title(ServerAppIds.dj), 'DJ');
  });

  test('reads the DJ room state', () {
    final room = DjRoomState.fromJson(_state());
    expect(room.status, 'playing');
    expect(room.listeners, ['1', '2']);
    expect(room.autoplayPlaylist?.name, 'Chill');
    expect(room.current?.title, 'Super Soakers');
    expect(room.current?.likes, ['1']);
    expect(room.current?.skipVotes, ['2']);
    expect(room.current?.queuedBy?.displayName, 'Member');
    expect(room.upNext.single, 'b' * 32);
    expect(room.queue.single.by?.displayName, 'Owner');
    expect(room.queue.single.ready, isTrue);
    expect(formatDjDuration(room.queue.single.durationSeconds), '3:07');
    expect(formatDjDuration(3725), '1:02:05');
    expect(formatDjDuration(0), '');
  });

  test('unavailable DJ info hides everything', () {
    final info = ServerDj.fromJson({'enabled': false});
    expect(info.canView, isFalse);
    expect(info.canQueue, isFalse);
    expect(info.toolsReady, isTrue);
  });

  test('DJ requests carry the session and long lookups get time', () async {
    final seen = <String>[];
    final api = ApiClient(
      clientFactory: (_) => MockClient((request) async {
        seen.add('${request.method} ${request.url.path}');
        expect(request.headers['authorization'], 'Bearer t');
        if (request.url.path == '/api/dj/queue') {
          expect(jsonDecode(request.body), {'input': 'some song'});
          return _json({'ok': true, 'added': 1, 'note': ''});
        }
        return _json({'ok': false}, 500);
      }),
    );
    final json = await api.djRequest(
      baseUrl: _base,
      token: 't',
      method: 'POST',
      path: '/api/dj/queue',
      body: {'input': 'some song'},
    );
    expect(json['added'], 1);
    expect(seen, ['POST /api/dj/queue']);
  });

  test('a cut-short song download leaves no file behind', () async {
    final dir = await Directory.systemTemp.createTemp('yappa-dj-test-');
    addTearDown(() => dir.delete(recursive: true));
    final destination = File('${dir.path}/song.mp3');
    final api = ApiClient(
      clientFactory: (_) => MockClient.streaming((request, _) async {
        expect(request.url.path, '/api/dj/audio/${'c' * 32}');
        return http.StreamedResponse(
          Stream.value(utf8.encode('ID3')),
          200,
          contentLength: 100,
        );
      }),
    );
    await expectLater(
      api.downloadDjAudio(
        baseUrl: _base,
        token: 't',
        audioKey: 'c' * 32,
        destination: destination,
      ),
      throwsA(isA<ApiException>()),
    );
    expect(await destination.exists(), isFalse);
    expect(await File('${destination.path}.part').exists(), isFalse);
  });

  testWidgets('the mini player shows the playing song', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final api = ApiClient(
      clientFactory: (_) =>
          MockClient((request) async => _json({'ok': false}, 404)),
    );
    final controller = DjController(api: api);
    addTearDown(controller.dispose);
    // Not attached: shows nothing.
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DjMiniPlayer(controller: controller, onOpen: () {}),
        ),
      ),
    );
    expect(find.byKey(const ValueKey('dj-mini-player')), findsNothing);
    // A push that arrives while no server is open is ignored.
    controller.handleRealtimeState(_state());
    await tester.pump();
    expect(find.text('Super Soakers'), findsNothing);
    controller.debugSetInfo(
      const ServerDj(
        enabled: true,
        canManage: false,
        canView: true,
        canQueue: true,
      ),
      room: DjRoomState.fromJson(_state()),
    );
    await tester.pump();
    expect(find.text('Super Soakers'), findsOneWidget);
    expect(find.text('Sauce Twinz'), findsOneWidget);
    expect(find.byKey(const ValueKey('dj-volume')), findsOneWidget);
    // Hidden while the DJ app itself is open.
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DjMiniPlayer(
            controller: controller,
            onOpen: () {},
            hidden: true,
          ),
        ),
      ),
    );
    expect(find.text('Super Soakers'), findsNothing);
  });
}
