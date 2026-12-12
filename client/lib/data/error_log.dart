import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// Keeps a small file of the errors Yappa hits while running, so a problem
/// that cannot be made to happen again (a screen that stops reacting, say)
/// still leaves a trace to look at afterwards.
///
/// Nothing is written unless an error happens, so it costs nothing while
/// Yappa runs normally. The file lives beside Yappa's other data
/// (on Linux `~/.local/share/com.example.Yappa/logs/yappa-errors.log`) and
/// is cut back to its newest half once it passes [_maxBytes].
class ErrorLog {
  ErrorLog._();

  static const int _maxBytes = 512 * 1024;

  /// Where Yappa keeps its data; tests point this at a temporary folder.
  @visibleForTesting
  static Future<Directory> Function() dataFolder =
      getApplicationSupportDirectory;

  /// Waits for everything recorded so far to reach the file.
  @visibleForTesting
  static Future<void> flush() => _queue;

  static Future<File?>? _file;
  static Future<void> _queue = Future<void>.value();

  /// Starts catching errors. Call once, before `runApp`.
  static void install() {
    final previousFlutterError = FlutterError.onError;
    FlutterError.onError = (details) {
      record(
        details.exception,
        details.stack,
        context: details.context?.toDescription() ?? details.library,
      );
      if (previousFlutterError != null) {
        previousFlutterError(details);
      } else {
        FlutterError.presentError(details);
      }
    };

    final previousPlatformError = PlatformDispatcher.instance.onError;
    PlatformDispatcher.instance.onError = (error, stack) {
      record(error, stack, context: 'uncaught async error');
      // Keep the engine's own reporting (printing to the terminal).
      return previousPlatformError?.call(error, stack) ?? false;
    };
  }

  /// Writes [error] to the log file. Never throws.
  static void record(Object error, StackTrace? stack, {String? context}) {
    final time = DateTime.now().toIso8601String();
    final buffer = StringBuffer()
      ..writeln('==== $time${context == null ? '' : ' ($context)'}')
      ..writeln(error);
    if (stack != null) {
      final lines = stack.toString().trimRight().split('\n');
      buffer.writeln(lines.take(40).join('\n'));
    }
    final entry = buffer.toString();
    _queue = _queue.then((_) => _write(entry)).catchError((_) {});
  }

  static Future<File?> _open() async {
    try {
      final support = await dataFolder();
      final folder = Directory(
        '${support.path}${Platform.pathSeparator}logs',
      );
      await folder.create(recursive: true);
      return File('${folder.path}${Platform.pathSeparator}yappa-errors.log');
    } catch (_) {
      return null;
    }
  }

  static Future<void> _write(String entry) async {
    final file = await (_file ??= _open());
    if (file == null) return;
    try {
      if (await file.exists() && await file.length() > _maxBytes) {
        final text = await file.readAsString();
        await file.writeAsString(text.substring(text.length ~/ 2));
      }
      await file.writeAsString(entry, mode: FileMode.append, flush: true);
    } catch (_) {}
  }
}
