import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// How the desktop window looks right now, as far as Yappa's own title bar
/// needs to know.
@immutable
class WindowChromeState {
  /// Whether the window is maximized.
  final bool maximized;

  /// Whether the window fills the screen (a stream in full screen).
  final bool fullscreen;

  /// Whether this is the window the person is working in.
  final bool active;

  /// Whether the title bar has to offer the top resize edge itself. True on
  /// Windows, where nothing is left above the title bar to grab.
  final bool resizeFromTitleBar;

  const WindowChromeState({
    this.maximized = false,
    this.fullscreen = false,
    this.active = true,
    this.resizeFromTitleBar = false,
  });

  @override
  bool operator ==(Object other) =>
      other is WindowChromeState &&
      other.maximized == maximized &&
      other.fullscreen == fullscreen &&
      other.active == active &&
      other.resizeFromTitleBar == resizeFromTitleBar;

  @override
  int get hashCode =>
      Object.hash(maximized, fullscreen, active, resizeFromTitleBar);
}

/// The top edges of the window that the title bar can resize from.
enum WindowResizeEdge { top, topLeft, topRight }

/// Yappa's own title bar talks to the desktop window through this.
///
/// The Linux and Windows runners remove the system title bar and answer
/// these requests on the `yappa/window` channel. Where no runner answers
/// (tests, macOS, or a runner started with `YAPPA_SYSTEM_TITLE_BAR=1`),
/// [state] stays null and Yappa draws no title bar of its own.
class WindowChrome {
  WindowChrome._();

  static const MethodChannel _channel = MethodChannel('yappa/window');

  /// The window's state, or null while the system draws the title bar.
  static final ValueNotifier<WindowChromeState?> state =
      ValueNotifier<WindowChromeState?>(null);

  static bool _started = false;

  /// Asks the runner whether Yappa draws the title bar and starts following
  /// window changes. Safe to call more than once.
  static Future<void> start() async {
    if (_started) return;
    _started = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'chromeStateChanged') {
        state.value = _parse(call.arguments);
      }
      return null;
    });
    try {
      state.value = _parse(
        await _channel.invokeMethod<Object?>('getChromeState'),
      );
    } on MissingPluginException {
      state.value = null;
    } on PlatformException catch (error) {
      debugPrint('Window title bar state failed: ${error.message}');
      state.value = null;
    }
  }

  /// Forgets everything [start] learned. For tests.
  @visibleForTesting
  static void reset() {
    _started = false;
    _channel.setMethodCallHandler(null);
    state.value = null;
  }

  static WindowChromeState? _parse(Object? value) {
    if (value is! Map || value['custom'] != true) return null;
    return WindowChromeState(
      maximized: value['maximized'] == true,
      fullscreen: value['fullscreen'] == true,
      active: value['active'] != false,
      resizeFromTitleBar: value['resizeFromTitleBar'] == true,
    );
  }

  /// Lets the desktop move the window with the mouse press in progress.
  static Future<void> startDrag() => _send('startDrag');

  /// Lets the desktop resize the window from [edge] with the mouse press in
  /// progress.
  static Future<void> startResize(WindowResizeEdge edge) =>
      _send('startResize', {'edge': edge.name});

  /// Opens the desktop's own window menu (Move, Resize, Close and so on).
  static Future<void> showWindowMenu() => _send('showWindowMenu');

  static Future<void> minimize() => _send('minimize');

  /// Maximizes the window, or brings it back when it is maximized.
  static Future<void> toggleMaximize() => _send('toggleMaximize');

  /// Closes the window the same way the system close button would.
  static Future<void> close() => _send('close');

  /// Brings the window to the front, as when a notification is clicked.
  static Future<void> activate() => _send('activate');

  /// How long this computer has had no keyboard or mouse input, where the
  /// runner can tell (Windows). Null elsewhere.
  static Future<Duration?> systemIdleTime() async {
    try {
      final value = await _channel.invokeMethod<Object?>('idleMillis');
      if (value is int && value >= 0) return Duration(milliseconds: value);
    } catch (_) {}
    return null;
  }

  static Future<void> _send(String method, [Object? arguments]) async {
    try {
      await _channel.invokeMethod<Object?>(method, arguments);
    } on MissingPluginException {
      // No runner to ask; nothing to do.
    } on PlatformException catch (error) {
      debugPrint('Window request $method failed: ${error.message}');
    }
  }
}
