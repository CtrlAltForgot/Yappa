import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app/app.dart';
import 'app/yappa_fonts.dart';
import 'data/error_log.dart';

bool _isIgnorableWebRtcStreamCancelError(Object exception) {
  return exception is PlatformException &&
      exception.code == 'error' &&
      exception.message == 'No active stream to cancel';
}

void main() {
  final previousOnError = FlutterError.onError;

  FlutterError.onError = (FlutterErrorDetails details) {
    if (_isIgnorableWebRtcStreamCancelError(details.exception)) {
      if (kDebugMode) {
        debugPrint(
          '[Yappa] Ignored known FlutterWebRTC teardown warning: '
          '${details.exception}',
        );
      }
      return;
    }

    if (previousOnError != null) {
      previousOnError(details);
      return;
    }

    FlutterError.presentError(details);
  };
  // Also keep every error in a file, so a hang or glitch that cannot be
  // repeated on demand still leaves something to diagnose.
  ErrorLog.install();

  // The bundled fonts' SIL Open Font License texts travel with the app.
  LicenseRegistry.addLicense(() async* {
    for (final font in YappaFonts.licenseFiles.entries) {
      final text = await rootBundle.loadString(
        'assets/fonts/licenses/${font.value}',
      );
      yield LicenseEntryWithLineBreaks([font.key], text);
    }
  });

  runApp(const YappaApp());
}
