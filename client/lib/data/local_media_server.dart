import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

/// Serves videos that are already in this app's memory to its own embedded
/// video player, and to nothing else.
///
/// The player is a web view, which can only play from an address. Chat
/// videos are fetched (and, in encrypted chats, decrypted) by Yappa itself,
/// so they are handed to the player over the loopback interface:
///
/// * the listener is bound to 127.0.0.1 on a port the system picks, and
///   exists only while a video is open;
/// * every video sits behind its own 192-bit random path, so another local
///   program cannot find it by guessing;
/// * requests must be GET or HEAD and must name the loopback address as
///   their host, which stops a web page from reaching it through a DNS name.
class LocalMediaServer {
  static final LocalMediaServer instance = LocalMediaServer();

  final Map<String, _PublishedMedia> _media = {};
  final Random _random = Random.secure();
  HttpServer? _server;
  Future<HttpServer>? _starting;

  /// Video types the player is told about as they are. Anything else is
  /// offered as MP4, which the player sniffs.
  static const Set<String> _videoTypes = {
    'video/mp4',
    'video/webm',
    'video/ogg',
    'video/quicktime',
    'video/x-matroska',
    'video/x-m4v',
  };

  int get publishedCount => _media.length;

  /// Makes [bytes] playable and returns the address of its player page.
  Future<Uri> publish(Uint8List bytes, {required String mimeType}) async {
    final server = await (_starting ??= _start());
    final token = base64Url
        .encode(List<int>.generate(24, (_) => _random.nextInt(256)))
        .replaceAll('=', '');
    final type = mimeType.toLowerCase().split(';').first.trim();
    _media[token] = _PublishedMedia(
      bytes,
      _videoTypes.contains(type) ? type : 'video/mp4',
    );
    return Uri(
      scheme: 'http',
      host: InternetAddress.loopbackIPv4.address,
      port: server.port,
      pathSegments: [token, 'player.html'],
    );
  }

  /// Stops serving the video behind [playerPage]. The listener closes with
  /// the last video.
  Future<void> revoke(Uri playerPage) async {
    if (playerPage.pathSegments.isEmpty) return;
    _media.remove(playerPage.pathSegments.first);
    if (_media.isNotEmpty) return;
    final server = _server;
    _server = null;
    _starting = null;
    await server?.close(force: true);
  }

  /// Whether [candidate] is the player page at [playerPage] or its video.
  static bool isSamePlayer(Uri playerPage, String candidate) {
    final target = Uri.tryParse(candidate);
    if (target == null) return false;
    if (target.scheme == 'about') return true;
    return target.scheme == 'http' &&
        target.host == playerPage.host &&
        target.port == playerPage.port &&
        target.pathSegments.isNotEmpty &&
        playerPage.pathSegments.isNotEmpty &&
        target.pathSegments.first == playerPage.pathSegments.first;
  }

  Future<HttpServer> _start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server = server;
    server.listen((request) async {
      try {
        await _handle(request, server.port);
      } catch (_) {
        // The player went away mid-response.
      } finally {
        try {
          await request.response.close();
        } catch (_) {}
      }
    });
    return server;
  }

  Future<void> _handle(HttpRequest request, int port) async {
    final response = request.response;
    response.headers
      ..set(HttpHeaders.cacheControlHeader, 'no-store')
      ..set('X-Content-Type-Options', 'nosniff')
      ..set('Referrer-Policy', 'no-referrer');

    final host = request.headers.value(HttpHeaders.hostHeader);
    if (host != '127.0.0.1:$port') {
      response.statusCode = HttpStatus.forbidden;
      return;
    }
    if (request.method != 'GET' && request.method != 'HEAD') {
      response.statusCode = HttpStatus.methodNotAllowed;
      return;
    }
    final segments = request.uri.pathSegments;
    final media = segments.length == 2 ? _media[segments[0]] : null;
    if (media == null) {
      response.statusCode = HttpStatus.notFound;
      return;
    }
    final sendBody = request.method == 'GET';

    if (segments[1] == 'player.html') {
      final page = utf8.encode(_playerPage);
      response.headers
        ..contentType = ContentType.html
        ..contentLength = page.length
        ..set(
          'Content-Security-Policy',
          "default-src 'none'; media-src 'self'; style-src 'unsafe-inline'",
        );
      if (sendBody) response.add(page);
      return;
    }
    if (segments[1] != 'media') {
      response.statusCode = HttpStatus.notFound;
      return;
    }

    final total = media.bytes.length;
    response.headers
      ..set(HttpHeaders.contentTypeHeader, media.mimeType)
      ..set(HttpHeaders.acceptRangesHeader, 'bytes');
    final range = _parseRange(
      request.headers.value(HttpHeaders.rangeHeader),
      total,
    );
    if (range == null) {
      response.headers.contentLength = total;
      if (sendBody) response.add(media.bytes);
      return;
    }
    if (range.start >= total) {
      response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
      response.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$total');
      return;
    }
    response.statusCode = HttpStatus.partialContent;
    response.headers
      ..contentLength = range.end - range.start + 1
      ..set(
        HttpHeaders.contentRangeHeader,
        'bytes ${range.start}-${range.end}/$total',
      );
    if (sendBody) {
      response.add(
        Uint8List.sublistView(media.bytes, range.start, range.end + 1),
      );
    }
  }

  /// One `bytes=start-end`, `bytes=start-` or `bytes=-suffix` range, or null
  /// to send everything.
  static ({int start, int end})? _parseRange(String? header, int total) {
    if (header == null) return null;
    final match = RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(header.trim());
    if (match == null) return null;
    final first = match.group(1)!;
    final last = match.group(2)!;
    if (first.isEmpty && last.isEmpty) return null;
    if (first.isEmpty) {
      final suffix = int.parse(last);
      if (suffix == 0) return (start: total, end: total);
      return (start: max(0, total - suffix), end: total - 1);
    }
    final start = int.parse(first);
    if (start >= total) return (start: total, end: total);
    final end = last.isEmpty ? total - 1 : min(int.parse(last), total - 1);
    if (end < start) return null;
    return (start: start, end: end);
  }

  static const String _playerPage = '''
<!doctype html>
<html>
<head>
<meta charset="utf-8">
<style>
html, body { margin: 0; height: 100%; background: #000; overflow: hidden; }
video { width: 100%; height: 100%; background: #000; outline: none; }
</style>
</head>
<body>
<video src="media" controls autoplay playsinline></video>
</body>
</html>
''';
}

class _PublishedMedia {
  final Uint8List bytes;
  final String mimeType;

  const _PublishedMedia(this.bytes, this.mimeType);
}
