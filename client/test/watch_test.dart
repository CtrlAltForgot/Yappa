import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/app/theme.dart';
import 'package:yappa/data/watch_controller.dart';
import 'package:yappa/data/watch_sync.dart';
import 'package:yappa/features/watch/server_watch_view.dart';
import 'package:yappa/data/youtube_session.dart';
import 'package:yappa/features/watch/watch_admin_section.dart';
import 'package:yappa/features/watch/watch_dock.dart';
import 'package:yappa/features/watch/watch_player.dart';
import 'package:yappa/features/watch/youtube_sign_in.dart';

/// A stand-in for the server's Watch API with a clock the test moves.
class _FakeServer {
  final requests = <String>[];
  int now = 1000000;
  bool canControl = true;
  bool canManage = true;
  bool enabled = true;
  bool memberControl = true;
  String? refuse;

  Map<String, dynamic>? current;
  bool playing = false;
  int positionMs = 0;
  int anchorAt = 0;
  int revision = 1;
  int playId = 0;
  int nextQueueId = 1;
  final queue = <Map<String, dynamic>>[];
  final viewers = <Map<String, dynamic>>[
    {'id': '7', 'name': 'Tristan'},
    {'id': '8', 'name': 'Ajax'},
  ];
  Map<String, dynamic>? lastAction;

  Map<String, dynamic> video(String id, String title, int seconds) => {
    'videoId': id,
    'title': title,
    'channel': 'Channel $id',
    'durationMs': seconds * 1000,
    'live': false,
    'thumbnail': '',
  };

  int position() => positionMs + (playing ? now - anchorAt : 0);

  Map<String, dynamic> state() => {
    'serverTime': now,
    'revision': revision,
    'current': current,
    'playing': playing,
    'positionMs': position(),
    'anchorAt': now,
    'queue': queue,
    'viewers': viewers,
    'lastAction': lastAction,
  };

  void start(Map<String, dynamic> next, {String by = 'Tristan'}) {
    playId += 1;
    current = {
      ...next,
      'playId': playId,
      'addedBy': {'id': '7', 'name': by},
    };
    playing = true;
    positionMs = 0;
    anchorAt = now;
    revision += 1;
  }

  Future<Map<String, dynamic>> call(
    String method,
    String path, {
    Map<String, dynamic>? body,
  }) async {
    requests.add(
      '$method $path${body == null || body.isEmpty ? '' : ' $body'}',
    );
    final refused = refuse;
    if (refused != null && method != 'GET') throw Exception(refused);
    if (path == '/api/watch') {
      return {
        'watch': {
          'enabled': enabled,
          'memberControl': memberControl,
          'canManage': canManage,
          'canView': enabled,
          'canControl': enabled && canControl,
        },
        'activity': {
          'active': current != null,
          'playing': playing,
          'title': current?['title'],
          'viewers': viewers.length,
        },
      };
    }
    if (path == '/api/watch/settings') {
      enabled = body?['enabled'] as bool? ?? enabled;
      memberControl = body?['memberControl'] as bool? ?? memberControl;
      return call('GET', '/api/watch');
    }
    if (path == '/api/watch/state') return {'state': state()};
    if (path.startsWith('/api/watch/search')) {
      return {
        'results': [
          video('bbbbbbbbbb1', 'Cats being cats', 245),
          video('bbbbbbbbbb2', 'Ten hours of rain', 36000),
        ],
      };
    }
    if (path == '/api/watch/queue') {
      final id = (body?['videoId'] ?? 'cccccccccc1').toString();
      final next = video(
        id,
        id == 'bbbbbbbbbb1' ? 'Cats being cats' : 'From a link',
        245,
      );
      if (current == null) {
        start(next);
      } else {
        queue.add({
          ...next,
          'id': nextQueueId++,
          'addedBy': {'id': '7', 'name': 'Tristan'},
        });
        revision += 1;
      }
      return {'added': 1};
    }
    if (path == '/api/watch/play' || path == '/api/watch/pause') {
      positionMs = (body?['positionMs'] as int?) ?? position();
      playing = path.endsWith('play');
      anchorAt = now;
      revision += 1;
      lastAction = {
        'kind': playing ? 'play' : 'pause',
        'by': {'id': '7', 'name': 'Tristan'},
        'at': now,
      };
      return {};
    }
    if (path == '/api/watch/seek') {
      positionMs = body!['positionMs'] as int;
      anchorAt = now;
      revision += 1;
      return {};
    }
    if (path == '/api/watch/skip' || path == '/api/watch/ended') {
      if (queue.isEmpty) {
        current = null;
        playing = false;
      } else {
        start(queue.removeAt(0));
      }
      revision += 1;
      return {};
    }
    final item = RegExp(r'^/api/watch/queue/(\d+)').firstMatch(path);
    if (item != null && method == 'DELETE') {
      queue.removeWhere((q) => q['id'] == int.parse(item.group(1)!));
      revision += 1;
      return {};
    }
    return {};
  }
}

