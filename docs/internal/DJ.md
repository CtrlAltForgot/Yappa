# DJ App

A plug.dj-style shared listening room per server. Added 2026-12-09 in backend
schema 15. Summary and status live in [PROJECT_PLAN.md](PROJECT_PLAN.md#dj-app);
security notes in [SECURITY_PLAN.md](../security/SECURITY_PLAN.md).

## Pieces

| Where | What |
| --- | --- |
| `server/src/dj-match.js` | Song matching, ported from the Synopti bot (`DiscordVoiceBot/src/music.js` and `policy.js`). Pure: providers are passed in. |
| `server/src/dj-sources.js` | Providers: yt-dlp metadata and download, ytmusicapi search, Spotify embed metadata, FFmpeg conversion, process limits. |
| `server/src/dj-ytmusic-search.py` | YouTube Music song search (unchanged from Synopti apart from the docstring). |
| `server/src/dj.js` | Tables, settings, the room runtime (queue, preparation, timing, votes, listeners, cache), routes and the `dj:listen` socket handler. |
| `client/lib/data/dj_controller.dart` | Room state, clock sync, song downloads and the local `audioplayers` player. Owned by `AppState.dj`. |
| `client/lib/features/dj/` | The DJ view, sidebar mini player, Server Admin section and shared widgets. |

## How a song plays

1. A member queues a request (`POST /api/dj/queue {input}`). The matcher turns
   it into tracks: a YouTube/SoundCloud upload, YouTube's top result for a
   search, or Spotify metadata to match later. Up to 100 tracks per request.
2. While at least one device is listening and nothing is playing, the
   runtime takes the queue head (or a random autoplay playlist song not among
   the last 20 played), matches it if needed, and prepares it: yt-dlp
   `bestaudio`, FFmpeg to MP3 320 kbps 48 kHz stereo, ffprobe for the exact
   length. Up to five candidates are tried; a song that cannot be prepared is
   skipped with a `dj:notice`, and five failures in a row leave the room idle.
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

## Rules

- Listening: a device counts as listening when the server is open, the DJ is
  visible to the account, and the person has not turned listening off. The
  room only starts a new song while someone is listening.
- Voteskip: `ceil(listeners * skipPercent / 100)` votes, at least one. Votes
  count from anyone who can view. The owner, or whoever queued the song, can
  skip it outright. Likes and dislikes are kept in `dj_history`.
- Queue: 200 songs total; each member may have `maxQueuePerUser` songs
  waiting (the owner is exempt); songs longer than `maxTrackSeconds` are
  refused. Members remove their own entries; the owner reorders, removes and
  clears.
- Playlists: anyone who can queue can create playlists and add songs; the
  creator and the owner rename or delete them; songs can be removed by the
  person who added them, the playlist creator or the owner. Adding from what
  is playing or from history copies the stored track.

## API

All routes need a session. `GET /api/dj` (what this account may do),
`PATCH /api/dj/settings` (owner), `GET /api/dj/state`, `GET /api/dj/search?q=`,
`POST /api/dj/queue`, `PATCH /api/dj/queue/:id {index}` (owner),
`DELETE /api/dj/queue/:id`, `POST /api/dj/queue/clear` (owner),
`POST /api/dj/vote {vote: like|dislike|none}`, `POST /api/dj/skip-vote {skip}`,
`POST /api/dj/skip`, `POST /api/dj/stop` (owner), `GET /api/dj/audio/:key`,
`GET /api/dj/artwork?u=`, `GET /api/dj/history`, and playlists:
`GET|POST /api/dj/playlists`, `GET|PATCH|DELETE /api/dj/playlists/:id`,
`POST /api/dj/playlists/:id/tracks {input | fromCurrent | fromHistoryId}`,
`DELETE /api/dj/playlists/:id/tracks/:trackId`,
`POST /api/dj/playlists/:id/queue {shuffle}`.

Realtime: `dj:state` (full room snapshot, to viewers), `dj:notice`,
`dj:changed` (settings; clients refetch `GET /api/dj`), `dj:playlists`; the
client sends `dj:listen {listening}` and repeats it after every reconnect.

## Operating notes

- YouTube changes break yt-dlp regularly. The fix is a newer pinned
  `yt-dlp[default]` in `server/Dockerfile` and a backend release; Server
  Updates rebuilds the image.
- The cache in `<DATA_ROOT>/<serverId>/dj/cache` keeps about 3 GiB and is
  safe to delete. `dj/work` is emptied at startup.
- The client needs no extra system libraries on Windows. On Linux,
  `audioplayers` plays through GStreamer; MP3 needs the usual
  `gst-plugins-good` (mpg123), which desktop distributions install by default.
- Not ported from Synopti yet: Spotify OAuth playlist import past 100 tracks,
  owner-confirmed match overrides (`/music-fix`), local MP3s, loop and shuffle
  modes.
