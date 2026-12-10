import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

/// Something dragged in from a web browser could not be attached. The
/// message is written for the person, not for a log.
class WebDropException implements Exception {
  final String message;

  const WebDropException(this.message);

  @override
  String toString() => message;
}

typedef WebLinkDropListener = void Function(List<Uri> links, Offset position);

/// Web addresses dropped on the window.
///
/// A picture dragged out of a web browser is not a file: the browser hands
/// over the picture's address. The Linux window reports those addresses
/// here (`yappa/drop`), next to the file drops the drop plugin reports.
class WebLinkDrops {
  WebLinkDrops._();

  static final WebLinkDrops instance = WebLinkDrops._();

  static const MethodChannel _channel = MethodChannel('yappa/drop');

  final Set<WebLinkDropListener> _listeners = {};
  bool _listening = false;

  void addListener(WebLinkDropListener listener) {
    _listeners.add(listener);
    if (_listening) return;
    _listening = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'webLinks') return;
      final arguments = call.arguments;
      if (arguments is! Map) return;
      final links = parseLinks(
        (arguments['links'] as List? ?? const []).whereType<String>(),
      );
      final x = (arguments['x'] as num?)?.toDouble() ?? 0;
      final y = (arguments['y'] as num?)?.toDouble() ?? 0;
      if (links.isEmpty) return;
      for (final listener in _listeners.toList(growable: false)) {
        listener(links, Offset(x, y));
      }
    });
  }

  void removeListener(WebLinkDropListener listener) {
    _listeners.remove(listener);
  }

  /// The distinct http(s) addresses in [values], at most ten.
  static List<Uri> parseLinks(Iterable<String> values) {
    final links = <Uri>[];
    for (final value in values) {
      for (final line in value.split(RegExp(r'[\r\n]+'))) {
        final uri = Uri.tryParse(line.trim());
        if (uri == null || !uri.hasAuthority || uri.host.isEmpty) continue;
        if (uri.scheme != 'http' && uri.scheme != 'https') continue;
        if (links.contains(uri)) continue;
        links.add(uri);
        if (links.length == 10) return links;
      }
    }
    return links;
  }
}

/// Picture types a dropped web address may turn out to be, and the file
/// ending each is saved under.
const Map<String, String> _pictureExtensions = {
  'image/png': 'png',
  'image/jpeg': 'jpg',
  'image/gif': 'gif',
  'image/webp': 'webp',
  'image/bmp': 'bmp',
};

/// The largest picture fetched from a dropped web address.
const int maxWebDropBytes = 25 * 1024 * 1024;

/// Downloads the picture at [link] into a new private temporary folder and
/// returns the file. The caller deletes the file's folder when done.
///
/// The request goes straight from this device to that website, the same as
/// the browser the picture was dragged from; nothing but the address is sent.
Future<File> fetchDroppedWebPicture(
  Uri link, {
  http.Client? client,
  Duration timeout = const Duration(seconds: 20),
}) async {
  final ownClient = client == null;
  final active = client ?? http.Client();
  Directory? directory;
  try {
    final http.StreamedResponse response;
    try {
      response = await active
          .send(http.Request('GET', link)..headers['Accept'] = 'image/*')
          .timeout(timeout);
    } on WebDropException {
      rethrow;
    } catch (_) {
      throw const WebDropException(
        'Could not download that picture. Check the connection, or save it '
        'and drop the file instead.',
      );
    }
    if (response.statusCode != 200) {
      throw const WebDropException(
        'That website would not hand over the picture. Save it and drop '
        'the file instead.',
      );
    }
    final type = (response.headers['content-type'] ?? '')
        .split(';')
        .first
        .trim()
        .toLowerCase();
    final extension = _pictureExtensions[type];
    if (extension == null) {
      throw const WebDropException(
        'That link is not a picture. Drag the picture itself, or save it '
        'and drop the file.',
      );
    }
    if ((response.contentLength ?? 0) > maxWebDropBytes) {
      throw const WebDropException(
        'That picture is too large to fetch (over 25 MB). Save it and drop '
        'the file instead.',
      );
    }

    directory = await Directory.systemTemp.createTemp('yappa-web-drop-');
    final file = File(
      '${directory.path}${Platform.pathSeparator}'
      '${_fileName(link, extension)}',
    );
    final sink = file.openWrite();
    var received = 0;
    try {
      await for (final chunk in response.stream.timeout(timeout)) {
        received += chunk.length;
        if (received > maxWebDropBytes) {
          throw const WebDropException(
            'That picture is too large to fetch (over 25 MB). Save it and '
            'drop the file instead.',
          );
        }
        sink.add(chunk);
      }
    } on WebDropException {
      rethrow;
    } catch (_) {
      throw const WebDropException(
        'Could not download that picture. Check the connection, or save it '
        'and drop the file instead.',
      );
    } finally {
      await sink.close();
    }
    if (received == 0) {
      throw const WebDropException('That picture came back empty.');
    }
    return file;
  } catch (_) {
    try {
      await directory?.delete(recursive: true);
    } catch (_) {}
    rethrow;
  } finally {
    if (ownClient) active.close();
  }
}

/// A tidy file name from the address, always ending in the real type.
String _fileName(Uri link, String extension) {
  var base = link.pathSegments.isEmpty ? '' : link.pathSegments.last;
  try {
    base = Uri.decodeComponent(base);
  } catch (_) {}
  final dot = base.lastIndexOf('.');
  if (dot > 0) base = base.substring(0, dot);
  base = base.replaceAll(RegExp(r'[^A-Za-z0-9 _-]'), '').trim();
  if (base.length > 60) base = base.substring(0, 60);
  if (base.isEmpty) base = 'picture';
  return '$base.$extension';
}
