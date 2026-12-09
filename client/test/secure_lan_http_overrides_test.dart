import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/data/secure_lan_http_overrides.dart';

void main() {
  test(
    'LAN override creates a fresh client after a previous client closes',
    () async {
      final overrides = SecureLanHttpOverrides(
        expectedHost: 'media.example.test',
        lanHost: '192.168.1.254',
        lanPort: 443,
      );

      await HttpOverrides.runWithHttpOverrides<Future<void>>(() async {
        final preparationClient = HttpClient();
        expect(preparationClient, isA<HttpClient>());
        preparationClient.close();

        final signalingClient = HttpClient();
        expect(identical(signalingClient, preparationClient), isFalse);
        expect(signalingClient, isA<HttpClient>());
        signalingClient.close();
      }, overrides);
    },
  );
}
