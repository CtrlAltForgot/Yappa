import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitType;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../data/app_update_service.dart';

enum AppUpdateStage { hidden, available, downloading, installing, failed }

/// Checks GitHub Releases for a newer packaged build and installs it when the
/// person asks. Inactive for development builds and unsupported platforms.
class AppUpdateController extends ChangeNotifier {
  /// How often a running Yappa looks for a newer release on its own.
  static const Duration checkInterval = Duration(minutes: 20);

  /// The shortest wait between checks triggered by returning to the window.
  static const Duration minimumCheckGap = Duration(minutes: 2);

  final AppUpdateService _service;
  final Future<YappaBuildInfo?> Function() _readBuild;
  final AppUpdatePlatform? _platform;
  final Future<void> Function()? _beforeRestart;
  final Future<void> Function() _exitApp;

  AppUpdateController({
    AppUpdateService? service,
    Future<YappaBuildInfo?> Function()? readBuild,
    AppUpdatePlatform? platform,
    Future<void> Function()? beforeRestart,
    Future<void> Function()? exitApp,
  }) : _service = service ?? AppUpdateService(),
       _readBuild = readBuild ?? YappaBuildInfo.readInstalled,
       _platform = platform ?? AppUpdatePlatform.current,
       _beforeRestart = beforeRestart,
       _exitApp = exitApp ?? _defaultExit;

  AppUpdateStage _stage = AppUpdateStage.hidden;
  AppUpdateRelease? _release;
  YappaBuildInfo? _build;
  double _progress = 0;
  String? _error;
  String? _dismissedTag;
  Timer? _timer;
  DateTime? _lastCheckAt;
  bool _checking = false;
  bool _disposed = false;

  AppUpdateStage get stage => _stage;
  AppUpdateRelease? get release => _release;
  double get progress => _progress;
  String? get error => _error;

  /// Loads the running build's identity and begins periodic checks.
  Future<void> start() async {
    if (_platform == null) return;
    _build = await _readBuild();
    if (_build == null || _disposed) return;
    _timer = Timer.periodic(checkInterval, (_) => unawaited(checkNow()));
    await checkNow();
  }

  Future<void> checkNow() async {
    final build = _build;
    final platform = _platform;
    if (build == null || platform == null || _checking || _disposed) return;
    if (_stage == AppUpdateStage.downloading ||
        _stage == AppUpdateStage.installing) {
      return;
    }
    _checking = true;
    _lastCheckAt = DateTime.now();
    try {
      final found = await _service.check(build: build, platform: platform);
      if (_disposed) return;
      if (found == null) {
        if (_stage == AppUpdateStage.available) {
          _release = null;
          _setStage(AppUpdateStage.hidden);
        }
        return;
      }
      if (found.tag == _dismissedTag) return;
      if (_stage == AppUpdateStage.failed && _release?.tag == found.tag) {
        return;
      }
      _release = found;
      _error = null;
      _setStage(AppUpdateStage.available);
    } catch (_) {
      // A failed background check is silent; the next one tries again.
    } finally {
      _checking = false;
    }
  }

  /// Checks again unless a check ran very recently. Called when the person
  /// comes back to the Yappa window.
  Future<void> checkIfDue() async {
    final last = _lastCheckAt;
    if (last != null && DateTime.now().difference(last) < minimumCheckGap) {
      return;
    }
    await checkNow();
  }

  /// Hides the offer for this release until Yappa restarts.
  void dismiss() {
    if (_stage == AppUpdateStage.downloading ||
        _stage == AppUpdateStage.installing) {
      return;
    }
    _dismissedTag = _release?.tag;
    _error = null;
    _setStage(AppUpdateStage.hidden);
  }

  /// Downloads, verifies and installs the offered release, then restarts.
  Future<void> installNow() async {
    final release = _release;
    final platform = _platform;
    if (release == null || platform == null) return;
    if (_stage == AppUpdateStage.downloading ||
        _stage == AppUpdateStage.installing) {
      return;
    }

    _progress = 0;
    _error = null;
    _setStage(AppUpdateStage.downloading);

    PreparedAppUpdate? prepared;
    try {
      prepared = await _service.prepare(
        release: release,
        platform: platform,
        onProgress: _reportProgress,
      );
      if (_disposed) {
        await AppUpdateService.discardStaging(prepared.stagingRoot);
        return;
      }
      _setStage(AppUpdateStage.installing);
      try {
        await _beforeRestart?.call();
      } catch (_) {}
      await _service.startInstall(update: prepared, platform: platform);
    } catch (error) {
      if (prepared != null) {
        await AppUpdateService.discardStaging(prepared.stagingRoot);
      }
      _error = error is AppUpdateException
          ? error.message
          : 'The update could not be installed.';
      _setStage(AppUpdateStage.failed);
      return;
    }
    await _exitApp();
  }

  void _reportProgress(double fraction) {
    final next = fraction.clamp(0.0, 1.0).toDouble();
    if (next - _progress < 0.01 && next < 1.0) return;
    _progress = next;
    if (!_disposed) notifyListeners();
  }

  void _setStage(AppUpdateStage next) {
    _stage = next;
    if (!_disposed) notifyListeners();
  }

  static Future<void> _defaultExit() async {
    // Ask the engine to shut down cleanly, and make sure the process is gone
    // before the install helper gives up waiting for it.
    Timer(const Duration(seconds: 4), () => exit(0));
    try {
      await ServicesBinding.instance.exitApplication(AppExitType.required);
    } catch (_) {
      exit(0);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    super.dispose();
  }
}
