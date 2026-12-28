import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yappa/app/theme.dart';
import 'package:yappa/data/api_client.dart';
import 'package:yappa/data/dj_controller.dart';
import 'package:yappa/data/spotify_import.dart';
import 'package:yappa/features/dj/dj_mini_player.dart';
import 'package:yappa/features/dj/dj_spotify_setup.dart';
import 'package:yappa/features/dj/dj_widgets.dart';
import 'package:yappa/features/dj/server_dj_view.dart';
import 'package:yappa/models/channel_layout_model.dart';
import 'package:yappa/models/dj_model.dart';
import 'package:yappa/shared/marquee_text.dart';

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

  // The sidebar is narrow, and owners see more controls than members do, so
  // render both at sidebar width and press everything.
  testWidgets('the mini player has media controls for owners and members', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final seen = <String>[];
    final api = ApiClient(
      clientFactory: (_) => MockClient((request) async {
        seen.add(
          '${request.method} ${request.url.path} ${request.body}'.trim(),
        );
        return _json({'ok': true, 'state': _state()});
      }),
    );
    for (final width in const [300.0, 200.0]) {
      for (final owner in [true, false]) {
        final controller = DjController(api: api);
        controller.attach(
          serverId: 's',
          baseUrl: _base,
          token: 't',
          emitListen: (_) {},
        );
        final state = _state();
        (state['current'] as Map<String, dynamic>)['title'] =
            'A very long song title that cannot fit in the sidebar at all';
        controller.debugSetInfo(
          ServerDj(
            enabled: true,
            canManage: owner,
            canView: true,
            canQueue: true,
          ),
          room: DjRoomState.fromJson(state),
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.bottomLeft,
                child: SizedBox(
                  width: width,
                  child: DjMiniPlayer(
                    key: UniqueKey(),
                    controller: controller,
                    currentUserId: '2',
                    onOpen: () {},
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));
        final reason = 'owner=$owner width=$width';
        expect(tester.takeException(), isNull, reason: reason);
        expect(find.byType(MarqueeText), findsOneWidget);
        for (final key in ['dj-previous', 'dj-play-pause', 'dj-next']) {
          expect(
            find.byKey(ValueKey(key)),
            owner ? findsOneWidget : findsNothing,
            reason: '$key $reason',
          );
        }
        expect(
          find.byKey(const ValueKey('dj-mini-seek')),
          owner ? findsOneWidget : findsNothing,
        );
        expect(
          find.byKey(const ValueKey('dj-mini-voteskip')),
          owner ? findsNothing : findsOneWidget,
        );
        expect(find.byKey(const ValueKey('dj-mini-like')), findsOneWidget);
        expect(find.byKey(const ValueKey('dj-mini-dislike')), findsOneWidget);
        expect(find.byKey(const ValueKey('dj-volume')), findsOneWidget);

        seen.clear();
        await tester.tap(find.byKey(const ValueKey('dj-mini-like')));
        await tester.pump();
        expect(seen.single, contains('/api/dj/vote'), reason: reason);
        seen.clear();
        if (owner) {
          await tester.tap(find.byKey(const ValueKey('dj-play-pause')));
          await tester.tap(find.byKey(const ValueKey('dj-next')));
          await tester.tap(find.byKey(const ValueKey('dj-previous')));
          await tester.pump();
          expect(seen.map((line) => line.split(' ')[1]), [
            '/api/dj/pause',
            '/api/dj/skip',
            '/api/dj/previous',
          ], reason: reason);
          seen.clear();
          final seek = find.byKey(const ValueKey('dj-mini-seek'));
          await tester.tapAt(tester.getCenter(seek));
          await tester.pump();
          expect(seen.single, contains('/api/dj/seek'), reason: reason);
          final sent =
              (jsonDecode(seen.single.split(' ').last) as Map)['positionMs']
                  as int;
          expect(sent, closeTo(113000, 6000), reason: reason);
        } else {
          // User 2 already voted to skip, so pressing takes the vote back.
          await tester.tap(find.byKey(const ValueKey('dj-mini-voteskip')));
          await tester.pump();
          expect(seen.single, contains('/api/dj/skip-vote'), reason: reason);
        }
        expect(tester.takeException(), isNull, reason: reason);
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
      }
    }
  });

  testWidgets('a long title scrolls after a rest and a short one stays put', (
    tester,
  ) async {
    Widget host(String title) => MaterialApp(
      home: Scaffold(body: SizedBox(width: 120, child: MarqueeText(title))),
    );
    double offset() => tester
        .widget<Transform>(
          find.descendant(
            of: find.byType(MarqueeText),
            matching: find.byType(Transform),
          ),
        )
        .transform
        .storage[12];
    await tester.pumpWidget(host('A long title that will not fit'));
    await tester.pump();
    expect(offset(), 0);
    await tester.pump(const Duration(seconds: 4));
    expect(offset(), 0);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(offset(), lessThan(0));
    await tester.pump(const Duration(seconds: 30));
    expect(offset(), 0);
    await tester.pumpWidget(host('Short'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(MarqueeText),
        matching: find.byType(Transform),
      ),
      findsNothing,
    );
    await tester.pumpWidget(const SizedBox());
  });

  // Release .18 froze and closed the app as soon as an owner opened the DJ
  // with a song playing: the seek bar wrapped itself. These render the
  // owner's view for real so a layout bug like that fails here first.
  testWidgets('the owner seek bar renders, and a click or drag seeks', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final api = ApiClient(
      clientFactory: (_) =>
          MockClient((request) async => _json({'ok': false}, 404)),
    );
    final controller = DjController(api: api);
    addTearDown(controller.dispose);
    controller.debugSetInfo(
      const ServerDj(
        enabled: true,
        canManage: true,
        canView: true,
        canQueue: true,
      ),
      room: DjRoomState.fromJson(_state()),
    );
    final seeks = <Duration>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 400,
              child: DjProgress(controller: controller, onSeek: seeks.add),
            ),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    final bar = find.byKey(const ValueKey('dj-seek-bar'));
    expect(bar, findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    await tester.tapAt(tester.getCenter(bar));
    await tester.pump();
    expect(seeks.single.inMilliseconds, closeTo(113000, 1500));
    await tester.dragFrom(tester.getCenter(bar), const Offset(100, 0));
    await tester.pump();
    expect(seeks.length, 2);
    expect(seeks.last.inMilliseconds, closeTo(169500, 3000));
    expect(tester.takeException(), isNull);
  });

  testWidgets('the whole DJ view renders for owners and members', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final api = ApiClient(
      clientFactory: (_) =>
          MockClient((request) async => _json({'ok': false}, 404)),
    );
    for (final size in const [Size(1400, 900), Size(520, 700)]) {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      for (final owner in [true, false]) {
        for (final playing in [true, false]) {
          final controller = DjController(api: api);
          final state = _state();
          if (!playing) state.remove('current');
          controller.debugSetInfo(
            ServerDj(
              enabled: true,
              canManage: owner,
              canView: true,
              canQueue: true,
            ),
            room: DjRoomState.fromJson(state),
          );
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: ServerDjView.forController(
                  key: UniqueKey(),
                  controller: controller,
                  currentUserId: '1',
                ),
              ),
            ),
          );
          await tester.pump(const Duration(milliseconds: 100));
          expect(
            tester.takeException(),
            isNull,
            reason: 'owner=$owner playing=$playing size=$size',
          );
          expect(
            find.byKey(const ValueKey('dj-seek-bar')),
            owner && playing ? findsOneWidget : findsNothing,
          );
          expect(
            find.text('Super Soakers'),
            playing ? findsOneWidget : findsNothing,
          );
          if (owner && playing && size.width > 1000) {
            // Back, play/pause and next share the line with the votes.
            expect(
              tester.getCenter(find.byKey(const ValueKey('dj-play-pause'))).dy,
              closeTo(
                tester.getCenter(find.byKey(const ValueKey('dj-like'))).dy,
                1,
              ),
            );
          }
          await tester.pumpWidget(const SizedBox.shrink());
          controller.dispose();
        }
      }
    }
  });

  test('lyrics know which line is being sung', () {
    final lyrics = DjLyrics.tryParse({
      'synced': true,
      'lines': [
        {'at': 1000, 'text': 'One'},
        {'at': 2000, 'text': ''},
        {'at': 3000, 'text': 'Two'},
      ],
      'source': 'LRCLIB',
    })!;
    expect([0, 999, 1000, 2500, 3000, 99999].map(lyrics.lineAt), [
      -1,
      -1,
      0,
      1,
      2,
      2,
    ]);
    // A line without a time means the lyrics cannot be followed.
    final untimed = DjLyrics.tryParse({
      'synced': true,
      'lines': [
        {'at': null, 'text': 'One'},
      ],
    })!;
    expect(untimed.synced, isFalse);
    expect(untimed.lineAt(5000), -1);
    expect(DjLyrics.tryParse(null), isNull);
  });

  test(
    'lyrics are fetched once per song and dropped when switched off',
    () async {
      SharedPreferences.setMockInitialValues({'yappa_dj_listening': false});
      final asked = <String>[];
      final controller = DjController(
        api: ApiClient(
          clientFactory: (_) => MockClient((request) async {
            final path = request.url.path;
            if (path == '/api/dj') {
              return _json({
                'ok': true,
                'dj': {'enabled': true, 'canView': true, 'lyrics': true},
              });
            }
            if (path == '/api/dj/state') {
              return _json({'ok': true, 'state': _state()});
            }
            asked.add(path);
            return _json({
              'ok': true,
              'lyrics': {
                'synced': true,
                'lines': [
                  {'at': 1000, 'text': 'La'},
                ],
              },
            });
          }),
        ),
      );
      addTearDown(controller.dispose);
      await controller.loadPreferences();
      controller.attach(
        serverId: 's',
        baseUrl: _base,
        token: 't',
        emitListen: (_) {},
      );
      await controller.refreshInfo();
      await pumpEventQueue();
      await controller.refreshState();
      await pumpEventQueue();
      expect(asked, ['/api/dj/lyrics/${'a' * 32}']);
      expect(controller.lyrics!.lines.single.text, 'La');
      expect(controller.lyricsLoading, isFalse);
      await controller.setShowLyrics(false);
      expect(controller.lyrics, isNull);
      controller.detach();
    },
  );

  testWidgets('the DJ room follows timed lyrics without moving the page', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(1000, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final controller = DjController(
      api: ApiClient(
        clientFactory: (_) =>
            MockClient((request) async => _json({'ok': false}, 404)),
      ),
    );
    const info = ServerDj(
      enabled: true,
      canManage: false,
      canView: true,
      canQueue: true,
      lyrics: true,
    );
    // A paused room holds the position still: 100 s in, then 30 s in.
    DjRoomState at(int ms) {
      final state = _state(startedAt: 0);
      (state['current'] as Map)['pausedAt'] = ms;
      return DjRoomState.fromJson(state);
    }

    final lyrics = DjLyrics(
      synced: true,
      source: 'LRCLIB',
      lines: [
        for (var i = 0; i < 60; i += 1)
          DjLyricLine(atMs: i * 3000, text: 'Line $i'),
      ],
    );
    Color? colorOf(String text) => tester
        .widget<RichText>(
          find.descendant(of: find.text(text), matching: find.byType(RichText)),
        )
        .text
        .style
        ?.color;

    controller.debugSetInfo(info, room: at(100000), lyrics: lyrics);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ServerDjView.forController(
            controller: controller,
            currentUserId: '1',
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    final panel = tester.getRect(find.byKey(const ValueKey('dj-lyrics')));
    expect(colorOf('Line 33'), NewChatColors.foreground);
    expect(panel.contains(tester.getCenter(find.text('Line 33'))), isTrue);

    controller.debugSetInfo(info, room: at(30000));
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    expect(colorOf('Line 10'), NewChatColors.foreground);
    expect(panel.contains(tester.getCenter(find.text('Line 10'))), isTrue);
    expect(tester.getRect(find.byKey(const ValueKey('dj-lyrics'))), panel);

    // Scrolling by hand holds the list there for a few seconds.
    await tester.drag(
      find.byKey(const ValueKey('dj-lyrics')),
      const Offset(0, -150),
    );
    await tester.pump(const Duration(seconds: 1));
    final held = tester.getTopLeft(find.text('Line 10')).dy;
    controller.debugSetInfo(info, room: at(33000));
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.getTopLeft(find.text('Line 10')).dy, held);
    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(panel.contains(tester.getCenter(find.text('Line 11'))), isTrue);

    // Dragging the grip resizes the panel, within limits, and is kept.
    final grip = find.byKey(const ValueKey('dj-lyrics-resize'));
    await tester.ensureVisible(grip);
    await tester.pump();
    await tester.drag(grip, const Offset(0, -80));
    await tester.pump(const Duration(milliseconds: 500));
    expect(controller.lyricsHeight, 180);
    expect(tester.getSize(find.byKey(const ValueKey('dj-lyrics'))).height, 180);
    await tester.ensureVisible(grip);
    await tester.pump();
    await tester.drag(grip, const Offset(0, -300));
    await tester.pump(const Duration(milliseconds: 500));
    expect(controller.lyricsHeight, DjController.minLyricsHeight);
    expect(
      (await SharedPreferences.getInstance()).getDouble(
        'yappa_dj_lyrics_height',
      ),
      DjController.minLyricsHeight,
    );
    await tester.ensureVisible(grip);
    await tester.pump();
    await tester.tap(grip);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tap(grip);
    await tester.pump(const Duration(milliseconds: 500));
    expect(controller.lyricsHeight, DjController.defaultLyricsHeight);

    // Back to the top of the page, where the player's buttons are.
    tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position
        .jumpTo(0);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('dj-lyrics-toggle')));
    await tester.pump();
    expect(find.byKey(const ValueKey('dj-lyrics')), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  testWidgets('an idle room lists only five favourite songs', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final api = ApiClient(
      clientFactory: (_) => MockClient((request) async {
        if (request.url.path == '/api/dj/popular') {
          return _json({
            'ok': true,
            'popular': [
              for (var i = 0; i < 8; i++)
                {
                  'historyId': '$i',
                  'title': 'Favourite $i',
                  'artist': 'Band',
                  'duration': 180,
                  'plays': 9 - i,
                  'likes': 1,
                },
            ],
          });
        }
        return _json({'ok': false}, 404);
      }),
    );
    tester.view.physicalSize = const Size(1400, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final controller = DjController(api: api);
    controller.attach(
      serverId: 's',
      baseUrl: _base,
      token: 't',
      emitListen: (_) {},
    );
    final state = _state()..remove('current');
    controller.debugSetInfo(
      const ServerDj(
        enabled: true,
        canManage: true,
        canView: true,
        canQueue: true,
      ),
      room: DjRoomState.fromJson(state),
    );
    await tester.runAsync(() async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ServerDjView.forController(
              controller: controller,
              currentUserId: '1',
            ),
          ),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    expect(find.text('Favourite 0'), findsOneWidget);
    expect(find.text('Favourite 4'), findsOneWidget);
    expect(find.text('Favourite 5'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  testWidgets('a played song can be rated from History', (tester) async {
    SharedPreferences.setMockInitialValues({'yappa_dj_listening': false});
    var myVote = 'none';
    final votes = <String>[];
    final api = ApiClient(
      clientFactory: (_) => MockClient((request) async {
        if (request.url.path == '/api/dj/history') {
          return _json({
            'ok': true,
            'history': [
              {
                'id': '4',
                'title': 'Missed song',
                'artist': 'Band',
                'duration': 180,
                'likes': myVote == 'like' ? 1 : 0,
                'dislikes': myVote == 'dislike' ? 1 : 0,
                'myVote': myVote,
                'endReason': 'finished',
              },
            ],
          });
        }
        if (request.url.path == '/api/dj/history/4/vote') {
          myVote = (jsonDecode(request.body) as Map)['vote'] as String;
          votes.add(myVote);
          return _json({'ok': true});
        }
        return _json({'ok': false}, 404);
      }),
    );
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final controller = DjController(api: api);
    controller.attach(
      serverId: 's',
      baseUrl: _base,
      token: 't',
      emitListen: (_) {},
    );
    controller.debugSetInfo(
      const ServerDj(
        enabled: true,
        canManage: false,
        canView: true,
        canQueue: false,
      ),
      room: DjRoomState.fromJson(_state()),
    );
    Future<void> settle() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ServerDjView.forController(
            controller: controller,
            currentUserId: '2',
          ),
        ),
      ),
    );
    await tester.tap(find.text('History'));
    await settle();
    expect(find.text('Missed song'), findsOneWidget);
    final like = find.byKey(const ValueKey('dj-history-like-button-4'));
    final dislike = find.byKey(const ValueKey('dj-history-dislike-button-4'));
    expect(
      tester
          .widget<DjVotePill>(find.byKey(const ValueKey('dj-history-like-4')))
          .active,
      isFalse,
    );
    await tester.tap(like);
    await settle();
    expect(votes, ['like']);
    expect(
      tester
          .widget<DjVotePill>(find.byKey(const ValueKey('dj-history-like-4')))
          .active,
      isTrue,
    );
    await tester.tap(dislike);
    await settle();
    // Pressing your own rating takes it back.
    await tester.tap(dislike);
    await settle();
    expect(votes, ['like', 'dislike', 'none']);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  test('room state counts the whole queue and settings carry Spotify', () {
    final room = DjRoomState.fromJson({
      ..._state(),
      'queue': [
        {'id': '1', 'title': 'One'},
      ],
      'queueLength': 1400,
    });
    expect(room.queue.length, 1);
    expect(room.queueLength, 1400);
    final info = ServerDj.fromJson({
      'enabled': true,
      'canView': true,
      'canQueue': true,
      'maxQueuePerUser': 0,
      'spotifyClientId': 'abcdef0123456789abcdef0123456789',
    });
    expect(info.maxQueuePerUser, 0);
    expect(info.spotifyClientId, 'abcdef0123456789abcdef0123456789');
    final popular = DjTrack.fromJson({
      'id': '0',
      'title': 'Hit',
      'plays': 4,
      'historyId': '12',
    });
    expect(popular.plays, 4);
    expect(popular.historyId, '12');
  });

  test('Spotify playlist links and tracks are read safely', () {
    expect(
      SpotifyPlaylistImporter.playlistIdFrom(
        'https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M?si=abc',
      ),
      '37i9dQZF1DXcBWIGoYBM5M',
    );
    expect(
      SpotifyPlaylistImporter.playlistIdFrom(
        'spotify:playlist:37i9dQZF1DXcBWIGoYBM5M',
      ),
      '37i9dQZF1DXcBWIGoYBM5M',
    );
    expect(
      SpotifyPlaylistImporter.playlistIdFrom(
        'https://evil.example/playlist/37i9dQZF1DXcBWIGoYBM5M',
      ),
      isNull,
    );
    expect(
      SpotifyPlaylistImporter.playlistIdFrom(
        'https://open.spotify.com/track/37i9dQZF1DXcBWIGoYBM5M',
      ),
      isNull,
    );
    final track = SpotifyPlaylistImporter.trackFromSpotify({
      'type': 'track',
      'name': 'Song',
      'artists': [
        {'name': 'A'},
        {'name': 'B'},
      ],
      'explicit': true,
      'duration_ms': 201000,
      'external_ids': {'isrc': 'USRC17607839'},
      'external_urls': {'spotify': 'https://open.spotify.com/track/x'},
      'album': {
        'images': [
          {'url': 'https://i.scdn.co/image/abc'},
        ],
      },
    })!;
    expect(track['spotifyArtists'], ['A', 'B']);
    expect(track['artist'], 'A, B');
    expect(track['spotifyExplicit'], true);
    expect(track['spotifyIsrc'], 'USRC17607839');
    expect(track['duration'], 201.0);
    expect(track.containsKey('url'), isFalse);
    expect(
      SpotifyPlaylistImporter.trackFromSpotify({'is_local': true, 'name': 'x'}),
      isNull,
    );
    expect(
      SpotifyPlaylistImporter.trackFromSpotify({
        'type': 'episode',
        'name': 'x',
      }),
      isNull,
    );
  });

  test('a Spotify playlist is read page by page', () async {
    final pages = <String>[];
    final importer = SpotifyPlaylistImporter(
      client: MockClient((request) async {
        expect(request.headers['authorization'], 'Bearer tok');
        if (request.url.path == '/v1/playlists/abcdefghij') {
          return _json({'name': 'Big list'});
        }
        pages.add(request.url.query);
        final offset = int.parse(request.url.queryParameters['offset'] ?? '0');
        Map<String, dynamic> item(int i) => {
          'item': {
            'type': 'track',
            'name': 'Song $i',
            'artists': [
              {'name': 'Artist'},
            ],
            'duration_ms': 1000,
          },
        };
        return _json({
          'total': 120,
          'items': [
            for (var i = offset; i < offset + 50 && i < 120; i++)
              i == 5
                  ? {
                      'item': {'is_local': true},
                    }
                  : item(i),
          ],
          'next': offset + 50 < 120
              ? 'https://api.spotify.com/v1/playlists/abcdefghij/items?offset=${offset + 50}&limit=50'
              : null,
        });
      }),
    );
    importer.debugSetToken('cid', 'tok');
    final progress = <int>[];
    final result = await importer.fetchPlaylist(
      'cid',
      'abcdefghij',
      onProgress: (loaded, total) => progress.add(loaded),
    );
    expect(result.name, 'Big list');
    expect(result.tracks.length, 119);
    expect(result.skipped, 1);
    expect(pages.length, 3);
    expect(progress, [50, 100, 120]);
  });

  testWidgets('Spotify setup checks the Client ID and logs in before saving', (
    tester,
  ) async {
    const id = 'abcdef0123456789abcdef0123456789';
    final importer = SpotifyPlaylistImporter(
      client: MockClient((request) async {
        expect(request.url.path, '/v1/me');
        return _json({'display_name': 'Tristan'});
      }),
    );
    importer.debugSetToken(id, 'tok');
    final saved = <String?>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: DjSpotifySetup(
              clientId: null,
              saving: false,
              importer: importer,
              save: (value) async {
                saved.add(value);
                return true;
              },
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('dj-spotify-setup')));
    await tester.pump();
    expect(find.byKey(const ValueKey('dj-spotify-wizard')), findsOneWidget);
    expect(find.text(SpotifyPlaylistImporter.redirectUri), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('dj-spotify-client-id')),
      'not an id',
    );
    await tester.ensureVisible(find.byKey(const ValueKey('dj-spotify-login')));
    await tester.tap(find.byKey(const ValueKey('dj-spotify-login')));
    await tester.pump();
    expect(saved, isEmpty);
    expect(find.textContaining('32 letters'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('dj-spotify-client-id')),
      id.toUpperCase(),
    );
    await tester.ensureVisible(find.byKey(const ValueKey('dj-spotify-login')));
    await tester.tap(find.byKey(const ValueKey('dj-spotify-login')));
    await tester.pumpAndSettle();
    expect(saved, [id]);
    expect(find.textContaining('Connected as Tristan'), findsOneWidget);
  });
}
