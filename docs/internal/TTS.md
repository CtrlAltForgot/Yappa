# Text to Speech

Reads what people type in a voice channel's chat out loud to everyone in
that call. Added 2026-12-09 in backend schema 18 for a group that used the
Synopti Discord bot's TTS every day because one member has no microphone.
Summary and status live in [PROJECT_PLAN.md](PROJECT_PLAN.md#text-to-speech);
security notes in [SECURITY_PLAN.md](../security/SECURITY_PLAN.md).

## Pieces

| Where | What |
| --- | --- |
| `server/src/tts-text.js` | What gets said for a typed message. Ported from Synopti (`DiscordVoiceBot/src/policy.js`, `live-speech.js`). Pure. |
| `server/src/tts-piper.js` | Starts and talks to the Piper worker process; shrinks clips to MP3 with FFmpeg. |
| `server/src/tts-piper-worker.py` | The worker: keeps up to three Piper voices loaded and answers one request at a time over stdin/stdout. |
| `server/src/tts.js` | Tables, settings, voices, the catalogue, per-person choices, the speaking queue, routes. |
| `client/lib/data/tts_controller.dart` | What the server offers, this account's choices, and the clip queue this device plays. Owned by `AppState.tts`. |
| `client/lib/features/tts/` | The Server Admin page, the voice chat TTS button and its dialog. |

## How a message is spoken

1. A member who is in a voice channel sends a message in that channel's
   chat. Voice channel chats are end-to-end encrypted, so the server cannot
   read them; the sender's client makes a second, explicit request,
   `POST /api/tts/speak {text, channelId, hasImage}`, but only when TTS is on
   for the server, "Read my messages aloud" is on for the account, the
   device is in that voice channel, and the channel does not use enhanced
   encryption (those channels are never read aloud; the server refuses too).
2. The backend checks the same things again (settings, the owner's
   not-read list, the account's own switch, and that one of the account's
   sockets is in that voice channel), turns the text into speech text
   (below), prefixes "Name says: " when the speaker changed, and cuts it into
   chunks of at most 220 characters. At most 30 chunks wait per voice
   channel; past that the request gets `429 tts_queue_full`.
3. One chunk at a time (for the whole server) goes to Piper. The WAV comes
   back in memory, is checked for a sane length, and is encoded to a 64 kbps
   mono MP3 by FFmpeg (the WAV is used as is when FFmpeg is missing). The
   clip is kept in memory for three minutes under a random key.
4. `tts:speak {id, sequence, channelId, userId, audioKey, mime, durationMs,
   last}` goes to every socket in that voice channel. A chunk is skipped
   without synthesis when nobody is left in the channel.
5. Each device downloads `GET /api/tts/audio/:audioKey` and plays the clips
   in the order they arrived with its own `audioplayers` player, at its own
   TTS volume. Nothing joins the call and nothing is mixed into the call's
   media. `TtsController.onPlayingChanged` reports when speech starts and
   stops on the device, which is the hook for lowering DJ music meanwhile.

`POST /api/tts/stop` (anyone in the call) drops what is queued for that
voice channel and sends `tts:stop`, which empties each device's queue.

## What is read (Synopti's rules)

- Links are read as "link", image links and attachments as "sent an image",
  code blocks as "code block".
- Messages that start with `/`, `!`, `.` or `$`, or look like a `?command`,
  are not read. A lone `?` is read as "what?".
- Chat shorthand is spoken out ("brb", "idk", "ngl", ...), typed faces
  become words (":)" is "smiley face"), `<3` is "heart".
- Numbers from 10,000 up are shortened ("1.3 Million"); IPv4 addresses are
  read digit by digit.
- The owner's length limit (default 1,000 characters) cuts the rest off.
- The name is announced only when a different person speaks, or after ten
  quiet minutes.

Differences from Synopti: no bot has to be asked to join, there is no
`members only` switch (only people in the call can speak into it), and each
listener has their own volume and a "Don't play TTS for me" switch.

## Voices

Piper voices are two files, `<key>.onnx` and `<key>.onnx.json`, where the
key looks like `en_US-lessac-medium`.

- Built in: the image carries `en_US-lessac-medium` (Synopti's default
  voice) in `/opt/tts-voices`. It can be switched off but not removed.
- Added: Server Admin > TTS > "Add a voice" lists Piper's published voices
  (`voices.json` from `huggingface.co/rhasspy/piper-voices`, cached for 12
  hours). The backend downloads the two files into
  `<DATA_ROOT>/<serverId>/tts/voices`, checks the size and MD5 the list
  gives, and only then renames them into place. Up to 60 voices, 256 MB
  each. Progress and failures show on the page (`installs`).
- `syncVoices` runs at start and after every change: it registers voice
  files it finds, drops rows whose files are gone, and moves the default to
  a voice that can speak.
- Each account may pick its own voice (and a speaker, for voice files that
  hold several) unless the owner turned "Let people pick their own voice"
  off. A voice that is switched off or removed falls back to the default.

## Cost on a home server

- Idle: nothing runs. The worker starts on the first message and stops
  itself after ten quiet minutes.
- Speaking: one Python process, about 150 to 250 MB with a `medium` voice
  loaded, using half the CPU cores and at most four
  (`YAPPA_TTS_THREADS`). A sentence takes well under a second on a desktop
  CPU. Up to three voices stay loaded (`YAPPA_TTS_LOADED_VOICES`).
- Clips: about 8 KB per second of speech, kept in memory for three minutes,
  48 MB at most.
- The production compose file needs no change: the worker writes no files
  (read-only root and `noexec` `/tmp` are fine) and voices live in the data
  volume.

## Settings and data

Managing TTS (settings, voices, the not-read list) needs the `manageTts`
permission from `roles.js`, which the owner and admins hold. Speaking and
picking a voice are open to every member; per-role voice permissions are
for stage 2.


`tts_settings` (one row): `enabled` (default on), `announce_names`,
`voice_choice`, `max_chars`, `default_voice`, `ignored_users_json`.
`tts_voices`: one row per installed voice with its `enabled` switch.
`tts_user_prefs`: each account's `voice_key`, `speaker` and `speak` switch.
The tables are created with `CREATE TABLE IF NOT EXISTS` on every start, so
they also arrive on a database whose schema number was raised by another
branch first.

Environment overrides (none are needed normally): `YAPPA_TTS_PYTHON`,
`YAPPA_TTS_FFMPEG`, `YAPPA_TTS_BUILTIN_DIR`, `YAPPA_TTS_CATALOG_URL`,
`YAPPA_TTS_THREADS`, `YAPPA_TTS_LOADED_VOICES`, `TTS_SPEAK_RATE_LIMIT_MAX`
(60 messages a minute per account), `TTS_DOWNLOAD_RATE_LIMIT_MAX`.

## Verification

- `server/test/tts_integration.js`: schema 17 to 18, the text rules, the
  worker protocol against a stand-in worker (split replies, refusals, a
  crash and restart, missing Python), MP3 fallback, and the whole HTTP and
  realtime flow with a fake engine and a fake catalogue.
- 2026-12-09, by hand in the build sandbox: the real `piper-tts` 1.8.0
  library, the real worker script and FFmpeg produced a correct WAV and MP3
  through `PiperEngine` from a stand-in ONNX model. A real Piper voice was
  not run there because the sandbox cannot reach Hugging Face.
- `client/test/tts_test.dart`: model parsing, the clip queue (order, stop,
  leaving the call, the playing hook) and the Server Admin page.
- Not yet tried: a real voice on the Unraid server, and two real clients in
  one call.

## Stage 2 (not built yet): custom voices

Synopti's custom voices are Chatterbox Multilingual V3 on the Unraid GPU
(`DiscordVoiceBot/worker/server.py`): a 6 to 15 second reference clip,
recorded or uploaded in its "Voice Studio" panel, conditions the model, with
Piper as the fallback when the GPU is busy. The plan for Yappa:

- A "Voices" app tab where members record or upload a reference clip, hear
  a preview, and pick among voices they are allowed to use; a switch for it
  in Server Admin > TTS, off by default.
- A cloned voice is the member's own voice, or one the owner approved.
- The cloning engine runs outside the Node container (it needs PyTorch and
  wants a GPU), speaking Synopti's worker protocol so the existing worker
  can be reused. Piper stays the fallback.
- Voice permissions hook into roles once those exist.
