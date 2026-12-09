import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app/app.dart';
import 'app/yappa_fonts.dart';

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
