import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/shared/avatar_image.dart';
import 'package:yappa/shared/network_asset_scope.dart';

void main() {
  test('zero-delay GIF frames use a browser-compatible delay', () {
    expect(
      normalizedGifFrameDuration(Duration.zero),
      const Duration(milliseconds: 100),
    );
    expect(
      normalizedGifFrameDuration(const Duration(milliseconds: 10)),
      const Duration(milliseconds: 100),
    );
    expect(
      normalizedGifFrameDuration(const Duration(milliseconds: 120)),
      const Duration(milliseconds: 120),
    );
  });

  testWidgets('avatar updates immediately from a newly selected data image', (
    tester,
  ) async {
    const png =
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';
    final source = ValueNotifier<String?>(null);

    await tester.pumpWidget(
      MaterialApp(
        home: NetworkAssetScope(
          loader: (_) async => Uint8List(0),
          child: ValueListenableBuilder<String?>(
            valueListenable: source,
            builder: (context, value, _) =>
                AvatarImage(source: value, fallbackInitial: 'Y', size: 48),
          ),
        ),
      ),
    );
    expect(find.text('Y'), findsOneWidget);

    source.value = 'data:image/png;base64,$png';
    await tester.pumpAndSettle();

    expect(find.text('Y'), findsNothing);
    expect(find.byType(Image), findsOneWidget);
  });

  test('a still frame keeps the shape of the picture', () {
    expect(avatarStillFrameSize(400, 200, 42), const ui.Size(84, 42));
    expect(avatarStillFrameSize(200, 400, 42), const ui.Size(42, 84));
    expect(avatarStillFrameSize(300, 300, 42), const ui.Size(42, 42));
    // A picture smaller than its box is not enlarged.
    expect(avatarStillFrameSize(30, 20, 42), const ui.Size(30, 20));
  });

  testWidgets('the still frame of a wide animated GIF is not squashed', (
    tester,
  ) async {
    // A 40 x 20 GIF with two frames.
    final gif = base64Decode(
      'R0lGODlhKAAUAIEAAP8AAAAAAAAAAAAAACH/C05FVFNDQVBFMi4wAwEAAAAh+QQACgAAACwAAAAAKAAUAAAIMAABCBxIsKDBgwgTKlzIsKHDhxAjSpxIsaLFixgzatzIsaPHjyBDihxJsqTJkxQDAgAh+QQBCgABACwAAAAAKAAUAIEA/wAAAAAAAAAAAAAIMAABCBxIsKDBgwgTKlzIsKHDhxAjSpxIsaLFixgzatzIsaPHjyBDihxJsqTJkxQDAgA7',
    );
    await tester.runAsync(() async {
      final png = await avatarStillFramePng(gif, 10);
      final codec = await ui.instantiateImageCodec(png!);
      final frame = await codec.getNextFrame();
      expect(frame.image.width, 20);
      expect(frame.image.height, 10);
      frame.image.dispose();
      codec.dispose();
    });
  });

  testWidgets('the still frame is not decoded into a forced square', (
    tester,
  ) async {
    final gif = base64Decode(
      'R0lGODlhKAAUAIEAAP8AAAAAAAAAAAAAACH/C05FVFNDQVBFMi4wAwEAAAAh+QQACgAAACwAAAAAKAAUAAAIMAABCBxIsKDBgwgTKlzIsKHDhxAjSpxIsaLFixgzatzIsaPHjyBDihxJsqTJkxQDAgAh+QQBCgABACwAAAAAKAAUAIEA/wAAAAAAAAAAAAAIMAABCBxIsKDBgwgTKlzIsKHDhxAjSpxIsaLFixgzatzIsaPHjyBDihxJsqTJkxQDAgA7',
    );
    await tester.runAsync(() async {
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: SizedBox(
              width: 42,
              height: 42,
              child: AvatarImage(
                source: 'data:image/gif;base64,${base64Encode(gif)}',
                fallbackInitial: 'Y',
                size: 42,
                animate: false,
              ),
            ),
          ),
        ),
      );
      for (var i = 0; i < 50 && find.byType(Image).evaluate().isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
      }
    });
    final image = tester.widget<Image>(find.byType(Image));
    expect(image.image, isA<MemoryImage>());
    expect(image.fit, BoxFit.cover);
  });
}
