import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Whether this device's embedded player is signed in to a YouTube account.
///
/// Yappa never sees the account or its password. The sign-in happens on
/// Google's own page inside the embedded web view, and the web view keeps
/// the cookies. This only remembers the yes or no the player last reported,
/// so the Watch tab can say "Signed in" before a video has loaded.
class YouTubeSession {
  static const _prefKey = 'yappa_watch_youtube_signed_in';

  static final ValueNotifier<bool> signedIn = ValueNotifier<bool>(false);
  static bool _loaded = false;

  static Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      signedIn.value = prefs.getBool(_prefKey) ?? false;
    } catch (_) {}
  }

  /// What a page on youtube.com just reported.
  static void note(bool value) {
    if (signedIn.value == value) return;
    signedIn.value = value;
    SharedPreferences.getInstance()
        .then((prefs) => prefs.setBool(_prefKey, value))
        .catchError((_) => false);
  }

  /// True when [cookies] (a page's `document.cookie`) holds the cookie
  /// YouTube sets for a signed-in account and lets scripts read.
  static bool cookiesShowSignIn(String cookies) =>
      RegExp(r'(?:^|;\s*)(?:SAPISID|__Secure-3PAPISID)=').hasMatch(cookies);
}
