import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitType;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../data/app_update_service.dart';

enum AppUpdateStage { hidden, available, downloading, installing, failed }

/// Checks GitHub Releases for a newer packaged build and installs it when the
/// person asks, or on its own when they turned on automatic updates.
/// Inactive for development builds and unsupported platforms.
class AppUpdateController extends ChangeNotifier {
  static const String autoInstallPreferenceKey = 'yappa_auto_update';

  /// How often a running Yappa looks for a newer release on its own, whether
  /// or not its window is focused. GitHub allows 60 anonymous release-list
  /// requests an hour per address, so this leaves plenty of room.
  static const Duration checkInterval = Duration(minutes: 5);

  /// How often a postponed automatic install looks again for a quiet moment,
  /// for example the end of a voice call.
  static const Duration busyRetryInterval = Duration(seconds: 30);

  /// The shortest wait between checks triggered by returning to the window.
  static const Duration minimumCheckGap = Duration(minutes: 2);

  final AppUpdateService _service;
  final Future<YappaBuildInfo?> Function() _readBuild;
  final AppUpdatePlatform? _platform;
  final Future<void> Function()? _beforeRestart;
  final Future<void> Function() _exitApp;
  final bool Function() _isBusy;
  final Future<bool> Function() _loadAutoInstall;
  final Future<void> Function(bool) _saveAutoInstall;

  /// [isBusy] reports when an automatic restart would interrupt the person,
  /// such as during a voice call. Automatic installs wait until it is false.
  AppUpdateController({
    AppUpdateService? service,
    Future<YappaBuildInfo?> Function()? readBuild,
    AppUpdatePlatform? platform,
    Future<void> Function()? beforeRestart,
    Future<void> Function()? exitApp,
    bool Function()? isBusy,
    Future<bool> Function()? loadAutoInstall,
    Future<void> Function(bool)? saveAutoInstall,
  }) : _service = service ?? AppUpdateService(),
       _readBuild = readBuild ?? YappaBuildInfo.readInstalled,
       _platform = platform ?? AppUpdatePlatform.current,
       _beforeRestart = beforeRestart,
       _exitApp = exitApp ?? _defaultExit,
       _isBusy = isBusy ?? _neverBusy,
       _loadAutoInstall = loadAutoInstall ?? _loadAutoInstallPreference,
       _saveAutoInstall = saveAutoInstall ?? _saveAutoInstallPreference;

  AppUpdateStage _stage = AppUpdateStage.hidden;
  AppUpdateRelease? _release;
  YappaBuildInfo? _build;
  double _progress = 0;
  String? _error;
  String? _dismissedTag;
  Timer? _timer;
  Timer? _busyRetryTimer;
  DateTime? _lastCheckAt;
  bool _checking = false;
  bool _disposed = false;
  bool _started = false;
  bool _autoInstall = false;
  bool _lastCheckFailed = false;

  AppUpdateStage get stage => _stage;
  AppUpdateRelease? get release => _release;
  double get progress => _progress;
  String? get error => _error;

  /// The running packaged build, or null for development builds.
  YappaBuildInfo? get build => _build;

  /// Whether this platform has packaged releases Yappa can install itself.
  bool get platformSupported => _platform != null;

  /// Whether this copy of Yappa can update itself: a packaged release build
  /// on a supported platform.
  bool get canUpdate => _platform != null && _build != null;

  /// True once [start] has finished looking up the running build.
  bool get started => _started;

  bool get checking => _checking;
  DateTime? get lastCheckAt => _lastCheckAt;

  /// True when the most recent check could not reach GitHub.
  bool get lastCheckFailed => _lastCheckFailed;

  /// Install new releases without asking (restarting Yappa), unless the
  /// person is busy, for example in a voice call.
  bool get autoInstall => _autoInstall;

  Future<void> setAutoInstall(bool enabled) async {
    if (_autoInstall == enabled) return;
    _autoInstall = enabled;
    if (!_disposed) notifyListeners();
    try {
      await _saveAutoInstall(enabled);
    } catch (_) {}
    if (enabled) unawaited(_maybeAutoInstall());
  }

  /// Loads the running build's identity and begins periodic checks.
  Future<void> start() async {
    try {
      _autoInstall = await _loadAutoInstall();
    } catch (_) {
      _autoInstall = false;
    }
    if (_platform == null) {
      _markStarted();
      return;
    }
    _build = await _readBuild();
    _markStarted();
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
    notifyListeners();
    try {
      final found = await _service.check(build: build, platform: platform);
      _lastCheckFailed = false;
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
      _lastCheckFailed = true;
    } finally {
      _checking = false;
      if (!_disposed) notifyListeners();
    }
    await _maybeAutoInstall();
  }

  /// Installs the offered release on its own when automatic updates are on
  /// and nothing would be interrupted. Otherwise the banner stays up and it
  /// looks again shortly, so the install follows soon after the person stops
  /// being busy, without waiting for them to come back to the window.
  Future<void> _maybeAutoInstall() async {
    _busyRetryTimer?.cancel();
    _busyRetryTimer = null;
    if (!_autoInstall || _disposed) return;
    if (_stage != AppUpdateStage.available || _release == null) return;
    bool busy;
    try {
      busy = _isBusy();
    } catch (_) {
      busy = true;
    }
    if (busy) {
      _busyRetryTimer = Timer(
        busyRetryInterval,
        () => unawaited(_maybeAutoInstall()),
      );
      return;
    }
    await installNow();
  }

  /// Clears a manual dismissal so a release hidden with "Later" is offered
  /// again, then checks.
  Future<void> checkNowFromSettings() async {
    _dismissedTag = null;
    if (_stage == AppUpdateStage.failed) {
      _error = null;
      _release = null;
      _setStage(AppUpdateStage.hidden);
    }
    await checkNow();
  }

  void _markStarted() {
    _started = true;
    if (!_disposed) notifyListeners();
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

  static bool _neverBusy() => false;

  static Future<bool> _loadAutoInstallPreference() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(autoInstallPreferenceKey) ?? false;
  }

  static Future<void> _saveAutoInstallPreference(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(autoInstallPreferenceKey, enabled);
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
    _busyRetryTimer?.cancel();
    super.dispose();
  }
}

/// Makes the app's [AppUpdateController] reachable from anywhere below the
/// app, including dialogs such as App Settings.
class AppUpdateScope extends InheritedNotifier<AppUpdateController> {
  const AppUpdateScope({
    super.key,
    required AppUpdateController controller,
    required super.child,
  }) : super(notifier: controller);

  static AppUpdateController? maybeOf(BuildContext context) {
    return context
        .dependOnInheritedWidgetOfExactType<AppUpdateScope>()
        ?.notifier;
  }
}
