# Watch App

The Watch tab lets everyone in a server watch YouTube videos together:
one shared player state (video, position, playing or paused) and one
shared queue per server. Added December 2026.

## Shape

- Server: `server/src/watch.js`. Tables `watch_settings`, `watch_queue`
  and `watch_state` are created on every start (`CREATE TABLE IF NOT
  EXISTS`), so there is no schema number change. App id `watch` in
  `channel-layout.js`; permission `manageWatch` in `roles.js`.
- Client: `client/lib/models/watch_model.dart`,
  `client/lib/data/watch_controller.dart`, `client/lib/data/watch_sync.dart`,
  `client/lib/features/watch/`.
- The server never fetches or relays video. Each client plays YouTube's
  own embed page (`https://www.youtube.com/embed/<id>`) in the system web
  view (`webview_all`: WebKitGTK on Linux, WebView2 on Windows), the same
  component the chat link player uses. The server only uses `yt-dlp`
  (already required by the DJ) for titles, durations, playlists and
  search, and falls back to YouTube oEmbed for a title when `yt-dlp` is
  not available (duration is then reported by the first client that
  loads the video).

## Sync model

The room stores "position P was true at server time T" plus `playing`.
Each client estimates the server clock from its fastest
`GET /api/watch/state` round trip (as the DJ does) and works out where
the video should be now. `WatchSync` (pure Dart, unit tested) compares
that with what the embedded player reports once a second and on media
events:

- The room changed: command the player (play, pause, seek, load).
  Drift over 1.5 s is corrected with a seek; retries back off from 1.5 s
  to 12 s so a slow connection is not seeked in a loop.
- The person used YouTube's own buttons or timeline: send that as an
  intent to the room (only if they may control it; otherwise the player
  is put back).
- Advertisements and live streams are left alone; a video's end is
  reported once and only near the room's end, so one early client cannot
  skip for everyone.

Every play has a unique `playId`, so late answers about an earlier video
are ignored.

## Join and leave

Watching works like a call. Opening the tab shows the room (video,
position, queue) without playing anything; Join tunes in. Once joined,
the video keeps playing on any screen until Leave: the one player
(`WatchPlayer.sharedKey`, a GlobalKey) moves from the Watch stage to a
zero-size spot in the sidebar card (`watch_dock.dart`) without reloading
the page, and the card offers play/pause, Leave and a way back. The
client tells the server `watching` (joined, counts as a viewer and keeps
the room moving) or `observing` (tab open, gets the room's state only).
Adding a video to an empty room or pressing play joins.

Only one shared sound plays at a time: joining Watch turns DJ listening
off, and turning DJ listening on leaves Watch (`AppState`).

Measured in the sandbox (software decoding, no GPU): the web process
uses about 4% of a core while a joined video plays behind another
screen (it still decodes the video), and nothing once you leave.

## YouTube sign-in

A person with YouTube Premium can sign in to their own Google account in
the Watch tab (`youtube_sign_in.dart`), so their player has no ads.
Premium only covers their own view. The sign-in is Google's own page in
a separate embedded web view limited to google.com and youtube.com hosts;
Yappa never reads what is typed. Signed-in is detected from YouTube's
script-readable `SAPISID` cookie, reported by the player bridge, and the
yes/no is kept in shared preferences only for the label.

Cookies of every embedded web view now persist: on Linux the runner's
`persistWebCookies` method (`my_application.cc`) points WebKitGTK at
`<app support>/web/cookies.sqlite`; on Windows WebView2's user data
folder is `<app support>/web`. Sign out clears all embedded web cookies.
No ad blocking or stripping: that breaks YouTube's terms.

Google refuses sign-in in some embedded browsers ("This browser or app
may not be secure"). The sign-in page loaded and accepted input in the
sandbox's WebKitGTK; a full sign-in was not possible there, and WebView2
on Windows is reported to be refused more often.

## Staying light

- The room only moves while somebody has joined
  (`watch:watching`). When the last viewer leaves, it pauses and
  remembers that it was playing; the first person back resumes it.
- Full state is pushed only to sockets that are watching. Everyone else
  gets a small `watch:activity` line for the sidebar badge.
- The seek bar ticker runs only while playing and while the window is in
  front (`WindowActivity.inFront`). Nothing else animates.
- Leaving the tab stops all media in the web view and loads a blank
  page. One web view is reused for the whole run (see below).
- While a video is audible here, DJ music is ducked to silence with the
  DJ's own fade (`dj.setDuck('watch', 0)`).

## Permissions

- Server Admin > Watch: "Watch tab" (on by default) and "Members can
  control" (on by default). With member control off, members can watch
  and add to the queue, but only roles with `manageWatch` can play,
  pause, seek, skip, reorder or clear. People can always remove their
  own queue items.
- The server rejects videos `yt-dlp` reports as not embeddable or age
  restricted, because the embed would only show an error.

## Linux web view rules (`client/lib/shared/embedded_web.dart`)

The Linux web view is a native GTK widget laid over the Flutter view.
Found while running the real app:

1. It takes keyboard focus when created, and Flutter text fields then
   receive nothing. `returnKeyboardToYappa()` (method `focusView` on the
   `yappa/window` channel, `linux/runner/my_application.cc`) gives focus
   back on any pointer press inside Flutter.
2. It is positioned only when its render box repaints, so it can sit in
   a stale place after start-up. `EmbeddedWebView` re-sends the global
   rect after each frame when it changed.
3. It draws over Flutter dialogs. `WatchPlayer` hides it while its route
   is not the current one.
4. The plugin's `dispose` only hides the widget; the web process keeps
   running the page. So the Watch player keeps one controller for the
   whole run and empties it (`emptyEmbeddedWeb`) when the tab closes.
   Measured: about 4.7% of a core left running before this, idle after.

Windows: `prepareEmbeddedWeb()` starts WebView2 with
`--autoplay-policy=no-user-gesture-required`, which must happen before
the first web view of the run (the chat players call it too).

## Verified and not verified

Verified in a real Linux release build (X11, software rendering), two
clients against a local backend, with a stand-in page serving a real
`<video>` because the build sandbox cannot reach YouTube: autoplay
without a click, Flutter controls driving the video, the video's own
controls driving the room, a second client joining at the exact paused
position, two clients about 30 ms apart while playing, search, queue,
skip, end of video, restart, leaving and returning to the tab.

Not verified: real YouTube (the `movie_player` script API,
`loadVideoById`, advertisements, the error overlay, real `yt-dlp`
embeddable and age checks, oEmbed), Windows entirely (never built or
run), KDE and Wayland, DJ ducking with real audio.

## Not built

Other video sites, chat beside the video (use a text channel or voice
side chat), watching inside a voice call view, per-person volume memory.
