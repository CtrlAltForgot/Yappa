import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Puts Yappa's desktop window into or out of operating-system full screen.
///
/// The Linux and Windows runners answer `setFullScreen` on the `yappa/window`
/// channel. Elsewhere (tests, macOS) the call does nothing and the caller's
/// in-window full-screen view still covers Yappa's own window.
class WindowFullscreen {
  WindowFullscreen._();

  static const MethodChannel _channel = MethodChannel('yappa/window');

  /// Requests full screen when [enabled] is true and leaves it otherwise.
  /// Returns whether the platform accepted the request.
  static Future<bool> set(bool enabled) async {
    try {
      final result = await _channel.invokeMethod<bool>('setFullScreen', {
        'enabled': enabled,
      });
      return result ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException catch (error) {
      debugPrint('Window full screen failed: ${error.message}');
      return false;
    }
  }
}
