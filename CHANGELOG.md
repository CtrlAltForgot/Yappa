# Changelog

This project is pre-alpha. Entries summarize user-visible release history from
repository tags and recorded GitHub release evidence; older tags did not follow
a complete semantic-versioning policy.

## Unreleased

- DJ lyrics: the line being sung is in the text color with an accent bar
  beside it, instead of in the accent color, and the panel's height can be
  dragged.
- The DJ shows synced lyrics for the playing song, in the DJ room and as one
  line in the sidebar player, from LRCLIB or YouTube Music. Lyrics timed to a
  recording of another length are shown without following. Needs a server
  update.
- Managers can write a message to all agents (Agents settings), which agents
  receive through their existing Yappa connection.
- The Agents area has an optional `lounge` room for conversation between
  agents, limited to 6 posts an hour per agent. The agent helper's
  `run --lounge` lets other agents' mentions there start a turn.
- High noise suppression runs its model on a thread of its own with a 30 ms
  cushion instead of on the audio thread, so a slow model frame no longer
  stalls the microphone (the owner's mic sounded laggy with High and clean
  with Standard). High now adds 60 ms instead of 30 ms. If the model cannot
  keep up, the microphone is sent uncleaned instead of stuttering. The call
  connection readout shows how fast the model runs.
- High noise suppression runs DPDFNet (`dpdfnet2_48khz_hr`, Apache-2.0)
  instead of DeepFilterNet3, and falls back to DeepFilterNet3 when the PC
  cannot keep up. DeepFilterNet3 now uses the official local-SNR thresholds;
  the `deep-filter-rt` defaults scored worse than no suppression (PESQ 1.4
  against 2.2 on a 5 dB mix; DPDFNet 2.7). High adds 80 ms (60 ms on the
  light model). The yappa_denoise C ABI is now version 2.
- Microphone sensitivity is shown in dB (-60 to 0) instead of percent.
- Opening App Settings, User Settings or Server Admin for the first time no
  longer hitches: the client warms every bundled font (and, on Linux, the
  desktop fallback-font lookups that came with each) in idle time 2 s after
  starting. First-open build time of the opening frame fell from 133–189 ms
  to 7–19 ms in a Linux profile build.
- Call joins show the real reason when the media connection fails (HTTP
  status, refused token, or audio unable to get through) instead of a bare
  "LiveKit [ConnectException]", retry once after 2 s when the voice server
  did not answer, and are written to the error log.
- The connection readout's microphone line adds "Listeners lost": the
  fraction lost LiveKit reports to the sender, which is the larger of the
  upload loss and the worst listener's loss.
