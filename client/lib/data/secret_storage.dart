import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

abstract interface class SecretStorage {
  Future<String?> read(String key);

  Future<void> write(String key, String value);

  Future<void> delete(String key);
}

class OsSecretStorage implements SecretStorage {
  const OsSecretStorage();

  static const FlutterSecureStorage _storage = FlutterSecureStorage();

  Future<T> _withKeyringRetry<T>(Future<T> Function() operation) async {
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        return await operation();
      } on PlatformException catch (error) {
        if (error.code != 'Libsecret error' && error.code != 'KeyringLocked') {
          rethrow;
        }
        if (attempt == 2) {
          throw StateError(
            'Linux secure storage is unavailable. Unlock your wallet and restart Yappa.',
          );
        }
        await Future<void>.delayed(
          Duration(milliseconds: 300 * (attempt + 1)),
        );
      }
    }
    throw StateError('Linux secure storage is unavailable.');
  }

  @override
  Future<String?> read(String key) =>
      _withKeyringRetry(() => _storage.read(key: key));

  @override
  Future<void> write(String key, String value) =>
      _withKeyringRetry(() => _storage.write(key: key, value: value));

  @override
  Future<void> delete(String key) =>
      _withKeyringRetry(() => _storage.delete(key: key));
}
