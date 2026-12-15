import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yappa/app/theme.dart';
import 'package:yappa/data/api_client.dart';
import 'package:yappa/data/tts_controller.dart';
import 'package:yappa/features/tts/server_voices_view.dart';
import 'package:yappa/features/tts/tts_add_voice_dialog.dart';
import 'package:yappa/features/tts/tts_admin_section.dart';
import 'package:yappa/features/tts/tts_composer_button.dart';
import 'package:yappa/features/tts/tts_voice_recorder.dart';
import 'package:yappa/models/channel_layout_model.dart';
import 'package:yappa/models/tts_model.dart';

const _base = 'http://127.0.0.1:4100';

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

/// A small stand-in for the server's custom voice routes.
class _FakeServer {
  bool manager = false;
  bool enabled = true;
  bool engineReady = true;
  bool engineConfigured = true;
  int limit = 3;
  String? chosen;
  String? voiceKey;
  final voices = <Map<String, dynamic>>[
    {
      'id': 'aaaaaaaa-0000-0000-0000-000000000001',
      'name': 'Ajax',
      'seconds': 12.4,
      'ownerId': '2',
      'ownerName': 'Ajax',
      'mine': true,
      'shareState': 'private',
    },
    {
      'id': 'aaaaaaaa-0000-0000-0000-000000000002',
      'name': 'Narrator',
      'seconds': 15,
      'ownerId': '1',
      'ownerName': 'Tristan',
      'mine': false,
      'shareState': 'shared',
    },
  ];
  final requests = <String>[];
  final bodies = <Map<String, dynamic>>[];
  Uint8List? uploaded;
  String? uploadedName;
  String? uploadError;

  Map<String, dynamic> tts() => {
    'enabled': true,
    'toolsReady': true,
    'ready': true,
    'announceNames': true,
    'voiceChoice': true,
    'maxChars': 1000,
    'defaultVoice': 'en_US-lessac-medium',
    'muted': false,
    'canManage': manager,
    'voices': [
      {
        'key': 'en_GB-alan-medium',
        'name': 'Alan',
        'languageName': 'English (Great Britain)',
        'quality': 'medium',
        'speakers': 1,
        'source': 'catalog',
        'enabled': true,
      },
      {
        'key': 'en_US-lessac-medium',
        'name': 'Lessac',
        'languageName': 'English (United States)',
        'quality': 'medium',
        'speakers': 1,
        'source': 'builtin',
        'enabled': true,
      },
    ],
    'me': {
      'voiceKey': voiceKey,
      'speaker': null,
      'speak': true,
      'customVoiceId': chosen,
    },
    if (manager) 'ignoredUserIds': <String>[],
    if (manager) 'installs': <Object>[],
    'custom': {
      'enabled': enabled,
      'active': enabled,
      'engineReady': engineReady,
      'engineConfigured': engineConfigured,
      'engineReason': engineConfigured
          ? (engineReady ? null : 'GPU is busy')
          : 'Not set up',
      'perMemberLimit': limit,
      'voices': enabled || manager ? voices : <Object>[],
      if (manager)
        'engine': {
          'configured': engineConfigured,
          'available': engineReady,
          'warm': false,
          'model': engineConfigured ? 'Chatterbox Multilingual V3' : '',
          'reason': engineReady ? null : 'GPU is busy',
        },
    },
  };

