import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_all/webview_all.dart';

import '../../app/theme.dart';
import '../../data/watch_controller.dart';
import '../../data/watch_sync.dart';
import '../../models/watch_model.dart';
import '../../data/youtube_session.dart';
import '../../shared/embedded_web.dart';

/// Where the player page for a video lives. Tests replace it.
typedef WatchEmbedUri =
    Uri Function(String videoId, {required int startMs, required bool play});

Uri youtubeEmbedUri(
  String videoId, {
  required int startMs,
  required bool play,
}) => Uri.https('www.youtube.com', '/embed/$videoId', {
  'autoplay': play ? '1' : '0',
  'playsinline': '1',
  'rel': '0',
  if (startMs >= 1000) 'start': '${startMs ~/ 1000}',
});

/// Runs inside the player page. It reports what the page's video element is
/// doing once a second and on every media event, and carries out orders.
/// YouTube's own player object is used where it has what is needed
/// (jumping, changing video without reloading the page); everything else
/// goes through the standard video element.
const watchBridgeScript = r'''
(function () {
  if (window.__yappaWatch) return;
  function video() { return document.querySelector('video'); }
  function player() {
    var p = document.getElementById('movie_player');
    return p && typeof p.seekTo === 'function' ? p : null;
  }
  function adShowing() {
    var p = document.getElementById('movie_player');
    return !!(p && p.classList && (p.classList.contains('ad-showing') ||
      p.classList.contains('ad-interrupting')));
  }
  function failed() {
    return !!document.querySelector('.ytp-error, .ytp-embed-error');
  }
  function videoId() {
    try {
      var p = player();
      var data = p && p.getVideoData && p.getVideoData();
      return (data && data.video_id) || null;
    } catch (e) { return null; }
  }
  function send(event) {
    var v = video();
    var msg = { e: event, err: failed(), id: videoId(),
      si: /(^|;\s*)(SAPISID|__Secure-3PAPISID)=/.test(document.cookie) };
    if (v) {
      msg.p = v.paused;
      msg.c = Math.round(v.currentTime * 1000);
      msg.d = isFinite(v.duration) ? Math.round(v.duration * 1000) : 0;
      msg.end = v.ended;
      msg.ad = adShowing();
    } else {
      msg.nv = true;
    }
    try { YappaWatch.postMessage(JSON.stringify(msg)); } catch (e) {}
  }
  var hooked = null;
  function hook() {
    var v = video();
    if (!v || v === hooked) return;
    hooked = v;
    ['play', 'pause', 'seeked', 'ended', 'loadedmetadata', 'playing']
      .forEach(function (name) {
        v.addEventListener(name, function () { send(name); });
      });
    send('ready');
  }
  window.__yappaWatch = {
    apply: function (play, seekMs) {
      var v = video();
      if (!v) return;
      if (seekMs !== null && seekMs !== undefined) {
        var p = player();
        if (p) p.seekTo(seekMs / 1000, true);
        else v.currentTime = seekMs / 1000;
      }
      if (play) {
        var started = v.play();
        if (started && started.catch) {
          started.catch(function () { send('blocked'); });
        }
      } else {
        v.pause();
      }
    },
    load: function (id, startMs) {
      var p = player();
      if (p && typeof p.loadVideoById === 'function') {
        p.loadVideoById(id, startMs / 1000);
        return true;
      }
      return false;
    }
  };
  setInterval(function () {
    hook();
    var v = video();
    if (!v || !v.seeking) send('tick');
  }, 1000);
  hook();
})();
''';

/// The video of the Watch room on this device: YouTube's embedded player in
/// a web view, kept in step with the room by [WatchSync].
///
/// It exists only while the Watch tab is showing a video. Leaving the tab
/// shuts the page down, so nothing decodes or plays in the background.
class WatchPlayer extends StatefulWidget {
  /// The one player of the run. The Watch tab shows it; while somebody is
  /// tuned in on another screen the shell keeps it, hidden, so the sound
  /// goes on. The same key moves the same page between the two places.
  static final GlobalKey sharedKey = GlobalKey(debugLabel: 'watch-player');

  final WatchController watch;
  final WatchEmbedUri embedUri;

  /// True while the player is kept for its sound only: nothing is drawn
  /// and the page is taken off the screen.
  final bool hidden;

  /// Changing it loads the video again (after a YouTube sign-in, so the
  /// player picks the account up).
  final int reloadToken;

