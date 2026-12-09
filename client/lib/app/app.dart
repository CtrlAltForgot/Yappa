import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart';

import '../data/window_restart.dart';
import '../features/connect/connect_screen.dart';
import '../features/shell/shell_screen.dart';
import '../features/updates/app_update_banner.dart';
import '../features/updates/app_update_controller.dart';
import '../shared/network_asset_scope.dart';
import 'app_state.dart';
import 'theme.dart';

class YappaApp extends StatefulWidget {
  const YappaApp({super.key});

  @override
  State<YappaApp> createState() => _YappaAppState();
}

class _YappaAppState extends State<YappaApp> with WidgetsBindingObserver {
  late final Future<AppState> _appStateFuture;
  late final AppUpdateController _updates;
  AppState? _appState;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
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
    await YappaAppearance.load();
    return AppState.load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _updates.dispose();
    _appState?.dispose();
    super.dispose();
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
            home: const _BootScreen(),
          );
        }

        if (snapshot.hasError) {
          return MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: buildYappaTheme(),
            home: _ErrorScreen(errorText: snapshot.error.toString()),
          );
        }

        final appState = snapshot.data!;
        _appState = appState;

        return AnimatedBuilder(
          animation: Listenable.merge([appState, YappaAppearance.notifier]),
          builder: (context, _) {
            return MaterialApp(
              title: 'Yappa',
              debugShowCheckedModeBanner: false,
              theme: buildYappaTheme(),
              builder: (context, child) => AppUpdateScope(
                controller: _updates,
                child: NetworkAssetScope(
                  loader: appState.downloadNetworkAsset,
                  child: Column(
                    children: [
                      AppUpdateBanner(controller: _updates),
                      Expanded(child: child ?? const SizedBox.shrink()),
                    ],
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

class _BootScreen extends StatelessWidget {
  const _BootScreen();

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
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
