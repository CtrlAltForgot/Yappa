import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

/// Reads a whole Spotify playlist with the user's own Spotify sign-in, so the
/// DJ can queue all of it instead of the first hundred songs the public page
/// shows.
///
/// Spotify only lets an app read playlists the signed-in person owns or
/// collaborates on. The server owner registers a Spotify app and puts its
/// Client ID in Server Admin > DJ. Sign-in uses the PKCE flow with a loopback
/// redirect, so no client secret is involved and the token never leaves this
/// device. Yappa never sends the token to the Yappa server: only the song
/// titles, artists and lengths go there, and the server finds each song on
/// YouTube just before it plays.
class SpotifyPlaylistImporter {
  /// The redirect URI the owner must add to their Spotify app. Spotify does
  /// not accept a changing port, so this one is fixed.
  static const int redirectPort = 43117;
  static const String redirectUri = 'http://127.0.0.1:$redirectPort/callback';
  static const String _scopes =
      'playlist-read-private playlist-read-collaborative';
  static const int maxTracks = 5000;

  SpotifyPlaylistImporter({http.Client? client, this.openBrowser})
    : _client = client ?? http.Client();

  final http.Client _client;

  /// One sign-in per app run, shared by the admin setup and every import.
  static final SpotifyPlaylistImporter session = SpotifyPlaylistImporter();

  HttpServer? _server;
  String? _accountName;

  /// The Spotify account signed in this run, once known.
  String? get accountName => _accountName;

  bool signedInFor(String clientId) => _tokenValid(clientId);

  /// Gives up on a sign-in that is waiting for the browser.
  void cancelSignIn() {
    final server = _server;
    _server = null;
    if (server != null) unawaited(server.close(force: true));
  }

  /// Forgets the sign-in on this device.
  void signOut() {
    cancelSignIn();
    _accessToken = null;
    _expiresAt = null;
    _tokenClientId = null;
    _accountName = null;
  }

  /// Signs in if needed and returns the Spotify account's display name.
  Future<String> connect(String clientId) async {
    await signIn(clientId);
    final me = await _get(Uri.https('api.spotify.com', '/v1/me'), {
      'Authorization': 'Bearer $_accessToken',
    });
    final name = (me['display_name'] ?? me['id'] ?? 'Spotify account')
        .toString();
    _accountName = name;
    return name;
  }

  /// Opens the Spotify sign-in page. Replaceable for tests.
  final Future<bool> Function(Uri uri)? openBrowser;

  String? _accessToken;
  DateTime? _expiresAt;
  String? _tokenClientId;

  @visibleForTesting
  void debugSetToken(String clientId, String token) {
    _accessToken = token;
    _tokenClientId = clientId;
    _expiresAt = DateTime.now().add(const Duration(hours: 1));
  }

  /// The playlist id in an open.spotify.com link or a spotify: URI.
  static String? playlistIdFrom(String input) {
    final text = input.trim();
    final uriMatch = RegExp(
      r'^spotify:playlist:([A-Za-z0-9]{10,40})$',
    ).firstMatch(text);
    if (uriMatch != null) return uriMatch.group(1);
    final uri = Uri.tryParse(text);
    if (uri == null || uri.scheme != 'https') return null;
    if (uri.host != 'open.spotify.com') return null;
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    final index = segments.indexOf('playlist');
    if (index < 0 || index + 1 >= segments.length) return null;
    final id = segments[index + 1];
    return RegExp(r'^[A-Za-z0-9]{10,40}$').hasMatch(id) ? id : null;
  }

  bool _tokenValid(String clientId) =>
      _accessToken != null &&
      _tokenClientId == clientId &&
      _expiresAt != null &&
      DateTime.now().isBefore(_expiresAt!);

  static String _randomUrlSafe(int bytes) {
    final random = Random.secure();
    final data = List<int>.generate(bytes, (_) => random.nextInt(256));
    return base64Url.encode(data).replaceAll('=', '');
  }

