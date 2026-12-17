import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// Keeps Yappa bootable when its settings file is damaged.
///
/// On Windows and Linux, shared_preferences keeps every setting in one
/// `shared_preferences.json` and rewrites it in place on each save. If Yappa
/// is killed or the computer loses power mid-save, the file can be left
/// empty-looking (Windows fills it with NUL bytes) and shared_preferences then
/// throws a FormatException on every start, so Yappa never boots.
///
/// [repair] runs before shared_preferences reads the file. A file that does
/// not decode is moved aside to `shared_preferences.json.corrupt` and replaced
/// with the last good copy (`shared_preferences.json.bak`), or removed when
/// there is none. [backUp] saves that good copy once Yappa has booted.
class PrefsFileGuard {
  PrefsFileGuard._();

  static const fileName = 'shared_preferences.json';

  /// What [repair] did on this start, for the error log. Null if nothing.
  static String? lastRepair;

  static String _join(String directory, String name) =>
      '$directory${Platform.pathSeparator}$name';

  static bool get _usesJsonFile =>
      !kIsWeb && (Platform.isWindows || Platform.isLinux);

  static Future<String?> _directory() async {
    if (!_usesJsonFile) return null;
    try {
      return (await getApplicationSupportDirectory()).path;
    } catch (_) {
      return null;
    }
  }

  static Future<void> repair() async {
    final directory = await _directory();
    if (directory == null) return;
    lastRepair = await repairIn(directory);
  }

  static Future<void> backUp() async {
    final directory = await _directory();
    if (directory == null) return;
    await backUpIn(directory);
  }

  /// True when [file] holds what shared_preferences can read: nothing, or a
  /// JSON object.
  @visibleForTesting
  static Future<bool> isReadable(File file) async {
    try {
      final text = await file.readAsString();
      if (text.isEmpty) return true;
      return jsonDecode(text) is Map;
    } catch (_) {
      return false;
    }
  }

  /// Repairs the settings file in [directory]. Returns what it did, or null
  /// when the file was fine or missing.
  @visibleForTesting
  static Future<String?> repairIn(String directory) async {
    try {
      final file = File(_join(directory, fileName));
      if (!await file.exists() || await isReadable(file)) return null;

      await file.rename(_join(directory, '$fileName.corrupt'));
      final backup = File(_join(directory, '$fileName.bak'));
      if (await backup.exists() && await isReadable(backup)) {
        await backup.copy(file.path);
        return 'Settings file was damaged; restored the last good copy.';
      }
      return 'Settings file was damaged and had no backup; started fresh.';
    } catch (error) {
      return 'Settings file was damaged and could not be repaired: $error';
    }
  }

  /// Copies a readable settings file in [directory] to the backup, through a
  /// temporary file so a cut-off copy never replaces a good backup.
  @visibleForTesting
  static Future<void> backUpIn(String directory) async {
    try {
      final file = File(_join(directory, fileName));
      if (!await file.exists() || !await isReadable(file)) return;
      final text = await file.readAsString();
      if (text.isEmpty) return;
      final temp = File(_join(directory, '$fileName.bak.tmp'));
      await temp.writeAsString(text, flush: true);
      await temp.rename(_join(directory, '$fileName.bak'));
    } catch (_) {
      // A missing backup only matters if the file is damaged later.
    }
  }
}
