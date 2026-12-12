import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/data/error_log.dart';

void main() {
  test('framework and uncaught errors end up in the log file', () async {
    final folder = await Directory.systemTemp.createTemp('yappa-log');
    addTearDown(() => folder.delete(recursive: true));
    ErrorLog.dataFolder = () async => folder;

    final previousFlutter = FlutterError.onError;
    final previousPlatform = PlatformDispatcher.instance.onError;
    FlutterError.onError = (_) {};
    addTearDown(() {
      FlutterError.onError = previousFlutter;
      PlatformDispatcher.instance.onError = previousPlatform;
    });
    ErrorLog.install();

    FlutterError.reportError(
      FlutterErrorDetails(
        exception: StateError('build broke'),
        stack: StackTrace.current,
        library: 'widgets library',
      ),
    );
    PlatformDispatcher.instance.onError!(
      StateError('async broke'),
      StackTrace.current,
    );
    await ErrorLog.flush();

    final text = await File(
      '${folder.path}/logs/yappa-errors.log',
    ).readAsString();
    expect(text, contains('build broke'));
    expect(text, contains('async broke'));
    expect(text, contains('uncaught async error'));
  });
}