  const WatchPlayer({
    super.key,
    required this.watch,
    this.embedUri = youtubeEmbedUri,
    this.hidden = false,
    this.reloadToken = 0,
  });

  @override
  State<WatchPlayer> createState() => _WatchPlayerState();
}

class _WatchPlayerState extends State<WatchPlayer> {
  static const _referer = 'https://app.yappa.invalid/';

  /// One web view for the whole run, shared by every visit to the Watch
  /// tab. The Linux plugin never frees a web view it made, so making one
  /// per visit would pile them up; this one is emptied when the tab is left
  /// and loaded again when it is opened.
  static WebViewController? _sharedWeb;

  /// The player on screen, which the shared web view reports to.
  static _WatchPlayerState? _active;

  final WatchSync _sync = WatchSync();
  WebViewController? _web;
  bool _creating = false;
  int? _playId;
  int _seenRevision = -1;
  bool _pageReady = false;

  /// Reports from before the current video's page is up are about the
  /// previous video and are dropped until this passes or the page says so.
  DateTime? _ignoreReadingsUntil;

  bool _blocked = false;
  bool _failed = false;
  bool _adPlaying = false;
  String? _loadError;

  WatchController get _watch => widget.watch;

  @override
  void initState() {
    super.initState();
    _watch.addListener(_onRoom);
    _onRoom();
  }