  /// Signs in through the browser and keeps the token in memory only.
  Future<void> signIn(String clientId) async {
    if (_tokenValid(clientId)) return;
    cancelSignIn();
    final verifier = _randomUrlSafe(64);
    final challenge = base64Url
        .encode(sha256.convert(ascii.encode(verifier)).bytes)
        .replaceAll('=', '');
    final state = _randomUrlSafe(16);

    HttpServer server;
    try {
      server = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        redirectPort,
      );
    } on SocketException {
      throw Exception(
        'Port $redirectPort is busy, so Spotify sign-in cannot finish. Close '
        'whatever is using it and try again.',
      );
    }
    _server = server;
    try {
      final authorize = Uri.https('accounts.spotify.com', '/authorize', {
        'client_id': clientId,
        'response_type': 'code',
        'redirect_uri': redirectUri,
        'code_challenge_method': 'S256',
        'code_challenge': challenge,
        'scope': _scopes,
        'state': state,
      });
      final opened =
          await (openBrowser ??
              (uri) => launchUrl(uri, mode: LaunchMode.externalApplication))(
            authorize,
          );
      if (!opened) throw Exception('Could not open the Spotify sign-in page.');

      final code = await _waitForCode(server, state).timeout(
        const Duration(minutes: 3),
        onTimeout: () => throw Exception('Spotify sign-in timed out.'),
      );
      final response = await _client
          .post(
            Uri.https('accounts.spotify.com', '/api/token'),
            headers: {'Content-Type': 'application/x-www-form-urlencoded'},
            body: {
              'grant_type': 'authorization_code',
              'code': code,
              'redirect_uri': redirectUri,
              'client_id': clientId,
              'code_verifier': verifier,
            },
          )
          .timeout(const Duration(seconds: 20));
      final json = _decode(response.body);
      final token = json['access_token'];
      if (response.statusCode != 200 || token is! String || token.isEmpty) {
        throw Exception(
          'Spotify did not accept the sign-in'
          '${json['error_description'] is String ? ': ${json['error_description']}' : '.'}',
        );
      }
      final seconds = json['expires_in'] is num
          ? (json['expires_in'] as num).toInt()
          : 3600;
      _accessToken = token;
      _tokenClientId = clientId;
      _expiresAt = DateTime.now().add(Duration(seconds: max(60, seconds - 60)));
    } finally {
      if (identical(_server, server)) _server = null;
      await server.close(force: true);
    }
  }

  Future<String> _waitForCode(HttpServer server, String state) async {
    await for (final request in server) {
      if (request.uri.path != '/callback') {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
        continue;
      }
      final params = request.uri.queryParameters;
      final ok = params['state'] == state && (params['code'] ?? '').isNotEmpty;
      request.response.headers.contentType = ContentType.html;
      request.response.write(
        '<!doctype html><meta charset="utf-8"><title>Yappa</title>'
        '<body style="font-family:sans-serif;padding:40px">'
        '${ok ? 'Spotify is connected. You can close this tab and go back to Yappa.' : 'Spotify sign-in did not finish. Go back to Yappa and try again.'}'
        '</body>',
      );
      await request.response.close();
      if (params['state'] != state) continue;
      if (!ok) {
        throw Exception(
          params['error'] == 'access_denied'
              ? 'Spotify sign-in was cancelled.'
              : 'Spotify sign-in failed.',
        );
      }
      return params['code']!;
    }
    throw Exception('Spotify sign-in was cancelled.');
  }

  /// Every playable song in the playlist, as DJ track metadata. Local files
  /// and podcast episodes are left out.
  Future<({String name, List<Map<String, dynamic>> tracks, int skipped})>
  fetchPlaylist(
    String clientId,
    String playlistId, {
    void Function(int loaded, int total)? onProgress,
  }) async {
    await signIn(clientId);
    final token = _accessToken!;
    final headers = {'Authorization': 'Bearer $token'};

    final info = await _get(
      Uri.https('api.spotify.com', '/v1/playlists/$playlistId', {
        'fields': 'name',
      }),
      headers,
    );
    final name = (info['name'] ?? 'Spotify playlist').toString();

    final tracks = <Map<String, dynamic>>[];
    var skipped = 0;
    Uri? next = Uri.https(
      'api.spotify.com',
      '/v1/playlists/$playlistId/items',
      {'limit': '50', 'offset': '0'},
    );
    var total = 0;
    while (next != null && tracks.length < maxTracks) {
      final page = await _get(next, headers);
      total = page['total'] is num ? (page['total'] as num).toInt() : total;
      final items = page['items'];
      if (items is List) {
        for (final entry in items) {
          final track = entry is Map ? (entry['item'] ?? entry['track']) : null;
          final mapped = track is Map ? trackFromSpotify(track) : null;
          if (mapped == null) {
            skipped += 1;
          } else {
            tracks.add(mapped);
          }
        }
      }
      onProgress?.call(tracks.length + skipped, total);
      final link = page['next'];
      next = link is String ? Uri.tryParse(link) : null;
      if (next != null && next.host != 'api.spotify.com') next = null;
    }
    return (name: name, tracks: tracks, skipped: skipped);
  }

  /// One Spotify track object as the DJ server expects it.
  static Map<String, dynamic>? trackFromSpotify(Map track) {
    if (track['is_local'] == true) return null;
    if (track['type'] != null && track['type'] != 'track') return null;
    final title = (track['name'] ?? '').toString().trim();
    final artists = <String>[
      if (track['artists'] is List)
        for (final artist in track['artists'] as List)
          if (artist is Map &&
              (artist['name'] ?? '').toString().trim().isNotEmpty)
            artist['name'].toString().trim(),
    ];
    if (title.isEmpty || artists.isEmpty) return null;
    final externalIds = track['external_ids'];
    final isrc = externalIds is Map ? externalIds['isrc']?.toString() : null;
    final urls = track['external_urls'];
    final link = urls is Map ? urls['spotify']?.toString() : null;
    final album = track['album'];
    String? artwork;
    if (album is Map && album['images'] is List) {
      for (final image in album['images'] as List) {
        if (image is Map && image['url'] is String) {
          artwork = image['url'] as String;
          break;
        }
      }
    }
    final durationMs = track['duration_ms'] is num
        ? (track['duration_ms'] as num).toDouble()
        : 0.0;
    return {
      'title': title,
      'artist': artists.join(', '),
      'spotifyTitle': title,
      'spotifyArtists': artists,
      'spotifyExplicit': track['explicit'] == true,
      if (isrc != null && isrc.isNotEmpty) 'spotifyIsrc': isrc,
      if (link != null && link.isNotEmpty) 'spotifyUrl': link,
      'artwork': ?artwork,
      'duration': durationMs / 1000,
    };
  }

  Future<Map<String, dynamic>> _get(
    Uri uri,
    Map<String, String> headers,
  ) async {
    for (var attempt = 0; ; attempt++) {
      final response = await _client
          .get(uri, headers: headers)
          .timeout(const Duration(seconds: 20));
      if (response.statusCode == 429 && attempt < 4) {
        final wait = int.tryParse(response.headers['retry-after'] ?? '') ?? 2;
        await Future<void>.delayed(Duration(seconds: wait.clamp(1, 30)));
        continue;
      }
      final json = _decode(response.body);
      if (response.statusCode == 200) return json;
      if (response.statusCode == 401) {
        _accessToken = null;
        throw Exception('Your Spotify sign-in expired. Try again.');
      }
      if (response.statusCode == 403 || response.statusCode == 404) {
        throw Exception(
          'Spotify would not share that playlist. Spotify only lets apps read '
          'playlists you own or collaborate on, and your Spotify account must '
          'be added as a user of this server\'s Spotify app.',
        );
      }
      final error = json['error'];
      throw Exception(
        'Spotify could not load the playlist'
        '${error is Map && error['message'] is String ? ': ${error['message']}' : ' (${response.statusCode}).'}',
      );
    }
  }

  static Map<String, dynamic> _decode(String body) {
    try {
      final value = jsonDecode(body);
      return value is Map ? Map<String, dynamic>.from(value) : {};
    } catch (_) {
      return {};
    }
  }

  void dispose() => _client.close();
}
