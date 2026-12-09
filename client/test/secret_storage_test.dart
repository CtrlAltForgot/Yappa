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
}
