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
   mono MP3 by FFmpeg (the WAV is used as is when FFmpeg is missing). Since
   2026-12-15 FFmpeg also normalizes every clip, Piper's and cloned ones
   alike, to -16 LUFS with a -1.5 dBTP ceiling (`loudnorm`), because voices
   came out at very different levels; a clip it cannot measure (pure
   silence) is encoded without it. The
   clip is kept in memory for three minutes under a random key.
4. `tts:speak {id, sequence, channelId, userId, audioKey, mime, durationMs,
   last}` goes to every socket in that voice channel. A chunk is skipped
   without synthesis when nobody is left in the channel.
5. Each device downloads `GET /api/tts/audio/:audioKey` and plays the clips
   in the order they arrived with its own `audioplayers` player, at its own
   TTS volume (default 100% since 2026-12-15, was 85%) times the volume
   this person set for the speaker by right-clicking them in the call,
   capped at the player's full volume. Nothing joins the call and nothing is mixed into the call's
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
- Emoji are said by their GitHub/Discord shortcode with underscores as
  spaces (😭 is "sob", 😂 is "joy"), or by their description when the
  shortcode is not plain words (👍 is "thumbs up", 🇯🇵 is "flag of
  Japan"). Skin tones are ignored and a run of the same emoji is said once.
  The table is `server/src/tts-emoji.js`, generated from gemoji by
  `server/tool/generate_tts_emoji.py` (2026-12-15).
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
not built.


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

## Custom voices (schema 19)

Added 2026-12-10. Server: `server/src/tts-custom.js` (storage, rules,
routes), `tts-clone.js` (reference clips, the cloning engine client) and
`src/voice-worker/` (the engine itself). Client: `ServerVoicesView`,
`TtsAddVoiceDialog`, `tts_voice_recorder.dart`, and the "Custom voices"
card in `TtsAdminSection`.

### What it does

- Off until someone with `manageTts` switches on "Let members make custom
  voices" in Server Admin > TTS. A "Voices" app tab then appears in the
  channel list (app id `voices`, placed like the other apps).
- In the Voices tab a member records themselves reading a short script
  (the microphone is opened plain, with no gain, echo or noise processing)
  or uploads an audio file, names it, and ticks that it is their own voice
  or that they have the person's permission. They pick any voice they may
  use there: their own, shared ones and the built-in ones.
- A voice belongs to its maker and only they can use it. They can ask for
  it to be shared; it is shared with the server only once someone with
  `manageTts` approves, after listening to the recording in Server Admin >
  TTS. Managers see every voice, can share or delete any, and are not held
  to the per-member limit (default 3, 1 to 10; 200 voices per server).
- A member's messages are read in their custom voice by the cloning
  engine. Their built-in choice stays beside it as the fallback.
- Since 2026-12-15 a message waits for the engine instead of falling back
  at once: a cold engine is told to load and the message is held until the
  model is in memory, a busy one is asked again, and a loaded engine that
  reports the GPU as busy is waited for up to 8 seconds. The whole wait is
  capped at 30 seconds (`YAPPA_TTS_CLONE_WAIT_MS`, 0 to 120000). An engine
  that cannot load at all (not set up, unreachable, not enough free GPU
  memory) is not waited for. Before, every clip the engine could not make
  at that instant (including the first message after it went idle) was
  read in the built-in voice, so picking a custom voice in the Voices tab
  often looked like it did nothing.
- Cloned voices sometimes ran on past the text with made-up words. Since
  2026-12-15 the backend ends the text with a full stop when it has no end
  punctuation, asks the worker for steadier sampling (`speechSettings`
  temperature 0.6, top_p 0.9, both within what the worker accepts), and
  cuts a cloned clip that runs past about 0.55 s per word plus 1.2 s
  (at least 2.5 s) with an 80 ms fade (`tts-text.js` `trimWav`). Not yet
  checked against the real model.
- When the built-in voice reads a message instead, the sender gets a
  `tts:notice` saying why (at most once a minute), shown on the composer's
  TTS button. `GET /api/tts` gives every member `custom.engineConfigured`
  and `custom.engineReason` (managers still get the full `engine` block),
  and the Voices tab shows that reason, including free GPU memory when
  that is the cause.

### Reference clips

The upload is the audio file itself (`POST /api/tts/custom-voices`, at most
24 MB, name and consent in the query string). It is written to
`data/<server>/tts/custom/incoming`, decoded by FFmpeg to mono 24 kHz
16-bit, and the part used is chosen the way Synopti's Voice Studio does by
default: from just before the first sound, at most 15 seconds, at least 6.
Silent, too quiet and mostly-silent recordings are refused with a reason
the member sees. Nothing is denoised or re-pitched. The chosen part is
kept as `tts/custom/<uuid>.wav`; the upload is deleted.

### The cloning engine

Cloning is Chatterbox Multilingual V3, the model Synopti uses. It needs
PyTorch and a GPU, so it does not run in the backend container. The backend
speaks Synopti's worker protocol over HTTP with a bearer token:

- `GET /status` for readiness (cached 15 seconds),
- `POST /activity` while someone who uses a custom voice is in a voice
  channel (checked every 45 seconds), so the model is loaded before their
  first message and released after the worker's idle time,
- `POST /synthesize` with the text (at most 450 characters; chunks are 220)
  and the voice's id. The worker keeps the voice's conditioning by id and
  answers 409 when it does not have it; the request is then repeated with
  the reference clip attached.

`YAPPA_TTS_CLONE_URL` and `YAPPA_TTS_CLONE_TOKEN` in `.env` point the
backend at a worker. Without them custom voices can still be made and
kept, and are read by the built-in voice.

`src/voice-worker/` is Synopti's worker (`server.py`, `voice_cache.py`,
`activity.py`, `speech_settings.py`) with one change: the address it
listens on comes from `VOICE_BIND`. `setup.sh` there, run as root in
the server folder, builds the image `yappa-voice-worker:local` (on top of
Synopti's worker image when that is on the machine, so nothing large is
downloaded), writes `docker-compose.override.yml` with a `yappa-voice`
service (NVIDIA runtime, read-only root, no capabilities, no published
port), creates `voice-worker-token.txt`, sets the two `.env` lines and
restarts the backend. Docker Compose reads the override file by itself and
the updater does not touch it, so Server Updates keep working. `setup.sh
--remove` undoes it. The model files are not downloaded by Yappa: `--models
DIR`, or `YAPPA_VOICE_MODELS=DIR` in `.env`, names a folder holding `v3`
and `v3-pkuseg` (default: Synopti's
`/mnt/cache/appdata/synoptibot-v3-models`).

