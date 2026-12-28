# DJ App

A plug.dj-style shared listening room per server. Added 2026-12-09 in backend
schema 15. Summary and status live in [PROJECT_PLAN.md](PROJECT_PLAN.md#dj-app);
security notes in [SECURITY_PLAN.md](../security/SECURITY_PLAN.md).

## Pieces

| Where | What |
| --- | --- |
| `server/src/dj-match.js` | Song matching, ported from the Synopti bot (`DiscordVoiceBot/src/music.js` and `policy.js`). Pure: providers are passed in. |
| `server/src/dj-sources.js` | Providers: yt-dlp metadata and download, ytmusicapi search, Spotify embed metadata, FFmpeg conversion, process limits. |
| `server/src/dj-artwork.js` | Album cover lookup (Deezer by ISRC, iTunes Search, Deezer search, YouTube Music) for songs whose source gave none. Pure: `fetchJson` and `searchMusic` are passed in. |
| `server/src/dj-lyrics.js` | Synced lyrics lookup (LRCLIB, then YouTube Music) and LRC reading. Pure like the cover lookup. |
| `server/src/dj-ytmusic-lyrics.py` | YouTube Music's lyrics for one video id, through ytmusicapi. |
| `server/src/dj-ytmusic-search.py` | YouTube Music song search (unchanged from Synopti apart from the docstring). |
| `server/src/dj.js` | Tables, settings, the room runtime (queue, preparation, timing, votes, listeners, cache), routes and the `dj:listen` socket handler. |
| `client/lib/data/dj_controller.dart` | Room state, clock sync, song downloads and the local `audioplayers` player. Owned by `AppState.dj`. |
| `client/lib/features/dj/` | The DJ view, sidebar mini player, Server Admin section and shared widgets. |

## How a song plays

1. A member queues a request (`POST /api/dj/queue {input}`). The matcher turns
   it into tracks: a YouTube/SoundCloud upload, YouTube's top result for a
   search, or Spotify metadata to match later. Up to 1,000 tracks per
   request (YouTube playlists); Spotify links give at most 100 because
   Spotify's public embed stops there. Whole Spotify playlists come in
   through the client import below.
2. While at least one device is listening and nothing is playing, the
   runtime takes the queue head (or a random autoplay playlist song not among
   the last 20 played), matches it if needed, and prepares it: yt-dlp
   `bestaudio`, FFmpeg to MP3 320 kbps 48 kHz stereo, ffprobe for the exact
   length. Up to five candidates are tried; a song that cannot be prepared is
   skipped with a `dj:notice`. Matching is tiered (see "Matching tiers"
   below) so a song is only skipped when no upload resembles it, and a
   stored YouTube or SoundCloud link that no longer plays is replaced by
   another upload of the same song. After ten failures in a row the room pauses
   for 15 seconds and then carries on with the rest of the queue, so a run of
   unmatched songs in a big import does not stop playback.
3. The song starts at `now + 2 s`. `dj:state` gives `current.audioKey`,
   `startedAt`, `durationMs` and `serverTime`. A timer ends it at
   `startedAt + durationMs + 0.5 s`.
4. Each listening client downloads `GET /api/dj/audio/:audioKey` to its temp
   folder (bearer auth, through the same pinned/LAN-aware HTTP client as other
   requests; native players could not use those routes) and plays it from
   `serverNow - startedAt`. The clock offset comes from the fastest
   `GET /api/dj/state` round trip, refreshed every 45 s. Every second the
   client compares the player's position and re-seeks past 600 ms of drift
   (at most every 3 s). The next two songs (`upNext`) are downloaded early,
   and the backend prepares them early too.

## Sing along (voice and music together)

Added 2026-12-09, client only (`client/lib/data/sing_along.dart`, wired in
`AppState._singAlong`). Active while this device is in a voice deck and
playing the DJ. Nothing to switch on; the owner asked for no buttons.

- Tight clock: `DjController.setVoiceSync(tight: true)` holds the player
  within 35 ms of `serverNow - startedAt` instead of 600 ms
  (`PlaybackAligner`). It learns how far this player's seeks miss and aims
  off by that; after five misses in a row the tolerance doubles (up to
  600 ms) so a player that cannot be placed precisely is not skipped every
  1.5 s. Entering a call takes five quick clock readings, and in a call only
  a round trip within 5 ms of the best replaces the clock offset.
- Singer: `SingerTracker` reads LiveKit's speaking flags four times a
  second. Someone on for 70% of three seconds becomes the singer and stays
  it until quiet for 12 s or gone. Ties go to the lower user id so every
  device agrees. It cannot tell singing from a long stretch of talking.
- Shift: every device except the singer's plays its music later by
  `send + receive`. `send` (30 ms capture and encode + half the
  singer's round trip to LiveKit) is published by each device every 5 s as
  an unreliable LiveKit data message, topic `yappa.sing.delay`,
  `{"v":1,"sendDelayMs":n}`. `receive` is half this device's round trip +
  the jitter buffer average over the last 2 s (`inbound-rtp`
  `jitterBufferDelay / jitterBufferEmittedCount`) + 25 ms for the speakers.
  The 30 and 25 ms are typical figures, not measurements. There is no
  switch and no fine-tune: the owner asked on 2026-12-10 for the timing to
  be fully automatic, so the settings added on 2026-12-09 were removed (the
  coordinator still accepts `fineTuneMs`/`followSinger`, fixed at 0/true). `MusicDelaySmoother` applies the median of five readings and
  moves only on a change over 30 ms, because each move is a small skip.
- The limit: voice takes time to travel, so only one direction can be
  exact. The singer hears everyone else about two trips late. Not fixable.
- Not verified with real audio: the sandbox has no sound device or second
  client. Covered by `client/test/sing_along_test.dart` (stats parsing,
  singer choice, smoothing, aligner, coordinator with a fake call). To
  check on real devices: whether `audioplayers` on Linux (GStreamer) can
  be placed within 35 ms, and whether shifts are audible as skips.
- Not done: voice processing is unchanged (noise suppression and voice
  isolation can dull singing; the DJ plays outside WebRTC so echo
  cancellation does not remove it from a microphone near speakers), no
  jitter buffer target (the WebRTC plugin exposes none), no lining up of
  two singers for a listener, no measured calibration of device delay.

## Ducking (talk over music)

Added 2026-12-09, client only. `DjController` keeps a map of duck requests
(`setDuck(source, level)`, lowest wins) and fades its player volume toward
it in 30 ms steps: 150 ms down, 600 ms up. The level multiplies the
person's own DJ volume, so nothing is sent anywhere and other devices are
unaffected.

- Voices: `SingAlongCoordinator` (so only while in a voice deck and playing
  the DJ) requests `YappaAudioPreferences.duckLevel` (default 0.35) whenever
  anyone but this device has LiveKit's speaking flag set, and withdraws it
  700 ms after the last one clears. When the only voice is the tracked
  singer the request is halfway between that level and full, so singing
  is not buried and the song is not lost. A long monologue is also treated
  as singing after three seconds (the tracker cannot tell them apart), so
  the music comes halfway back under it.
- Text to speech: call `appState.dj.setSpeechPlaying('tts', true)` when
  speech starts on this device and `false` when it ends. It applies the
  same level if "When text to speech plays" is on, in or out of a call.
- Own voice (2026-12-10, owner's request: he cannot talk and listen at
  once): `duckForOwnVoice`, off by default, ducks for this device's own
  speech too, from the mic gate (`MicInputService.voiceDetected`, unmuted)
  or LiveKit's local speaking flag. Not while this device is the tracked
  singer, so singing ducks only for the first three seconds.
- Settings > Voice & audio > Music in voice: three switches and the level
  (5-90%).
- Not checked with real audio. Volume steps go through
  `audioplayers.setVolume`; listen for zipper noise during fades.

## Volume fades

2026-12-10, owner's request: no volume change may jump. `DjController`
applies `(volumeNow * duckGain * entryGain)^2` and steps all three in one
30 ms timer: `volumeNow` follows the slider (full range in 300 ms, the
slider itself shows the new value at once), `duckGain` as above, and
`entryGain` runs 0 to 1 over 400 ms when playback starts more than a second
into a song. A song starting at its beginning does not fade in. In calls,
`VoiceTransportService` eases each person's playback gain the same way
(`PeerGainFade`, 300 ms for a change of 1.0), which covers the per-person
volume slider, deafen and server mute; someone heard for the first time
starts at their volume. Not faded: the DJ stopping or changing song, and
text to speech volume.

## Matching tiers

`matchCandidates` returns every acceptable upload, best first, and the room
tries up to eight. Each tier only adds uploads the earlier ones did not
take; `match.tier` names it and `match.fallback` is true for all but
`strict`.

| Tier | Accepts |
| --- | --- |
| `strict` | Synopti's rules, unchanged (`scoreSpotifyCandidate`). |
| `close` | Same version labels, 60% of the title, length within max(20 s, 15%), and the first artist unless the length is within 8 s. Never a labelled clean edit of an explicit song. |
| `loose` | No extra version label (an unlabelled radio edit, clean cut or extended cut counts), half the title, any credited artist (or the whole title and a length within 10 s), length within max(45 s, 35%). |
| `best-effort` | The same song in another cut (live, acoustic, clean, radio edit) with half the title, a length between half and double, and an artist or close length. Never a cover, remix, karaoke, instrumental, sped-up, slowed, bass-boosted or reverb edit. |

Titles are compared by the song's own name (`coreTitle`): featured credits
("(feat. Drake, 2 Chainz & Kendrick Lamar)") and release notes ("2011
Remaster", "Album Version", "From ...") are dropped, because uploads rarely
repeat them. Censored words match their plain spelling ("F**kin'" and
"Fuckin'"), "-in'" matches "-ing", and artists match across "$"/"S" ("A$AP"
and "ASAP"), a leading "The", and run-together channel names.

The first round of searches is Synopti's (YouTube Music for "title artists",
YouTube for the ISRC, explicit/official-audio and plain queries). Only when
`strict` and `close` find nothing, a second round runs: YouTube Music for
the short title with the first artist, and YouTube for "artist - title",
lyrics and audio uploads, and the bare ISRC.

When every candidate for a stored link fails to download,
`alternativeCandidates` reads the artist and title from the stored names
("Artist - Title (Official Video)") and matches them the same way, leaving
out the dead link. Those carry `match.replacement` and the client's
"matched" title shows what is actually playing.

The sandbox this was written in cannot reach YouTube, so the tiers are
covered by fixtures in `server/test/dj_integration.js`, not by live
results. `[dj]` log lines show lookup and download failures on a real
server.

## Album covers

What a song shows, in order:

1. The cover its source gave: Spotify's album image (the client import, or
   the embed's `visualIdentity`/`coverArt`; a playlist's own picture is
   never used for its songs), a YouTube Music catalog cover (asked for at
   544 px), or SoundCloud's artwork.
2. A cover found for it and kept in `dj_artwork` (keyed like the song's
   queue identity). A YouTube Music catalog match supplies one directly.
   Otherwise `dj-artwork.js` asks, in order: Deezer by ISRC, Apple's iTunes
   Search, Deezer search, YouTube Music song search. A result is used only
   when its title and artist agree with the song and it is not a karaoke,
   cover or remix release, so a wrong cover is not shown.
3. The video thumbnail it was stored with.

A video thumbnail counts as "no cover": YouTube songs get the lookup too,
with the artist and title read from the video title, and for those the
length must agree as well.

The lookup runs when a song is prepared (it holds the start for at most
6 s; a later answer goes out in a new `dj:state`) and in a background
backfill over the queue, the last 300 history rows and every playlist,
400 songs a run, started 30 s after boot and after every queue or
playlist addition. iTunes requests are spaced 3.2 s apart (Apple allows
about 20 a minute), Deezer 250 ms. "Nothing found" is remembered for a
week; a failed service is not remembered, and after five failures in a row
the backfill waits ten minutes. Covers are applied when tracks are
serialized, so queue, playlists, history and popular songs all show them
without rewriting stored rows; new history rows store the cover.

`dj_artwork` was added within schema 15 (`CREATE TABLE IF NOT EXISTS`); it
is a cache and safe to empty.

## Synced lyrics

Added 2026-12-28. `GET /api/dj/lyrics/:audioKey`
(anyone who can view; only the playing song and the next two, like the audio)
returns `{lyrics: {synced, instrumental, lines: [{at, text}], source}}`, or
`lyrics: null` while a lookup is running or after one failed; the client then
asks again up to three times. `GET /api/dj` carries `lyrics: true` so a client
can tell an older backend apart and hides lyrics there.

- Sources, in order: LRCLIB (`lrclib.net`, open, no account) by exact name
  and length, LRCLIB search, then YouTube Music's timed lyrics for the exact
  upload being played. A result must agree on title and artist by the same
  rules as covers (`agreement` in `dj-artwork.js`).
- Times are only trusted when the recording they belong to is within 3 s of
  the length of the audio Yappa plays. Otherwise the words are kept without
  times and shown as plain text. A music video with a long intro therefore
  often gets plain lyrics.
- The lookup starts when a song is prepared and never delays it. Results are
  stored in `dj_lyrics` by upload (`audioKey`), newest 5,000. Timed lyrics
  and "instrumental" are kept for good, anything else is looked up again
  after a week, and a failed service is not recorded (retry after 30 s).
  The table was added within schema 15 (`CREATE TABLE IF NOT EXISTS`); it is
  a cache and safe to empty.
- Client: `DjController.lyricsPositionMs` follows what this device's
  speakers play: the room position, minus the sing along shift, plus the
  player's last measured error (up to 600 ms is tolerated outside calls).
  `dj_lyrics.dart` has the panel in the DJ room and the single line in the
  sidebar player. The line being sung uses the text color with an accent
  bar, since some accents (pure red) are hard to read. The grip under the
  panel resizes it (`yappa_dj_lyrics_height`, 110 to 900, double-click
  resets). Scrolling by hand holds the list for five seconds. The
  lyrics button on the player hides both on this device
  (`yappa_dj_lyrics`, on by default).

## Owner controls

`POST /api/dj/pause {paused}`, `POST /api/dj/seek {positionMs}` and
`POST /api/dj/previous` are owner-only. `POST /api/dj/start` (anyone who can queue) starts an idle room
that has songs waiting or an autoplay playlist; the client shows it as a Play
button and turns listening on first. Pausing stores `current.pausedAt`
(state `paused`, timer stopped); resuming and seeking move `startedAt` to
`now + 600 ms - position`, so every client re-seeks (the client treats a
changed `startedAt` as a jump). Back restarts the song when it is more than
5 s in, otherwise puts the current song and the previous finished history
song at the front of the queue and advances (`end_reason` `previous`).

## Rules

- Listening: a device counts as listening when the server is open, the DJ is
  visible to the account, and the person has not turned listening off. The
  room only starts a new song while someone is listening.
- Voteskip: `ceil(listeners * skipPercent / 100)` votes, at least one. Votes
  count from anyone who can view. The owner, or whoever queued the song, can
  skip it outright. Likes and dislikes are kept in `dj_history`.
  Who voted is kept in `dj_history_votes` (added by structure within schema
  15) when a song ends, so `GET /api/dj/history` returns each person's
  `myVote` and `POST /api/dj/history/:id/vote {vote}` lets them rate a played
  song or change their rating afterwards; the totals move by the change, and
  a rating on the playing song's history row becomes a live vote.
- Queue: 5,000 songs total; each member may have `maxQueuePerUser` songs
  waiting (0 = no limit, shown in Server Admin as an unticked "Limit songs
  per person" checkbox; the default stays 10, the owner is exempt;
  role-based overrides wait for roles); songs
  longer than `maxTrackSeconds` are refused. `dj:state` carries only the first
  100 queue entries plus `queueLength`. Imports and playlist queueing trim to
  what fits instead of refusing the whole batch. Members remove their own entries; the owner reorders, removes and
  clears.
- Playlists: anyone who can queue can create playlists and add songs; the
  creator and the owner rename or delete them; songs can be removed by the
  person who added them, the playlist creator or the owner. Adding from what
  is playing or from history copies the stored track.

## API

All routes need a session. `GET /api/dj` (what this account may do),
`PATCH /api/dj/settings` (owner), `GET /api/dj/state`, `GET /api/dj/search?q=`,
`POST /api/dj/queue {input | fromHistoryId | tracks}`, `PATCH /api/dj/queue/:id {index}` (owner),
`DELETE /api/dj/queue/:id`, `POST /api/dj/queue/clear` (owner),
`POST /api/dj/vote {vote: like|dislike|none}`, `POST /api/dj/skip-vote {skip}`,
`POST /api/dj/skip`, `POST /api/dj/stop` (owner), `GET /api/dj/audio/:key`, `GET /api/dj/lyrics/:key`,
`GET /api/dj/artwork?u=`, `GET /api/dj/history`, `GET /api/dj/popular`, and
playlists:
`GET|POST /api/dj/playlists`, `GET|PATCH|DELETE /api/dj/playlists/:id`,
`POST /api/dj/playlists/:id/tracks {input | fromCurrent | fromHistoryId | tracks}`,
`DELETE /api/dj/playlists/:id/tracks/:trackId`,
`POST /api/dj/playlists/:id/queue {shuffle}`.

Realtime: `dj:state` (full room snapshot, to viewers), `dj:notice`,
`dj:changed` (settings; clients refetch `GET /api/dj`), `dj:playlists`; the
client sends `dj:listen {listening}` and repeats it after every reconnect.

## Whole Spotify playlists

Spotify's public embed only lists the first 100 songs, and since February
2026 the Web API only returns playlist contents to the playlist's owner or
collaborators, through that user's own sign-in. So the import runs in the
client (`client/lib/data/spotify_import.dart`):

1. Spotify has no API for creating developer apps, so Server Admin > DJ has
   a "Set up Spotify" wizard (`client/lib/features/dj/dj_spotify_setup.dart`)
   that opens the dashboard's create page, lists the exact name, description
   and redirect URI with copy buttons, and takes the Client ID. "Log in with
   Spotify" signs in with that ID and reads `/v1/me`, and only then saves it,
   so a mistyped ID never reaches members. The sign-in is kept for the rest
   of the app run and shared with imports (`SpotifyPlaylistImporter.session`).
   In short: the owner registers a Spotify app, adds the redirect URI
   `http://127.0.0.1:43117/callback` (Spotify refuses changing ports), and
   saves its Client ID in Server Admin > DJ (`spotifyClientId`, a 32-hex
   column added to `dj_settings` within schema 15 by structure check). While
   the app is in development mode, each importer's Spotify account must be
   added under User Management (max 5) and the app owner needs Premium.
2. A member pastes a playlist link (or presses "Import a whole Spotify
   playlist"). The client signs in with PKCE (no secret), listening once on
   127.0.0.1:43117, scopes `playlist-read-private playlist-read-collaborative`,
   keeps the token in memory, and pages `GET /v1/playlists/{id}/items`
   (50 at a time, honouring 429 Retry-After), skipping local files and
   episodes. Up to 5,000 songs.
3. It sends the metadata in batches of 200 to `POST /api/dj/queue {tracks}`
   or a new server playlist's `/tracks {tracks}`. The server drops any `url`,
   forces `source` to "Spotify match", sanitizes every field, allows 250 per
   request on the content rate limit, and matches each song on YouTube only
   when it is about to play (the normal lazy Spotify path).

## Popular songs

`GET /api/dj/popular` groups the last 2,000 `dj_history` rows by track and
scores likes × 2 + plays − dislikes, returning the top 12 with a positive
score and the newest history id for each. The DJ tab shows them under the
idle card ("Popular in this server") with queue and save buttons
(`POST /api/dj/queue {fromHistoryId}`); History has a "Queue again" button
that uses the same route.

## Operating notes

- 2026-12-09 fix: the default install's `DB_PATH=./data/newchat.db` makes
  the data root relative, and `res.sendFile` rejects relative paths, so the
  audio route returned 500 and clients showed "Downloading the song…"
  forever. `cacheRoot`/`workRoot` are now resolved to absolute paths, and
  the integration test uses a relative data root to keep it that way.
- Song and artwork downloads use their own limiter (1,200 a minute per
  account, `DJ_DOWNLOAD_RATE_LIMIT_MAX`). Lookup, YouTube Music and download
  failures are logged as `[dj] ...` with links removed:
  `docker logs newchat-node 2>&1 | grep '\[dj\]'`.

- The backend image's music tools (FFmpeg, Python with yt-dlp and
  ytmusicapi) come from `server/Dockerfile`. Since this release,
  `update-in-place.sh` also replaces the Dockerfile (Compose file and
  Caddyfile stay the operator's), so Server Updates installs them. Updaters
  from before this release skip it until their helper scripts refresh after
  one successful update.

- YouTube changes break yt-dlp regularly. The fix is a newer pinned
  `yt-dlp[default]` in `server/Dockerfile` and a backend release; Server
  Updates rebuilds the image.
- The cache in `<DATA_ROOT>/<serverId>/dj/cache` keeps about 3 GiB and is
  safe to delete. `dj/work` is emptied at startup.
- The client needs no extra system libraries on Windows. On Linux,
  `audioplayers` plays through GStreamer; MP3 needs the usual
  `gst-plugins-good` (mpg123), which desktop distributions install by default.
- Not ported from Synopti yet: owner-confirmed match overrides (`/music-fix`), local MP3s, loop and shuffle
  modes.
