import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/data/prefs_file_guard.dart';

void main() {
  late Directory dir;
  File file(String name) => File('${dir.path}${Platform.pathSeparator}$name');

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('prefs_guard');
  });

  tearDown(() async {
    await dir.delete(recursive: true);
  });

  test('leaves a good or missing settings file alone', () async {
    expect(await PrefsFileGuard.repairIn(dir.path), isNull);
    await file('shared_preferences.json').writeAsString('{"flutter.a":1}');
    expect(await PrefsFileGuard.repairIn(dir.path), isNull);
    expect(
      await file('shared_preferences.json').readAsString(),
      '{"flutter.a":1}',
    );
  });

  test('restores the backup when the file is full of NUL bytes', () async {
    await file('shared_preferences.json').writeAsString('{"flutter.a":1}');
    await PrefsFileGuard.backUpIn(dir.path);
    await file('shared_preferences.json').writeAsBytes(List.filled(300, 0));

    final result = await PrefsFileGuard.repairIn(dir.path);

    expect(result, contains('restored'));
    expect(
      await file('shared_preferences.json').readAsString(),
      '{"flutter.a":1}',
    );
    expect(await file('shared_preferences.json.corrupt').exists(), isTrue);
  });

  test(
    'starts fresh when the file is damaged and there is no backup',
    () async {
      await file('shared_preferences.json').writeAsString('{"flutter.a":');

      final result = await PrefsFileGuard.repairIn(dir.path);

      expect(result, contains('started fresh'));
      expect(await file('shared_preferences.json').exists(), isFalse);
    },
  );

  test('never backs up a damaged file', () async {
    await file('shared_preferences.json').writeAsString('{"flutter.a":1}');
    await PrefsFileGuard.backUpIn(dir.path);
    await file('shared_preferences.json').writeAsBytes(List.filled(10, 0));
    await PrefsFileGuard.backUpIn(dir.path);

    expect(
      await file('shared_preferences.json.bak').readAsString(),
      '{"flutter.a":1}',
    );
  });
}
