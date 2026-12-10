import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Tells the desktop runner that Yappa is about to restart itself, so the
/// next start can look the way this one did: minimized if the window is
/// minimized now, and without taking focus if it does not have it.
///
/// The Linux and Windows runners answer `prepareRestart` on the
/// `yappa/window` channel (see `linux/runner/window_state.cc` and
/// `windows/runner/window_state.cpp`), where window size, position and
/// maximized state are also remembered on every run. Elsewhere the call does
/// nothing.
class WindowRestart {
  WindowRestart._();

  static const MethodChannel _channel = MethodChannel('yappa/window');

  /// Returns whether the platform recorded the window's state.
  static Future<bool> prepare() async {
    try {
      final result = await _channel
          .invokeMethod<bool>('prepareRestart')
          .timeout(const Duration(seconds: 3));
      return result ?? false;
    } on MissingPluginException {
      return false;
    } catch (error) {
      debugPrint('Window restart note failed: $error');
      return false;
    }
  }
}
