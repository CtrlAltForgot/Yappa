import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/data/secret_storage.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test(
    'retries a temporary Linux keyring read without losing the session',
    () async {
      var reads = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'read') {
              reads++;
              if (reads == 1) {
                throw PlatformException(code: 'Libsecret error');
              }
              return 'saved-session';
            }
            return null;
          });

      expect(await const OsSecretStorage().read('session'), 'saved-session');
      expect(reads, 2);
    },
  );

  test('never lets two secure storage calls overlap', () async {
    var running = 0;
    var mostAtOnce = 0;
    final order = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          running++;
          if (running > mostAtOnce) mostAtOnce = running;
          await Future<void>.delayed(const Duration(milliseconds: 5));
          final key = (call.arguments as Map)['key'];
          order.add('${call.method} $key');
          running--;
          return call.method == 'read' ? 'value' : null;
        });

    const storage = OsSecretStorage();
    await Future.wait([
      storage.write('token', 't'),
      storage.read('identity'),
      storage.write('identity', 'i'),
      storage.delete('old'),
    ]);

    expect(mostAtOnce, 1);
    expect(order, [
      'write token',
      'read identity',
      'write identity',
      'delete old',
    ]);
  });
}