  Future<http.Response> handle(http.Request request) async {
    final path = request.url.path;
    requests.add('${request.method} $path');
    Map<String, dynamic> body = const {};
    if (request.headers['content-type']?.contains('json') == true &&
        request.body.isNotEmpty) {
      body = jsonDecode(request.body) as Map<String, dynamic>;
      bodies.add(body);
    }
    http.Response ok() => _json({'ok': true, 'tts': tts()});
    if (path.startsWith('/api/tts/audio/')) {
      return http.Response.bytes(utf8.encode('audio'), 200);
    }
    if (path == '/api/tts/me') {
      if (body.containsKey('customVoiceId')) {
        chosen = body['customVoiceId'] as String?;
      } else if (body.containsKey('voiceKey')) {
        voiceKey = body['voiceKey'] as String?;
        chosen = null;
      }
      return ok();
    }
    if (path == '/api/tts/custom-settings') {
      if (body['enabled'] is bool) enabled = body['enabled'] as bool;
      if (body['perMemberLimit'] is int) limit = body['perMemberLimit'] as int;
      return ok();
    }
    if (path == '/api/tts/preview') {
      return _json({
        'ok': true,
        'audioKey': 'builtin-sample',
        'mime': 'audio/wav',
        'durationMs': 400,
      });
    }
    if (path == '/api/tts/custom-voices' && request.method == 'POST') {
      if (uploadError != null) {
        return _json({
          'ok': false,
          'error': {'code': 'tts_voice_audio', 'message': uploadError},
        }, 400);
      }
      uploaded = request.bodyBytes;
      uploadedName = request.url.queryParameters['name'];
      expect(request.url.queryParameters['confirmed'], '1');
      const id = 'aaaaaaaa-0000-0000-0000-000000000009';
      voices.add({
        'id': id,
        'name': uploadedName,
        'seconds': 8.0,
        'ownerId': '2',
        'ownerName': 'Ajax',
        'mine': true,
        'shareState': 'private',
      });
      return _json({'ok': true, 'voiceId': id, 'tts': tts()});
    }
    final match = RegExp(
      r'^/api/tts/custom-voices/([a-f0-9-]+)(/\w+)?$',
    ).firstMatch(path);
    if (match != null) {
      final voice = voices.firstWhere((entry) => entry['id'] == match[1]);
      if (match[2] == '/preview') {
        return _json({
          'ok': true,
          'audioKey': 'custom-sample',
          'mime': 'audio/wav',
          'durationMs': 400,
        });
      }
      if (match[2] == '/reference') {
        return http.Response.bytes(utf8.encode('RIFFreference'), 200);
      }
      if (request.method == 'DELETE') {
        voices.remove(voice);
        if (chosen == voice['id']) chosen = null;
        return ok();
      }
      if (body['name'] is String) voice['name'] = body['name'];
      if (body['shared'] == true) {
        voice['shareState'] = manager ? 'shared' : 'requested';
      } else if (body['shared'] == false) {
        voice['shareState'] = 'private';
      }
      return ok();
    }
    return ok();
  }
}

class _FakeRecorder implements TtsVoiceRecorder {
  final controller = StreamController<Uint8List>();
  bool stopped = false;
  bool failStart = false;

  @override
  int get sampleRate => 1000;

  @override
  Future<Stream<Uint8List>> start() async {
    if (failStart) throw StateError('no microphone');
    return controller.stream;
  }

  @override
  Future<void> stop() async => stopped = true;

  @override
  Future<void> dispose() async {}

  /// One second of a loud square wave.
  void second() {
    final data = ByteData(sampleRate * 2);
    for (var i = 0; i < sampleRate; i += 1) {
      data.setInt16(i * 2, i.isEven ? 12000 : -12000, Endian.little);
    }
    controller.add(data.buffer.asUint8List());
  }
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
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;
  late _FakeServer server;
  late TtsController tts;
  late List<String> played;

