import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/features/voice/video_stage.dart';

void main() {
  group('zoom maths', () {
    const viewport = Size(800, 450);

    test('zooming around a point keeps that point still', () {
      const focal = Offset(200, 100);
      final zoomed = zoomVideoStage(Matrix4.identity(), 2, focal, viewport);
      expect(zoomed.getMaxScaleOnAxis(), closeTo(2, 1e-9));
      final moved = MatrixUtils.transformPoint(zoomed, focal);
      expect(moved.dx, closeTo(focal.dx, 1e-9));
      expect(moved.dy, closeTo(focal.dy, 1e-9));
    });

    test('zoom stays between 100% and the maximum', () {
      final out = zoomVideoStage(
        Matrix4.identity(),
        0.5,
        viewport.center(Offset.zero),
        viewport,
      );
      expect(out, Matrix4.identity());
      final far = zoomVideoStage(
        Matrix4.identity(),
        100,
        viewport.center(Offset.zero),
        viewport,
      );
      expect(far.getMaxScaleOnAxis(), videoStageMaxScale);
    });

    test('zooming out near an edge never shows past the video', () {
      // Zoomed 4x into the bottom-right corner, then zoomed out around the
      // middle of the view.
      var transform = zoomVideoStage(
        Matrix4.identity(),
        4,
        const Offset(800, 450),
        viewport,
      );
      transform = zoomVideoStage(
        transform,
        0.5,
        viewport.center(Offset.zero),
        viewport,
      );
      final scale = transform.getMaxScaleOnAxis();
      final topLeft = MatrixUtils.transformPoint(transform, Offset.zero);
      final bottomRight = MatrixUtils.transformPoint(
        transform,
        const Offset(800, 450),
      );
      expect(scale, closeTo(2, 1e-9));
      expect(topLeft.dx, lessThanOrEqualTo(0));
      expect(topLeft.dy, lessThanOrEqualTo(0));
      expect(bottomRight.dx, greaterThanOrEqualTo(800 - 1e-9));
      expect(bottomRight.dy, greaterThanOrEqualTo(450 - 1e-9));
    });
  });

  group('stage', () {
    Future<void> pumpStage(
      WidgetTester tester, {
      VoidCallback? onFullscreen,
      VoidCallback? onParticipants,
      bool participantsHidden = false,
    }) async {
      await tester.binding.setSurfaceSize(const Size(800, 450));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: VideoStage(
              video: const ColoredBox(
                key: ValueKey('video'),
                color: Colors.blue,
              ),
              overlay: const Positioned(
                left: 12,
                bottom: 12,
                child: Text('Ajax'),
              ),
              onToggleFullscreen: onFullscreen,
              onToggleParticipants: onParticipants,
              participantsHidden: participantsHidden,
            ),
          ),
        ),
      );
    }

    Future<TestGesture> hover(WidgetTester tester) async {
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(400, 200));
      addTearDown(mouse.removePointer);
      await mouse.moveTo(const Offset(410, 210));
      await tester.pump();
      return mouse;
    }

    double zoomOf(WidgetTester tester) {
      final viewer = tester.widget<InteractiveViewer>(
        find.byType(InteractiveViewer),
      );
      return viewer.transformationController!.value.getMaxScaleOnAxis();
    }

    testWidgets('toolbar appears on hover and the buttons zoom', (
      tester,
    ) async {
      await pumpStage(tester, onFullscreen: () {});
      expect(find.text('Ajax'), findsOneWidget);
      expect(find.text('100%'), findsOneWidget);

      await hover(tester);
      await tester.tap(find.byKey(const ValueKey('video-stage-zoom-in')));
      await tester.pump();
      expect(zoomOf(tester), closeTo(1.5, 1e-9));
      expect(find.text('150%'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('video-stage-zoom-in')));
      await tester.pump();
      expect(find.text('225%'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('video-stage-zoom-out')));
      await tester.pump();
      expect(find.text('150%'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('video-stage-zoom-reset')));
      await tester.pump();
      expect(zoomOf(tester), 1);
      expect(find.text('100%'), findsOneWidget);

      // Let the toolbar's hide timer finish.
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets('the mouse wheel zooms in and the video can be dragged', (
      tester,
    ) async {
      await pumpStage(tester);
      final mouse = await hover(tester);
      await tester.sendEventToBinding(
        const PointerScrollEvent(
          position: Offset(400, 200),
          scrollDelta: Offset(0, -300),
        ),
      );
      await tester.pump();
      final zoomed = zoomOf(tester);
      expect(zoomed, greaterThan(1));

      final viewer = tester.widget<InteractiveViewer>(
        find.byType(InteractiveViewer),
      );
      final before = viewer.transformationController!.value.getTranslation();
      await tester.drag(
        find.byKey(const ValueKey('video')),
        const Offset(60, 40),
      );
      await tester.pump();
      final after = viewer.transformationController!.value.getTranslation();
      expect(after.x, isNot(before.x));
      await mouse.moveTo(const Offset(420, 220));
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets('full screen and hide-others buttons call back', (
      tester,
    ) async {
      var fullscreen = 0;
      var participants = 0;
      await pumpStage(
        tester,
        onFullscreen: () => fullscreen += 1,
        onParticipants: () => participants += 1,
      );
      await hover(tester);
      await tester.tap(find.byKey(const ValueKey('video-stage-fullscreen')));
      await tester.tap(find.byKey(const ValueKey('video-stage-participants')));
      await tester.pump();
      expect(fullscreen, 1);
      expect(participants, 1);
      expect(find.byTooltip('Hide other people'), findsOneWidget);

      // Double-clicking the video also goes full screen.
      await tester.tap(find.byKey(const ValueKey('video')));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.byKey(const ValueKey('video')));
      await tester.pumpAndSettle(const Duration(seconds: 3));
      expect(fullscreen, 2);
    });

    testWidgets('buttons are hidden when there is nothing to do', (
      tester,
    ) async {
      await pumpStage(tester);
      await hover(tester);
      expect(
        find.byKey(const ValueKey('video-stage-fullscreen')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('video-stage-participants')),
        findsNothing,
      );
      await tester.pump(const Duration(seconds: 3));
    });
  });

  testWidgets('Escape leaves full screen', (tester) async {
    var exits = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: VideoStageFullscreen(
          video: const ColoredBox(color: Colors.blue),
          onExit: () => exits += 1,
        ),
      ),
    );
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    expect(exits, 0);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    expect(exits, 1);
  });
}
