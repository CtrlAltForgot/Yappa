import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yappa/app/app_state.dart';
import 'package:yappa/app/theme.dart';
import 'package:yappa/data/audio_preferences.dart';
import 'package:yappa/data/video_preferences.dart';
import 'package:yappa/features/settings/yappa_settings_dialog.dart';
import 'package:yappa/features/voice/screen_share_go_live_dialog.dart';

class _FakeAppState extends Fake implements AppState {
  @override
  void addListener(VoidCallback listener) {}
  @override
  void removeListener(VoidCallback listener) {}

  double level = 0.34;
  double threshold = 0.18;

  @override
  Listenable get micInputMeter => _meter;
  final ValueNotifier<int> _meter = ValueNotifier<int>(0);

  @override
  double get micInputLevel => level;
  @override
  double get micInputPeak => 0.52;
  @override
  double get micInputThreshold => threshold;
  @override
  bool get micCaptureActive => true;
  @override
  bool get micVoiceDetected => level >= threshold;
  @override
  String? get micInputError => null;
  @override
  bool get voiceTransportInitialized => true;
  @override
  bool get voiceTransportJoined => true;
  @override
  bool get voiceTransportMicrophoneReady => true;
  @override
  bool get voiceTransportRemoteAudioAttached => false;
  @override
  Future<bool> ensureMicInputPermission() async => true;
  @override
  Future<void> startMicInputCapture() async {}
  @override
  Future<void> stopMicInputCapture() async {}
}

class _Source extends Fake implements DesktopCapturerSource {
  @override
  final String id;
  @override
  final String name;
  @override
  final SourceType type;
  @override
  final Uint8List? thumbnail;

  _Source(this.id, this.name, this.type, {this.thumbnail});
}

List<DesktopCapturerSource> _sources({Uint8List? Function(int)? thumb}) => [
  _Source('screen-1', 'Screen 1', SourceType.Screen, thumbnail: thumb?.call(0)),
  _Source('screen-2', 'Screen 2', SourceType.Screen, thumbnail: thumb?.call(1)),
  _Source(
    'window-1',
    'Deep Rock Galactic',
    SourceType.Window,
    thumbnail: thumb?.call(2),
  ),
  _Source('window-2', 'Firefox', SourceType.Window, thumbnail: thumb?.call(3)),
];

Future<List<MediaDeviceInfo>> _devices() async => [
  MediaDeviceInfo(
    deviceId: 'mic-1',
    label: 'HyperX QuadCast S',
    kind: 'audioinput',
  ),
  MediaDeviceInfo(
    deviceId: 'out-1',
    label: 'SteelSeries Arctis Nova 7',
    kind: 'audiooutput',
  ),
];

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
    home: Scaffold(body: child),
  );
}

