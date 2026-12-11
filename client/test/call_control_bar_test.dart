import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/data/call_connection_stats.dart';
import 'package:yappa/features/voice/call_connection_dialog.dart';
import 'package:yappa/features/voice/call_control_bar.dart';

Widget _host(Widget child) => MaterialApp(
  home: Scaffold(body: SizedBox(width: 700, child: child)),
);

void main() {
  testWidgets('offers only Join when looking at a call from outside', (
    tester,
  ) async {
    var joined = 0;
    await tester.pumpWidget(
      _host(CallControlBar(inCall: false, onJoin: () async => joined += 1)),
    );
    expect(find.byKey(const ValueKey('call-control-bar')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('call-bar-join')));
    expect(joined, 1);
  });

  testWidgets('in a call each control flips its own setting', (tester) async {
    final calls = <String>[];
    await tester.pumpWidget(
      _host(
        CallControlBar(
          inCall: true,
          micMuted: false,
          audioMuted: true,
          cameraEnabled: false,
          screenShareEnabled: true,
          elapsedLabel: '03:12',
          onLeave: () async => calls.add('leave'),
          onSetMicMuted: (v) async => calls.add('mic $v'),
          onSetAudioMuted: (v) async => calls.add('audio $v'),
          onSetCameraEnabled: (v) async => calls.add('camera $v'),
          onSetScreenShareEnabled: (v) async => calls.add('share $v'),
        ),
      ),
    );
    expect(find.text('03:12'), findsOneWidget);
    for (final key in ['mic', 'audio', 'camera', 'share', 'leave']) {
      await tester.tap(find.byKey(ValueKey('call-bar-$key')));
    }
    expect(calls, [
      'mic true',
      'audio false',
      'camera true',
      'share false',
      'leave',
    ]);
  });

  testWidgets('leave waits while the app is busy and the bar fits narrow '
      'windows', (tester) async {
    var left = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 220,
            child: CallControlBar(
              inCall: true,
              busy: true,
              elapsedLabel: '1:03:12',
              onLeave: () async => left += 1,
            ),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    await tester.tap(find.byKey(const ValueKey('call-bar-leave')));
    expect(left, 0);
  });

  testWidgets('connection button opens a readout that samples until closed', (
    tester,
  ) async {
    var samples = 0;
    Future<List<CallConnectionLine>> sample() async {
      samples += 1;
      return const [
        CallConnectionLine(
          peerId: null,
          rates: CallAudioRates(route: CallRoute.directUdp, roundTripMs: 24),
        ),
        CallConnectionLine(
          peerId: 'u2',
          rates: CallAudioRates(
            route: CallRoute.directTcp,
            lossPercent: 4,
            concealedPercent: 6,
          ),
        ),
      ];
    }

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: CallControlBar(
              inCall: true,
              onShowConnection: () => showCallConnectionDialog(
                context: context,
                sample: sample,
                nameFor: (id) => id == 'u2' ? 'Ajax' : '?',
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.byKey(const ValueKey('call-bar-connection')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('call-bar-connection')));
    await tester.pumpAndSettle();
    expect(find.text('Call connection'), findsOneWidget);
    expect(find.text('Ajax, to you'), findsOneWidget);
    expect(
      find.textContaining('TCP fallback', findRichText: true),
      findsOneWidget,
    );
    await tester.pump(const Duration(seconds: 2));
    expect(samples, 2);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 5));
    expect(samples, 2);
  });
}
