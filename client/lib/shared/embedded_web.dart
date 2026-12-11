import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';

import 'package:webview_all/webview_all.dart';
import 'package:webview_all_linux/webview_all_linux.dart';
import 'package:webview_all_windows/webview_all_windows.dart';

/// Small platform differences of the embedded web view, in one place.
///
/// Linux uses WebKitGTK, Windows uses the WebView2 runtime. A synced video
/// has to start when someone else presses play, with no click on this
/// device, and both engines refuse that unless told otherwise.

bool _prepared = false;

/// Call before making a [WebViewController]. On Windows the first web view
/// fixes the engine's settings for the whole run, so every place that makes
/// one calls this first. It starts nothing by itself on Linux.
///
/// It also gives the web views a place to keep cookies between runs, so a
/// YouTube sign-in in the Watch tab is remembered.
Future<void> prepareEmbeddedWeb() async {
  _webViewMade = true;
  if (_prepared) return;
  _prepared = true;
  String? folder;
  try {
    folder =
        '${(await getApplicationSupportDirectory()).path}'
        '${Platform.pathSeparator}web';
  } catch (_) {}
  if (Platform.isLinux) {
    // WebKitGTK keeps cookies in memory only unless told otherwise.
    if (folder == null) return;
    try {
      await _windowChannel.invokeMethod<Object?>('persistWebCookies', {
        'path': '$folder${Platform.pathSeparator}cookies.sqlite',
      });
    } catch (_) {}
    return;
  }
  if (!Platform.isWindows) return;
  try {
    await WindowsWebViewController.initializeEnvironment(
      userDataPath: folder,
      additionalArguments: '--autoplay-policy=no-user-gesture-required',
    );
  } catch (_) {
    // Already started without it, or no WebView2 runtime: videos then need
    // one click to start, and the Watch player says so.
  }
}

/// Lets pages in [controller] start media without a click (Linux; Windows
/// is covered by [prepareEmbeddedWeb]).
Future<void> allowEmbeddedAutoplay(WebViewController controller) async {
  final platform = controller.platform;
  if (platform is LinuxWebViewController) {
    try {
      await platform.setMediaPlaybackRequiresUserGesture(false);
    } catch (_) {}
  }
}

/// Stops whatever [controller] is playing and leaves an empty page in it,
/// ready to be used again. Taking the widget off the screen is not enough:
/// the page would keep playing, sound included.
Future<void> emptyEmbeddedWeb(WebViewController controller) async {
  try {
    await controller.runJavaScript(
      "document.querySelectorAll('video,audio').forEach(function(m){"
      "try{m.pause();m.removeAttribute('src');m.load();}catch(e){}});",
    );
  } catch (_) {}
  try {
    await controller.loadHtmlString('<html><body></body></html>');
  } catch (_) {}
}

bool _webViewMade = false;
const MethodChannel _windowChannel = MethodChannel('yappa/window');

/// On Linux a web view is a native layer that takes the keyboard when it is
/// made or clicked, and typing in Yappa then goes nowhere. Called for every
/// click on Yappa's own interface to take the keyboard back. Does nothing
/// until a web view has existed in this run.
void returnKeyboardToYappa() {
  if (!_webViewMade || !Platform.isLinux) return;
  _windowChannel.invokeMethod<Object?>('focusView').catchError((_) => null);
}

/// Shows [controller]'s page and keeps it exactly where Yappa draws it.
///
/// On Linux the page is a native layer placed by screen position, and the
/// plugin only learns that position when its own box is repainted. A move
/// that repaints nothing (a screen sliding or zooming in, a neighbor
/// appearing) left the page in the old place, over other parts of the
/// window. This checks the position after every frame Yappa draws and
/// corrects it; it causes no frames of its own.
class EmbeddedWebView extends StatefulWidget {
  final WebViewController controller;

  const EmbeddedWebView({super.key, required this.controller});

  @override
  State<EmbeddedWebView> createState() => _EmbeddedWebViewState();
}

class _EmbeddedWebViewState extends State<EmbeddedWebView>
    with WidgetsBindingObserver {
  Rect? _lastRect;

  LinuxWebViewController? get _linux {
    final platform = widget.controller.platform;
    return platform is LinuxWebViewController ? platform : null;
  }

  @override
  void initState() {
    super.initState();
    if (_linux != null) {
      WidgetsBinding.instance.addObserver(this);
      _followNextFrame();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeMetrics() {
    // The plugin answers a resize by sending the place it remembers, which
    // may be the stale one; send the real one again after the next frame.
    _lastRect = null;
  }

  void _followNextFrame() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _follow();
      _followNextFrame();
    });
  }

  void _follow() {
    final linux = _linux;
    final box = context.findRenderObject();
    if (linux == null || box is! RenderBox || !box.attached || !box.hasSize) {
      return;
    }
    final topLeft = box.localToGlobal(Offset.zero);
    final bottomRight = box.localToGlobal(box.size.bottomRight(Offset.zero));
    final rect = Rect.fromPoints(topLeft, bottomRight);
    if (rect == _lastRect || rect.width <= 0 || rect.height <= 0) return;
    _lastRect = rect;
    linux.setFrame(rect, visible: true).catchError((_) {});
  }

  @override
  Widget build(BuildContext context) =>
      WebViewWidget(controller: widget.controller);
}
