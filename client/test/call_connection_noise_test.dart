import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/data/call_connection_stats.dart';
import 'package:yappa/features/voice/call_connection_dialog.dart';

void main() {
  testWidgets('the readout shows and copies the noise suppressor line', (
    tester,
  ) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    const noise =
        'Noise suppression (High, DPDFNet): 0.6 ms average, 3.7 ms slowest '
        'per 10 ms of audio, 0 late frames';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CallConnectionDialog(
            sample: () async => const [
              CallConnectionLine(
                peerId: null,
                rates: CallAudioRates(route: CallRoute.directUdp),
              ),
            ],
            nameFor: (_) => '?',
            sampleNoiseSuppression: () async => noise,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(noise), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('call-connection-copy')));
    await tester.pump();
    expect(copied, startsWith('My microphone -> server: Direct (UDP)'));
    expect(copied, endsWith('\n$noise'));
    await tester.pump(const Duration(seconds: 3));
  });
}