Since 2026-12-15 nobody has to run it by hand. `setup.sh --auto` runs at
the end of `start-yappa.sh` (new installs) and, through
`backend-updater.sh` (helper version 5), once a minute on servers with
Server Updates. It sets the worker up when Docker has the NVIDIA runtime
and the model folder exists, rebuilds the image and recreates the
container when an update changed the worker's files (a fingerprint of
them, the model folder and the base image is kept in
`voice-worker-state.txt` beside `.env`), and otherwise exits at once.
Machines without a GPU or the models are recorded as `skipped` with the
reason and looked at again once an hour; a failed build is retried once an
hour too. It never replaces an override file it did not write, and after
`setup.sh --remove` it stays out until `setup.sh` is run by hand again.
Its output goes to `backend-updater/voice-worker.log`. The helper scripts
are refreshed after a successful update, so a server on helper version 4
picks this up in the first minute after updating to the release that
carries it. Checked by `server/test/voice_worker_setup.js` with a stand-in
Docker.

Synopti's own worker cannot be shared as it is: it listens on the host's
loopback address, which the backend container cannot reach. Both workers
can run on the same GPU; each loads the model (about 5 GB of VRAM) only
while it is in use.

Each worker loads its model only with at least 5000 MB of free GPU memory
and keeps it for 30 minutes after its last use (`IDLE_SECONDS`). On a GPU
that cannot hold two copies, Yappa's worker cannot load while the Synopti
bot's worker has its model loaded; the Voices tab and the sender's notice
then say "GPU memory is low (N MB free; loading the model needs about 5000
MB)". Stopping the Synopti bot (or its worker) frees that memory.

### Importing Synopti's voices

Voices made in the Synopti bot's Voice Studio can be brought over without
recording them again. `src/voice-worker/import-synopti-voices.sh`, run as
root in the server folder, copies Synopti's reference clips
(`voices/<id>.wav`) and its `state.json` into
`data/<server>/tts/custom/import/`; Synopti's files are only read. The
backend takes the folder in at start and whenever someone with `manageTts`
loads `GET /api/tts` (`CustomVoices.importPending`): each `{ id, name }`
in the list with a matching clip becomes a voice with the same id, shared
with the server and owned by the server owner, who can rename, unshare or
delete it like any other. A clip already in the engine's form (mono 16-bit
24 kHz WAV of 6 to 15.5 seconds, which is what Synopti stores) is kept
byte for byte, so the voice sounds as it did; anything else goes through
the usual FFmpeg preparation. Ids that are not UUIDs, missing or unusable
clips, and voices that are already here are skipped, the 200 voice total
still holds, and the folder is emptied afterwards, so running the script
again adds only what is new. Synopti's per-person voice choices are keyed
by Discord ids and are not carried over: each member picks a voice in the
Voices tab. Its per-voice speech settings are not carried over either.

### Verification

- `server/test/tts_custom_integration.js`: schema 18 to 19, the reference
  clip rules (and a real FFmpeg pass when FFmpeg is present), the engine
  client against a stand-in worker speaking the real protocol, and the HTTP
  flow: switch, upload checks, privacy of a private voice, preview,
  speaking in the cloned voice, every fallback, keeping the engine warm,
  sharing with approval, and removal.
  It also covers the import folder: clips kept byte for byte or prepared,
  bad entries skipped, a second run adding nothing.
- `client/test/tts_voices_test.dart`: parsing, the controller, the Voices
  tab, recording and uploading in the add dialog, and the admin card.
- Not tried anywhere yet (the build sandbox has no GPU and cannot reach
  the model): the worker container on Unraid, `setup.sh` against a real
  Docker host, a real cloned clip, and recording from a real microphone.

### Not built

- Choosing which part of a long upload to use, and per-voice sampling
  settings (Synopti's Voice Studio has both).
- Sharing a voice with particular roles rather than everyone.
