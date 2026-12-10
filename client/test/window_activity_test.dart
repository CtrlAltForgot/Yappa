import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/shared/marquee_text.dart';
import 'package:yappa/shared/window_activity.dart';

void main() {
  testWidgets('animated pictures only play while the window is in front', (
    tester,
  ) async {
    late bool tickers;
    await tester.pumpWidget(
      PlaysOnlyInFront(
        child: Builder(
          builder: (context) {
            tickers = TickerMode.valuesOf(context).enabled;
            return const SizedBox();
          },
        ),
      ),
    );
    expect(tickers, isTrue);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(WindowActivity.inFront.value, isFalse);
    expect(tickers, isFalse);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump();
    expect(tickers, isFalse);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(WindowActivity.inFront.value, isTrue);
    expect(tickers, isTrue);
  });

  testWidgets('a long title stops scrolling while the window is behind', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(
      const MaterialApp(
        home: Center(
          child: SizedBox(
            width: 80,
            child: MarqueeText(
              'A very long song title that cannot possibly fit in here',
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 6));
    expect(tester.binding.hasScheduledFrame, isTrue);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    await tester.pump(const Duration(seconds: 8));
    await tester.pump(const Duration(seconds: 8));
    expect(tester.binding.hasScheduledFrame, isFalse);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump(const Duration(seconds: 6));
    expect(tester.binding.hasScheduledFrame, isTrue);
  });
}
