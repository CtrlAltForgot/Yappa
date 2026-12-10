import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yappa/app/theme.dart';
import 'package:yappa/data/api_client.dart';
import 'package:yappa/data/tts_controller.dart';
import 'package:yappa/features/chat/message_input.dart';
import 'package:yappa/features/tts/tts_composer_button.dart';
import 'package:yappa/models/channel_model.dart';
import 'package:yappa/models/tts_model.dart';

ChatChannel _channel(String name, ChannelType type) =>
    ChatChannel(id: '7', serverId: 's1', name: name, type: type);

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
  late TtsController tts;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await YappaAppearance.load();
    tts = TtsController(
      api: ApiClient(
        clientFactory: (_) =>
            MockClient((request) async => http.Response('{}', 200)),
      ),
      currentVoiceChannelId: () => '7',
    );
    tts.debugSetInfo(const ServerTts(enabled: true, ready: true));
  });

  tearDown(() => tts.dispose());

  Widget host(double width, Widget child, {String? fontFamily}) {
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
        backgroundColor: NewChatColors.panel,
        body: Align(
          alignment: Alignment.bottomLeft,
          child: SizedBox(width: width, child: child),
        ),
      ),
    );
  }

  Widget voiceBox(String name) => MessageInput(
    channel: _channel(name, ChannelType.voice),
    onSend: (_) {},
    dragHandlingEnabled: false,
    leadingAction: TtsComposerButton(tts: tts, channelId: '7'),
  );

  testWidgets('the voice chat message box stays one line when narrow', (
    tester,
  ) async {
    for (final width in [240.0, 300.0, 360.0]) {
      await tester.pumpWidget(
        host(width, voiceBox('A very long voice channel name indeed')),
      );
      await tester.pump();
      expect(tester.takeException(), isNull, reason: 'overflow at $width');
      final box = tester.getSize(find.byKey(const ValueKey('composer-box')));
      // One line of text, not a tall wrapped placeholder.
      expect(box.height, lessThan(56), reason: 'height at $width');
      final field = tester.getSize(find.byType(TextField));
      // The text keeps most of the box even with every button showing.
      expect(field.width, greaterThan(width * 0.3), reason: 'field at $width');
      expect(find.byKey(const ValueKey('composer-attach')), findsOneWidget);
      expect(find.byKey(const ValueKey('tts-composer-button')), findsOneWidget);
      expect(find.byKey(const ValueKey('composer-send')), findsOneWidget);
      expect(
        tester
            .widget<TextField>(find.byType(TextField))
            .decoration!
            .hintMaxLines,
        1,
      );
    }
  });

  testWidgets('typing and sending still work, and long text grows the box', (
    tester,
  ) async {
    final sent = <String>[];
    await tester.pumpWidget(
      host(
        320,
        MessageInput(
          channel: _channel('Lobby', ChannelType.voice),
          onSend: sent.add,
          dragHandlingEnabled: false,
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), 'hello there');
    await tester.tap(find.byKey(const ValueKey('composer-send')));
    await tester.pump();
    expect(sent, ['hello there']);
    final single = tester
        .getSize(find.byKey(const ValueKey('composer-box')))
        .height;
    await tester.enterText(find.byType(TextField), 'word ' * 60);
    await tester.pump();
    expect(
      tester.getSize(find.byKey(const ValueKey('composer-box'))).height,
      greaterThan(single),
    );
    expect(tester.takeException(), isNull);
  });

  // Renders preview images for design review. Only runs when asked:
  //   YAPPA_PREVIEW_DIR=/some/dir flutter test test/message_input_layout_test.dart
  final previewDir = Platform.environment['YAPPA_PREVIEW_DIR'];
  testWidgets('renders preview images', (tester) async {
    await tester.runAsync(_loadRealFonts);
    autoUpdateGoldenFiles = true;
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 2;
    try {
      tester.view.physicalSize = const Size(720, 260);
      await tester.pumpWidget(
        host(360, voiceBox('Lobby'), fontFamily: 'YappaInter'),
      );
      await tester.pump();
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('$previewDir/composer-voice-360.png'),
      );
      await tester.enterText(
        find.byType(TextField),
        'brb grabbing food, keep the queue going and save me a spot',
      );
      await tester.pump();
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('$previewDir/composer-voice-360-typing.png'),
      );
      tester.view.physicalSize = const Size(1800, 260);
      await tester.pumpWidget(
        host(
          900,
          MessageInput(
            channel: _channel('general', ChannelType.text),
            onSend: (_) {},
            dragHandlingEnabled: false,
          ),
          fontFamily: 'YappaInter',
        ),
      );
      await tester.pump();
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('$previewDir/composer-text-900.png'),
      );
    } finally {
      autoUpdateGoldenFiles = false;
    }
  }, skip: previewDir == null);
}