  Future<void> settle() async {
    for (var i = 0; i < 20; i += 1) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    dir = await Directory.systemTemp.createTemp('yappa-voices-test');
    server = _FakeServer();
    played = [];
    tts = TtsController(
      api: ApiClient(clientFactory: (_) => MockClient(server.handle)),
      currentVoiceChannelId: () => '7',
    );
    tts.debugCacheDir = dir;
    tts.debugPlayer = (file, clip, volume) async {
      expect(file.existsSync(), isTrue);
      played.add(clip.audioKey);
    };
    tts.attach(serverId: 's1', baseUrl: _base, token: 't');
    await settle();
  });

  tearDown(() async {
    tts.dispose();
    await dir.delete(recursive: true);
  });

  Widget host(Widget child) => MaterialApp(
    theme: ThemeData.dark(useMaterial3: true),
    home: Scaffold(body: child),
  );

  // Lets real file and timer work finish between frames. A spinner means
  // something is still running (a slow disk, for example), so wait for it
  // rather than for a fixed time.
  // [until] names what the step is waiting for when nothing on screen
  // shows it, such as a file being written before it is played.
  Future<void> pumpReal(WidgetTester tester, {bool Function()? until}) async {
    for (var i = 0; i < 250; i += 1) {
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      final busy = find.byType(CircularProgressIndicator).evaluate().isNotEmpty;
      if (i >= 5 && !busy && (until == null || until())) break;
    }
    await tester.pumpAndSettle();
  }

  test('custom voices parse, and the Voices app has a name', () {
    final info = ServerTts.fromJson(
      (server
            ..manager = true
            ..chosen = 'aaaaaaaa-0000-0000-0000-000000000001')
          .tts(),
    );
    expect(info.canManage, isTrue);
    expect(info.custom.active, isTrue);
    expect(info.custom.engineConfigured, isTrue);
    expect(info.custom.engineModel, 'Chatterbox Multilingual V3');
    expect(info.custom.mineCount, 1);
    expect(info.effectiveCustomVoice?.name, 'Ajax');
    expect(info.custom.voices.last.shared, isTrue);
    // A server from before custom voices.
    final old = ServerTts.fromJson({'enabled': true, 'me': <String, Object>{}});
    expect(old.custom.active, isFalse);
    expect(old.effectiveCustomVoice, isNull);
    expect(ServerAppIds.all, contains(ServerAppIds.voices));
    expect(ServerAppIds.title(ServerAppIds.voices), 'Voices');
  });

  test('recordings become WAV files and levels follow loudness', () {
    final pcm = Uint8List.fromList([0, 64, 0, 192, 1]);
    final wav = wavFromPcm16(pcm, 48000);
    expect(ascii.decode(wav.sublist(0, 4)), 'RIFF');
    expect(ascii.decode(wav.sublist(8, 12)), 'WAVE');
    final header = ByteData.sublistView(wav);
    expect(header.getUint32(24, Endian.little), 48000);
    expect(header.getUint16(22, Endian.little), 1);
    expect(header.getUint32(40, Endian.little), 4);
    expect(wav.length, 48);
    expect(pcm16Level(Uint8List(200)), 0);
    expect(pcm16Level(Uint8List.fromList([0, 64, 0, 192])), greaterThan(0.8));
    expect(pcm16Level(Uint8List(0)), 0);
  });

  test('controller adds, chooses, previews, shares and removes', () async {
    final id = await tts.addCustomVoice(
      name: 'My voice',
      audio: Uint8List.fromList(utf8.encode('RIFFdata')),
    );
    expect(id, 'aaaaaaaa-0000-0000-0000-000000000009');
    expect(server.uploadedName, 'My voice');
    expect(utf8.decode(server.uploaded!), 'RIFFdata');
    expect(tts.info.custom.voices.length, 3);

    await tts.setCustomVoice(id);
    expect(server.bodies.last, {'customVoiceId': id});
    expect(tts.info.effectiveCustomVoice?.name, 'My voice');

    await tts.previewCustomVoice(id!);
    expect(played, ['custom-sample']);
    await tts.playCustomVoiceRecording(tts.info.custom.voiceFor(id)!);
    expect(played.last, 'recording');

    await tts.setCustomVoiceShared(id, true);
    expect(tts.info.custom.voiceFor(id)!.shareRequested, isTrue);
    await tts.renameCustomVoice(id, 'Renamed');
    expect(tts.info.custom.voiceFor(id)!.name, 'Renamed');
    await tts.removeCustomVoice(id);
    expect(tts.info.custom.voiceFor(id), isNull);
    expect(tts.info.effectiveCustomVoice, isNull);

    // Choosing a built-in voice ends the custom choice.
    await tts.setCustomVoice('aaaaaaaa-0000-0000-0000-000000000001');
    await tts.setVoice('en_GB-alan-medium');
    expect(tts.info.myCustomVoiceId, isNull);

    server.uploadError = 'Record or upload at least 6 seconds of speech.';
    await expectLater(
      tts.addCustomVoice(name: 'Short', audio: Uint8List(10)),
      throwsA(
        isA<ApiException>().having(
          (error) => error.message,
          'message',
          contains('at least 6 seconds'),
        ),
      ),
    );
  });

  testWidgets('Voices tab lists, selects and manages voices', (tester) async {
    tester.view.physicalSize = const Size(1200, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    String? added;
    await tester.pumpWidget(
      host(ServerVoicesView(tts: tts, addVoice: (_) async => added)),
    );
    await pumpReal(tester);

    expect(find.text('My voices'), findsOneWidget);
    expect(find.text('Ajax'), findsOneWidget);
    expect(find.text('Narrator'), findsOneWidget);
    expect(find.text('By Tristan · 15 second recording'), findsOneWidget);
    expect(find.text('Shared'), findsOneWidget);
    expect(find.text('Server default'), findsOneWidget);
    expect(find.byKey(const ValueKey('voices-engine-notice')), findsNothing);
    // Nothing chosen yet: the server default is in use.
    expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);

    // Picking my own voice.
    await tester.tap(find.text('Ajax'));
    await pumpReal(tester);
    expect(server.chosen, 'aaaaaaaa-0000-0000-0000-000000000001');
    expect(find.text('Used when your custom voice cannot speak.'), findsOne);

    // Hearing it goes through the cloning engine.
    await tester.tap(find.byTooltip('Hear this voice').first);
    await pumpReal(tester, until: () => played.isNotEmpty);
    expect(played, ['custom-sample']);

    // My voice has a menu; someone else's shared voice does not.
    expect(
      find.byKey(
        const ValueKey('voices-menu-aaaaaaaa-0000-0000-0000-000000000002'),
      ),
      findsNothing,
    );
    await tester.tap(
      find.byKey(
        const ValueKey('voices-menu-aaaaaaaa-0000-0000-0000-000000000001'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Play the recording'), findsOneWidget);
    await tester.tap(find.text('Ask to share with the server'));
    await pumpReal(tester);
    expect(find.text('Waiting for approval'), findsOneWidget);

    // Back to a built-in voice.
    await tester.tap(find.text('Alan'));
    await pumpReal(tester);
    expect(server.voiceKey, 'en_GB-alan-medium');
    expect(server.chosen, isNull);

    // A voice that was just made is chosen straight away.
    server.voices.add({
      'id': 'aaaaaaaa-0000-0000-0000-000000000009',
      'name': 'Fresh',
      'seconds': 9,
      'ownerId': '2',
      'ownerName': 'Ajax',
      'mine': true,
      'shareState': 'private',
    });
    added = 'aaaaaaaa-0000-0000-0000-000000000009';
    await tester.tap(find.byKey(const ValueKey('voices-add')));
    await pumpReal(tester);
    expect(server.chosen, added);
    expect(find.text('Fresh'), findsOneWidget);

    // Deleting asks first.
    await tester.tap(
      find.byKey(
        const ValueKey('voices-menu-aaaaaaaa-0000-0000-0000-000000000009'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(find.text('Delete Fresh?'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await pumpReal(tester);
    expect(find.text('Fresh'), findsNothing);

    // At the limit, adding is not offered; a quiet engine is explained.
    server
      ..limit = 1
      ..engineReady = false;
    await tester.runAsync(tts.refresh);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<FilledButton>(find.byKey(const ValueKey('voices-add')))
          .onPressed,
      isNull,
    );
    expect(find.byKey(const ValueKey('voices-engine-notice')), findsOneWidget);
    // It says why, so a voice that is not heard is not a mystery.
    expect(find.textContaining('(GPU is busy)'), findsOneWidget);
    expect(find.byTooltip('Hear this voice'), findsNothing);

    // Switched off by the server.
    server.enabled = false;
    await tester.runAsync(tts.refresh);
    await tester.pumpAndSettle();
    expect(find.textContaining('switched off on this server'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('adding a voice by recording', (tester) async {
    tester.view.physicalSize = const Size(1200, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final recorder = _FakeRecorder();
    await tester.pumpWidget(
      host(
        Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              await showDialog<String>(
                context: context,
                builder: (_) => TtsAddVoiceDialog(
                  tts: tts,
                  createRecorder: () => recorder,
                  pickFile: () async => null,
                ),
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    FilledButton create() => tester.widget<FilledButton>(
      find.byKey(const ValueKey('tts-voice-create')),
    );
    expect(create().onPressed, isNull);

    // Too short a recording is refused.
    await tester.tap(find.byKey(const ValueKey('tts-record-button')));
    await tester.pump();
    recorder.second();
    await tester.pump();
    await tester.pump();
    expect(find.text('1.0 s'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('tts-record-button')));
    await pumpReal(tester);
    expect(find.text('Keep talking for at least 6 seconds.'), findsOneWidget);
    expect(recorder.stopped, isTrue);
    expect(create().onPressed, isNull);
  });

  testWidgets('a long enough recording is uploaded as a WAV', (tester) async {
    tester.view.physicalSize = const Size(1200, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final recorder = _FakeRecorder();
    String? result;
    await tester.pumpWidget(
      host(
        Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              result = await showDialog<String>(
                context: context,
                builder: (_) => TtsAddVoiceDialog(
                  tts: tts,
                  createRecorder: () => recorder,
                  pickFile: () async => null,
                ),
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('tts-record-button')));
    await tester.pump();
    for (var i = 0; i < 8; i += 1) {
      recorder.second();
      await tester.pump();
    }
    await tester.pump();
    expect(find.text('8.0 s'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('tts-record-button')));
    await pumpReal(tester);
    expect(find.text('Record again'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('tts-record-listen')));
    await pumpReal(tester, until: () => played.isNotEmpty);
    expect(played, ['recording']);

    final create = find.byKey(const ValueKey('tts-voice-create'));
    // Still needs the consent tick.
    expect(tester.widget<FilledButton>(create).onPressed, isNull);
    await tester.tap(find.byKey(const ValueKey('tts-voice-consent')));
    await tester.pump();
    await tester.tap(create);
    await tester.pump();
    expect(find.text('Give the voice a name.'), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('tts-voice-name')),
      'Sounds like me',
    );
    await tester.tap(create);
    await pumpReal(tester);

    expect(result, 'aaaaaaaa-0000-0000-0000-000000000009');
    expect(server.uploadedName, 'Sounds like me');
    final wav = server.uploaded!;
    expect(ascii.decode(wav.sublist(0, 4)), 'RIFF');
    expect(ByteData.sublistView(wav).getUint32(24, Endian.little), 1000);
    expect(wav.length, 44 + 8 * 2000);
  });

  testWidgets('adding a voice from a file, and server refusals', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    server.uploadError = 'That recording is mostly silence.';
    await tester.pumpWidget(
      host(
        TtsAddVoiceDialog(
          tts: tts,
          createRecorder: _FakeRecorder.new,
          pickFile: () async =>
              ('grandpa story.mp3', Uint8List.fromList(utf8.encode('mp3'))),
        ),
      ),
    );
    await tester.tap(find.text('Upload'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('tts-upload-pick')));
    await tester.pumpAndSettle();
    expect(find.text('grandpa story.mp3'), findsOneWidget);
    // The file's name is offered as the voice's name.
    expect(find.text('grandpa story'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('tts-voice-consent')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('tts-voice-create')));
    await pumpReal(tester);
    expect(find.text('That recording is mostly silence.'), findsOneWidget);
    expect(server.uploaded, isNull);
  });

  testWidgets('a microphone that will not open is explained', (tester) async {
    final recorder = _FakeRecorder()..failStart = true;
    await tester.pumpWidget(
      host(
        TtsAddVoiceDialog(
          tts: tts,
          createRecorder: () => recorder,
          pickFile: () async => null,
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('tts-record-button')));
    await tester.pumpAndSettle();
    expect(find.textContaining('microphone could not be opened'), findsOne);
  });

  testWidgets('Server Admin: switch, engine state and share requests', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1400, 2200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    server
      ..manager = true
      ..enabled = false
      ..engineConfigured = false
      ..engineReady = false;
    server.voices.first['shareState'] = 'requested';
    await tester.runAsync(tts.refresh);
    await tester.pumpWidget(host(TtsAdminSection(tts: tts, members: const [])));
    await pumpReal(tester);

    expect(find.text('Custom voices'), findsOneWidget);
    expect(find.textContaining('setup.sh'), findsOneWidget);
    expect(
      tester
          .widget<Switch>(find.byKey(const ValueKey('tts-custom-enabled')))
          .value,
      isFalse,
    );
    await tester.tap(find.byKey(const ValueKey('tts-custom-enabled')));
    await pumpReal(tester);
    expect(server.enabled, isTrue);
    expect(find.textContaining('A Voices tab appears'), findsOneWidget);

    // A member asked to share their voice.
    expect(find.text('Waiting for your approval'), findsOneWidget);
    expect(
      find.text('Ajax wants everyone to be able to use it'),
      findsOneWidget,
    );
    await tester.tap(find.byTooltip('Play the recording'));
    await pumpReal(tester, until: () => played.isNotEmpty);
    expect(played, ['recording']);
    await tester.tap(find.widgetWithText(FilledButton, 'Approve'));
    await pumpReal(tester);
    expect(server.voices.first['shareState'], 'shared');
    expect(find.text('Waiting for your approval'), findsNothing);

    server
      ..engineConfigured = true
      ..engineReady = true;
    await tester.runAsync(tts.refresh);
    await tester.pumpAndSettle();
    expect(
      find.textContaining(
        'Voice cloning engine connected (Chatterbox Multilingual V3)',
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('the TTS options say when a custom voice is in use', (
    tester,
  ) async {
    server.chosen = 'aaaaaaaa-0000-0000-0000-000000000001';
    await tester.runAsync(tts.refresh);
    await tester.pumpWidget(host(TtsOptionsDialog(tts: tts)));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('tts-custom-voice-note')), findsOneWidget);
    expect(find.textContaining('your custom voice, Ajax'), findsOneWidget);
  });

  // Renders preview images for design review. Only runs when asked:
  //   YAPPA_PREVIEW_DIR=/some/dir flutter test test/tts_voices_test.dart
  final previewDir = Platform.environment['YAPPA_PREVIEW_DIR'];
  testWidgets('renders preview images', (tester) async {
    await tester.runAsync(_loadRealFonts);
    tester.view.physicalSize = const Size(1800, 1700);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    autoUpdateGoldenFiles = true;
    final theme = ThemeData.dark(
      useMaterial3: true,
    ).copyWith(scaffoldBackgroundColor: NewChatColors.panel);
    Widget shown(Widget child) => MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: theme.copyWith(
        textTheme: theme.textTheme.apply(fontFamily: 'YappaInter'),
      ),
      home: Scaffold(body: child),
    );
    try {
      server
        ..manager = true
        ..chosen = 'aaaaaaaa-0000-0000-0000-000000000001';
      server.voices.first['shareState'] = 'requested';
      await tester.runAsync(tts.refresh);
      await tester.pumpWidget(shown(ServerVoicesView(tts: tts)));
      await pumpReal(tester);
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('$previewDir/voices-tab.png'),
      );
      await tester.pumpWidget(
        shown(
          TtsAddVoiceDialog(
            tts: tts,
            createRecorder: _FakeRecorder.new,
            pickFile: () async => null,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('$previewDir/voices-add.png'),
      );
      await tester.pumpWidget(
        shown(TtsAdminSection(tts: tts, members: const [])),
      );
      await pumpReal(tester);
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('$previewDir/voices-admin.png'),
      );
    } finally {
      autoUpdateGoldenFiles = false;
    }
  }, skip: previewDir == null);
}
