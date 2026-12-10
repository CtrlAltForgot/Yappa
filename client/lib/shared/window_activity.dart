import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// Whether Yappa's window is the one the person is working in.
///
/// Decoration that keeps moving by itself (animated pictures, scrolling
/// titles, the drifting background) follows this and holds still while the
/// window is behind something else or minimized. A window that is not in
/// front is usually behind a game or another app, where every redraw is work
/// nobody sees and the game pays for.
class WindowActivity with WidgetsBindingObserver {
  WindowActivity._();

  static final WindowActivity _instance = WindowActivity._();
  static final ValueNotifier<bool> _inFront = ValueNotifier<bool>(true);
  static bool _started = false;

  /// True while the window has the person's attention. Before the desktop
  /// has said anything it counts as in front.
  static ValueListenable<bool> get inFront {
    if (!_started) {
      _started = true;
      final binding = WidgetsBinding.instance;
      binding.addObserver(_instance);
      _inFront.value = _isFront(binding.lifecycleState);
    }
    return _inFront;
  }

  static bool _isFront(AppLifecycleState? state) =>
      state == null || state == AppLifecycleState.resumed;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _inFront.value = _isFront(state);
  }
}

/// Lets animated pictures under it play only while the window is in front.
///
/// Flutter's own images stop on their current frame when tickers are turned
/// off, so this simply turns them off for [child] while the window is behind
/// something else. Keep it tight around the picture: an ordinary animation
/// under it (a fade, a spinner) would also wait until the window is back.
class PlaysOnlyInFront extends StatelessWidget {
  final Widget child;

  const PlaysOnlyInFront({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: WindowActivity.inFront,
      builder: (context, inFront, child) =>
          TickerMode(enabled: inFront, child: child!),
      child: child,
    );
  }
}
