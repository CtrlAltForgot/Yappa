import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/data/api_client.dart';
import 'package:yappa/models/server_model.dart';

ChatServer _server(Map<String, dynamic> extra) =>
    ChatServer.fromJson({'id': 'srv', 'name': 'Test', ...extra});

void main() {
  group('display name rule', () {
    test('a server without the setting keeps 2 to 32', () {
      final server = _server({});
      expect(server.displayNameMinLength, 2);
      expect(server.displayNameMaxLength, 32);
      expect(server.displayNameLengthLabel, '2 to 32 characters');
      expect(server.acceptsDisplayName('b'), isFalse);
      expect(server.acceptsDisplayName('bo'), isTrue);
    });

    test('a server can allow one character names', () {
      final server = _server({
        'displayNameMinLength': 1,
        'displayNameMaxLength': 32,
      });
      expect(server.displayNameLengthLabel, '1 to 32 characters');
      expect(server.acceptsDisplayName('b'), isTrue);
      // One emoji counts as one character, as on the backend.
      expect(server.acceptsDisplayName('😀'), isTrue);
      expect(server.acceptsDisplayName('x' * 33), isFalse);
    });

    test('out of range values are clamped', () {
      expect(_server({'displayNameMinLength': 0}).displayNameMinLength, 1);
      expect(_server({'displayNameMinLength': 99}).displayNameMinLength, 32);
      expect(
        _server({'displayNameMinLength': 32}).displayNameLengthLabel,
        '32 characters',
      );
    });

    test('survives a save and reload of the server list', () {
      final saved = ChatServer.fromJson(
        _server({'displayNameMinLength': 1}).toJson(),
      );
      expect(saved.displayNameMinLength, 1);
    });

    test('server settings read the minimum, or null from older servers', () {
      expect(
        ServerSettings.fromJson({
          'displayNameMinLength': 3,
        }).displayNameMinLength,
        3,
      );
      expect(ServerSettings.fromJson({}).displayNameMinLength, isNull);
    });
  });
}
