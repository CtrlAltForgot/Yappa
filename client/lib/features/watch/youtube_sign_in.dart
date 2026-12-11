import 'dart:async';

import 'package:flutter/material.dart';
import 'package:webview_all/webview_all.dart';

import '../../app/theme.dart';
import '../../data/youtube_session.dart';
import '../../shared/embedded_web.dart';

/// Where the sign-in starts: Google's own page, which ends on YouTube.
final Uri youtubeSignInUri = Uri.https('accounts.google.com', '/ServiceLogin', {
  'service': 'youtube',
  'continue': 'https://www.youtube.com/',
});

/// Only Google's and YouTube's own pages may open in the sign-in view.
bool youtubeSignInAllows(String url) {
  final target = Uri.tryParse(url);
  if (target == null) return false;
  if (target.scheme == 'about') return true;
  if (target.scheme != 'https') return false;
  final host = target.host.toLowerCase();
  for (final site in const ['google.com', 'youtube.com']) {
    if (host == site || host.endsWith('.$site')) return true;
  }
  return false;
}

/// True for the page Google sends the person to once they are signed in.
bool youtubeSignInFinishedAt(String url) {
  final target = Uri.tryParse(url);
  if (target == null || target.scheme != 'https') return false;
  final host = target.host.toLowerCase();
  return host == 'www.youtube.com' || host == 'm.youtube.com';
}

/// Removes every cookie of the embedded web views, which signs the player
/// out of YouTube on this device.
Future<void> signOutOfYouTube() async {
  try {
    await WebViewCookieManager().clearCookies();
  } catch (_) {}
  YouTubeSession.note(false);
}

/// Google's sign-in page, shown where the video normally is.
///
/// A person with YouTube Premium signs in here once and the player on this
/// device then has no advertisements. Yappa does not read what is typed:
/// the page is Google's, and the only thing Yappa looks at is whether the
/// page it ends on is YouTube and says somebody is signed in.
class YouTubeSignIn extends StatefulWidget {
  /// Called when the person is done, with whether they are signed in.
  final ValueChanged<bool> onClosed;

  const YouTubeSignIn({super.key, required this.onClosed});

  @override
  State<YouTubeSignIn> createState() => _YouTubeSignInState();
}

class _YouTubeSignInState extends State<YouTubeSignIn> {
  /// One web view for every sign-in of the run (the Linux plugin never
  /// frees one), separate from the player's.
  static WebViewController? _sharedWeb;
  static _YouTubeSignInState? _active;

  WebViewController? _web;
  String? _problem;
  bool _closed = false;

  @override
  void initState() {
    super.initState();
    _active = this;
    unawaited(_start());
  }

  @override
  void dispose() {
    if (identical(_active, this)) _active = null;
    final web = _web;
    if (web != null) unawaited(emptyEmbeddedWeb(web));
    super.dispose();
  }

  Future<void> _start() async {
    try {
      var controller = _sharedWeb;
      if (controller == null) {
        await prepareEmbeddedWeb();
        // The engine's own browser name on purpose: Google turns away
        // sign-ins from a browser that claims to be another one.
        controller = WebViewController(
          onPermissionRequest: (request) => request.deny(),
        );
        await controller.setJavaScriptMode(JavaScriptMode.unrestricted);
        await controller.setNavigationDelegate(
          NavigationDelegate(
            onNavigationRequest: (request) =>
                !request.isMainFrame || youtubeSignInAllows(request.url)
                ? NavigationDecision.navigate
                : NavigationDecision.prevent,
            onPageFinished: (url) => unawaited(_active?._pageFinished(url)),
            onWebResourceError: (error) {
              if (error.isForMainFrame != true) return;
              _active?._fail();
            },
          ),
        );
        _sharedWeb = controller;
      }
      if (!mounted) return;
      setState(() => _web = controller);
      await controller.loadRequest(youtubeSignInUri);
    } catch (_) {
      _fail();
    }
  }

  void _fail() {
    if (!mounted) return;
    setState(() {
      _problem =
          "Google's sign-in page could not be opened. Check your "
          'connection and try again.';
    });
  }

  Future<void> _pageFinished(String url) async {
    final web = _web;
    if (web == null || _closed || !youtubeSignInFinishedAt(url)) return;
    final signedIn = await _readSignedIn(web);
    if (signedIn) _close(true);
  }

  Future<bool> _readSignedIn(WebViewController web) async {
    try {
      final cookies = await web.runJavaScriptReturningResult('document.cookie');
      return YouTubeSession.cookiesShowSignIn('$cookies');
    } catch (_) {
      return false;
    }
  }

  void _close(bool signedIn) {
    if (_closed) return;
    _closed = true;
    if (signedIn) YouTubeSession.note(true);
    if (mounted) widget.onClosed(signedIn);
  }

  @override
  Widget build(BuildContext context) {
    final web = _web;
    // On Linux the page is a native layer over the window: hidden while a
    // dialog or menu is open so it does not cover it.
    final covered = !(ModalRoute.of(context)?.isCurrent ?? true);
    return ClipRRect(
      borderRadius: BorderRadius.circular(YappaRadii.card),
      child: ColoredBox(
        color: Colors.black,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 10, 10),
              child: Row(
                children: [
                  Icon(
                    Icons.lock_outline_rounded,
                    size: 16,
                    color: NewChatColors.textMuted,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      "This is Google's own sign-in page. Yappa never "
                      'sees your password, and the sign-in stays on this '
                      'computer.',
                      style: TextStyle(
                        color: NewChatColors.textMuted,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  TextButton(
                    key: const ValueKey('youtube-sign-in-close'),
                    onPressed: () async {
                      final current = _web;
                      final signedIn = current == null
                          ? false
                          : await _readSignedInAnywhere(current);
                      _close(signedIn);
                    },
                    child: const Text('Back to the video'),
                  ),
                ],
              ),
            ),
            Expanded(
              child: _problem != null
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          _problem!,
                          textAlign: TextAlign.center,
                          style: TextStyle(color: NewChatColors.textMuted),
                        ),
                      ),
                    )
                  : web == null || covered
                  ? const SizedBox.expand()
                  : EmbeddedWebView(controller: web),
            ),
          ],
        ),
      ),
    );
  }

  /// When the person closes the page themselves it may not be on YouTube,
  /// where the answer can be read; then nothing is claimed.
  Future<bool> _readSignedInAnywhere(WebViewController web) async {
    try {
      final url = await web.currentUrl();
      if (url == null || !youtubeSignInFinishedAt(url)) return false;
    } catch (_) {
      return false;
    }
    return _readSignedIn(web);
  }
}
