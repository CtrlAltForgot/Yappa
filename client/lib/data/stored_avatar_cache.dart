import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

/// Keeps downloaded profile pictures so each one is fetched once.
///
/// A server stores every uploaded profile picture under its own name that is
/// never reused, so a copy can be kept for good. Pictures are shared in
/// memory between every place that shows them, and kept on disk between
/// runs, which matters now that an animated picture can be many megabytes.
class StoredAvatarCache {
  StoredAvatarCache({
    Future<Directory?> Function()? directory,
    this.maxMemoryBytes = 96 * 1024 * 1024,
    this.maxDiskBytes = 400 * 1024 * 1024,
  }) : _directoryProvider = directory ?? _defaultDirectory;

  final Future<Directory?> Function() _directoryProvider;
  final int maxMemoryBytes;
  final int maxDiskBytes;

  final LinkedHashMap<String, Uint8List> _memory =
      LinkedHashMap<String, Uint8List>();
  int _memoryBytes = 0;
  final Map<String, Future<Uint8List>> _inFlight = {};
  Future<Directory?>? _directory;

  static final RegExp _storedPath = RegExp(
    r'^/uploads/[0-9A-Za-z_-]+/avatars/([0-9A-Za-z_-][0-9A-Za-z_.-]*)$',
  );

  /// The name a server gave a stored profile picture, or null when [url] is
  /// anything else (those are never cached here).
  static String? storedName(String url) {
    final Uri uri;
    try {
      uri = Uri.parse(url);
    } catch (_) {
      return null;
    }
    return _storedPath.firstMatch(uri.path)?.group(1);
  }

  /// The id of the server that stores the picture at [url], if it is one.
  static String? storedServerId(String url) {
    if (storedName(url) == null) return null;
    return Uri.parse(url).pathSegments[1];
  }

  /// Returns the picture at [url], downloading it with [download] only when
  /// no copy is kept. Anything that is not a stored profile picture is
  /// downloaded every time, as before.
  Future<Uint8List> load(String url, Future<Uint8List> Function() download) {
    final name = storedName(url);
    if (name == null) return download();

    final cached = _memory.remove(name);
    if (cached != null) {
      _memory[name] = cached;
      return Future<Uint8List>.value(cached);
    }
    final pending = _inFlight[name];
    if (pending != null) return pending;

    final future = _loadUncached(name, download);
    _inFlight[name] = future;
    return future.whenComplete(() {
      _inFlight.remove(name);
    });
  }

  Future<Uint8List> _loadUncached(
    String name,
    Future<Uint8List> Function() download,
  ) async {
    final file = await _fileFor(name);
    if (file != null) {
      try {
        if (await file.exists()) {
          final bytes = await file.readAsBytes();
          if (bytes.isNotEmpty) {
            _remember(name, bytes);
            unawaited(_touch(file));
            return bytes;
          }
        }
      } catch (_) {
        // An unreadable copy is replaced by a fresh download below.
      }
    }

    final bytes = await download();
    _remember(name, bytes);
    if (file != null && bytes.isNotEmpty) {
      unawaited(_store(file, bytes));
    }
    return bytes;
  }

  void _remember(String name, Uint8List bytes) {
    if (bytes.lengthInBytes > maxMemoryBytes) return;
    final previous = _memory.remove(name);
    if (previous != null) _memoryBytes -= previous.lengthInBytes;
    _memory[name] = bytes;
    _memoryBytes += bytes.lengthInBytes;
    while (_memoryBytes > maxMemoryBytes && _memory.length > 1) {
      final oldest = _memory.keys.first;
      _memoryBytes -= _memory.remove(oldest)!.lengthInBytes;
    }
  }

  /// Partial files that a write in progress still needs.
  final Set<String> _writing = <String>{};

  Future<File?> _fileFor(String name) async {
    final directory = await (_directory ??= _openDirectory());
    return directory == null ? null : File('${directory.path}/$name');
  }

  Future<Directory?> _openDirectory() async {
    try {
      final directory = await _directoryProvider();
      if (directory == null) return null;
      await directory.create(recursive: true);
      unawaited(_prune(directory));
      return directory;
    } catch (_) {
      return null;
    }
  }

  Future<void> _touch(File file) async {
    try {
      await file.setLastModified(DateTime.now());
    } catch (_) {
      // Only affects which copy is dropped first when space runs out.
    }
  }

  Future<void> _store(File file, Uint8List bytes) async {
    final partial = File('${file.path}.part');
    _writing.add(partial.path);
    try {
      await partial.writeAsBytes(bytes, flush: true);
      await partial.rename(file.path);
      _writing.remove(partial.path);
    } catch (_) {
      _writing.remove(partial.path);
      try {
        if (await partial.exists()) await partial.delete();
      } catch (_) {
        // Nothing else to clean up.
      }
    }
  }

  /// Drops the least recently shown pictures once the folder is over its
  /// size limit, along with leftovers from interrupted writes.
  Future<void> _prune(Directory directory) async {
    try {
      final entries = <(File, FileStat)>[];
      var total = 0;
      await for (final entity in directory.list()) {
        if (entity is! File) continue;
        if (entity.path.endsWith('.part')) {
          // A copy being written right now is not a leftover.
          if (_writing.contains(entity.path)) continue;
          await entity.delete();
          continue;
        }
        final stat = await entity.stat();
        entries.add((entity, stat));
        total += stat.size;
      }
      if (total <= maxDiskBytes) return;
      entries.sort((a, b) => a.$2.modified.compareTo(b.$2.modified));
      for (final (file, stat) in entries) {
        if (total <= maxDiskBytes) break;
        await file.delete();
        total -= stat.size;
      }
    } catch (_) {
      // Pruning is best effort.
    }
  }

  static Future<Directory?> _defaultDirectory() async {
    try {
      final base = await getApplicationCacheDirectory();
      return Directory('${base.path}/avatars');
    } catch (_) {
      return null;
    }
  }
}
