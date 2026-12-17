import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart';

import '../data/error_log.dart';
import '../data/prefs_file_guard.dart';
import '../data/window_chrome.dart';
import '../data/window_restart.dart';
import '../shared/embedded_web.dart';
import '../features/connect/connect_screen.dart';
import '../features/shell/shell_bar_controls.dart';
import '../features/shell/shell_screen.dart';
import '../features/updates/app_update_banner.dart';
import '../features/updates/app_update_controller.dart';
import '../shared/network_asset_scope.dart';
import 'ambient_background.dart';
import 'app_state.dart';
import 'font_warmup.dart';
import 'theme.dart';
import 'window_title_bar.dart';

class YappaApp extends StatefulWidget {
  const YappaApp({super.key});

  @override
  State<YappaApp> createState() => _YappaAppState();
}

class _YappaAppState extends State<YappaApp> with WidgetsBindingObserver {
  late final Future<AppState> _appStateFuture;
  late final AppUpdateController _updates;
  final _CoveredObserver _routes = _CoveredObserver();
  AppState? _appState;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Finds out whether Yappa draws its own title bar on this desktop.
    unawaited(WindowChrome.start());
    _appStateFuture = _bootstrap();
    _updates = AppUpdateController(
      beforeRestart: () async {
        // Note how the window looks so the new build comes back the same.
        await WindowRestart.prepare();
        await _appState?.prepareForAppExit();
      },
      // Automatic updates restart Yappa, so never do it mid-call.
      isBusy: () => _appState?.voiceTransportJoined ?? false,
    );
    unawaited(_updates.start().catchError((_) {}));
    // Load the bundled fonts in the background so the settings pages that
    // show all of them open without a hitch.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => FontWarmup.start(base: buildYappaTheme().textTheme.bodyMedium),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Coming back to the window is a good moment to look for an update.
    if (state == AppLifecycleState.resumed) {
      unawaited(_updates.checkIfDue().catchError((_) {}));
    }
  }

  @override
  Future<AppExitResponse> didRequestAppExit() async {
    await _appState?.prepareForAppExit();
    return AppExitResponse.exit;
  }

  Future<AppState> _bootstrap() async {
    // Must run before anything reads shared_preferences.
    await PrefsFileGuard.repair();
    final repair = PrefsFileGuard.lastRepair;
    if (repair != null) {
      ErrorLog.record(repair, null, context: 'settings file');
    }
    await YappaAppearance.load();
    final state = await AppState.load();
    unawaited(PrefsFileGuard.backUp());
    return state;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _updates.dispose();
    _appState?.dispose();
    super.dispose();
  }

  YappaThemeMode _builtMode = YappaAppearance.themeMode;

  /// Many widgets read [NewChatColors] directly rather than through the
  /// theme, and some are const, so a new theme alone would leave them in the
  /// old colors. When dark or light mode changes, every widget is rebuilt
  /// once after the frame. Open dialogs and their state stay as they are.
  void _refreshAllOnModeChange(BuildContext context) {
    if (_builtMode == YappaAppearance.themeMode) return;
    _builtMode = YappaAppearance.themeMode;
    final root = context as Element;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!root.mounted) return;
      void rebuild(Element element) {
        element.markNeedsBuild();
        element.visitChildren(rebuild);
      }

      root.visitChildren(rebuild);
    });
  }

  /// Puts Yappa's title bar above a screen that has nothing else on top.
  static Widget _withTitleBar(BuildContext context, Widget? child) {
    return _withBackdrop(
      Column(
        children: [
          const WindowTitleBar(),
          Expanded(child: child ?? const SizedBox.shrink()),
        ],
      ),
    );
  }

  /// Puts the ambient background behind everything in the window, and an
  /// Overlay over it so the title bar's tooltips have somewhere to open.
  static Widget _withBackdrop(Widget child) {
    return WindowOverlay(
      child: Stack(
        fit: StackFit.expand,
        children: [
          AmbientBackground(
            moving: YappaAppearance.movingBackground,
            glow: YappaAppearance.glowLevel,
          ),
          child,
        ],
      ),
    );
  }

  /// The open server's name, the way the title bar shows it.
  static String _windowTitle(AppState appState) {
    final server = appState.selectedServer;
    final name = server.name.trim();
    return server.id == 'no_server' || name.isEmpty ? 'Yappa' : name;
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<AppState>(
      future: _appStateFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildYappaTheme(),
            builder: _withTitleBar,
            home: const _BootScreen(),
          );
        }

        if (snapshot.hasError) {
          return MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildYappaTheme(),
            builder: _withTitleBar,
            home: _ErrorScreen(errorText: snapshot.error.toString()),
          );
        }

        final appState = snapshot.data!;
        _appState = appState;

        return AnimatedBuilder(
          animation: Listenable.merge([appState, YappaAppearance.notifier]),
          builder: (context, _) {
            _refreshAllOnModeChange(context);
            return MaterialApp(
              title: 'Yappa',
              debugShowCheckedModeBanner: false,
              theme: buildYappaTheme(),
              navigatorObservers: [_routes],
              // A click anywhere in Yappa takes the keyboard back from an
              // embedded video (see returnKeyboardToYappa).
              builder: (context, child) => Listener(
                behavior: HitTestBehavior.translucent,
                onPointerDown: (_) => returnKeyboardToYappa(),
                child: AppUpdateScope(
                  controller: _updates,
                  child: NetworkAssetScope(
                    loader: appState.downloadNetworkAsset,
                    child: _withBackdrop(
                      Column(
                        children: [
                          ListenableBuilder(
                            listenable: Listenable.merge([
                              _routes.covered,
                              _routes.dimmed,
                            ]),
                            builder: (context, _) => WindowTitleBar(
                              title: appState.hasActiveSession
                                  ? _windowTitle(appState)
                                  : 'Yappa',
                              titleFont: appState.hasActiveSession
                                  ? appState.selectedServer.brandFont
                                  : null,
                              // Under a dialog the bar darkens with the rest
                              // of the window, so no bright strip is left.
                              color: _routes.dimmed.value
                                  ? Colors.black54
                                  : null,
                              // On the main screen the title bar is the app's
                              // top bar too: logo, profile and settings.
                              leading: appState.hasActiveSession
                                  ? ShellBarControls(
                                      appState: appState,
                                      blocked: _routes.covered.value,
                                      dimmed: _routes.dimmed.value,
                                    )
                                  : null,
                            ),
                          ),
                          AppUpdateBanner(controller: _updates),
                          Expanded(child: child ?? const SizedBox.shrink()),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              home: appState.hasActiveSession
                  ? ShellScreen(appState: appState)
                  : ConnectScreen(appState: appState),
            );
          },
        );
      },
    );
  }
}

/// Notices what is open over the first screen, so the title bar's controls
/// for that screen can step back.
class _CoveredObserver extends NavigatorObserver {
  /// A dialog, menu or page is open: the controls should ignore clicks.
  final ValueNotifier<bool> covered = ValueNotifier<bool>(false);

  /// What is open dims the screen (a dialog or page, not a small menu): the
  /// controls should dim with it.
  final ValueNotifier<bool> dimmed = ValueNotifier<bool>(false);

  final List<Route<dynamic>> _routes = [];

  static bool _dims(Route<dynamic> route) {
    if (route is PageRoute) return true;
    final barrier = route is ModalRoute ? route.barrierColor : null;
    return barrier != null && barrier.a > 0;
  }

  void _changed() {
    final over = _routes.skip(1);
    final isCovered = over.isNotEmpty;
    final isDimmed = over.any(_dims);
    // Routes change while widgets are building; tell listeners afterwards.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      covered.value = isCovered;
      dimmed.value = isDimmed;
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _routes.add(route);
    _changed();
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _routes.remove(route);
    _changed();
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _routes.remove(route);
    _changed();
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    final index = oldRoute == null ? -1 : _routes.indexOf(oldRoute);
    if (index >= 0 && newRoute != null) {
      _routes[index] = newRoute;
    }
    _changed();
  }
}

class _BootScreen extends StatelessWidget {
  const _BootScreen();

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      backgroundColor: NewChatColors.chrome,
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 18),
            Text('Loading saved nodes and Yappa settings...'),
          ],
        ),
      ),
    );
  }
}

class _ErrorScreen extends StatelessWidget {
  final String errorText;

  const _ErrorScreen({required this.errorText});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline_rounded, size: 42),
              const SizedBox(height: 16),
              const Text('Yappa could not boot cleanly.'),
              const SizedBox(height: 10),
              Text(errorText, textAlign: TextAlign.center),
            ],
          ),
        ),
      ),
    );
  }
}