Widget _app(Widget child, {String? fontFamily}) {
  var theme = buildYappaTheme();
  if (fontFamily != null) {
    theme = theme.copyWith(
      textTheme: theme.textTheme.apply(fontFamily: fontFamily),
    );
  }
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: theme,
    home: Scaffold(
      body: ColoredBox(color: NewChatColors.background, child: child),
    ),
  );
}

Future<void> _loadRealFonts() async {
  Future<ByteData> bytes(String path) async =>
      ByteData.sublistView(await File(path).readAsBytes());
  final inter = FontLoader('YappaInter')
    ..addFont(bytes('assets/fonts/Inter-Regular.ttf'))
    ..addFont(bytes('assets/fonts/Inter-Bold.ttf'));
  await inter.load();
  final flutterRoot = Platform.environment['FLUTTER_ROOT'];
  if (flutterRoot != null) {
    final icons = File(
      '$flutterRoot/bin/cache/artifacts/material_fonts/'
      'MaterialIcons-Regular.otf',
    );
    if (icons.existsSync()) {
      final loader = FontLoader('MaterialIcons')..addFont(bytes(icons.path));
      await loader.load();
    }
  }
}

void main() {
  group('keeping the player in step', () {
    WatchShared shared({
      int playId = 1,
      bool playing = true,
      int at = 60000,
      int duration = 300000,
      bool canControl = true,
      bool live = false,
    }) => WatchShared(
      playId: playId,
      playing: playing,
      positionMs: at,
      durationMs: duration,
      canControl: canControl,
      live: live,
    );
    WatchReading reading({
      String event = 'tick',
      bool paused = false,
      int at = 60000,
      bool ended = false,
      bool ad = false,
    }) => WatchReading(
      event: event,
      paused: paused,
      positionMs: at,
      durationMs: 300000,
      ended: ended,
      ad: ad,
    );

    test('a freshly loaded player is brought to the room and left alone', () {
      final sync = WatchSync();
      var result = sync.onReading(
        shared(),
        reading(event: 'ready', paused: true, at: 0),
        0,
      );
      expect(result.command?.play, isTrue);
      expect(result.command?.seekToMs, 60000);
      expect(result.intent, isNull);
      // Still loading: the order is not repeated straight away.
      result = sync.onReading(
        shared(at: 60500),
        reading(paused: true, at: 0),
        500,
      );
      expect(result.command, isNull);
      result = sync.onReading(shared(at: 61000), reading(at: 60800), 1000);
      expect(result.command, isNull);
      expect(sync.settled, isTrue);
      // Ordinary playback wanders a little without being corrected.
      result = sync.onReading(shared(at: 70000), reading(at: 69100), 10000);
      expect(result.command, isNull);
      expect(result.intent, isNull);
    });

    test('an order that does not take is given again, more slowly', () {
      final sync = WatchSync();
      final times = <int>[];
      for (var now = 0; now <= 30000; now += 500) {
        final result = sync.onReading(
          shared(at: 60000 + now),
          reading(paused: true, at: 0),
          now,
        );
        if (result.command != null) times.add(now);
      }
      expect(times, [0, 1500, 4500, 10500, 22500]);
    });

    test('pausing in the player pauses the room once', () {
      final sync = WatchSync();
      sync.onReading(shared(), reading(), 0);
      final result = sync.onReading(
        shared(at: 65000),
        reading(event: 'pause', paused: true, at: 64900),
        5000,
      );
      expect(result.intent?.kind, WatchIntentKind.pause);
      expect(result.intent?.positionMs, 64900);
      expect(result.command, isNull);
      // The room now says paused there; nothing more happens.
      final after = sync.onReading(
        shared(playing: false, at: 64900),
        reading(paused: true, at: 64900),
        6000,
      );
      expect(after.intent, isNull);
      expect(after.command, isNull);
    });

    test('pressing play in the player plays for the room', () {
      final sync = WatchSync();
      sync.onReading(shared(playing: false), reading(paused: true), 0);
      final result = sync.onReading(
        shared(playing: false),
        reading(event: 'play', at: 60000),
        2000,
      );
      expect(result.intent?.kind, WatchIntentKind.play);
    });

    test('seeking in the player moves the room; falling behind does not', () {
      final sync = WatchSync();
      sync.onReading(shared(), reading(), 0);
      var result = sync.onReading(
        shared(at: 61000),
        reading(event: 'seeked', at: 200000),
        1000,
      );
      expect(result.intent?.kind, WatchIntentKind.seek);
      expect(result.intent?.positionMs, 200000);
      expect(result.command, isNull);

      // A player that stalled is put back without touching the room.
      result = sync.onReading(shared(at: 202000), reading(at: 202000), 2000);
      result = sync.onReading(shared(at: 212000), reading(at: 207000), 12000);
      expect(result.intent, isNull);
      expect(result.command?.seekToMs, 212000);
      expect(result.command?.play, isTrue);
    });

    test('someone who may not control is put back instead', () {
      final sync = WatchSync();
      final room = shared(canControl: false);
      sync.onReading(room, reading(), 0);
      var result = sync.onReading(
        room,
        reading(event: 'pause', paused: true),
        100,
      );
      expect(result.intent, isNull);
      expect(result.command?.play, isTrue);

      final other = WatchSync();
      other.onReading(room, reading(), 0);
      result = other.onReading(
        shared(canControl: false, at: 61000),
        reading(event: 'seeked', at: 200000),
        1000,
      );
      expect(result.intent, isNull);
      expect(result.command?.seekToMs, 61000);
    });

    test('a change in the room is carried out at once', () {
      final sync = WatchSync();
      sync.onReading(shared(), reading(), 0);
      // Someone else paused.
      var command = sync.onShared(shared(playing: false, at: 62000), 2000);
      expect(command?.play, isFalse);
      // The player follows; its pause event is not sent back as an intent.
      var result = sync.onReading(
        shared(playing: false, at: 62000),
        reading(event: 'pause', paused: true, at: 62050),
        2100,
      );
      expect(result.intent, isNull);
      expect(result.command, isNull);
      // Someone else jumped ahead while paused.
      command = sync.onShared(shared(playing: false, at: 150000), 5000);
      expect(command?.seekToMs, 150000);
      result = sync.onReading(
        shared(playing: false, at: 150000),
        reading(event: 'seeked', paused: true, at: 150000),
        5200,
      );
      expect(result.intent, isNull);
      // Queue or viewer updates that leave playback alone order nothing.
      expect(sync.onShared(shared(playing: false, at: 150000), 9000), isNull);
    });

    test('what the person did in the player is not ordered back', () {
      final sync = WatchSync();
      sync.onReading(shared(), reading(), 0);
      sync.onReading(
        shared(at: 65000),
        reading(event: 'pause', paused: true, at: 65000),
        5000,
      );
      // The controller applied the pause to the room straight away.
      expect(sync.onShared(shared(playing: false, at: 65000), 5001), isNull);
      expect(sync.settled, isTrue);
    });

    test('the end is reported once, and only when the room is there too', () {
      final sync = WatchSync();
      sync.onReading(shared(at: 299000), reading(at: 299000), 0);
      var result = sync.onReading(
        shared(at: 300000),
        reading(event: 'ended', paused: true, at: 300000, ended: true),
        1000,
      );
      expect(result.intent?.kind, WatchIntentKind.ended);
      result = sync.onReading(
        shared(at: 300000),
        reading(paused: true, at: 300000, ended: true),
        2000,
      );
      expect(result.intent, isNull);

      // An end the room does not expect (someone sought back meanwhile)
      // never pauses or ends the room; the player is put back.
      final other = WatchSync();
      other.onReading(shared(at: 299000), reading(at: 299000), 0);
      result = other.onReading(
        shared(at: 100000),
        reading(event: 'ended', paused: true, at: 300000, ended: true),
        1000,
      );
      expect(result.intent, isNull);
      expect(result.command?.seekToMs, 100000);
    });

    test('adverts and live video are not compared by position', () {
      final sync = WatchSync();
      sync.onReading(shared(), reading(), 0);
      var result = sync.onReading(
        shared(at: 90000),
        reading(event: 'pause', paused: true, at: 3000, ad: true),
        30000,
      );
      expect(result.intent, isNull);
      expect(result.command, isNull);

      final live = WatchSync();
      result = live.onReading(
        shared(live: true, at: 0, duration: 0),
        reading(at: 5000000),
        0,
      );
      expect(result.command, isNull);
      result = live.onReading(
        shared(live: true, playing: false, at: 0, duration: 0),
        reading(at: 5001000),
        1000,
      );
      expect(result.command?.play, isFalse);
      expect(result.command?.seekToMs, isNull);
    });

    test('a new video starts over', () {
      final sync = WatchSync();
      sync.onReading(shared(), reading(), 0);
      final result = sync.onReading(
        shared(playId: 2, at: 0),
        reading(event: 'ready', paused: true, at: 0),
        100,
      );
      expect(result.intent, isNull);
      expect(result.command?.play, isTrue);
    });
  });

  test('links are told apart from words to search for', () {
    expect(WatchController.looksLikeLink('https://youtu.be/abc'), isTrue);
    expect(WatchController.looksLikeLink('youtube.com/watch?v=abc'), isTrue);
    expect(WatchController.looksLikeLink('www.youtube.com/watch?v=a'), isTrue);
    expect(WatchController.looksLikeLink('cat videos'), isFalse);
    expect(formatWatchTime(245000), '4:05');
    expect(formatWatchTime(3723000), '1:02:03');
    expect(
      youtubeEmbedUri('dQw4w9WgXcQ', startMs: 90500, play: true).toString(),
      'https://www.youtube.com/embed/dQw4w9WgXcQ'
      '?autoplay=1&playsinline=1&rel=0&start=90',
    );
  });

  test('the controller follows the room only while the tab is open', () async {
    final server = _FakeServer();
    var clock = 5000000; // This device's clock is far from the server's.
    final watching = <String>[];
    final watch = WatchController.withTransport(
      server.call,
      clock: () => clock,
    );
    watch.attach(
      serverId: 's',
      baseUrl: 'https://yappa.example',
      token: 't',
      emitWatching: (joined, looking) =>
          watching.add(joined ? 'joined' : (looking ? 'looking' : 'gone')),
    );
    await watch.refreshInfo();
    expect(watch.info.canView, isTrue);
    expect(watch.audible, isFalse);

    // Not open: pushes are ignored, only the sidebar line is kept.
    server.start(server.video('aaaaaaaaaa1', 'First', 300));
    watch.handleRealtimeState(server.state());
    expect(watch.room.current, isNull);
    watch.handleActivity({
      'active': true,
      'playing': true,
      'title': 'First',
      'viewers': 2,
    });
    expect(watch.activity.viewers, 2);

    // Opening the tab shows the room; nothing plays here until Join.
    watch.open();
    await pumpEventQueue();
    expect(watching, ['looking']);
    expect(watch.room.current?.video.title, 'First');
    expect(watch.audible, isFalse);
    watch.join();
    expect(watching, ['looking', 'joined']);
    expect(watch.audible, isTrue);

    // Ten seconds later on both clocks the video is ten seconds in.
    server.now += 10000;
    clock += 10000;
    expect(watch.positionMs, 10000);

    // Pausing answers at once, before the server does.
    final before = watch.playbackRevision;
    final pause = watch.pause(positionMs: 10200);
    expect(watch.room.playing, isFalse);
    expect(watch.positionMs, 10200);
    expect(watch.playbackRevision, greaterThan(before));
    expect(await pause, isNull);
    clock += 60000;
    server.now += 60000;
    expect(watch.positionMs, 10200);

    // A refused action is undone by what the server says.
    server.refuse = 'Only people who manage Watch can control the video here.';
    expect(await watch.play(), contains('manage Watch'));
    await pumpEventQueue();
    expect(watch.room.playing, isFalse);
    server.refuse = null;

    // A reconnect tells the server again that this device is watching.
    watch.handleConnected();
    await pumpEventQueue();
    expect(watching, ['looking', 'joined', 'joined']);

    // Leaving the tab keeps a joined device in the room, still following.
    watch.close();
    expect(watching.last, 'joined');
    server.start(server.video('aaaaaaaaaa2', 'Second', 200));
    watch.handleRealtimeState(server.state());
    expect(watch.room.current?.video.title, 'Second');
    expect(watch.audible, isTrue);

    watch.leave();
    expect(watching.last, 'gone');
    expect(watch.audible, isFalse);
    watch.handleRealtimeState(server.state());
    watch.dispose();
  });

  Future<WatchController> open(
    WidgetTester tester,
    _FakeServer server, {
    Size size = const Size(1280, 760),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final watch = WatchController.withTransport(
      server.call,
      clock: () => server.now,
    );
    await watch.refreshInfo();
    await tester.pumpWidget(
      _app(
        ServerWatchView(
          watch: watch,
          currentUserId: '7',
          playerBuilder: (_) => const ColoredBox(
            key: ValueKey('fake-player'),
            color: Colors.black,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return watch;
  }

  testWidgets('an empty room invites a video; a link starts one', (
    tester,
  ) async {
    final server = _FakeServer();
    await open(tester, server);
    expect(find.text('Nothing is on yet'), findsOneWidget);
    expect(find.byKey(const ValueKey('fake-player')), findsNothing);
    expect(find.text('Tristan'), findsOneWidget);
    expect(find.text('Ajax'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('watch-input')),
      'https://youtu.be/cccccccccc1',
    );
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(server.requests.last, contains('https://youtu.be/cccccccccc1'));
    // The server pushes the new room.
    final watch = tester
        .widget<ServerWatchView>(find.byType(ServerWatchView))
        .watch;
    watch.handleRealtimeState(server.state());
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('fake-player')), findsOneWidget);
    expect(find.text('From a link'), findsOneWidget);
    expect(
      find.text('Channel cccccccccc1  ·  added by Tristan'),
      findsOneWidget,
    );
    expect(find.text('4:05'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('search, queue, and the shared controls', (tester) async {
    final server = _FakeServer();
    server.start(server.video('aaaaaaaaaa1', 'Opening film', 600));
    final watch = await open(tester, server);
    expect(find.text('Opening film'), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('watch-input')), 'cats');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('watch-submit')));
    await tester.pumpAndSettle();
    expect(find.text('Results'), findsOneWidget);
    expect(find.text('10:00:00'), findsOneWidget);
    await tester.tap(find.text('Cats being cats'));
    await tester.pumpAndSettle();
    expect(
      server.requests.last,
      'POST /api/watch/queue {videoId: bbbbbbbbbb1}',
    );
    watch.handleRealtimeState(server.state());
    await tester.tap(find.byKey(const ValueKey('watch-close-results')));
    await tester.pumpAndSettle();
    expect(find.text('Up next  ·  1'), findsOneWidget);
    expect(find.text('Cats being cats'), findsOneWidget);

    // Pause for everyone, then the line says who did it.
    await tester.tap(find.byKey(const ValueKey('watch-play-pause')));
    await tester.pump();
    expect(watch.room.playing, isFalse);
    expect(server.requests.last, startsWith('POST /api/watch/pause'));
    watch.handleRealtimeState(server.state());
    await tester.pumpAndSettle();
    expect(find.text('Tristan paused'), findsOneWidget);

    // Dragging the bar seeks once, on release.
    final seeksBefore = server.requests.where((r) => r.contains('seek')).length;
    await tester.drag(
      find.byKey(const ValueKey('watch-seek')),
      const Offset(200, 0),
    );
    await tester.pumpAndSettle();
    final seeks = server.requests.where((r) => r.contains('seek')).toList();
    expect(seeks.length, seeksBefore + 1);
    expect(watch.positionMs, greaterThan(100000));

    // Remove from the queue.
    await tester.tap(find.byKey(const ValueKey('watch-remove-1')));
    await tester.pumpAndSettle();
    expect(server.requests.last, 'DELETE /api/watch/queue/1');

    // Skip with nothing queued ends the video.
    await tester.tap(find.byKey(const ValueKey('watch-skip')));
    await tester.pumpAndSettle();
    watch.handleRealtimeState(server.state());
    await tester.pumpAndSettle();
    expect(find.text('Nothing is on yet'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('a video that is on waits for Join, like a call', (tester) async {
    final server = _FakeServer();
    server.start(server.video('aaaaaaaaaa1', 'Opening film', 600));
    final watch = await open(tester, server);
    expect(find.byKey(const ValueKey('watch-join-stage')), findsOneWidget);
    expect(find.byKey(const ValueKey('fake-player')), findsNothing);
    expect(watch.audible, isFalse);

    await tester.tap(find.byKey(const ValueKey('watch-join-stage-button')));
    await tester.pumpAndSettle();
    expect(watch.joined, isTrue);
    expect(find.byKey(const ValueKey('fake-player')), findsOneWidget);
    expect(find.byKey(const ValueKey('watch-leave')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('watch-leave')));
    await tester.pumpAndSettle();
    expect(watch.joined, isFalse);
    expect(find.byKey(const ValueKey('watch-join-stage')), findsOneWidget);

    // Leaving the screen after joining keeps this device in the room.
    await tester.tap(find.byKey(const ValueKey('watch-join-stage-button')));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(watch.isOpen, isFalse);
    expect(watch.joined, isTrue);
    expect(watch.audible, isTrue);
  });

  testWidgets('the sidebar card shows while tuned in elsewhere', (
    tester,
  ) async {
    final server = _FakeServer();
    server.start(server.video('aaaaaaaaaa1', 'Opening film', 600));
    final watch = WatchController.withTransport(
      server.call,
      clock: () => server.now,
    );
    await watch.refreshInfo();
    var opened = 0;
    Widget dock({bool hidden = false}) => _app(
      Align(
        alignment: Alignment.bottomCenter,
        child: SizedBox(
          width: 260,
          child: WatchDock(
            watch: watch,
            hidden: hidden,
            onOpen: () => opened += 1,
          ),
        ),
      ),
    );
    await tester.pumpWidget(dock());
    expect(find.byKey(const ValueKey('watch-dock')), findsNothing);

    watch.join();
    await tester.pumpAndSettle();
    expect(find.text('Opening film'), findsOneWidget);
    expect(find.text('Watching'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('watch-dock-play')));
    await tester.pump();
    expect(watch.room.playing, isFalse);
    await tester.tap(find.text('Opening film'));
    expect(opened, 1);

    // The Watch tab in front hides the card.
    await tester.pumpWidget(dock(hidden: true));
    expect(find.byKey(const ValueKey('watch-dock')), findsNothing);
    await tester.pumpWidget(dock());
    await tester.tap(find.byKey(const ValueKey('watch-dock-leave')));
    await tester.pumpAndSettle();
    expect(watch.joined, isFalse);
    expect(find.byKey(const ValueKey('watch-dock')), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  test('YouTube sign-in: only Google pages, and how it is recognised', () {
    expect(youtubeSignInUri.host, 'accounts.google.com');
    expect(
      youtubeSignInAllows('https://accounts.google.com/v3/signin'),
      isTrue,
    );
    expect(youtubeSignInAllows('https://www.youtube.com/'), isTrue);
    expect(youtubeSignInAllows('https://myaccount.google.com/x'), isTrue);
    expect(youtubeSignInAllows('http://accounts.google.com/'), isFalse);
    expect(youtubeSignInAllows('https://google.com.evil.example/'), isFalse);
    expect(youtubeSignInAllows('https://evilyoutube.com/'), isFalse);
    expect(youtubeSignInFinishedAt('https://www.youtube.com/'), isTrue);
    expect(
      youtubeSignInFinishedAt('https://accounts.google.com/signin'),
      isFalse,
    );
    expect(YouTubeSession.cookiesShowSignIn('PREF=f6=4; SAPISID=abc'), isTrue);
    expect(
      YouTubeSession.cookiesShowSignIn('__Secure-3PAPISID=x; YSC=1'),
      isTrue,
    );
    expect(
      YouTubeSession.cookiesShowSignIn('PREF=f6=4; VISITOR_INFO1=a'),
      isFalse,
    );
    expect(YouTubeSession.cookiesShowSignIn('NOTSAPISID=1'), isFalse);
  });

  testWidgets('without control the buttons are off but adding still works', (
    tester,
  ) async {
    final server = _FakeServer()..canControl = false;
    server.start(server.video('aaaaaaaaaa1', 'Opening film', 600));
    server.queue.add({
      ...server.video('bbbbbbbbbb2', 'Someone else\'s', 100),
      'id': 5,
      'addedBy': {'id': '8', 'name': 'Ajax'},
    });
    server.queue.add({
      ...server.video('bbbbbbbbbb3', 'Mine', 100),
      'id': 6,
      'addedBy': {'id': '7', 'name': 'Tristan'},
    });
    await open(tester, server, size: const Size(820, 900));
    expect(find.byKey(const ValueKey('watch-skip')), findsNothing);
    final before = server.requests.length;
    await tester.tap(find.byKey(const ValueKey('watch-play-pause')));
    await tester.pump();
    expect(server.requests.length, before);
    expect(find.byKey(const ValueKey('watch-remove-5')), findsNothing);
    expect(find.byKey(const ValueKey('watch-remove-6')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('Server Admin turns Watch and member control on and off', (
    tester,
  ) async {
    final server = _FakeServer();
    final watch = WatchController.withTransport(server.call);
    await tester.pumpWidget(_app(WatchAdminSection(watch: watch)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('watch-member-control')));
    await tester.pumpAndSettle();
    expect(server.memberControl, isFalse);
    expect(
      find.textContaining('Only admins control the video'),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('watch-enabled')));
    await tester.pumpAndSettle();
    expect(server.enabled, isFalse);
    expect(find.text('Off'), findsOneWidget);
  });

  final previewDir = Platform.environment['YAPPA_PREVIEW_DIR'];
  testWidgets('renders preview images', (tester) async {
    await tester.runAsync(_loadRealFonts);
    tester.view.physicalSize = const Size(2560, 1520);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    autoUpdateGoldenFiles = true;
    Future<void> shot(String name) => expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('$previewDir/$name.png'),
    );
    try {
      final server = _FakeServer();
      final watch = WatchController.withTransport(
        server.call,
        clock: () => server.now,
      );
      await watch.refreshInfo();
      await tester.pumpWidget(
        _app(
          ServerWatchView(
            watch: watch,
            currentUserId: '7',
            playerBuilder: (_) => Center(
              child: AspectRatio(
                aspectRatio: 16 / 9,
                child: Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(YappaRadii.control),
                    gradient: const LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [Color(0xFF1B2735), Color(0xFF090A0F)],
                    ),
                  ),
                  alignment: Alignment.center,
                  child: const Text(
                    'YouTube video plays here',
                    style: TextStyle(color: Colors.white38, fontSize: 18),
                  ),
                ),
              ),
            ),
          ),
          fontFamily: 'YappaInter',
        ),
      );
      await tester.pumpAndSettle();
      await shot('watch-empty');

      server.start(
        server.video('aaaaaaaaaa1', 'The making of a tiny planet', 1325),
      );
      for (final title in [
        'Cats being cats',
        'Speedrun explained in 12 minutes',
        'Lo-fi beats to chat to',
      ]) {
        server.queue.add({
          ...server.video(
            'q${server.nextQueueId}'.padRight(11, 'x'),
            title,
            245 * server.nextQueueId,
          ),
          'id': server.nextQueueId++,
          'addedBy': {'id': '8', 'name': 'Ajax'},
        });
      }
      server.now += 412000;
      server.lastAction = {
        'kind': 'seek',
        'by': {'id': '8', 'name': 'Ajax'},
        'at': server.now,
      };
      watch.handleRealtimeState(server.state());
      await tester.pumpAndSettle();
      await shot('watch-playing');
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    } finally {
      autoUpdateGoldenFiles = false;
    }
  }, skip: previewDir == null);
}
