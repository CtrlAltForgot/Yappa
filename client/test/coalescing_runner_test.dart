import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/data/coalescing_runner.dart';

void main() {
  test('calls for one key never overlap and share one follow-up run', () async {
    final runner = CoalescingRunner<String>();
    var active = 0;
    var maxActive = 0;
    var runs = 0;
    final gates = <Completer<void>>[];
    Future<void> task() async {
      runs += 1;
      active += 1;
      if (active > maxActive) maxActive = active;
      final gate = Completer<void>();
      gates.add(gate);
      await gate.future;
      active -= 1;
    }

    final first = runner.run('a', task);
    final second = runner.run('a', task);
    final third = runner.run('a', task);
    expect(identical(second, third), isTrue);
    expect(runner.isRunning('a'), isTrue);
    expect(runs, 1);

    gates[0].complete();
    await first;
    await pumpEventQueue();
    expect(runs, 2);
    gates[1].complete();
    await second;
    expect(runs, 2);
    expect(maxActive, 1);
    expect(runner.isRunning('a'), isFalse);
  });

  test('different keys run side by side', () async {
    final runner = CoalescingRunner<String>();
    final gate = Completer<void>();
    var started = 0;
    Future<void> task() {
      started += 1;
      return gate.future;
    }

    final a = runner.run('a', task);
    final b = runner.run('b', task);
    expect(started, 2);
    gate.complete();
    await Future.wait([a, b]);
  });

  test('a failed run still lets the queued one go and frees the key', () async {
    final runner = CoalescingRunner<String>();
    final gate = Completer<void>();
    var runs = 0;
    final first = runner.run('a', () async {
      runs += 1;
      await gate.future;
      throw StateError('offline');
    });
    final second = runner.run('a', () async {
      runs += 1;
    });
    gate.complete();
    await expectLater(first, throwsStateError);
    await second;
    expect(runs, 2);
    expect(runner.isRunning('a'), isFalse);
  });

  test('a queued run is dropped when it is no longer wanted', () async {
    final runner = CoalescingRunner<String>();
    final gate = Completer<void>();
    var runs = 0;
    final first = runner.run('a', () async {
      runs += 1;
      await gate.future;
    });
    final second = runner.run('a', () async {
      runs += 1;
    }, stillWanted: () => false);
    gate.complete();
    await first;
    await second;
    expect(runs, 1);
  });
}