  @override
  void didUpdateWidget(WatchPlayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.reloadToken != widget.reloadToken) {
      final current = _watch.room.current;
      final web = _web;
      if (current != null && web != null) {
        _sync.playerReloading();
        _ignoreReadingsUntil = DateTime.now().add(const Duration(seconds: 4));
        unawaited(
          _load(
            web,
            current.video,
            startMs: current.video.live ? 0 : _watch.positionMs,
            play: _watch.room.playing,
          ),
        );
      }
    }
  }

  @override
  void dispose() {
    _watch.removeListener(_onRoom);
    if (identical(_active, this)) _active = null;
    final web = _web;
    _web = null;
    if (web != null) unawaited(emptyEmbeddedWeb(web));
    super.dispose();
  }

  int get _now => DateTime.now().millisecondsSinceEpoch;

  WatchShared? get _shared {
    final current = _watch.room.current;
    if (current == null) return null;
    return WatchShared(
      playId: current.playId,
      playing: _watch.room.playing,
      positionMs: _watch.positionMs,
      durationMs: current.video.durationMs,
      live: current.video.live,
      canControl: _watch.info.canControl,
    );
  }

  void _onRoom() {
    final current = _watch.room.current;
    if (current == null) {
      _playId = null;
      return;
    }
    if (current.playId != _playId) {
      _playId = current.playId;
      _seenRevision = _watch.playbackRevision;
      unawaited(_startVideo(current));
      return;
    }
    if (_watch.playbackRevision != _seenRevision) {
      _seenRevision = _watch.playbackRevision;
      final shared = _shared;
      if (shared == null || !_pageReady) return;
      final command = _sync.onShared(shared, _now);
      if (command != null) _send(command);
    }
  }

  bool _allowed(NavigationRequest request, Uri page) {
    if (!request.isMainFrame) return true;
    final target = Uri.tryParse(request.url);
    if (target == null) return false;
    if (target.scheme == 'about') return true;
    return target.scheme == page.scheme &&
        target.host == page.host &&
        target.port == page.port &&
        target.path.startsWith('/embed/');
  }

  Future<void> _startVideo(WatchCurrent current) async {
    final video = current.video;
    final play = _watch.room.playing;
    final startMs = video.live ? 0 : _watch.positionMs;
    _sync.playerReloading();
    _ignoreReadingsUntil = DateTime.now().add(const Duration(seconds: 4));
    if (mounted) {
      setState(() {
        _blocked = false;
        _failed = false;
        _adPlaying = false;
        _loadError = null;
      });
    }

    final existing = _web;
    if (existing != null && _pageReady) {
      // Same page, next video: no reload, and the page keeps the click that
      // let it play sound.
      try {
        final swapped = await existing.runJavaScriptReturningResult(
          'window.__yappaWatch ? '
          'window.__yappaWatch.load(${jsonEncode(video.videoId)}, $startMs) '
          ': false',
        );
        if ('$swapped' == 'true' || '$swapped' == '1') return;
      } catch (_) {}
      _pageReady = false;
      await _load(existing, video, startMs: startMs, play: play);
      return;
    }
    if (existing != null || _creating) {
      if (existing != null) {
        await _load(existing, video, startMs: startMs, play: play);
      }
      return;
    }

    _creating = true;
    try {
      _active = this;
      var controller = _sharedWeb;
      if (controller == null) {
        await prepareEmbeddedWeb();
        controller = WebViewController(
          onPermissionRequest: (request) => request.deny(),
        );
        await allowEmbeddedAutoplay(controller);
        await controller.setUserAgent(
          'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 '
          '(KHTML, like Gecko) Chrome/124 Safari/537.36 Yappa/0.1',
        );
        await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
        await controller.addJavaScriptChannel(
          'YappaWatch',
          onMessageReceived: (message) => _active?._onMessage(message.message),
        );
        final page = widget.embedUri(video.videoId, startMs: 0, play: false);
        await controller.setNavigationDelegate(
          NavigationDelegate(
            onNavigationRequest: (request) => _allowed(request, page)
                ? NavigationDecision.navigate
                : NavigationDecision.prevent,
            onPageFinished: (_) => unawaited(_active?._inject()),
            onWebResourceError: (error) {
              if (error.isForMainFrame != true) return;
              _active?._showLoadError();
            },
          ),
        );
        _sharedWeb = controller;
      }
      if (!mounted) {
        if (identical(_active, this)) _active = null;
        unawaited(emptyEmbeddedWeb(controller));
        return;
      }
      final web = controller;
      setState(() => _web = web);
      // The room may have moved on while the web view was being made.
      final latest = _watch.room.current;
      if (latest == null) return;
      await _load(
        controller,
        latest.video,
        startMs: latest.video.live ? 0 : _watch.positionMs,
        play: _watch.room.playing,
      );
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loadError = 'Videos cannot be shown inside Yappa on this device.';
      });
    } finally {
      _creating = false;
    }
  }

  void _showLoadError() {
    if (!mounted) return;
    setState(() {
      _loadError = 'YouTube could not be loaded on this device.';
    });
  }

  Future<void> _load(
    WebViewController controller,
    WatchVideo video, {
    required int startMs,
    required bool play,
  }) async {
    _pageReady = false;
    // YouTube refuses an embed that does not say where it is shown; loading
    // it as the page itself with a Referer is what every desktop web view
    // sends reliably (see the chat's link player).
    await controller.loadRequest(
      widget.embedUri(video.videoId, startMs: startMs, play: play),
      headers: const {'Referer': _referer},
    );
  }

  Future<void> _inject() async {
    final web = _web;
    if (web == null) return;
    try {
      await web.runJavaScript(watchBridgeScript);
      _pageReady = true;
    } catch (_) {}
  }

  void _send(WatchCommand command) {
    final web = _web;
    if (web == null) return;
    unawaited(
      web
          .runJavaScript(
            'window.__yappaWatch && window.__yappaWatch.apply('
            '${command.play}, ${command.seekToMs ?? 'null'});',
          )
          .catchError((_) {}),
    );
  }

  void _onMessage(String raw) {
    if (!mounted) return;
    Map<String, dynamic> json;
    try {
      json = Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } catch (_) {
      return;
    }
    _pageReady = true;
    final signedIn = json['si'];
    if (signedIn is bool) YouTubeSession.note(signedIn);
    final current = _watch.room.current;
    final shared = _shared;
    if (current == null || shared == null) return;
    final event = (json['e'] ?? 'tick').toString();

    final failed = json['err'] == true;
    if (failed != _failed) setState(() => _failed = failed);
    if (event == 'blocked') {
      if (!_blocked) setState(() => _blocked = true);
      return;
    }
    if (json['nv'] == true) return;

    // A report that names another video is from before the change.
    final reportedId = json['id']?.toString();
    if (reportedId != null &&
        reportedId.isNotEmpty &&
        reportedId != current.video.videoId) {
      return;
    }
    final ignoreUntil = _ignoreReadingsUntil;
    if (ignoreUntil != null) {
      final fresh =
          reportedId == current.video.videoId ||
          event == 'ready' ||
          event == 'loadedmetadata' ||
          DateTime.now().isAfter(ignoreUntil);
      if (!fresh) return;
      _ignoreReadingsUntil = null;
    }

    final reading = WatchReading(
      event: event,
      paused: json['p'] == true,
      positionMs: (json['c'] as num?)?.toInt() ?? 0,
      durationMs: (json['d'] as num?)?.toInt() ?? 0,
      ended: json['end'] == true,
      ad: json['ad'] == true,
    );
    if (reading.ad != _adPlaying) setState(() => _adPlaying = reading.ad);
    if (_blocked && !reading.paused) setState(() => _blocked = false);
    if (!reading.ad &&
        reading.durationMs >= 1000 &&
        shared.durationMs == 0 &&
        !shared.live) {
      _watch.reportDuration(shared.playId, reading.durationMs);
    }

    final result = _sync.onReading(shared, reading, _now);
    final command = result.command;
    if (command != null) _send(command);
    final intent = result.intent;
    if (intent == null) return;
    switch (intent.kind) {
      case WatchIntentKind.play:
        unawaited(_watch.play(positionMs: intent.positionMs));
      case WatchIntentKind.pause:
        unawaited(_watch.pause(positionMs: intent.positionMs));
      case WatchIntentKind.seek:
        unawaited(_watch.seek(intent.positionMs));
      case WatchIntentKind.ended:
        _watch.reportEnded(shared.playId);
    }
    // What the person just did is already in the room; do not treat it as
    // a change to carry out.
    _seenRevision = _watch.playbackRevision;
  }

  String? get _hint {
    if (_loadError != null) return _loadError;
    if (_failed) return 'YouTube will not play this video inside other apps.';
    if (_adPlaying) {
      return 'An ad is playing for you. You rejoin the others when it ends.';
    }
    if (_blocked) {
      return 'Click the video once to start it. After that it follows the room by itself.';
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    // Kept for its sound: the page leaves the screen (on Linux the native
    // layer is hidden, which also stops it drawing frames).
    if (widget.hidden) return const SizedBox.shrink();
    final web = _web;
    final current = _watch.room.current;
    // On Linux the web view is a native layer above everything Yappa
    // draws, so it steps aside while a menu or dialog is open.
    final covered =
        Platform.isLinux && !(ModalRoute.of(context)?.isCurrent ?? true);
    final hint = _hint;
    final canSkip = _watch.info.canControl;

    return Column(
      children: [
        Expanded(
          child: Center(
            child: AspectRatio(
              aspectRatio: 16 / 9,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(YappaRadii.control),
                child: ColoredBox(
                  color: Colors.black,
                  child: web != null && !covered && _loadError == null
                      ? EmbeddedWebView(controller: web)
                      : _Poster(video: current?.video, loading: web == null),
                ),
              ),
            ),
          ),
        ),
        AnimatedSize(
          duration: YappaMotion.enter,
          curve: YappaMotion.curve,
          alignment: Alignment.topCenter,
          child: hint == null
              ? const SizedBox(width: double.infinity)
              : Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        Icons.info_outline_rounded,
                        size: 16,
                        color: NewChatColors.accentGlow,
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          hint,
                          style: TextStyle(
                            color: NewChatColors.textMuted,
                            fontSize: 13,
                          ),
                        ),
                      ),
                      if ((_failed || _loadError != null) &&
                          current != null) ...[
                        const SizedBox(width: 12),
                        TextButton(
                          onPressed: () => launchUrl(
                            Uri.https('www.youtube.com', '/watch', {
                              'v': current.video.videoId,
                            }),
                            mode: LaunchMode.externalApplication,
                          ),
                          child: const Text('Open on YouTube'),
                        ),
                        if (canSkip)
                          TextButton(
                            onPressed: () => unawaited(_watch.skip()),
                            child: const Text('Skip'),
                          ),
                      ],
                    ],
                  ),
                ),
        ),
      ],
    );
  }
}

class _Poster extends StatelessWidget {
  final WatchVideo? video;
  final bool loading;

  const _Poster({required this.video, required this.loading});

  @override
  Widget build(BuildContext context) {
    final thumbnail = video?.thumbnail ?? '';
    return Stack(
      fit: StackFit.expand,
      children: [
        if (thumbnail.isNotEmpty)
          Opacity(
            opacity: 0.45,
            child: Image.network(
              thumbnail,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => const SizedBox.shrink(),
            ),
          ),
        if (loading)
          const Center(
            child: SizedBox(
              width: 26,
              height: 26,
              child: CircularProgressIndicator(strokeWidth: 2.4),
            ),
          ),
      ],
    );
  }
}
