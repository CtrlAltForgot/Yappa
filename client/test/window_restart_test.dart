import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/data/window_restart.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('yappa/window');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('asks the runner to note the window state before a restart', () async {
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return true;
    });

    expect(await WindowRestart.prepare(), isTrue);
    expect(calls, ['prepareRestart']);
  });

  test('does nothing on platforms without a runner handler', () async {
    expect(await WindowRestart.prepare(), isFalse);
  });

  test('a runner error does not stop the restart', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      throw PlatformException(code: 'failed');
    });

    expect(await WindowRestart.prepare(), isFalse);
  });
}
