import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/app/window_title_bar.dart';
import 'package:yappa/data/window_chrome.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('yappa/window');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late List<MethodCall> calls;

  /// Answers like a runner that removed the system title bar.
  void useRunner({bool maximized = false, bool resizeFromTitleBar = false}) {
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'getChromeState') {
        return {
          'custom': true,
          'maximized': maximized,
          'fullscreen': false,
          'active': true,
          'resizeFromTitleBar': resizeFromTitleBar,
        };
      }
      return true;
    });
  }

  Future<void> runnerSays(Map<String, Object?> state) async {
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(MethodCall('chromeStateChanged', state)),
      (_) {},
    );
  }

  Widget app() => MaterialApp(
    builder: (context, child) => Column(
      children: [
        const WindowTitleBar(title: 'The Hangout'),
        Expanded(child: child!),
      ],
    ),
    home: const Scaffold(body: Text('content')),
  );

  List<String> sent() => [
    for (final call in calls)
      if (call.method != 'getChromeState') call.method,
  ];

  setUp(() {
    calls = [];
    WindowChrome.reset();
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    WindowChrome.reset();
  });

  testWidgets('takes no space while the system draws the title bar', (
    tester,
  ) async {
    await tester.runAsync(WindowChrome.start);
    await tester.pumpWidget(app());

    expect(WindowChrome.state.value, isNull);
    expect(find.text('The Hangout'), findsNothing);
    expect(tester.getTopLeft(find.byType(Scaffold)).dy, 0);
  });

  testWidgets('a runner that keeps the system title bar gets no bar', (
    tester,
  ) async {
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => {'custom': false},
    );
    await tester.runAsync(WindowChrome.start);
    await tester.pumpWidget(app());

    expect(find.text('The Hangout'), findsNothing);
  });

  testWidgets('shows the title and the three window buttons', (tester) async {
    useRunner();
    await tester.runAsync(WindowChrome.start);
    await tester.pumpWidget(app());

    expect(find.text('The Hangout'), findsOneWidget);
    expect(tester.getTopLeft(find.byType(Scaffold)).dy, WindowTitleBar.height);

    await tester.tap(find.byKey(const ValueKey('window-minimize')));
    await tester.tap(find.byKey(const ValueKey('window-maximize')));
    await tester.tap(find.byKey(const ValueKey('window-close')));
    expect(sent(), ['minimize', 'toggleMaximize', 'close']);
    await tester.pump(kDoubleTapTimeout);
  });

  testWidgets('with leading controls the bar is taller and they stay usable', (
    tester,
  ) async {
    useRunner();
    await tester.runAsync(WindowChrome.start);
    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => Column(
          children: [
            WindowTitleBar(
              title: 'The Hangout',
              leading: Center(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => taps += 1,
                  child: const SizedBox(
                    key: ValueKey('leading'),
                    width: 80,
                    height: 30,
                  ),
                ),
              ),
            ),
            Expanded(child: child!),
          ],
        ),
        home: const Scaffold(body: Text('content')),
      ),
    );

    expect(
      tester.getTopLeft(find.byType(Scaffold)).dy,
      WindowTitleBar.tallHeight,
    );
    expect(find.text('The Hangout'), findsOneWidget);

    // A click on a control is the control's, not a window drag.
    await tester.tap(find.byKey(const ValueKey('leading')));
    expect(taps, 1);
    expect(sent(), isEmpty);

    // The rest of the bar still moves the window.
    await tester.drag(find.text('The Hangout'), const Offset(60, 20));
    expect(sent(), ['startDrag']);
    await tester.pump(kDoubleTapTimeout);
  });

  testWidgets('a tooltip in the bar opens instead of breaking the bar', (
    tester,
  ) async {
    // The bar sits above the Navigator, so only WindowOverlay gives its
    // controls somewhere to float. Without it this tooltip threw, and release
    // builds painted a grey error box across the title bar.
    useRunner();
    await tester.runAsync(WindowChrome.start);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => WindowOverlay(
          child: Column(
            children: [
              const WindowTitleBar(
                title: 'The Hangout',
                leading: Center(
                  child: Tooltip(
                    message: 'Set your status',
                    child: SizedBox(
                      key: ValueKey('status'),
                      width: 80,
                      height: 30,
                    ),
                  ),
                ),
              ),
              Expanded(child: child!),
            ],
          ),
        ),
        home: const Scaffold(body: Text('content')),
      ),
    );

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.byKey(const ValueKey('status'))));
    await tester.pump(const Duration(seconds: 1));

    expect(tester.takeException(), isNull);
    expect(find.byType(ErrorWidget), findsNothing);
    expect(find.text('Set your status'), findsOneWidget);
    expect(find.text('The Hangout'), findsOneWidget);
    expect(find.byKey(const ValueKey('window-close')), findsOneWidget);

    await mouse.moveTo(Offset.zero);
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('dragging the bar moves the window', (tester) async {
    useRunner();
    await tester.runAsync(WindowChrome.start);
    await tester.pumpWidget(app());

    await tester.drag(find.text('The Hangout'), const Offset(60, 20));
    expect(sent(), ['startDrag']);
    await tester.pump(kDoubleTapTimeout);
  });

  testWidgets('double-click maximizes and right-click opens the window menu', (
    tester,
  ) async {
    useRunner();
    await tester.runAsync(WindowChrome.start);
    await tester.pumpWidget(app());

    final title = tester.getCenter(find.text('The Hangout'));
    await tester.tapAt(title);
    await tester.pump(kDoubleTapMinTime);
    await tester.tapAt(title);
    await tester.pumpAndSettle();
    expect(sent(), ['toggleMaximize']);

    calls.clear();
    await tester.tapAt(title, buttons: kSecondaryMouseButton);
    await tester.pumpAndSettle();
    expect(sent(), ['showWindowMenu']);
  });

  testWidgets('follows the window when it is maximized or made full screen', (
    tester,
  ) async {
    useRunner();
    await tester.runAsync(WindowChrome.start);
    await tester.pumpWidget(app());
    expect(find.byKey(const ValueKey('window-restore')), findsNothing);

    await runnerSays({'custom': true, 'maximized': true});
    await tester.pump();
    expect(find.byKey(const ValueKey('window-restore')), findsOneWidget);
    expect(find.byKey(const ValueKey('window-maximize')), findsNothing);

    // A stream in full screen has no title bar above it.
    await runnerSays({'custom': true, 'fullscreen': true});
    await tester.pump();
    expect(find.text('The Hangout'), findsNothing);
    expect(tester.getTopLeft(find.byType(Scaffold)).dy, 0);
  });

  testWidgets('offers the top resize edge only where the runner asks', (
    tester,
  ) async {
    useRunner(resizeFromTitleBar: true);
    await tester.runAsync(WindowChrome.start);
    await tester.pumpWidget(app());

    // The very top of the bar resizes; lower down it still moves the window.
    final down = await tester.startGesture(const Offset(300, 1));
    await down.up();
    expect(sent(), ['startResize']);
    expect(calls.last.arguments, {'edge': 'top'});

    calls.clear();
    final corner = await tester.startGesture(const Offset(2, 2));
    await corner.up();
    expect(calls.last.arguments, {'edge': 'topLeft'});

    // Nothing to resize while maximized.
    calls.clear();
    await runnerSays({
      'custom': true,
      'maximized': true,
      'resizeFromTitleBar': true,
    });
    await tester.pump();
    final maximized = await tester.startGesture(const Offset(300, 1));
    await maximized.up();
    expect(sent(), isEmpty);
    await tester.pump(kDoubleTapTimeout);
  });
}
