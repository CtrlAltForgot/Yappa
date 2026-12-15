import 'dart:async';
import 'dart:io';

import 'package:dbus/dbus.dart';
import 'package:flutter/foundation.dart';

import 'window_chrome.dart';

/// Reads how long this computer has had no keyboard or mouse input, or
/// null when the desktop does not say.
typedef SystemIdleSource = Future<Duration?> Function();

/// Watches for the computer going idle or to sleep, for automatic Away.
///
/// Idle means no input anywhere on the computer for [threshold] (20
/// minutes). Windows answers through the runner (GetLastInputInfo); Linux
/// asks GNOME (Mutter's idle monitor) or KDE and other desktops (the
/// freedesktop screen saver) over D-Bus. Where neither answers, input in
/// Yappa's own window is all it can see.
///
/// Sleep is noticed when the clock jumps further than the check interval:
/// the computer counts as idle from then until someone uses it again.
class IdleMonitor {
  static const Duration threshold = Duration(minutes: 20);
  static const Duration pollInterval = Duration(seconds: 15);

  /// A wall-clock gap this much longer than [pollInterval] means the
  /// computer was asleep (or suspended) in between.
  static const Duration sleepGap = Duration(seconds: 60);

  final SystemIdleSource _systemIdle;
  final DateTime Function() _now;

  /// True while the computer is idle or just woke from sleep.
  final ValueNotifier<bool> idle = ValueNotifier<bool>(false);

  Timer? _timer;
  DateTime? _lastPoll;
  DateTime _lastInAppActivity;
  bool _wokeFromSleep = false;
  bool _polling = false;

  IdleMonitor({SystemIdleSource? systemIdle, DateTime Function()? now})
    : _systemIdle = systemIdle ?? defaultSystemIdleSource(),
      _now = now ?? DateTime.now,
      _lastInAppActivity = (now ?? DateTime.now)();

  bool get isRunning => _timer != null;

  void start() {
    if (_timer != null) return;
    _lastPoll = _now();
    _lastInAppActivity = _now();
    _timer = Timer.periodic(pollInterval, (_) => unawaited(poll()));
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
    _wokeFromSleep = false;
    idle.value = false;
  }

  void dispose() {
    stop();
    idle.dispose();
  }

  /// Input inside Yappa's own window.
  void noteActivity() {
    _lastInAppActivity = _now();
    if (_wokeFromSleep || idle.value) unawaited(poll());
  }

  /// One check. Public so tests can drive it.
  @visibleForTesting
  Future<void> poll() async {
    if (_polling) return;
    _polling = true;
    try {
      final now = _now();
      final last = _lastPoll;
      _lastPoll = now;
      if (last != null && now.difference(last) > pollInterval + sleepGap) {
        _wokeFromSleep = true;
      }

      final inApp = now.difference(_lastInAppActivity);
      Duration? system;
      try {
        system = await _systemIdle();
      } catch (_) {
        system = null;
      }
      final idleFor = system == null || inApp < system ? inApp : system;

      if (_wokeFromSleep && idleFor < pollInterval * 2) {
        // Someone touched the computer after it woke.
        _wokeFromSleep = false;
      }
      idle.value = _wokeFromSleep || idleFor >= threshold;
    } finally {
      _polling = false;
    }
  }

  /// The idle source for this platform.
  static SystemIdleSource defaultSystemIdleSource() {
    if (kIsWeb) return () async => null;
    if (Platform.isWindows) return WindowChrome.systemIdleTime;
    if (Platform.isLinux) return LinuxIdleSource().read;
    return () async => null;
  }
}

/// Linux idle time over the session D-Bus.
class LinuxIdleSource {
  DBusClient? _client;
  bool _mutterMissing = false;
  bool _screenSaverMissing = false;

  // The freedesktop call is specified in seconds, but some desktops answer
  // in milliseconds. Until two growing readings tell which, its answer is
  // not used (a misread unit would show someone Away while they work).
  int? _lastScreenSaverValue;
  DateTime? _lastScreenSaverAt;
  bool? _screenSaverInMilliseconds;

  Future<Duration?> read() async {
    if (_mutterMissing && _screenSaverMissing) return null;
    DBusClient client;
    try {
      client = _client ??= DBusClient.session();
    } catch (_) {
      _mutterMissing = _screenSaverMissing = true;
      return null;
    }

    if (!_mutterMissing) {
      try {
        final reply = await client.callMethod(
          destination: 'org.gnome.Mutter.IdleMonitor',
          path: DBusObjectPath('/org/gnome/Mutter/IdleMonitor/Core'),
          interface: 'org.gnome.Mutter.IdleMonitor',
          name: 'GetIdletime',
          replySignature: DBusSignature('t'),
        );
        return Duration(milliseconds: reply.values.first.asUint64());
      } catch (_) {
        _mutterMissing = true;
      }
    }

    if (!_screenSaverMissing) {
      try {
        final reply = await client.callMethod(
          destination: 'org.freedesktop.ScreenSaver',
          path: DBusObjectPath('/org/freedesktop/ScreenSaver'),
          interface: 'org.freedesktop.ScreenSaver',
          name: 'GetSessionIdleTime',
          replySignature: DBusSignature('u'),
        );
        final value = reply.values.first.asUint32();
        final now = DateTime.now();
        final lastValue = _lastScreenSaverValue;
        final lastAt = _lastScreenSaverAt;
        _lastScreenSaverValue = value;
        _lastScreenSaverAt = now;
        if (lastValue != null && lastAt != null && value > lastValue) {
          final elapsed = now.difference(lastAt).inMilliseconds / 1000;
          if (elapsed >= 5) {
            _screenSaverInMilliseconds = value - lastValue > elapsed * 20;
          }
        }
        final inMilliseconds = _screenSaverInMilliseconds;
        if (inMilliseconds == null) return null;
        return inMilliseconds
            ? Duration(milliseconds: value)
            : Duration(seconds: value);
      } catch (_) {
        _screenSaverMissing = true;
      }
    }
    return null;
  }
}
