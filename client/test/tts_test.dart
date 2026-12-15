import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yappa/data/api_client.dart';
import 'package:yappa/data/tts_controller.dart';
import 'package:yappa/features/tts/tts_admin_section.dart';
import 'package:yappa/features/tts/tts_composer_button.dart';
import 'package:yappa/models/tts_model.dart';

const _base = 'http://127.0.0.1:4100';

http.Response _json(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

Map<String, dynamic> _tts({
  bool speak = true,
  String? voiceKey,
  bool owner = false,
  bool enabled = true,
}) => {
  'enabled': enabled,
  'toolsReady': true,
  'ready': enabled,
  'announceNames': true,
  'voiceChoice': true,
  'maxChars': 1000,
  'defaultVoice': 'en_US-lessac-medium',
  'muted': false,
  'voices': [
    {
      'key': 'en_GB-alan-medium',
      'name': 'Alan',
      'language': 'en_GB',
      'languageName': 'English (Great Britain)',
      'quality': 'medium',
      'speakers': 1,
      'source': 'catalog',
      'enabled': true,
      'sizeBytes': 63201294,
    },
    {
      'key': 'en_US-lessac-medium',
      'name': 'Lessac',
      'language': 'en_US',
      'languageName': 'English (United States)',
      'quality': 'medium',
      'speakers': 1,
      'source': 'builtin',
      'enabled': true,
      'sizeBytes': 63201294,
    },
  ],
  'me': {'voiceKey': voiceKey, 'speaker': null, 'speak': speak},
  if (owner) 'ignoredUserIds': <String>[],
  if (owner)
    'installs': [
      {
        'key': 'en_US-amy-low',
        'state': 'downloading',
        'receivedBytes': 10,
        'totalBytes': 40,
        'error': null,
      },
    ],
};

Map<String, dynamic> _clip(String key, {String channelId = '7'}) => {
  'id': 'm:$key',
  'sequence': 1,
  'channelId': channelId,
  'userId': '2',
  'audioKey': key,
  'mime': 'audio/mpeg',
  'durationMs': 900,
  'last': true,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('server TTS parses and resolves the voice in use', () {
    final info = ServerTts.fromJson(_tts(voiceKey: 'en_GB-alan-medium'));
    expect(info.ready, isTrue);
    expect(info.voices.map((voice) => voice.name), ['Alan', 'Lessac']);
    expect(info.effectiveVoice?.key, 'en_GB-alan-medium');
    expect(info.voices.last.builtin, isTrue);
    expect(info.voices.first.label, 'Alan · English (Great Britain)');
    expect(info.voices.first.qualityLabel, 'Standard');
    expect(
      ServerTts.fromJson(_tts()).effectiveVoice?.key,
      'en_US-lessac-medium',
    );
    expect(ServerTts.fromJson(const {}).enabled, isFalse);
    expect(
      ServerTts.fromJson(_tts(owner: true)).installs.single.progress,
      0.25,
    );

    expect(TtsClip.fromJson(_clip('abcDEF_-1234'))?.extension, 'mp3');
    expect(TtsClip.fromJson(_clip('../../etc/passwd')), isNull);
    expect(TtsClip.fromJson(_clip('short')), isNull);
  });

  group('controller', () {
    late Directory dir;
    late List<String> requests;
    late List<Map<String, dynamic>> bodies;
    late List<String> played;
    late List<double> volumes;
    late Map<String, double> personVolumes;
    late List<bool> playingChanges;
    late TtsController tts;
    String? voiceChannel;
    Completer<void>? gate;
    var speakStatus = 200;

    /// Lets pending work run. With [until], keeps waiting (up to ten
    /// seconds) for that to hold, since downloads and file writes take as
    /// long as the machine makes them take.
    Future<void> settle({bool Function()? until}) async {
      for (var i = 0; i < 20; i += 1) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      if (until == null) return;
      for (var i = 0; i < 2000 && !until(); i += 1) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    }

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('yappa-tts-test');
      requests = [];
      bodies = [];
      played = [];
      volumes = [];
      personVolumes = {};
      playingChanges = [];
      voiceChannel = '7';
      gate = null;
      speakStatus = 200;
      final api = ApiClient(
        clientFactory: (_) => MockClient((request) async {
          requests.add('${request.method} ${request.url.path}');
          if (request.body.isNotEmpty) {
            bodies.add(jsonDecode(request.body) as Map<String, dynamic>);
          }
          final path = request.url.path;
          if (path.startsWith('/api/tts/audio/')) {
            if (path.endsWith('missing-clip')) return _json({'ok': false}, 404);
            return http.Response.bytes(utf8.encode('audio:$path'), 200);
          }
          if (path == '/api/tts/speak') {
            if (speakStatus != 200) {
              return _json({
                'ok': false,
                'error': {'code': 'tts_queue_full', 'message': 'Catching up.'},
              }, speakStatus);
            }
            return _json({'ok': true, 'spoken': true, 'chunks': 1});
          }
          if (path == '/api/tts/me') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            return _json({
              'ok': true,
              'tts': _tts(
                speak: body['speak'] != false,
                voiceKey: body['voiceKey'] as String?,
              ),
            });
          }
          if (path == '/api/tts/preview') {
            return _json({
              'ok': true,
              'audioKey': 'preview-clip',
              'mime': 'audio/wav',
              'durationMs': 500,
            });
          }
          return _json({'ok': true, 'tts': _tts()});
        }),
      );
      tts = TtsController(
        api: api,
        currentVoiceChannelId: () => voiceChannel,
        onPlayingChanged: playingChanges.add,
        personVolume: (userId) => personVolumes[userId] ?? 1.0,
      );
      tts.debugCacheDir = dir;
      tts.debugPlayer = (file, clip, volume) async {
        expect(file.existsSync(), isTrue);
        played.add(clip.audioKey);
        volumes.add(volume);
        await gate?.future;
      };
      tts.attach(serverId: 's1', baseUrl: _base, token: 't');
      await settle(until: () => tts.info.ready);
    });

    tearDown(() async {
      tts.dispose();
      await dir.delete(recursive: true);
    });

    test('plays at full volume by default, scaled per person', () async {
      tts.handleSpeak(_clip('clip-one-1'));
      await settle(until: () => played.length == 1 && !tts.playing);
      expect(tts.volume, 1.0);
      expect(volumes.last, 1.0);
      // The volume set for a person in the call applies to their TTS.
      personVolumes['2'] = 0.5;
      await tts.setVolume(0.8);
      tts.handleSpeak(_clip('clip-two-2'));
      await settle(until: () => played.length == 2 && !tts.playing);
      expect(volumes.last, closeTo(0.8 * 0.8 * 0.5, 1e-9));
      // Turning someone up cannot go past the player's full volume.
      personVolumes['2'] = 1.5;
      await tts.setVolume(1.0);
      expect(tts.volumeForSpeaker('2'), 1.0);
      expect(tts.volumeForSpeaker('3'), 1.0);
    });

    test('loads what the server offers', () {
      expect(requests, contains('GET /api/tts'));
      expect(tts.info.ready, isTrue);
      expect(tts.willSpeakIn('7'), isTrue);
      expect(tts.willSpeakIn('8'), isFalse);
    });

    test('plays clips in order and reports when speech is playing', () async {
      gate = Completer<void>();
      tts.handleSpeak(_clip('clip-one-1'));
      tts.handleSpeak(_clip('clip-two-2'));
      await settle(until: () => played.isNotEmpty);
      expect(played, ['clip-one-1']);
      expect(tts.playing, isTrue);
      expect(playingChanges, [true]);
      gate!.complete();
      await settle(until: () => played.length == 2 && !tts.playing);
      expect(played, ['clip-one-1', 'clip-two-2']);
      expect(tts.playing, isFalse);
      expect(playingChanges, [true, false]);
      // Played clips are deleted.
      expect(dir.listSync(), isEmpty);
    });

    test(
      'ignores clips for another call, bad clips and failed downloads',
      () async {
        tts.handleSpeak(_clip('other-call', channelId: '9'));
        tts.handleSpeak({'audioKey': '../bad'});
        tts.handleSpeak(_clip('missing-clip'));
        tts.handleSpeak(_clip('good-clip-1'));
        await settle(until: () => playingChanges.length == 2);
        expect(played, ['good-clip-1']);
        expect(playingChanges, [true, false]);
      },
    );

    test('stop and leaving the call drop what is queued', () async {
      gate = Completer<void>();
      tts.handleSpeak(_clip('clip-one-1'));
      tts.handleSpeak(_clip('clip-two-2'));
      // The first clip must be playing before the stop arrives.
      await settle(until: () => played.isNotEmpty);
      tts.handleStop('7');
      await settle(until: () => playingChanges.length == 2);
      expect(tts.playing, isFalse);
      expect(playingChanges, [true, false]);
      gate!.complete();
      await settle();
      expect(played, ['clip-one-1']);

      // A clip that arrives after leaving is not played.
      gate = null;
      voiceChannel = null;
      tts.handleSpeak(_clip('clip-three'));
      await settle();
      expect(played, ['clip-one-1']);
    });

    test('"Don\'t play TTS for me" is kept on this device', () async {
      await tts.setDeafened(true);
      tts.handleSpeak(_clip('clip-one-1'));
      await settle();
      expect(played, isEmpty);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('yappa_tts_deafened'), isTrue);
      await tts.setVolume(0.4);
      expect(prefs.getDouble('yappa_tts_volume'), 0.4);
    });

    test('speaks sent messages only when TTS applies', () async {
      requests.clear();
      await tts.speak('hello', channelId: '7');
      expect(requests, ['POST /api/tts/speak']);
      expect(bodies.last, {
        'text': 'hello',
        'channelId': '7',
        'hasImage': false,
      });

      requests.clear();
      await tts.speak('hello', channelId: '8');
      await tts.speak('   ', channelId: '7');
      voiceChannel = null;
      await tts.speak('hello', channelId: '7');
      expect(requests, isEmpty);

      voiceChannel = '7';
      await tts.setSpeak(false);
      requests.clear();
      await tts.speak('hello', channelId: '7');
      expect(requests, isEmpty);
      await tts.setSpeak(true);

      speakStatus = 429;
      await tts.speak('hello', channelId: '7');
      expect(tts.notice, 'Catching up.');
      tts.clearNotice();
      expect(tts.notice, isNull);
    });

    test('voice choice and preview', () async {
      await tts.setVoice('en_GB-alan-medium');
      expect(tts.info.myVoiceKey, 'en_GB-alan-medium');
      expect(bodies.last, {'voiceKey': 'en_GB-alan-medium', 'speaker': null});
      await tts.preview('en_GB-alan-medium');
      expect(played, ['preview-clip']);
    });

    testWidgets('composer button and options dialog', (tester) async {
      await tester.runAsync(() async {
        await tts.refresh();
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TtsComposerButton(tts: tts, channelId: '7'),
          ),
        ),
      );
      expect(find.byIcon(Icons.record_voice_over_rounded), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('tts-composer-button')));
      await tester.pumpAndSettle();
      expect(find.text('Read my messages aloud'), findsOneWidget);
      expect(find.text('Don\'t play TTS for me'), findsOneWidget);
      expect(find.textContaining('Server default (Lessac)'), findsOneWidget);

      tts.debugSetInfo(ServerTts.fromJson(_tts(speak: false)));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<SwitchListTile>(
              find.byKey(const ValueKey('tts-speak-switch')),
            )
            .value,
        isFalse,
      );
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.voice_over_off_rounded), findsOneWidget);

      tts.debugSetInfo(ServerTts.fromJson(_tts(enabled: false)));
      await tester.pump();
      expect(find.byKey(const ValueKey('tts-composer-button')), findsNothing);
    });

    testWidgets('Server Admin page lists voices and downloads', (tester) async {
      tester.view.physicalSize = const Size(1400, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      tts.debugSetInfo(ServerTts.fromJson(_tts(owner: true)));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TtsAdminSection(tts: tts, members: const []),
          ),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      tts.debugSetInfo(ServerTts.fromJson(_tts(owner: true)));
      await tester.pump();
      expect(find.text('Text to speech'), findsOneWidget);
      expect(find.byKey(const ValueKey('tts-enabled')), findsOneWidget);
      expect(find.text('Alan'), findsOneWidget);
      expect(find.text('Lessac'), findsOneWidget);
      expect(find.text('Default'), findsOneWidget);
      expect(find.text('Make default'), findsOneWidget);
      expect(find.textContaining('Built in'), findsOneWidget);
      expect(find.text('Downloading en_US-amy-low…'), findsOneWidget);
      // Only the added voice can be removed.
      expect(find.byIcon(Icons.delete_outline_rounded), findsOneWidget);
      expect(find.byKey(const ValueKey('tts-add-voice')), findsOneWidget);
    });
  });
}