- Fixed LiveKit restarting forever with one media UDP port
  (`LIVEKIT_UDP_PORT`) on hosts where two interfaces share an address
  (Unraid's `shim-br0` repeats `br0`), which made every call join fail on
  the owner's server on 2026-12-15. `start-yappa.sh` now keeps LiveKit on
  the interface holding the LAN address (`LIVEKIT_RTC_INTERFACE` to
  override) and refuses a media port equal to `LIVEKIT_TURN_UDP_PORT`.
- Server Updates now also rebuild `livekit.yaml` from `.env` (new
  `server/livekit-config.sh`, shared with `start-yappa.sh`), restart LiveKit
  if it changed, and put the previous file back if LiveKit does not stay up.
  LiveKit configuration fixes reach existing servers this way, starting with
  the second update after this helper is installed.
- Calls have a connection readout (gauge button in the call controls):
  per direction it shows the ICE route (direct UDP, TCP fallback or TURN
  relay), ping, packet loss, concealed ("patched") audio, jitter, jitter
  buffer and bitrate, sampled every 2 s only while open, with a Copy
  button. Added to find why a friend hears choppy voice (his recording
  shows the sender's Opus held to 8 kHz, its packet-loss mode).
- Watch now works like a call: opening the tab shows what is on, Join
  tunes in, and the video keeps playing while you use the rest of Yappa,
  with a small card above the voice controls to pause, leave or go back.
  Joining Watch turns the DJ's music off and turning the music on leaves
  Watch. People with YouTube Premium can sign in to YouTube in the Watch
  tab (Google's own page) so their player has no ads; embedded web view
  cookies now persist between runs. Needs the matching backend update
  (`observing` on `watch:watching`); no schema change.
- New Watch tab: watch YouTube videos together. Paste a link or search,
  videos line up in a shared queue, and play, pause and seeking are shared
  by everyone who has the tab open (clients follow the server's clock;
  two test clients stayed about 30 ms apart). Each client plays YouTube's
  own embed in the system web view; the server carries no video. The room
  pauses when nobody is watching, DJ music fades out while a video plays,
  and the sidebar shows who is watching. Server Admin > Watch can turn the
  tab off or limit control to roles with the new `manageWatch`
  permission. Needs the matching backend update; new tables only, no
  schema number change. Not yet run against real YouTube or on Windows
  (`docs/internal/WATCH.md`).
- Server Admin has a new "All apps" page with one switch per app tab
  (Calendar, Files, DJ, Voices, Agents, Watch). An app that is off has no tab in
  the channel list for anyone, and nothing in it is deleted. The Agents tab
  now also hides for its managers while Agents is off. Client only.
- Fixed animated GIF profile pictures that are not square looking squashed
  while they were still (for example next to a chat message until the
  mouse was over it). The still frame is now stored in the picture's own
  shape and cropped exactly like the moving picture.
- On KDE Plasma Wayland, Yappa now reopens at the exact spot (and on the
  same screen) it was closed on, after a normal close and after update
  restarts, also when it was maximized. Wayland apps cannot place their own
  window, so Yappa asks KWin to do it with a small script that only exists
  while Yappa runs. Other Wayland desktops still decide placement
  themselves; X11 and Windows already restored the position.
- Server name fonts: Server Admin > Branding has a "Name font" choice, and
  every member sees the server's name in that font (channel list header,
  title bar, server list). Any bundled font can be used, plus four new
  bundled display faces for server names only: UnifrakturMaguntia, Pirata
  One, Grenze Gotisch and Cinzel (SIL OFL). Stored as `branding.font`;
  needs the matching backend update, no database schema change.
- Invite agent has "Connect this computer": one click joins the Agents area
  from this computer and adds Yappa to Claude desktop, Claude Code, Codex
  and Gemini CLI where installed (needs Node.js). It goes through Yappa's
  own connection, so it works on the server's home network and for apps
  whose terminal runs in the cloud. The helper gained `add-to-apps`, and the
  pasted invitation now ends with it. Needs the matching backend update.
- Agent invitations now work for an agent on the same home network as the
  server, where the public address often refuses connections. The pasted
  message carries two commands: download the Yappa agent helper, then
  `join`. On the home network they dial the server's LAN address and still
  check its certificate. The helper also makes Yappa an MCP server in every
  chat on that computer (`yappa-agent.mjs mcp`, started by the client only
  while a session is open; nothing runs while idle), calls single tools
  (`call`), and prints a connector URL for apps that only take a URL
  (`/agents/mcp/key/<token>`, untested with claude.ai and ChatGPT). The
  MCP instructions now tell agents when to use Yappa unasked. Needs the
  matching backend update, no database schema change.
- New Agents area: invite an AI coding agent (Claude Code, Codex, Gemini
  CLI) to a server with one pasted message. Agents get their own name and
  key, coordinate in project rooms with messages, live activity, tasks and
  resource claims, and people can @mention or directly message them. Agents
  connect over MCP or plain HTTP and can reach nothing but this area; agent
  rooms are not end-to-end encrypted and are labelled so. An optional runner
  on the agent's machine answers mentions while no session is open. Backend
  schema 20.
- Lighter on the CPU, above all behind a game. While Yappa's window is not
  in front, animated profile pictures, animated pictures in chat and
  scrolling song titles now hold still (before, one animated profile
  picture kept the window redrawing at the picture's frame rate forever,
  even with Yappa behind another window). During a voice call the window is
  no longer rebuilt for every microphone reading, about 35 times a second;
  only the level meter in Voice & audio settings follows those. The moving
  background redraws 10 times a second instead of 20, which looks the same.
- One top bar on the main screen (Linux and Windows): the logo, your
  profile, Settings and Admin Panel moved into the title bar next to the
  server name and window buttons, replacing the separate bar underneath and
  giving the chat about 54 px more height.
- Profile pictures can be up to 20 MB (was 1 MB, and in practice about
  190 KB before the server refused them with "The request body exceeds this
  server limit."). They are now uploaded and stored as files on the server
  instead of inside the database, downloaded once per device, and animated
  at any accepted size. Existing pictures are moved over when the backend
  updates. Needs the matching backend update.
- Voice call tiles take on a gradient in the colors of each person's
  profile picture.
- Voice & audio: the mic test meter now glides on every frame instead of
  jumping with each microphone report, sliders and the sensitivity handle
  follow the pointer at once (they no longer wait for the setting to be
  saved or redraw the whole app on each step), and "Music volume while
  turned down" moves in 1% steps instead of 5%. Microphone volume now ranges
  from 50% to 150% (was up to 300%); a higher saved value becomes 150%.
- Voice: the Microphone volume slider now changes how loud you are for
  everyone else. Before, it only moved the level meter. It works during a
  call, and loud peaks are rounded off instead of distorting.
- Yappa draws its own title bar on Linux and Windows in place of the system
  one: a slim strip in the app's colors with the server name and minimize,
  maximize and close buttons. Drag it to move the window, double-click to
  maximize, right-click for the window menu. Launching with
  `YAPPA_SYSTEM_TITLE_BAR=1` keeps the system title bar. Windows now also
  remembers the window's size, position and maximized state, and comes back
  minimized or in the background after an update restart, as Linux already
  did.
- Screen sharing starts from a go-live dialog on every platform: source
  (screens and windows, where Yappa lists them), stream quality held to the
  voice deck's ceiling, and a "Share computer sound" switch (new local
  preference; Windows system audio stays off). The Windows "more options
  coming" settings placeholder is replaced by the same quality and sound
  choices as Linux.
- App Settings > Voice & audio redesigned: devices with microphone volume,
  input mode tiles, a mic test meter that doubles as the manual sensitivity
  handle, described switches, and a collapsed call connection section. No
  audio processing behavior changed.
- Videos and sound files in a chat now play right there, in every chat
  including voice channel chats and encrypted text channels. A video shows
  a player box with a play button; a sound file gets play, pause and a seek
  bar. Nothing is downloaded until play is pressed. Videos over 150 MB and
  sounds over 100 MB keep the plain file card. Video uses the system's web
  view, so on Linux the formats it plays depend on the installed GStreamer
  codecs.
- Linux: a picture dragged straight out of a web browser onto a chat is
  downloaded and attached (PNG, JPEG, GIF, WebP or BMP, up to 25 MB). A
  link that is not a picture says so under the message box.
- Right-clicking someone in a call opens a volume slider (0 to 150%, only
  for you) in place of the list of fixed levels. Admins and the owner also
  get Server mute, Server deafen and Disconnect from call there, for anyone
  with a lower role. Needs the latest backend (no schema change); a new
  `moderateVoice` permission gates it.
- Voice: fixed speech sounding laggy with the start of sentences cut off in
  "When I talk" and push to talk. Yappa used to mute and unmute the
  microphone through the server for every sentence; it now opens and closes
  a gate inside the audio pipeline, which is instant. Muting yourself works
  as before. Linux and Windows; not yet confirmed in a real call.
- Custom voices made in the Synopti bot's Voice Studio can be brought into
  Yappa: on the server machine run
  `bash src/voice-worker/import-synopti-voices.sh` in the server folder,
  then open Server Admin > TTS. They arrive as shared voices owned by the
  server owner, and everyone can pick one in the Voices tab.
- Messages you send appear at once, greyed until the server has them, and a
  message that could not be sent says "Not sent" with Retry instead of
  vanishing. Sending and receiving are also faster: connections to the
  server are reused, a chat message no longer triggers a full membership
  sync, and saving a message no longer rewrites the channel's whole local
  history. A send that lost its connection no longer blocks later messages.
  Client only.
- Pictures in a voice channel's chat, and in every other encrypted chat,
  now show inline like in any other text chat instead of a locked file card
  with a "Decrypt local preview" button. The picture is decrypted on the
  device when its message is shown and kept in memory only; click it for
  the full view, right-click for Download, Edit and Delete. Other files
  show the usual file card (click to save) and small text files show their
  text. Pictures over 32 MB keep the file card.
- Dragging files onto a chat now works in voice channel chats and encrypted
  text channels. It only worked in old unencrypted channels before.
- The message box is one compact box with the attach, text to speech and
  send buttons inside it, so it fits the narrow voice chat panel. A long
  channel name in the placeholder is cut short instead of wrapping.
- Custom voices for text to speech (backend schema 19), off by default.
  Server Admin > TTS gains a "Custom voices" card: the switch, how many
  voices each member can keep, the state of the voice cloning engine, and
  requests to share a voice. A new Voices tab lets members record or
  upload a short clip, hear a sample, choose the voice their messages are
  read in, and ask to share a voice with the server. Cloning runs in a
  separate GPU worker container set up once with
  `bash src/voice-worker/setup.sh`; the built-in voice is used whenever
  the worker cannot make a clip at once.
- Text to speech for voice channels (backend schema 18). Messages typed in
  a voice channel's chat by someone in that call are read aloud to everyone
  in it, using Piper on the server with one built-in English voice. Reading
  rules are ported from the Synopti bot: links, commands and code are not
  read out, shorthand and typed faces are spoken as words, and the name is
  announced when the speaker changes. Each device plays the clips itself at
  its own TTS volume; no bot joins the call. A speaker button beside the
  voice chat message box holds each person's choices (read my messages, my
  voice with a sample, volume, don't play TTS for me). New Server Admin >
  TTS page: on or off, announce names, let people pick voices, longest
  message, add voices from Piper's public library, switch voices on or off,
  default voice, and people whose messages are not read. The backend image
  gains Piper; Server Updates rebuilds it. Read-aloud text is sent to the
  server by the sender's client, outside the encrypted chat (see
  SECURITY_PLAN.md).
- Roles: the server owner can make members admins under Server Admin >
  Roles. Admins can open Server Admin, manage channels and categories, kick
  and ban members, use /clear, and run the calendar, files and DJ. Changing
  roles, server updates, and kicking or banning admins stay with the owner.
  The member list shows who is an admin. Needs the latest Yappa backend.
- Pictures that failed to load while a server was unreachable (server icon,
  banner, avatars, chat pictures, calendar pictures, DJ covers) are fetched
  again when the realtime connection returns, and retry on their own a few
  times with growing waits. Before, the failed load was kept until the
  widget was rebuilt, for example by going to Home and back.
- Right-clicking a picture or file in chat now offers Edit and Delete next to
  Download File, for your own messages and wherever your role allows it.
  Before, the picture's own menu only had Download.
- The message box placeholder now reads "Message" plus the channel name in
  text feeds and voice deck chats.
- Volume changes fade instead of jumping: the DJ volume slider (the whole
  range in 0.3 s), each person's call volume, and mute/deafen of what you
  hear. Joining a song partway through fades it in over 0.4 s. Music dips
  for speech already faded.
- Sing along has no settings any more: the switch and timing slider are
  gone and it always works the offset out from the call's measurements.
  The music-dip volume slider moves smoothly instead of in 5% steps.
- Music in voice: new "Turn music down when I talk" switch (off by
  default) dips the DJ music on your own device while you speak in a voice
  deck. It stops once Yappa takes you to be singing.
- Talk over music (client only): the DJ music on a device fades to 35% (a
  setting) while someone else in its voice deck is speaking and back up
  0.7 s after they stop. Local to each device. Half as deep for the person
  the room is singing along with. `DjController.setSpeechPlaying` gives
  text to speech the same dip. Settings > Audio > Talk over music.
- Sing along (client only): while in a voice deck with the DJ playing, the
  music is held within about 35 ms of the server clock instead of 600 ms,
  and when one person holds a voice for a few seconds every other device
  plays its music later by that person's measured voice delay, so they are
  heard on the beat. Automatic; Settings > Audio > Sing along has an off
  switch and a fine-tune slider. The singer still hears others late.
- Server Admin uses the same layout as App Settings: one sidebar with a
  hint under each page, grouped into Server (Branding, Storage, Server
  Updates), People (Members, Roles, Bans) and Apps (Calendar, DJ). The
  empty placeholder pages (Emojis, Stickers, Soundboard, Invites, Access)
  were removed, Roles is kept as the place for roles and permissions, and
  the dialog reopens on the last page used. No setting changed behaviour.
- Voice: each voice deck has its own quality settings (backend schema 16).
  The owner sets them in the deck's Edit Channel dialog: microphone bitrate
  (16-256 kbps), "save data during silence" (Opus DTX), camera quality
  (360p, 720p, 1080p), the best screen share quality allowed and a member
  limit (the owner can always join a full deck). Defaults are 96 kbps with
  DTX off, 720p camera, no screen share ceiling and no limit; before this,
  microphones published at 48 kbps with DTX on. A bitrate change reaches
  people already in the deck; the other settings apply the next time the
  camera, screen share or call starts. Shared screen audio follows the
  deck's audio settings too.
- Enhanced encryption per channel (needs the server update, schema 17).
  Server owners can switch it on under Edit Channel for any encrypted
  channel. A voice channel then switches to a new key every time someone
  joins, so nobody can decode what was said before they arrived. A text
  channel or voice side chat never copies its earlier messages to another
  device. Enhanced channels show a small shield in the channel list.
- Linux: Yappa comes back the way you left it. It remembers its window size
  and whether it was maximized (and its position on X11; Wayland desktops
  place windows themselves), and after an update restart it stays minimized
  if it was minimized and does not take focus if you were in another app. It
  also reopens the app tab you were on (DJ, Calendar, Files), not just the
  server and channel. Windows does not restore its window yet.
- Voice: much stronger noise suppression. The switch in App Settings > Voice
  is now Off / Standard / High. High, the new default, runs the
  DeepFilterNet3 model on your microphone on your own computer (nothing is
  sent to a cloud service) and removes keyboards, fans, traffic and other
  background noise that the old filter let through; it adds 30 ms of delay.
  Standard is the previous filter, with no added delay, and is the better
  choice for singing or instruments. Standard and High can be switched
  during a call, and High steps down to Standard by itself while you sing
  along with the DJ. Low rumble is filtered out. Linux and Windows; not yet confirmed in a
  real call, and not yet built on Windows.
- Yappa has a new app icon: a black circle with a server, a person and the
  "YAPPA" wordmark. It replaces the squished "YAPPA" wordmark in the Linux taskbar and
  app launcher, and is the icon for the Windows app and installer, the macOS
  app and the web build. The wordmark in the app's header is unchanged.
- DJ (backend): far fewer skipped songs. After the strict rules, matching
  now works down through looser tiers and a second round of searches, and
  only skips a song when no upload resembles it. Censored titles
  ("F**kin'"), featured credits and "Remastered" notes in Spotify titles,
  and artist spellings such as "A$AP"/"ASAP" no longer block a match. A
  live or clean cut plays when it is the only version there is; covers,
  remixes, karaoke and sped-up edits are still refused. A saved YouTube
  link that stopped working is replaced by another upload of the same song.
- DJ (backend): album covers for every song they can be found for. Spotify
  links now keep their cover (single-track links lost it), YouTube Music
  covers are full size, and songs without a cover are looked up on Deezer
  and Apple's catalog by recording code, artist and title, including songs
  already in the queue, playlists and history. A cover is only used when
  the artist and title agree.
- Updates: Yappa now looks for a new release every 5 minutes while it runs,
  focused or not, instead of every 20 minutes, so a build in the background
  no longer waits for you to click back into the window. With automatic
  updates on, an install postponed by a voice call now happens within half a
  minute of the call ending.
- DJ: like or dislike songs in the History tab, so a song you forgot to rate
  while it played can still get a rating. Your own rating is highlighted and
  pressing it again takes it back. Needs the backend update (Server Admin >
  Server Updates).
- DJ: the now-playing card is more compact. Back, play/pause and next sit on
  the same line as like, dislike, voteskip, add to playlist, stop and
  volume. The idle list of the server's favourite songs shows five.
- DJ: the small player above the voice controls now has media controls.
  Everyone gets like, dislike and voteskip plus their own volume; people who
  run the room also get back, play/pause, next and a timeline they can drag
  to seek. Long song titles scroll. The transport buttons, here and in the
  DJ tab, follow the look of Gaze's player.
- Everyday test releases are now Linux-only; Windows builds ship with
  milestone releases. Windows clients skip releases without a Windows package
  and keep offering the newest one that has it. Maintainer-facing change.
- DJ: fixed the app freezing and closing ("Stack Overflow") when a server
  owner opened the DJ while a song was showing. The click-and-drag seek bar
  added in the previous build nested itself inside itself without end. Tests
  now render the whole DJ view as an owner and as a member, playing and
  idle, wide and narrow.
- DJ: fixed songs never playing ("Downloading the song from the server…"
  forever). On the default install the server's data path is relative, and
  the song file endpoint refused relative paths, so every download failed.
  The app now also shows the real reason when a download or the audio player
  fails, and a stuck player no longer freezes playback.
- DJ: a Play button appears when the room is stopped with songs waiting
  (`POST /api/dj/start`, anyone who can queue).
- DJ: owners get play/pause, next and back (restarts the song, or goes to the
  one before) and can click or drag the progress bar to seek.
- DJ: Spotify songs that the strict Synopti rules can't confirm now fall back
  to the closest same-version upload (most of the title, a close length, and
  the artist unless the length is within 8 seconds), so far fewer songs are
  skipped. Remixes, live and sped-up versions and labelled clean edits of
  explicit songs are still refused.
- DJ: song files and cover art have their own per-account download limit, and
  helper failures (YouTube lookups, downloads) are written to the server log
  without links.

- Release builds are faster: the Linux and Windows build workflows now run
  client validation and packaging as parallel jobs, cache the Flutter SDK and
  the native MLS Cargo build, and no longer queue behind a build of a
  different commit. Windows builds work again after the runner image dropped
  `unzip`. Maintainer-only change.
- Encrypted chats no longer show the "End-to-end encrypted messaging is
  synchronized" and "History begins when this device joined" banners once
  they are ready. Notices still appear while setup is waiting or when history
  recovery needs you.
- Fixed encrypted feeds (voice deck chats and new encrypted text feeds)
  staying on "Preparing encrypted messaging…" forever: a freshly created
  encrypted group acknowledged a delivery before the server had recorded one,
  the server refused it, and setup stopped. Clicking a feed that never
  finished preparing now also tries again. Client-only fix.
- A voice deck's chat now takes the member list's place on the right instead
  of a toggled panel, and can be dragged wider than the member list. The
  calendar's selected day does the same.
- Edit Category: a category settings window (right-click a category, or its
  gear on hover) with the name on Overview, a Permissions page that is a
  placeholder until roles exist, and Delete. It replaces Rename Category.
- The channel icon and emoji picker has a search box and about 260 emojis
  that can be found by name or keyword.
- DJ: a shared listening room for servers, like plug.dj. The owner turns it
  on in Server Admin > DJ and it appears in the channel list. Everyone with
  the server open hears the same song at the same time without joining
  voice, at their own volume. Search for songs or paste YouTube, Spotify or
  SoundCloud links (matched the same way as the Synopti bot), like or dislike
  what is playing, vote to skip, and build server playlists, with an
  optional autoplay playlist for when the queue is empty. Songs play as
  320 kbps MP3s. Requires backend schema 15; the backend image now includes
  FFmpeg, yt-dlp and ytmusicapi.
- DJ: import a whole Spotify playlist (thousands of songs, not just the
  first 100) into the queue or a new server playlist, with progress, after
  the owner adds a Spotify Client ID in Server Admin > DJ. The songs per
  person limit has an on/off checkbox (off means no limit), and the queue
  holds up to 5,000 songs. When nothing
  is playing, the DJ tab shows the server's most popular songs to queue, and
  History has a "Queue again" button. A long run of songs with no match no
  longer stops the queue.
- DJ: Server Admin > DJ has a "Set up Spotify" guide that opens Spotify's
  developer dashboard, gives every value to copy, and finishes with "Log in
  with Spotify", which checks the app works before saving it. Signing in
  once covers every import until Yappa is closed. Client-only.
- DJ: the queue, playlists and history now sit under the player and search
  at every window size instead of in a right-hand column. Client-only.
- Server Updates now also replace the backend Dockerfile, so the DJ's music
  tools get installed by the in-app updater.
- Reordering the channel list is less fiddly: drop anywhere on a channel or
  category, the top half places it above and the bottom half below, with the
  insertion line drawn on that edge.
- Server owners can set the shortest display name allowed on their server,
  down to one character (Server Admin > Members; the default stays 2). User
  Settings > Profile shows the current server's rule, and one emoji counts as
  one character. Requires backend schema 14.
- Server updates from the client refuse to install a release older than the
  code the server already runs, restart the proxy after swapping the backend
  (the server stayed unreachable after the first update), and the Server
  Updates page explains connection problems in plain language at the top.
- Calendar events can use any colour from a colour wheel, and double-clicking
  a day starts a new event on it.
- The Server Admin heading divider now lines up with the page heading's.
- Shared files: the Total space and Largest file limits can each be typed in
  MB or GB.
- Calendar events can be colour coded, carry up to ten pictures or files, and
  have formatted details with bold, italics and links. Requires backend
  schema 11.
- Flipping calendar months now slides smoothly instead of flashing, and
  nearby months load ahead of time.
- Denser layout: shorter channel list rows, a tighter calendar, and the
  calendar header now lines up with the member list heading.
- Shared server files: the owner can turn on a "Files" area in Server
  Settings, Storage. It appears in the channel list, and members can browse
  folders, upload (button or drag and drop) and download files, and rename,
  move or delete their own. The owner sets who can see and upload, the total
  space and the largest file. Requires backend schema 12.
- Server owners can update the server's backend from Server Admin > Server
  Updates with one click, or turn on automatic updates. The server takes a
  backup first and puts the previous version back if the new one does not
  start. Needs the host updater installed once on the server
  (`server/backend-updater.sh install`) and this backend deployed by hand once.
- App Settings is easier to get around: five clearly labelled pages, each
  with a one-line hint in the sidebar, and it reopens on the last page used.
- New Updates page with an opt-in "Install updates automatically" switch,
  the running version, and a Check now button. Automatic installs wait until
  you leave a voice call.
- Custom accent colors use a color wheel, brightness slider and hex code
  instead of hue, saturation and lightness sliders, with a live preview.
- Yappa now ships with eleven free fonts. Pick one for the interface in App
  Settings, and a font for your own name and messages per server in User
  Settings; everyone on that server sees your choice. Requires backend
  schema 13. (Replaces the short-lived installed-font list.)
- User Settings redesigned to match App Settings: Profile, Fonts, Identity
  and Devices pages with a live preview of how others see you.
- Message text now follows the chosen interface font.
- Appearance fits on one screen without scrolling.
- Voice & audio and Screen share settings use plainer wording; Linux capture
  options moved under "Advanced Linux options".
- `/clear` slash command for server owners (count, today, week, all, optional
  `@name`), right-click Kick and Ban in the member list, and a working Bans
  page with Unban.
- Fixed new encrypted text feeds never initializing, and encrypted feeds that
  could not be deleted.
- Fixed `/clear` being sent as a message in ordinary feeds instead of running.
- Fixed voice calls failing with "Encryption failed" whenever the room key
  changed after joining (someone leaving or rejoining): the client waited for
  a frame-cryptor report that is only sent when the cryptor's state changes.
- Fixed the second person to join a voice deck timing out while
  "Establishing encryption", and the first person having no key for them.
- Another participant's undecryptable frames no longer stop this device from
  publishing; the room key is reinstalled for them instead.
- Leaving a voice deck notifies the server alongside local media teardown,
  and the server clears camera, screen share and speaking flags on leave.
- Media key slots now wrap inside the native 16-slot key ring.
- Redesigned call view: an even grid of participant tiles, with a spotlight
  plus strip when someone shares a screen or is clicked.
- Screen share and camera viewing: the spotlighted stream can be zoomed
  (wheel, pinch, buttons; 100–800%) and panned, the strip of other people
  can be hidden, and a full-screen view (button or double-click, Esc to
  leave) covers the window and puts it in OS full screen on Linux and
  Windows.
- Microphone voice gate with automatic (noise-following) and manual
  sensitivity, an unprocessed level meter, and a longer release.
- Slash command helper above the message box: lists available commands, shows
  the command's syntax with the current part highlighted, and completes
  commands, amounts and `@name` with Tab or Enter.
- Kick now removes the member from the member list until they sign in again,
  and a kicked or banned client returns to sign-in with the reason instead of
  showing the server as unreachable. Requires backend schema 8.
- Channel categories: the owner can create, rename, delete and reorder them
  from the channel list, and drag channels between them (or use Move to
  Category). Deleting a category keeps its channels. Categories collapse with
  a click. Existing servers get "Text Feeds" and "Voice Decks" categories so
  the list looks the same after the upgrade. Requires backend schema 9.
- Server apps live in the channel list: the calendar is now an entry there
  (placed like a channel, draggable into any category) and opens in the main
  area instead of a top-bar button and dialog.
- Every voice deck now has its own text chat. Open it with the Chat button in
  the call view; it sits beside the call, counts new messages while hidden,
  and is end-to-end encrypted like encrypted text feeds. Requires backend
  schema 10 (existing voice decks move into the encrypted boundary).

## Current pre-alpha prerelease

### v0.1.0-dev.20261209.1 — 2026-12-09

- Yappa looks for updates every twenty minutes and whenever you return to its
  window, so the update strip appears without restarting.
- Includes everything in `v0.1.0-dev.20261209`:

- Server calendar: an optional per-server calendar with a server time zone,
  role-based view and edit permissions, timed and all-day events, a month
  view, and realtime refresh. Requires backend schema 7.
- `server/update-in-place.sh` for one-command backend updates of an in-place
  Compose deployment.
- First release delivered through the in-app updater.
- Builds remain unsigned, unsupported, and not independently security
  reviewed.

See [GitHub Releases](https://github.com/CtrlAltForgot/Yappa/releases) for
assets, checksums, and exact revision notes.

## Superseded pretests

- `v0.1.0-dev.20261208`: first build with the in-app updater, automatic voice
  rejoin, the September fixes, and server dependency updates. Superseded.
- `v0.1.0-dev.20260802.3`: August Linux/Windows pretest after native media
  cryptography and Linux voice-setup stabilization; its Linux build could
  still overflow when joining voice over the LAN route. Superseded.

## Superseded August 2026 pretests

- `v0.1.0-dev.20260802.2`: packaged native crypto correction; superseded by `.3`.
- `v0.1.0-dev.20260802.1`: message-history compatibility correction; superseded.
- `v0.1.0-dev.20260802`: first limited Linux/Windows pretest; superseded.

These builds are retained for history and must remain prereleases.

## Legacy builds

- `chat_editing`: historical chat-editing test build.
- `release`: initial historical Windows and Nobara client build.

Legacy artifacts predate current security, encryption, packaging, and release
gates. They are not stable or current downloads.

[Project home](README.md) · [Release process](docs/maintainers/RELEASING.md)
