import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yappa/app/app_state.dart';
import 'package:yappa/data/error_log.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'a failed session check is retried without pressing Retry, and logged',
    () async {
      // The microphone plugin has no native side in tests.
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('com.llfbandit.record/messages'),
            (_) async => null,
          );
      // The test binding answers every request with 400; use the real network.
      HttpOverrides.global = null;
      final folder = await Directory.systemTemp.createTemp('yappa-retry');
      ErrorLog.dataFolder = () async => folder;
      addTearDown(() => folder.delete(recursive: true));

      var checks = 0;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) {
        if (request.uri.path == '/api/server/identity') checks += 1;
        request.response.statusCode = 503;
        request.response.close();
      });

      SharedPreferences.setMockInitialValues({
        'yappa_servers': jsonEncode([
          {
            'id': 'server-1',
            'name': 'Test',
            'address': 'http://127.0.0.1:${server.port}',
          },
        ]),
        'yappa_authenticated_users': jsonEncode({'server-1': 'ajax'}),
        'yappa_active_server_id': 'server-1',
        'yappa_current_username': 'ajax',
        'yappa_selected_server_id': 'server-1',
      });
      FlutterSecureStorage.setMockInitialValues({
        'yappa.session_tokens.v1': jsonEncode({'server-1': 'token'}),
      });

      final state = await AppState.load();
      expect(state.isSelectedServerUnreachable, isTrue);
      expect(state.lastError, contains('keep trying'));
      final afterStart = checks;
      expect(afterStart, greaterThan(0));

      // First automatic retry comes after 2 seconds.
      await Future<void>.delayed(const Duration(seconds: 3));
      expect(checks, greaterThan(afterStart));

      await ErrorLog.flush();
      final log = await File(
        '${folder.path}/logs/yappa-errors.log',
      ).readAsString();
      expect(log, contains('server connection failed'));
      expect(log, contains('503'));

      // Leaving the server stops the retries.
      await state.goHome();
      await Future<void>.delayed(const Duration(seconds: 2));
      final afterLeaving = checks;
      await Future<void>.delayed(const Duration(seconds: 6));
      expect(checks, afterLeaving);
    },
  );
}