Widget _settings(YappaSettingsPage page, Widget body, {String? fontFamily}) =>
    _app(
      ColoredBox(
        color: const Color(0xFF0B0B0E),
        child: YappaSettingsPanel(
          selected: page,
          onSelect: (_) {},
          onClose: () {},
          pageBuilder: (_) => body,
        ),
      ),
      fontFamily: fontFamily,
    );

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
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await YappaAudioPreferences.load();
    await YappaAudioPreferences.setVoiceInputMode(
      YappaVoiceInputMode.voiceActivityDetection,
    );
    await YappaAudioPreferences.setAutomaticSensitivity(true);
    await YappaVideoPreferences.load();
  });

  Future<void> useDesktopWindow(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  Widget audioPage({String? fontFamily}) => _settings(
    YappaSettingsPage.audio,
    VoiceAudioSettingsPage(
      appState: _FakeAppState(),
      onChanged: () {},
      loadDevices: _devices,
    ),
    fontFamily: fontFamily,
  );

  group('Voice & audio page', () {
    testWidgets('lists devices and lays out without overflow', (tester) async {
      await useDesktopWindow(tester);
      await tester.pumpWidget(audioPage());
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('audio-input-device')), findsOneWidget);
      expect(find.byKey(const ValueKey('audio-output-device')), findsOneWidget);
      expect(find.byKey(const ValueKey('mic-level-meter')), findsOneWidget);
    });

    testWidgets('picking push to talk shows its key and saves the mode', (
      tester,
    ) async {
      await useDesktopWindow(tester);
      await tester.pumpWidget(audioPage());
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('push-to-talk-key')), findsNothing);

      await tester.tap(
        find.byKey(const ValueKey('voice-input-mode-pushToTalk')),
      );
      await tester.pumpAndSettle();

      expect(
        YappaAudioPreferences.voiceInputMode,
        YappaVoiceInputMode.pushToTalk,
      );
      expect(find.byKey(const ValueKey('push-to-talk-key')), findsOneWidget);
    });

    testWidgets('manual sensitivity is set by dragging on the meter', (
      tester,
    ) async {
      await useDesktopWindow(tester);
      await tester.pumpWidget(audioPage());
      await tester.pumpAndSettle();

      final meter = find.byKey(const ValueKey('mic-level-meter'));
      // Automatic: touching the meter changes nothing.
      final before = YappaAudioPreferences.manualSensitivity;
      await tester.tapAt(tester.getCenter(meter));
      await tester.pumpAndSettle();
      expect(YappaAudioPreferences.manualSensitivity, before);

      // In the middle of the page, clear of the floating button in the
      // bottom corner.
      await Scrollable.ensureVisible(
        tester.element(find.byKey(const ValueKey('mic-sensitivity-auto'))),
        alignment: 0.5,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('mic-sensitivity-auto')));
      await tester.pumpAndSettle();
      expect(YappaAudioPreferences.automaticSensitivity, isFalse);

      await tester.ensureVisible(meter);
      await tester.pumpAndSettle();
      await tester.tapAt(tester.getCenter(meter));
      await tester.pumpAndSettle();
      expect(YappaAudioPreferences.manualSensitivity, closeTo(0.5, 0.02));
      // Shown in dB, like Discord's input sensitivity.
      final db = YappaAudioPreferences.describeSensitivity(
        YappaAudioPreferences.manualSensitivity,
      );
      expect(db, matches(RegExp(r'^-(29|30|31) dB$')));
      expect(find.text('Sensitivity: $db'), findsOneWidget);
      expect(find.textContaining('handle above ($db)'), findsOneWidget);

      // Far right stops at the highest allowed value.
      final rect = tester.getRect(meter);
      await tester.tapAt(rect.centerRight - const Offset(2, 0));
      await tester.pumpAndSettle();
      expect(YappaAudioPreferences.manualSensitivity, closeTo(0.95, 0.001));
    });

    testWidgets('switches save their settings', (tester) async {
      await useDesktopWindow(tester);
      await tester.pumpWidget(audioPage());
      await tester.pumpAndSettle();

      for (final (key, read) in <(String, bool Function())>[
        ('echo-cancellation', () => YappaAudioPreferences.echoCancellation),
        ('auto-gain-control', () => YappaAudioPreferences.autoGainControl),
        ('duck-for-voice', () => YappaAudioPreferences.duckForVoice),
        ('duck-for-speech', () => YappaAudioPreferences.duckForSpeech),
        ('duck-for-own-voice', () => YappaAudioPreferences.duckForOwnVoice),
      ]) {
        final finder = find.byKey(ValueKey(key));
        await tester.scrollUntilVisible(
          finder,
          120,
          scrollable: find
              .descendant(
                of: find.byType(VoiceAudioSettingsPage),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.ensureVisible(finder);
        await tester.pumpAndSettle();
        final was = read();
        await tester.tap(finder);
        await tester.pumpAndSettle();
        expect(read(), !was, reason: key);
      }
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('the mic meter glides to a new level and then rests', (
    tester,
  ) async {
    Widget meter(double level) => _app(
      Center(
        child: SizedBox(
          width: 400,
          child: MicLevelMeter(level: level, peak: 0, threshold: 0.2),
        ),
      ),
    );
    await tester.pumpWidget(meter(0));
    await tester.pumpAndSettle();
    expect(tester.binding.hasScheduledFrame, isFalse);

    await tester.pumpWidget(meter(0.8));
    // Still moving a frame later: it does not jump.
    await tester.pump(const Duration(milliseconds: 16));
    expect(tester.binding.hasScheduledFrame, isTrue);
    // And it comes to rest instead of animating forever.
    await tester.pumpAndSettle();
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('a slider shows the dragged value at once, in 1% steps', (
    tester,
  ) async {
    await useDesktopWindow(tester);
    await YappaAudioPreferences.setDuckForVoice(true);
    await tester.pumpWidget(audioPage());
    await tester.pumpAndSettle();
    final slider = find.byKey(const ValueKey('duck-level'));
    await tester.scrollUntilVisible(
      slider,
      120,
      scrollable: find
          .descendant(
            of: find.byType(VoiceAudioSettingsPage),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.ensureVisible(slider);
    await tester.pumpAndSettle();
    final rect = tester.getRect(slider);
    // 37% of the way along a 5%..90% slider is about 36%, not a 5% step.
    await tester.tapAt(Offset(rect.left + rect.width * 0.37, rect.center.dy));
    await tester.pumpAndSettle();
    final percent = (YappaAudioPreferences.duckLevel * 100).round();
    expect(percent % 5, isNot(0));
    expect(find.text('$percent%'), findsOneWidget);
  });

  test('sensitivity reads in dB from -60 to 0', () {
    expect(YappaAudioPreferences.sensitivityDb(0), -60);
    expect(YappaAudioPreferences.sensitivityDb(1), 0);
    expect(YappaAudioPreferences.describeSensitivity(0.12), '-53 dB');
    expect(YappaAudioPreferences.describeSensitivity(0.5), '-30 dB');
    expect(YappaAudioPreferences.describeSensitivity(1), '0 dB');
    expect(YappaAudioPreferences.describeSensitivity(2), '0 dB');
  });

  test('microphone volume stays between 50% and 150%', () async {
    await YappaAudioPreferences.setInputGain(3.0);
    expect(YappaAudioPreferences.inputGain, 1.5);
    await YappaAudioPreferences.setInputGain(0.1);
    expect(YappaAudioPreferences.inputGain, 0.5);
    await YappaAudioPreferences.setInputGain(1.0);
  });

  group('Screen share settings page', () {
    testWidgets('has real options where Linux capture options are hidden', (
      tester,
    ) async {
      await useDesktopWindow(tester);
      await tester.pumpWidget(
        _settings(
          YappaSettingsPage.video,
          const ScreenShareSettingsPage(
            showLinuxOptions: false,
            audioSupported: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('More screen share options are coming'), findsNothing);
      expect(find.byKey(const ValueKey('linux-share-advanced')), findsNothing);
      await tester.tap(
        find.byKey(const ValueKey('share-quality-balanced1080p30')),
      );
      await tester.pumpAndSettle();
      expect(
        YappaVideoPreferences.screenShareQuality,
        YappaScreenShareQuality.balanced1080p30,
      );
      // Sound cannot be switched where it is not supported.
      final sound = tester.widget<Switch>(
        find.byKey(const ValueKey('share-sound')),
      );
      expect(sound.onChanged, isNull);
      expect(sound.value, isFalse);
    });

    testWidgets('shows the Linux capture options on Linux', (tester) async {
      await useDesktopWindow(tester);
      await tester.pumpWidget(
        _settings(
          YappaSettingsPage.video,
          const ScreenShareSettingsPage(
            showLinuxOptions: true,
            audioSupported: true,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('linux-share-advanced')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('share-sound')));
      await tester.pumpAndSettle();
      expect(YappaVideoPreferences.screenShareAudio, isFalse);
    });
  });

  group('go-live dialog', () {
    Future<ScreenShareStartChoice?> Function() open(
      WidgetTester tester, {
      required List<SourceType>? types,
      YappaScreenShareQuality ceiling = YappaScreenShareQuality.high1440p60,
      bool audioSupported = true,
      List<DesktopCapturerSource>? sources,
    }) {
      ScreenShareStartChoice? result;
      var done = false;
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      return () async {
        await tester.pumpWidget(
          _app(
            Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  result = await showDialog<ScreenShareStartChoice>(
                    context: context,
                    builder: (_) => ScreenShareGoLiveDialog(
                      sourceTypes: types,
                      ceiling: ceiling,
                      deckName: 'Lobby',
                      audioSupported: audioSupported,
                      loadSources: (_) async => sources ?? _sources(),
                    ),
                  );
                  done = true;
                },
                child: const Text('open'),
              ),
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        expect(done, isFalse);
        return result;
      };
    }

    testWidgets('waits for a source, then returns it with the choices', (
      tester,
    ) async {
      await open(tester, types: const [SourceType.Screen, SourceType.Window])();
      expect(tester.takeException(), isNull);

      FilledButton goLive() =>
          tester.widget<FilledButton>(find.byKey(const ValueKey('go-live')));
      // Two screens: nothing is chosen for the member.
      expect(goLive().onPressed, isNull);
      expect(find.text('Deep Rock Galactic'), findsNothing);

      await tester.tap(find.text('Windows'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Deep Rock Galactic'));
      await tester.pumpAndSettle(const Duration(milliseconds: 400));
      expect(goLive().onPressed, isNotNull);

      await tester.tap(
        find.byKey(const ValueKey('share-quality-efficient720p30')),
      );
      await tester.tap(find.byKey(const ValueKey('share-sound')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('go-live')));
      await tester.pumpAndSettle();

      expect(find.byType(ScreenShareGoLiveDialog), findsNothing);
      expect(
        YappaVideoPreferences.screenShareQuality,
        YappaScreenShareQuality.efficient720p30,
      );
      expect(YappaVideoPreferences.screenShareAudio, isFalse);
    });

    testWidgets('a single screen is ready to share at once', (tester) async {
      await open(
        tester,
        types: const [SourceType.Screen],
        sources: [_Source('only', 'Screen 1', SourceType.Screen)],
      )();
      final goLive = tester.widget<FilledButton>(
        find.byKey(const ValueKey('go-live')),
      );
      expect(goLive.onPressed, isNotNull);
      expect(find.byKey(const ValueKey('share-source-tabs')), findsNothing);
    });

    testWidgets('with the desktop chooser it asks only quality and sound', (
      tester,
    ) async {
      await open(tester, types: null)();
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey('share-system-chooser-note')),
        findsOneWidget,
      );
      expect(find.text('Choose screen'), findsOneWidget);
      final goLive = tester.widget<FilledButton>(
        find.byKey(const ValueKey('go-live')),
      );
      expect(goLive.onPressed, isNotNull);
    });

    testWidgets('a deck ceiling locks higher choices and keeps the saved one', (
      tester,
    ) async {
      await YappaVideoPreferences.setScreenShareQuality(
        YappaScreenShareQuality.high1440p60,
      );
      await open(
        tester,
        types: null,
        ceiling: YappaScreenShareQuality.balanced1080p30,
      )();

      await tester.tap(
        find.byKey(const ValueKey('share-quality-high1440p60')),
        warnIfMissed: false,
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('limits sharing to'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('go-live')));
      await tester.pumpAndSettle();
      // Started at the ceiling without lowering the member's own choice.
      expect(
        YappaVideoPreferences.screenShareQuality,
        YappaScreenShareQuality.high1440p60,
      );
    });

    testWidgets('cancel returns nothing and saves nothing', (tester) async {
      await open(tester, types: null)();
      await tester.tap(
        find.byKey(const ValueKey('share-quality-efficient720p30')),
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.byType(ScreenShareGoLiveDialog), findsNothing);
      expect(
        YappaVideoPreferences.screenShareQuality,
        YappaScreenShareQuality.smooth1080p60,
      );
    });
  });

  // Renders preview images for design review. Only runs when asked:
  //   YAPPA_PREVIEW_DIR=/some/dir flutter test \
  //     test/voice_screen_share_settings_test.dart
  final previewDir = Platform.environment['YAPPA_PREVIEW_DIR'];
  testWidgets('renders preview images', (tester) async {
    await tester.runAsync(_loadRealFonts);
    // Stand-in thumbnails: flat colored 16:9 images.
    final thumbs = await tester.runAsync(() async {
      final out = <Uint8List>[];
      for (final color in const [
        Color(0xFF24324A),
        Color(0xFF3A2440),
        Color(0xFF4A3420),
        Color(0xFF1F3F38),
      ]) {
        final recorder = ui.PictureRecorder();
        Canvas(
          recorder,
        ).drawRect(const Rect.fromLTWH(0, 0, 320, 180), Paint()..color = color);
        final image = await recorder.endRecording().toImage(320, 180);
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        out.add(data!.buffer.asUint8List());
      }
      return out;
    });
    tester.view.physicalSize = const Size(2360, 1560);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    autoUpdateGoldenFiles = true;
    const font = 'YappaInter';
    Future<void> shot(String name) => expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('$previewDir/$name.png'),
    );
    await YappaAudioPreferences.setManualSensitivity(0.18);
    await YappaAudioPreferences.setEchoCancellation(true);
    await YappaAudioPreferences.setAutoGainControl(true);
    await YappaAudioPreferences.setDuckForVoice(true);
    await YappaAudioPreferences.setDuckForSpeech(true);
    await YappaVideoPreferences.setScreenShareAudio(true);
    await YappaVideoPreferences.setScreenShareQuality(
      YappaScreenShareQuality.smooth1080p60,
    );
    try {
      await tester.pumpWidget(audioPage(fontFamily: font));
      await tester.pumpAndSettle();
      await shot('voice-audio-top');

      await tester.tap(find.byKey(const ValueKey('mic-sensitivity-auto')));
      await tester.pumpAndSettle();
      await shot('voice-audio-manual-sensitivity');

      await tester.drag(find.byType(ListView).last, const Offset(0, -900));
      await tester.pumpAndSettle();
      await shot('voice-audio-bottom');

      await tester.pumpWidget(
        _settings(
          YappaSettingsPage.video,
          const ScreenShareSettingsPage(
            showLinuxOptions: false,
            audioSupported: false,
          ),
          fontFamily: font,
        ),
      );
      await tester.pumpAndSettle();
      await shot('screen-share-settings-windows');

      Future<void> dialog(Widget child, String name) async {
        await tester.pumpWidget(
          _app(
            ColoredBox(
              color: const Color(0xFF0B0B0E),
              child: Center(child: child),
            ),
            fontFamily: font,
          ),
        );
        await tester.pumpAndSettle();
        if (find.text('Screen 2').evaluate().isNotEmpty) {
          await tester.tap(find.text('Screen 2'));
          await tester.pump(const Duration(milliseconds: 400));
        }
        // Let the thumbnails decode.
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 300)),
        );
        await tester.pumpAndSettle();
        await shot(name);
      }

      await dialog(
        ScreenShareGoLiveDialog(
          sourceTypes: const [SourceType.Screen, SourceType.Window],
          deckName: 'Lobby',
          audioSupported: false,
          loadSources: (_) async => _sources(thumb: (i) => thumbs![i]),
        ),
        'go-live-windows',
      );
      await dialog(
        const ScreenShareGoLiveDialog(
          sourceTypes: null,
          deckName: 'Lobby',
          audioSupported: true,
        ),
        'go-live-linux',
      );
    } finally {
      autoUpdateGoldenFiles = false;
    }
  }, skip: previewDir == null);
}
