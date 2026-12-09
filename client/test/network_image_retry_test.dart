import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/data/api_client.dart';
import 'package:yappa/shared/network_asset_scope.dart';

final Uint8List _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);

Widget _host(NetworkAssetLoader loader) => MaterialApp(
  home: NetworkAssetScope(
    loader: loader,
    child: RoutedNetworkImage(
      'https://yappa.test/uploads/icon.png',
      width: 56,
      height: 56,
      errorBuilder: (_, _, _) => const Text('ML'),
    ),
  ),
);

void main() {
  testWidgets('a picture that failed offline comes back on reconnect', (
    tester,
  ) async {
    var online = false;
    var calls = 0;
    Future<Uint8List> loader(String url) async {
      calls += 1;
      if (!online) throw Exception('Connection failed');
      return _png;
    }

    await tester.pumpWidget(_host(loader));
    await tester.pump();
    expect(find.text('ML'), findsOneWidget);
    expect(find.byType(Image), findsNothing);
    expect(calls, 1);

    online = true;
    NetworkAssetRetry.connectionRestored();
    await tester.pump();
    await tester.pump();

    expect(calls, 2);
    expect(find.text('ML'), findsNothing);
    expect(find.byType(Image), findsOneWidget);

    // A picture that loaded is left alone by later reconnects.
    NetworkAssetRetry.connectionRestored();
    await tester.pump();
    expect(calls, 2);
  });

  testWidgets('a failed picture retries by itself, with growing waits', (
    tester,
  ) async {
    var online = false;
    var calls = 0;
    Future<Uint8List> loader(String url) async {
      calls += 1;
      if (!online) throw Exception('Connection failed');
      return _png;
    }

    await tester.pumpWidget(_host(loader));
    await tester.pump();
    expect(calls, 1);

    await tester.pump(NetworkAssetRetry.backoff[0]);
    await tester.pump();
    expect(calls, 2);
    expect(find.text('ML'), findsOneWidget);

    online = true;
    await tester.pump(NetworkAssetRetry.backoff[0]);
    expect(calls, 2, reason: 'the second wait is longer than the first');
    await tester.pump(NetworkAssetRetry.backoff[1]);
    await tester.pump();
    expect(calls, 3);
    expect(find.byType(Image), findsOneWidget);

    await tester.pump(const Duration(minutes: 5));
    expect(calls, 3);
  });

  testWidgets('a missing picture is not retried on a timer', (tester) async {
    var calls = 0;
    Future<Uint8List> loader(String url) async {
      calls += 1;
      throw ApiException('Not found', statusCode: 404);
    }

    await tester.pumpWidget(_host(loader));
    await tester.pump();
    await tester.pump(const Duration(minutes: 5));
    expect(calls, 1);
    expect(find.text('ML'), findsOneWidget);

    NetworkAssetRetry.connectionRestored();
    await tester.pump();
    expect(calls, 2);
  });

  testWidgets('automatic retries stop after the last wait', (tester) async {
    var calls = 0;
    Future<Uint8List> loader(String url) async {
      calls += 1;
      throw Exception('Connection failed');
    }

    await tester.pumpWidget(_host(loader));
    await tester.pump();
    for (final wait in NetworkAssetRetry.backoff) {
      await tester.pump(wait);
      await tester.pump();
    }
    expect(calls, 1 + NetworkAssetRetry.backoff.length);
    await tester.pump(const Duration(minutes: 10));
    expect(calls, 1 + NetworkAssetRetry.backoff.length);
  });
}
