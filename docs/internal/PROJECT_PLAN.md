# Yappa Project Plan

## Purpose

Yappa consists of:

- A Flutter desktop client in `client/`.
- A Node.js, Express, Socket.IO, and SQLite backend in `server/`.
- A self-hosted LiveKit server for voice, camera, and screen sharing.
- A production-like home deployment on the owner's Unraid server.

This document is the operating guide for future Codex sessions. Read it before
changing client state, backend behavior, database models, realtime events, or
deployment configuration.

## Product Contract

Yappa is a privacy-first communication foundation that is:

- Fully open source.
- Free to use and self-host.
- Free of premium-only features, paid capability gates, advertising, and
  monetized surveillance.
- Designed so communities control their infrastructure and data.
- Honest about its security properties. Self-hosting is valuable, but it is
  not a substitute for transport encryption, end-to-end encryption, access
  control, safe key management, and independent review.

Security and privacy are release requirements, not optional polish. Do not
market or label Yappa as secure, private, or end-to-end encrypted until the
applicable acceptance criteria in `../security/SECURITY_PLAN.md` are implemented and verified.

## Product Experience Principle

Yappa should feel like one coherent social space rather than a collection of
modules, bots, commands, and configuration panels. Features should be
"melted together": navigation, permissions, identity, presence, notifications,
search, and visual language should connect naturally enough that people do not
need to learn a separate product for each capability.

This principle is part of product acceptance, not only visual polish:

- Prefer direct, discoverable interfaces over text commands or mandatory bots.
- Reuse server identity, roles, people, channels, presence, and notifications
  instead of creating parallel concepts for each feature.
- Let context flow between surfaces—for example, an event may open its related
  conversation or voice deck, and a music session may show the people already
  present—without surprising cross-posts or permission changes.
- Keep advanced administration available without making ordinary participation
  feel like configuration work.
- Apply one interaction and visual system across desktop platforms while
  respecting native accessibility, media, credential, and notification
  behavior.
- A feature is not complete merely because its backend and isolated screen
  work; its entry points, transitions, empty/error states, permissions, and
  relationship to the rest of Yappa must also feel intentional.

## Connection Experience

Yappa is competing with Discord and TeamSpeak, so joining and operating a
self-hosted server must not require users to understand DNS, TLS certificates,
reverse proxies, or WebRTC routing.

- The normal join credential is a public IP address with an optional port.
- Generated wildcard-DNS transport names are not part of Yappa's architecture.
  Public nodes use publicly trusted certificates for their literal IP address.
- A user-owned domain remains optional and should use a separate guided helper.
- The client must remember and verify server identity independently of a
  mutable network address.
- A client on the same LAN must reach its server even when the router lacks
  public-IP NAT loopback. LAN discovery/fallback must preserve identity
  verification and must never silently downgrade a public connection.
- HTTPS/WSS remains mandatory for public authentication, API, and signaling
  traffic. This transport protection is separate from media E2EE.
- Voice, camera, screen video, screen audio, and realtime media data must use
  client-controlled end-to-end encryption by default. The server/SFU must not
  possess the media decryption key, and there is no silent downgrade.
- One-command server startup must generate and persist everything needed;
  ordinary hosts should only start Yappa and forward the documented ports.

The repository contains no generated wildcard-DNS hostname handling in the
server, client, tests, or handoff documents. This is a pre-release reset rather
than an upgrade migration: nodes are saved and shared using their direct IP or
an explicitly configured user-owned domain.

As of 2026-07-24, entering a bare public IPv4 address connects directly over
trusted `https://PUBLIC_IP`; API, Socket.IO, and LiveKit signaling share TCP
443 by path. The server obtains and renews a six-day Let's Encrypt IP
certificate automatically. Default
LiveKit E2EE and automatic LAN fallback are implemented; native two-client
media validation, IP-change migration, and verified invite links remain active
work.
When the backend is reached through an explicitly entered private LAN address,
voice credentials return LiveKit's private signaling listener instead of the
configured public route. For saved public-IP nodes, signed LAN discovery and
certificate-preserving route selection now provide the automatic fallback
without changing the logical HTTPS/WSS origin.

The server now generates a persistent Ed25519 identity under its per-server
data root. Clients pin the public key on first contact and require a valid
signature over a fresh random challenge before sending a password, session
token, or session-rotation request. A changed key or server id disconnects the
realtime client, preserves the saved session locally, and displays an explicit
identity warning rather than treating the endpoint as the remembered server.
Automated client tests cover proof validation and changed-key rejection;
backend tests cover proof validation, restrictive private-key file permissions,
and identity persistence across restart. Existing saved nodes use a one-time
trust-on-first-use migration protected by their current transport; a future
verified invitation format should carry the identity key before first contact.
The backend identity implementation was deployed to Unraid on 2026-07-24 and
survived the schema/container restart. Real-client trust-on-first-use migration
verification remains pending.

Signed LAN discovery and certificate-preserving API/realtime fallback are
implemented locally. The server answers bounded UDP broadcasts on port `41200`
with its server id, public key, advertised public address, LAN TLS port, request
nonce, and an Ed25519 signature. A client accepts only private-address
responses matching its pinned identity and expected public address. Discovery
changes only the TCP dial target: HTTPS/WSS retains the original public
hostname, SNI, and normal certificate validation, so passwords and bearer
tokens are never sent through a plaintext LAN downgrade. The fallback route is
then rechecked using the fresh HTTP identity proof. Tests cover signed
discovery, wrong-address rejection, persistence, and backend response
verification. The same scoped secure-socket override is applied while LiveKit
prepares and connects its signaling session, so voice, camera, and screen
sharing retain the public LiveKit hostname and trusted certificate while
dialing the discovered LAN IP. Branding, legacy attachment, and encrypted
attachment multipart uploads now use the same scoped client transport rather
than opening a separate connection that bypasses the verified LAN route.
The 2026-09-29 Nobara voice retest exposed a recursion in the LiveKit LAN
override: its HTTP-client factory called `HttpClient` through that same
override. It now constructs a fresh direct client through the base override
implementation for each request, preserving the public TLS hostname and
certificate check. A focused regression test passes, and a local Linux call
stayed connected through signaling and the frame-encryption-ready event.
The KDE screen chooser and local share preview also worked. Remote media and
off-LAN routing remain unverified.
Automated client coverage proves encrypted uploads use the configured
transport and reject substituted server metadata. On the production LAN,
accessing the public hostname through the router failed, confirming that this
router lacks NAT loopback. Dialing the server's LAN address on port `8443`
while retaining the public hostname and certificate returned a healthy API
response with successful certificate validation. The original direct Docker
UDP publication accepted unicast traffic but dropped LAN broadcasts on the
production Unraid host. The distributable stack now uses a hardened,
unprivileged host-network discovery relay on UDP `41200`. It accepts only
bounded private IPv4 discovery requests, overwrites rather than trusts
forwarded source metadata, and relays them to the signing backend through
loopback-only UDP `41201`; it holds no identity key or user data. The raw
backend discovery socket is no longer directly published to the LAN.
Automated relay routing and deployment-hardening tests pass. The relay was
deployed to Unraid on 2026-07-24 and a workstation broadcast received the
correct signed response from the private LAN host. The real release client then
removed its saved plaintext private-LAN route and persisted the secure
public transport origin.
On 2026-12-17 a server restart left the production LAN client unable to kick
or join calls ("Connection refused" to the public IP) while chat kept working,
until Yappa was restarted. The session check after the restart cleared the LAN
route before probing the public address and cleared it again when the LAN
probe failed mid-restart, while the realtime socket kept its own LAN dialer and
reconnected. The client now probes the public address on a one-off direct
connection, drops the LAN route only after that probe succeeds, and keeps the
saved LAN route when every probe fails (discovery still replaces it if the
server moved).
On 2026-12-21 an off-LAN Windows client showed the server as unreachable while
the LAN client stayed connected; it later came back and the cause was not
recorded. The realtime socket is only opened after the session check passes, so
a check that failed at startup was never retried. A failed session check now
retries by itself after 2, 5, 10, 20 and then every 30 seconds while that server
stays selected (not after an identity or sign-in rejection), and the underlying
error of failed checks and lost realtime connections goes to `yappa-errors.log`.
Legacy saved nodes that still name the retired raw LAN backend on port `4100`
now use the signed response's advertised address to derive the secure public
origin before installing the LAN TLS dial override. The migration preserves
the pinned server id/key and remembered session; malformed or private
advertised routes still fail closed. Focused normalization, signature, and
route tests pass. Real-client route migration was verified against the
production Unraid node on 2026-07-24.

Session bearer tokens returned to clients are stored by the backend only as
prefixed SHA-256 digests. Existing raw-token database rows are migrated in
place after their next successful authentication. The client stores bearer
tokens and its YUID Ed25519 identity in the operating-system credential vault,
with write-before-delete migration from legacy plaintext preferences/files.
Sessions now have configurable absolute and idle expiry, rotate on restored
client startup, and can be listed and revoked from the signed-in devices panel.
Revocation, logout, and rotation also disconnect realtime sockets authenticated
by the affected session. This session hardening was deployed to Unraid and
verified on 2026-07-24 without exposing reusable token values. Windows secure
vault/runtime validation remains pending on Windows hardware.

Saved client sessions survive temporary server/network outages. The shell
retains cached server state and presents an in-place retry action; only an
explicit HTTP 401 or 403 response invalidates the local saved session.
Realtime Socket.IO reconnects remain automatic. Connection failure now marks
the selected server unreachable exactly once per outage, exposes the same
in-place retry, and tears down media-key coordination plus local capture
instead of retaining a stale encrypted-media epoch. A recovered socket clears
the warning without requiring the user to leave the server. Client lifecycle
coverage exercises repeated connection failure and intentional disposal.

As of 2026-12-08 a realtime outage no longer ends a call for good. When the
socket becomes unavailable, the client records the current voice deck and the
local mute/deafen state before the existing fail-closed teardown runs. After
realtime reconnects (including a manual retry for the same server) it performs
an ordinary fresh encrypted join of that deck, with up to three attempts, then
reapplies the remembered mute state; the microphone stays closed until that
has happened. Leaving, joining another deck, switching servers, signing out,
or closing the app cancels the pending rejoin. No key or media state is kept
across the outage. This is implemented in `AppState`; hosted Flutter analysis,
the existing client tests, and Linux and Windows packaging passed, but no test
exercises the rejoin and a real interrupted two-client call has not been tried.

The desktop client now has a one-click updater (2026-12-08). Linux and
Windows packaging writes `yappa-build.json` (version, commit, commit time)
into each package. `AppUpdateService` and `AppUpdateController` find a newer
GitHub release, download and verify the platform package, stage it beside the
install folder, and hand the swap to a small helper script that runs after
Yappa exits; `AppUpdateBanner` shows the offer above every screen. Development
builds without `yappa-build.json` never check. Release assets must keep the
`Yappa-<version>-linux-x64.tar.gz` / `-windows-x64.zip` names with `.sha256`
companions, and each release must target its exact build commit, or clients
will not see it. Never publish a release built from an older commit after a
newer one, because clients compare publication time. See
`docs/installation/CLIENT_INSTALLATION.md` and the supply-chain note in
`docs/security/SECURITY_PLAN.md`.

On 2026-12-10 the Voice & audio page was redesigned and moved to
`client/lib/features/settings/voice_audio_settings.dart` (layout only, no
audio processing change), the Screen share page moved to
`screen_share_settings.dart` and now has real options on every platform, and
screen sharing starts from a go-live dialog (see
`docs/platform/SCREEN_SHARING.md`).

App Settings was reorganized on 2026-12-09 into five pages (Appearance, Voice
& audio, Screen share, Updates, About) with one sidebar entry each; the
placeholder Plugins page was removed. User Settings uses the same frame
(`SettingsShell` in `client/lib/features/settings/settings_shell.dart`) with
Profile, Fonts, Identity and Devices pages. Server Admin
(`client/lib/features/admin/server_admin_dialog.dart`) uses that frame too
since 2026-12-09: `ServerAdminPage` lists its pages under three sidebar
groups, Server (Branding, Storage, Server Updates), People (Members, Roles,
Bans) and Apps (Calendar, DJ); a new page is one enum value plus one case in
`_buildPage`. The scaffold-only pages (Emojis, Stickers, Soundboard, Invites,
Access) were removed, and Roles (`roles_admin_section.dart`) is a reserved
slot for the roles and permissions work. The Updates page exposes an opt-in
"Install updates automatically" switch (local `SharedPreferences` key
`yappa_auto_update`, default off). When it is on, `AppUpdateController`
installs a found release by itself unless `isBusy` reports a joined voice
call, in which case the banner stays up and the controller looks again every
30 seconds, so the install follows the end of the call. Release checks run
every 5 minutes on a timer whether or not the window is focused (and when
returning to the window), so a backgrounded Yappa updates too. Before an
update restart the client calls `prepareRestart` on the `yappa/window`
channel. The Linux runner (`client/linux/runner/window_state.cc`) keeps the
window's size, position (X11 only; Wayland gives applications no position)
and maximized state in `$XDG_CONFIG_HOME/yappa/window-state.ini` on every run,
and `prepareRestart` adds a note, honoured for ten minutes and for one start,
that the window was minimized and/or unfocused, so the new build starts
minimized or without taking focus. Wayland does not report minimization, so
the runner infers it from the compositor no longer delivering frames
(verified on weston and X11/openbox; not yet on KWin). The Windows runner
(`client/windows/runner/window_state.cpp`) does the same with the window
placement in `%APPDATA%\Yappa\window-state.ini`; it compiles with MSVC in
CI (2026-12-10) but has not been run on Windows yet.

Position on KDE Plasma Wayland (2026-12-10): Wayland has no protocol for an
application to read or set its window position, so on KDE Wayland sessions
only (`XDG_CURRENT_DESKTOP` contains KDE) `window_state.cc` loads a temporary
KWin script over D-Bus (`org.kde.KWin /Scripting loadScript`, plugin name
`yappa-window-restore`). The script matches Yappa's window by process id,
moves it to the saved position (a maximized window is sent to the saved
screen and placed when it is first restored), and reports every finished
move back to the app with `callDBus` to `/com/yappa/WindowState`
`com.yappa.WindowState.Report(x, y)` on the app's unique bus name. Nothing is
installed: the script file lives in `$XDG_RUNTIME_DIR` only until KWin has
read it, a previous copy is unloaded before each load, and a saved position
that is no longer on any screen is ignored. `YAPPA_DEBUG_WINDOW=1` makes the
script print to the KWin log. Alternatives rejected: forcing XWayland (loses
native Wayland frame pacing and screen-share path), persistent KWin window
rules (edits the user's KWin config), xdg session restore (not available in
released compositors). Verified with a local release build against headless
KWin 5.27 with two outputs (plain, maximized, after kill, after normal
close). The Plasma 6 script API paths are written from documentation and not
yet run on KWin 6; on Plasma 5, unloading another script while Yappa starts
can make that one start skip the restore. GNOME and other Wayland desktops
are unchanged.

Yappa draws its own title bar (`client/lib/app/window_title_bar.dart`, state
and requests in `client/lib/data/window_chrome.dart`) above every screen from
the `MaterialApp` builder. The runners remove the system title bar and answer
`getChromeState`, `startDrag`, `startResize`, `showWindowMenu`, `minimize`,
`toggleMaximize` and `close` on `yappa/window`, and call `chromeStateChanged`
back when the window is maximized, made full screen or activated. Linux
(`client/linux/runner/window_chrome.cc`) gives the GTK window a hidden title
bar widget so GTK keeps drawing the shadow and resize borders itself on both
X11 and Wayland, and hands the last mouse press to the window manager for
moves; because the release then never reaches Flutter, the runner feeds
Flutter a synthetic release so the next click is not swallowed. Verified in a
local release build on X11/openbox and on Wayland/weston (drag, first click
after a drag, double-click maximize, minimize, close, position restore); not
yet on KWin. Windows answers `WM_NCCALCSIZE` so the client area covers the
title bar while the left, right and bottom resize borders, snapping and the
shadow stay; the top edge is offered by the Dart bar through `startResize`.
The Windows 11 snap-layout flyout on the maximize button is not available.
The Windows side is cross-compile checked only. `YAPPA_SYSTEM_TITLE_BAR=1`
keeps the system title bar on either platform. On the main screen
the title bar is also the app's top bar: `app.dart` passes
`ShellBarControls` (`client/lib/features/shell/shell_bar_controls.dart`:
logo, profile chip, Settings, Admin Panel) as the bar's `leading`, the bar
grows from 32 to 46 px, and `ShellScreen` hides its own 68 px `_TopFrameBar`
and fills in `ShellBarActions` so the buttons open its dialogs. Because the
bar lives above the Navigator, a `NavigatorObserver` in `app.dart` makes the
controls ignore clicks while any route is open over the first screen and dims
them under dialogs. Living above the Navigator also means the bar is outside
the Navigator's Overlay, so `_withBackdrop` wraps the whole window in
`WindowOverlay` (`Overlay.wrap`). Without it, a `Tooltip` in the bar (the
status button's, v0.1.0-dev.20261215.3) threw "No Overlay widget found" and
release builds drew the translucent grey `ErrorWidget` across the title bar
right of the profile chip; `window_title_bar_test.dart` covers a tooltip in
the bar. Without a custom title bar (macOS, tests) `_TopFrameBar`
is shown as before. The open app tab is stored as `yappa_selected_app`
next to the already-remembered server and channel. A failed install is not retried for the
same tag. `AppUpdateScope` exposes the controller to dialogs. Appearance uses
an HSV color wheel, brightness slider and hex field for the custom accent
(still stored as `yappa_custom_accent_hex`).

Fonts (2026-12-09): the client bundles eleven SIL OFL fonts
(`client/assets/fonts`, catalog in `client/lib/app/yappa_fonts.dart`). The
installed-system-font picker from the same day was removed because listing
and previewing hundreds of system fonts was slow. The interface font is local
device state (`yappa_interface_font`, display fonts excluded; old Serif and
Monospace choices migrate to Lora and JetBrains Mono). Each member's name font
and message font are shared/server state, per server: `users.name_font` and
`users.message_font` (schema 13), set through `PATCH /api/users/me`
(`nameFont`, `messageFont`, validated against `server/src/profile-fonts.js`),
serialized on every user/member payload and propagated by the existing
`presence:update` broadcast. Their name in chat and the member list and their
message text use that font for every reader, overriding the reader's
interface font. A client test keeps the client and server id lists equal.
Schema 13 is not yet deployed to Unraid; until it is, choosing a font reports
that the server needs a newer backend.

Server name font (2026-12-10): a server can show its own name in a bundled
font. It is shared server state inside `server_config.branding_json` as
`branding.font` (no schema change), set through `PATCH /api/admin/server`
(`manageServer` permission; validated against `BRANDING_FONT_IDS` in
`server/src/profile-fonts.js`; a request without the key keeps the stored
font, null clears it), serialized as `server.branding.font` and propagated
by the existing `server:update` broadcast. `BRANDING_FONT_IDS` is every
profile font plus four display faces offered for server names only
(`brandOnly` in the client catalog): UnifrakturMaguntia, Pirata One, Grenze
Gotisch and Cinzel, fifteen bundled fonts in all. The client
(`ChatServer.brandFont`, `YappaFonts.brandStyle`) draws the name in it in
the channel list header, the title bar, the saved-server list and the
Branding preview; fonts without a Bold file are drawn at regular weight.
The picker is "Name font" in Server Admin > Branding and reports when the
server is too old to keep the choice. Not yet deployed to Unraid.

Profile pictures (2026-12-10): pictures are files, not database values.
`POST /api/users/me/avatar` (multipart field `file`, limit `AVATAR_MAX_BYTES`,
default 20 MB) accepts PNG, JPEG, GIF and WebP judged by the file's own
leading bytes, stores it under `<data>/<serverId>/avatars/` with a new
unguessable name, and sets `users.avatar_url` to
`/uploads/<serverId>/avatars/<name>`, served without sign-in and cacheable
for good. The previous file is deleted on replace or removal. Before this the
client sent a base64 data URI inside `PATCH /api/users/me`, which the 256 KB
JSON body limit rejected with "The request body exceeds this server limit."
for anything over about 190 KB, and every member list carried every picture.
No schema change: on start the server moves existing inline pictures out to
files (`server/src/avatars.js`) and deletes files no account points at.
`PATCH /api/users/me` still takes a data URI from older clients (stored as a
file) and refuses any `/uploads/` path other than the caller's current one.
The client resolves the relative path against the owning server, keeps each
picture in memory once and on disk between runs
(`client/lib/data/stored_avatar_cache.dart`, 400 MB cap), and animates GIFs
up to the upload limit. Caddy sets no request size limit. Voice call tiles
without video are filled with a gradient of two colors taken from the
person's picture (`client/lib/shared/avatar_palette.dart`). Not yet verified
against the Unraid server or with a real 20 MB GIF on a slow connection;
clients older than this release show initials for pictures uploaded after
the server update.

Display name length (2026-12-09): the shortest allowed display name is shared
server state, `server_settings.display_name_min_length` (schema 14, 1-32,
default 2). The owner sets it with `PATCH /api/server/settings`
(`displayNameMinLength`) from Server Admin > Members. Because the settings
endpoint is owner-only, the rule is also public on the server object
(`displayNameMinLength`, `displayNameMaxLength` in `/api/server`, the session
bundle and `server:update`). `PATCH /api/users/me` enforces it, counting code
points so one emoji is one character; raising it leaves existing names alone.
The client validates against the selected server and shows the rule in User
Settings > Profile; older servers report nothing and keep 2-32.

Pretests are now published by pushing a `v*-dev.*` tag after the manual Linux
and Windows build workflows succeed on that commit; see
`docs/maintainers/RELEASING.md`. The `claude/discord-ready` work (the
September local changes, server dependency updates, the optional
`ACCOUNT_REGISTRATION=closed` sign-up lock, and voice rejoin) was merged to
`main` on 2026-12-08. The December backend changes are not deployed to Unraid;
the deployed server is still the 2026-09-29 upgrade.

The backend applies defensive HTTP headers, a configurable JSON body limit,
and in-memory per-address rate limits to sign-in and YUID challenge endpoints.
Browser CORS origins accept a comma-separated allowlist; wildcard mode remains
available only for intentional development/legacy configuration. Direct Node
startup with no CORS variable also defaults to native-only access.
Direct Node startup now binds `127.0.0.1` rather than every host interface.
Compose explicitly selects the private container interface while keeping the
published backend port host-loopback-only for Caddy. The startup helper
migrates older overrides to loopback and responses omit Express identification.
This hardening was deployed to Unraid on 2026-07-23 with native-only CORS.
Production verification confirmed HTTP 200 without a browser origin, HTTP 403
for an unconfigured origin, HTTP 413 for oversized JSON, the expected security
headers, and rate-limit headers on the YUID challenge endpoint.

Authenticated abuse controls are also implemented locally for message
mutations, uploads, link-preview fetches, voice-token issuance, account/device
changes, administrative mutations, attachment downloads, realtime connection
attempts, voice control events, legacy signaling, and media-key envelopes.
Legacy and encrypted attachment size ceilings are enforced while multipart
data is streaming rather than after the request has already been written.
Integration coverage proves oversized uploads receive HTTP 413 and create
neither a database row nor a leftover file.
Authenticated HTTP/realtime event budgets are account-scoped so people behind
one shared public IP do not consume each other's normal usage; pre-auth
connection and signed-download budgets remain address-scoped. Categories have
separate configurable budgets, bounded stale-entry cleanup, HTTP 429 rate
metadata, and structured realtime errors. Integration coverage proves account
isolation, category isolation, HTTP exhaustion, realtime-event exhaustion, and
realtime-handshake exhaustion. These controls and streaming upload limits were
deployed to Unraid on 2026-07-24; deliberate production limit exhaustion and
longer observation remain pending.

New account passwords use configurable bcrypt cost 12 with a 10-character
minimum. Existing bcrypt hashes are upgraded transparently after a successful
login, so older users are not forced through a destructive password reset.
Argon2id remains a future reviewed migration.

The backend security test command now launches disposable multi-user servers
and exercises HTTP and raw Socket.IO authorization boundaries. Public
pre-login responses are limited to branding/server identity, protected
resource routes require a session, owner-only mutations reject members,
cross-account session/message actions fail, invalid realtime authentication is
rejected, and bans invalidate active sessions.

Authentication abuse protection combines per-address request ceilings with a
bounded, account-aware exponential backoff for incorrect passwords. Defaults
allow three failures before delays grow from one to 30 seconds; successful
login clears the account state and stale entries expire. Regression tests cover
lock activation, `Retry-After`, expiry, and success reset without introducing
a permanent account lockout.

Operational logs are minimized and covered by automated leak tests. Server
request and realtime failures use stable public messages rather than returning
raw dependency exceptions; logs retain only bounded sanitized error codes.
The regression suite rejects direct backend `error.message` use. Unexpected
request errors expose only sanitized codes plus random incident ids, file
cleanup does not print private paths, startup omits database/data locations
and server identity, and authentication events omit account names. Static
scanning and runtime sentinels guard passwords, bearer tokens, private keys,
signatures, and message content. Security-sensitive numeric environment values
are bounded safe integers; malformed rate limits, authentication/password
policy, session lifetimes, attachment-grant lifetimes, or ports now refuse
startup with a generic diagnostic instead of silently disabling a control.
Configured attachment-signing and LiveKit API secrets also require at least
32 bytes; weak values fail closed without being copied into diagnostics.

Repository and CI security gates are now implemented locally. The backend
suite scans tracked and unignored files for production environment/database/key
artifacts and common private-key/token formats. GitHub Actions uses read-only
permissions, full-SHA action pins, locked dependency installation, production
npm auditing, backend security tests, Flutter analysis, and Flutter tests.
Desktop packaging is manual-only while Yappa is pre-release, labels artifacts
as `0.1.0-dev` development builds, pins Flutter 3.44.7, and validates before
packaging. The Flutter package version is likewise `0.1.0+1` so local metadata
does not imply that the security release gate has been met.
GitHub run history confirms that an older 2026-03-24 revision packaged Linux,
Windows, and macOS successfully. It predates the current security workflow and
cryptographic implementation, so hosted execution of the current gates,
artifact signing, provenance, and release-policy enforcement remain
unverified.

The distributable startup path no longer includes a tracked LiveKit
configuration with shared development credentials. It creates `.env` and
`livekit.yaml` under a private umask, enforces mode `0600`, never synthesizes
wildcard-DNS transport hostnames, and prints router rules as explicit
external-to-internal mappings. Automated deployment-safety checks
guard those properties and the loopback-only raw backend defaults. Unraid
deployment on 2026-07-24 confirmed `.env`/LiveKit mode `0600`, data mode `0700`
owned by UID/GID `1000`, and a LAN-inaccessible raw application port.

The distributable Compose stack is hardened locally at the container boundary.
The Node runtime image uses `npm ci --omit=dev`, contains only production
dependencies and `src/`, runs as UID/GID `1000:1000`, and has an internal
health check. The build context excludes `.env`, generated LiveKit
configuration, databases/data, backups, tests, and host dependencies. Node,
Caddy, and LiveKit have read-only roots, bounded hardened temporary mounts,
all default capabilities dropped, `no-new-privileges`, and init reaping;
only the two services that intentionally bind low ports receive
`NET_BIND_SERVICE`. Compose rendering and deployment regression checks pass.
The production image was built and started on Unraid on 2026-07-24. Runtime
inspection confirmed a healthy unprivileged Node process, read-only roots,
dropped capabilities, `no-new-privileges`, preserved users/messages, schema
version `3`, and clean startup logs.

Encrypted operational backups are implemented locally through
`server/backup-yappa.sh`. The command briefly pauses the backend for a
consistent SQLite/filesystem snapshot and streams `.env` plus `data/` directly
to passphrase-authenticated `age` encryption with no plaintext archive.
Overwrite refusal, partial-file cleanup, backend restart trapping, recovery
inspection, and the minimal restore set are documented. An isolated
orchestration integration test verifies successful archive contents and mode,
overwrite refusal, cleanup after an encryption failure, and backend
pause/resume behavior. It substitutes the encryption executable and therefore
does not replace a real `age` restore drill.
The bundled isolated restore verifier was deployed to Unraid on 2026-07-24
with mode `0700`. Local orchestration tests prove backup, decrypt-stream
restore, SQLite integrity validation, required identity/config checks, and
cleanup. The checksum-verified upstream `age` v1.3.1 binary is installed
persistently beside the production scripts. A real passphrase-encrypted
production backup and isolated restore verification passed on 2026-07-24:
SQLite integrity was valid at schema `3`, one user and ten legacy messages
were present, the required server identity/configuration passed validation,
and the isolated restored copy was removed. The resulting encrypted file is
mode `0600`, no partial output remained, and the backend automatically resumed
healthy under UID/GID `1000:1000`, a read-only root, and
`no-new-privileges`.

Database initialization now journals schema version `4` and runs base-schema
creation, additive migration, seed/config initialization, and version recording
inside one SQLite transaction. A failed migration leaves the pre-upgrade
schema/data intact, and a binary refuses to mutate or open a database with a
newer schema version. Tests cover legacy preservation, successful journaling,
future-version refusal without mutation, and full DDL rollback after an
injected migration failure. `server/MIGRATIONS.md` defines the forward-only
contract: rollback means restoring the matching encrypted pre-upgrade `.env`
and `data/` together, never opening an upgraded database with an older image.
Version 2 adds crash-safe MLS delivery operation ids without rewriting
existing version-1 wire rows. Version 3 adds the authenticated MLS device
credential directory and backfills verified historical bindings without
restoring consumed KeyPackage wire bytes. Version 4 removes all implicit
ordinary/encrypted chat-attachment expiry, resets retention to indefinite, and
rejects timed deletion until a visible prospective policy exists.
Previous-version fixtures verify
preservation and the new boundaries. Startup migration failures emit only a
sanitized reason code rather than a
stack trace, SQL statement, or database path; runtime log tests cover the
future-schema refusal path.
Schema versions 2 and 3 were deployed to Unraid on 2026-07-24 after verified
encrypted pre-upgrade backups. Production preserved one user, ten legacy
messages, and zero pre-activation MLS rows. The operation-id index, credential
directory, healthy loopback endpoint, unprivileged user, read-only root
filesystem, and `no-new-privileges` were verified. The subsequent real
schema-3 encrypted backup and isolated restore drill passed as recorded above.

The backend dependency lockfile was refreshed on 2026-07-23 to resolve all
nine npm audit findings through compatible Express, Multer, Socket.IO,
Engine.IO, WebSocket, and parser updates. The local post-fix audit reported
zero known vulnerabilities and the temporary-backend regression checks passed.
The lockfile was deployed to Unraid on 2026-07-23. The production image install
and a separate in-container audit both reported zero known vulnerabilities;
the API, CORS/security headers, hashed-session state, and post-restart client
session activity were verified.

Message attachments use short-lived, account-bound signed download URLs rather
than public static storage paths. Grants are validated against expiry,
signature, the current account/ban state, the attachment record, its channel,
and the server attachment root. Server branding remains publicly readable for
pre-login node rendering. This was deployed to Unraid on 2026-07-23 with a
production-only persistent signing secret. Verification against an existing
PNG confirmed full and ranged signed reads, rejection of guessed/tampered
grants, and removal of its former static path.

The desktop client requires HTTPS for public connections, including restored
saved sessions, while retaining HTTP support for explicit loopback/private-LAN
and development hosts. A bare public IPv4 join address is translated internally
to the server's literal trusted HTTPS IP origin. Realtime Socket.IO and
LiveKit signaling use the same normalized secure origin.

The distributable server Compose stack includes a pinned Caddy reverse proxy.
Fresh installs generate their application and LiveKit secrets locally, keep
the raw backend bound to host loopback, detect the public IPv4 address, and
configure automatically managed public HTTPS/WSS without DNS. Caddy requests
Let's Encrypt's short-lived profile for the literal public IP, renews it from
persistent state, and serves it as the default certificate for IP clients that
omit SNI. A separate script configures one optional user-owned domain, while
`--lan` retains private-network-only setup.
Certificate state persists in a Docker volume. Direct WebRTC UDP, ICE/TCP, and
authenticated embedded TURN/UDP on UDP `443` are included. Caddy relinquishes
HTTP/3's UDP `443` host mapping for that fallback. TURN/TLS on TCP `443`
remains a documented release-readiness gap because it cannot independently
terminate alongside Caddy on the same single-IP socket. An isolated run of the
exact pinned LiveKit `v1.13.4` image accepted the generated configuration and
started its embedded TURN/UDP listener; the hardened stack is deployed on
Unraid, while off-LAN relay verification remains pending.
The automatic-IP and custom-domain installer scripts were deployed to Unraid
on 2026-07-23 without changing its existing LAN addresses. Remote shell syntax,
Compose rendering, executable permissions, and direct/proxied health checks
passed. After router forwarding was configured, Let's Encrypt independently
reached the deployment and issued trusted certificates. On 2026-07-24 the
deployment migrated to a direct-IP certificate with `70.112.26.136` as its
critical SAN; API returned HTTP 200 and the shared LiveKit `/rtc` route
returned HTTP 401 for an intentionally invalid token, proving routing reached
LiveKit. Public TLS
termination is therefore verified; full off-LAN client and media testing
remains outstanding.

Client OS-backed secret storage was implemented and Linux/KDE migration was
verified on 2026-07-24. Session tokens and the YUID private identity are held
through the platform secure-storage plugin; legacy plaintext entries are
removed only after successful secure writes. A second client start restored
from the keyring with the legacy YUID file and secret preference keys absent.
Linux requires `libsecret` plus an active Secret Service provider such as
KWallet or GNOME Keyring. Windows build/runtime validation remains outstanding.

## Definition of Done

A feature is not complete merely because the Flutter UI appears to work.

For every user-facing value, first classify it as either:

1. **Shared/server state** — other users should see it, it should survive
   reinstalling the client, or it should follow the account to another device.
2. **Local device state** — it only makes sense on the current machine.

Shared/server state is complete only when all applicable layers are updated:

1. Flutter UI input and validation.
2. Flutter model serialization/deserialization.
3. `ApiClient` request and response handling.
4. `AppState` mutation, cache refresh, and error handling.
5. Express route authorization and validation.
6. SQLite schema plus a migration for existing installations.
7. Backend serializers used by HTTP and Socket.IO.
8. Realtime broadcast so other connected clients update immediately.
9. Refresh/reconnect behavior proving the value was persisted.
10. Backend deployment to Unraid and post-deployment verification.

Do not keep a shared customization only in a widget-local map or Flutter
preferences. Optimistic local updates are allowed, but the server remains the
source of truth.

## State Ownership Rules

The following are shared/server state:

- User display name and avatar.
- Server name, description, accent, icon, and banner.
- Channels, channel names, channel types, ordering, and channel glyphs.
- Messages, edits, deletions, and attachments.
- Server media/storage policy.
- Membership, roles, permissions, bans, invites, and access rules when those
  features become functional.
- Any future emoji, sticker, soundboard, or role customization intended to be
  visible to other users.
- Live voice presence and media state while connected.
- Files intentionally hosted in a server file library, including metadata,
  folder organization, permissions, quotas, retention, and audit ownership.

The following are normally local device state:

- Theme and font selection.
- Audio input/output device selection.
- Microphone processing preferences.
- Per-user playback volume.
- Linux capture backend selection.
- Screen-share quality ceiling.
- Window layout and transient UI state.

A member's chosen status (Online, Away, Do Not Disturb, Invisible) and their
server/channel mute and persistent-notification settings are shared state
since schema 22 (2026-12-15): stored per member on each server and pushed to
all of their devices with `me:preferences`. Whether desktop notifications
are on and whether automatic Away is on stay local device state. Details:
`docs/internal/PRESENCE_AND_NOTIFICATIONS.md`.

When uncertain, ask: “Would the user expect this to still exist after signing
in on another computer?” If yes, implement it as shared/server state.

## Client/Backend Change Checklist

For every client change involving a save, create, edit, delete, upload, picker,
toggle, or customization:

- Search for the UI callback.
- Trace it into `AppState`.
- Trace the `ApiClient` method and HTTP or Socket.IO operation.
- Confirm the server route/event exists and checks authorization.
- Confirm the database stores every field.
- Confirm old databases receive a non-destructive migration.
- Confirm server responses include the field.
- Confirm `server:hello`, `server:update`, presence, or the relevant message
  event includes the updated state.
- Confirm a second client receives the update without restarting.
- Confirm reconnecting or rebuilding the client retains the change.

Placeholders must clearly say they are placeholders. Do not present a success
message for a change that was only applied in memory.

## Backend Validation

Before deployment, run the applicable checks:

```bash
cd client
flutter analyze
flutter build linux --debug --no-pub
```

```bash
cd server
node --check src/server.js
node --check src/db.js
```

Also run:

```bash
git diff --check
```

When dependencies are installed, start the stack against temporary data or use
Docker and exercise changed routes. For persistence changes, verify:

- A fresh database.
- Migration from an existing database.
- Read-after-write.
- Realtime propagation where applicable.
- Authorization failure for non-owners or unrelated users.

Never use the production database as an experiment fixture.

## Unraid Deployment

Current LAN host:

```text
PRIVATE_LAN_IP
```

Deployment directory:

```text
/mnt/user/appdata/yappa
```

Containers:

```text
newchat-node
yappa-livekit
yappa-proxy
```

Endpoints and media ports:

```text
Backend HTTP / Socket.IO:  http://PRIVATE_LAN_IP:4100
Caddy LAN API proxy:       http://PRIVATE_LAN_IP:8088
LiveKit signaling:         ws://PRIVATE_LAN_IP:7880
Caddy LAN voice proxy:     ws://PRIVATE_LAN_IP:7882
LiveKit ICE/TCP:           PRIVATE_LAN_IP:7881
LiveKit ICE/UDP:           PRIVATE_LAN_IP:50000-50100
```

Persistent state lives under:

```text
/mnt/user/appdata/yappa/data
```

Production secrets live only in:

```text
/mnt/user/appdata/yappa/.env
/mnt/user/appdata/yappa/livekit.yaml
```

Never copy those files back into the repository or print their secret values.

## Future Codex SSH Access

Do not store a permanent root password or private key in this repository.

For a deployment session:

1. Attempt a read-only SSH connection to `root@PRIVATE_LAN_IP`.
2. If no approved key exists, create a temporary Ed25519 key under `/tmp`.
3. Show only the `.pub` value to the user.
4. Ask the user to append that public key to
   `/root/.ssh/authorized_keys` through the Unraid terminal.
5. Use the temporary private key only for the current deployment.
6. Inspect the existing deployment before writing anything.
7. Preserve `/mnt/user/appdata/yappa/data`, `.env`, and `livekit.yaml`.
8. After verification, remove the exact temporary public-key line from
   `authorized_keys`.
9. Delete the temporary private key and deployment archive.

Never request that the user paste their Unraid root password into chat.

## Deployment Rule

Whenever a completed change affects any of the following, deploy it to Unraid
in the same task:

- `server/src/**`
- `server/package.json` or `server/package-lock.json`
- `server/Dockerfile`
- `server/docker-compose.yml`
- `server/start-yappa.sh`
- LiveKit configuration or backend environment requirements
- Client behavior that requires a new or changed backend contract

The exception is when the user explicitly asks for local-only work, asks not to
deploy, or SSH/deployment access is unavailable. In that case, report clearly
that the repository is ahead of the deployed server.

### Safe update procedure

For a backend-code-only change (`server/src/**`, `package.json`,
`package-lock.json`), the owner can run `server/update-in-place.sh` on the
Unraid host itself, with no SSH access from a workstation:

```bash
curl -fsSL https://raw.githubusercontent.com/CtrlAltForgot/Yappa/main/server/update-in-place.sh | bash
```

It downloads the requested revision, builds the new image while the current
backend keeps running, stops the backend, copies `data/` and the previous code
to `/mnt/user/appdata/yappa-update-backups/<timestamp>`, starts the new
backend, and restores the previous code and data if the container does not
become healthy. It never changes `.env`, `docker-compose.yml` or `Caddyfile`;
changes to those still need the manual procedure below. Since 2026-12-15 it
rebuilds `livekit.yaml` from `.env` with the release's `livekit-config.sh`
and keeps the new file only if LiveKit stays up (see BACKEND_UPDATES.md). Added 2026-12-08 and exercised only against a simulated
deployment with a stand-in Docker command (success, build failure, unhealthy
rollback, already-current); it has not yet been run on the Unraid host.

Since 2026-12-09 the owner can also trigger that update from the client
(Server Admin > Server Updates) or turn on automatic updates, once the host
helper is installed with
`curl -fsSL https://raw.githubusercontent.com/CtrlAltForgot/Yappa/main/server/backend-updater.sh | bash -s -- install`.
The backend container stays unprivileged: it writes a request file into
`data/`, and the root helper run from cron resolves and verifies the newest
GitHub release itself, runs `update-in-place.sh`, and reports progress through
`data/backend-update-status.json`. Details and security notes:
[BACKEND_UPDATES.md](../maintainers/BACKEND_UPDATES.md). The owner installed both on Unraid on
2026-12-09. The first client-triggered update tried an older release over
newer hand-installed code, rolled back correctly, and left the proxy unable to
resolve the backend until `docker restart yappa-proxy`; the safeguards for both
are described in BACKEND_UPDATES.md.

1. Inspect container status and the current deployment.
2. Back up material data before a risky migration:

   ```bash
   cd /mnt/user/appdata/yappa
   cp -a data "data.backup-$(date +%Y%m%d-%H%M%S)"
   ```

3. Transfer only required source/config templates. Never overwrite production
   `.env`, `livekit.yaml`, or `data/` with repository copies (`livekit.yaml`
   is regenerated from `.env` by `livekit-config.sh`).
4. Rebuild and recreate:

   ```bash
   cd /mnt/user/appdata/yappa
   docker compose up -d --build
   ```

5. Verify both containers remain healthy:

   ```bash
   docker compose ps
   docker logs --tail 100 newchat-node
   docker logs --tail 100 yappa-livekit
   ```

6. Verify LAN endpoints:

   ```bash
   curl --fail http://127.0.0.1:4100/health
   curl --fail http://127.0.0.1:7880
   ```

7. For changed API behavior, perform an authenticated smoke test or test it
   from two Yappa clients.
8. Confirm the database and uploads still exist after container recreation.
9. If verification fails, inspect logs and restore the backup rather than
   deleting or resetting production data.

## Current Deployment Notes

- LiveKit is pinned to `v1.13.4`.
- LiveKit uses UDP range `50000-50100` by default. `LIVEKIT_UDP_PORT` in
  `.env` switches to one UDP mux port (2026-12-11, for the owner's router,
  which cannot forward ranges; the range had never been forwarded, so remote
  members fell back to ICE/TCP and stuttered). An earlier single-port attempt
  failed on this Unraid host for an unrecorded reason. On 2026-12-15
  `yappa-livekit` was found restart-looping every minute on
  `listen udp <LAN IP>:7885: bind: address already in use`, so every call
  join failed with an empty `ConnectException` (Caddy answered LiveKit's
  token check with no body). Cause: with `udp_port` LiveKit binds the port
  once per address on every interface without skipping repeats, and
  Unraid's `shim-br0` (host access to custom networks) carries `br0`'s
  address, so LiveKit's second bind hit its first. `start-yappa.sh` now
  writes `rtc.interfaces.includes` with the interface that holds the LAN
  address (override: `LIVEKIT_RTC_INTERFACE`), and refuses a media port
  equal to `LIVEKIT_TURN_UDP_PORT`. The owner applied the interface filter by
  hand on 2026-12-15. The generator now lives in `livekit-config.sh` and the
  backend updater runs it too, so later LiveKit configuration fixes arrive
  through Server Updates.
- LiveKit binds to `0.0.0.0` and advertises the private LAN address for LAN use.
- The Unraid deployment has working public TLS certificates for its internal
  IP-derived API and LiveKit transport names. Direct LAN HTTP/WS listeners
  remain available for local compatibility.
- Caddy `2.11.4` uses Unraid-safe internal host mappings because the Unraid
  management interface owns host ports 80 and 443; router ports 80 and 443 are
  forwarded to the selected Caddy mappings.
- Public off-LAN client/media, TURN/UDP `443`, and NAT-loopback-safe fallback
  validation, TURN/TLS planning, and security review remain outstanding. See
  `server/DEPLOYMENT.md`.
- Dependency audit findings must be reviewed before public exposure.
- On 2026-07-23, the deployed Node backend was updated so partial
  `voice:state` patches preserve unspecified flags. Previously a speaking,
  mute, or camera update could accidentally reset `screenShareEnabled`.
- The client currently uses a local `flutter_webrtc` 1.5.2 fork under
  `client/packages/flutter_webrtc_yappa`, selected with a dependency override.
  LiveKit client `2.9.0-dev.0` is required because older LiveKit client
  releases pin `flutter_webrtc` 1.3.0.
- Text-channel composers support pasting clipboard images and copied image
  files on desktop. Clipboard data is copied to a temporary file, uploaded
  through the existing authenticated attachment API, displayed as a pending
  attachment, and deleted locally after upload. Plain-text paste behavior is
  preserved. This uses `pasteboard`; `super_clipboard` 0.9.x cannot currently
  coexist with LiveKit's `device_info_plus` 12 constraint.
- Link cards use server-fetched metadata to provide a title, short description,
  favicon, and available preview image. YouTube, TikTok, and Vimeo links expose
  an allowlisted inline player in the desktop client. The third-party player
  is not loaded until the user presses Play, it cannot request camera or
  microphone permission, top-level navigation is restricted to the selected
  provider, and provider-specific aspect ratios keep portrait TikTok media
  vertical. The preview fetcher resolves and pins public DNS targets,
  revalidates redirects, limits response size/time, and rejects loopback,
  private, link-local, and cloud-metadata targets. Linux builds require the
  `webkit2gtk-4.1` development package (`webkit2gtk4.1-devel` on the current
  Nobara host); Windows uses the WebView2 runtime. The Nobara package and its
  development dependencies were installed through the authenticated system
  package manager on 2026-07-24. The current Linux debug and release bundles
  then built successfully, and the release binary launched. Bundle inspection
  confirmed the native MLS, LiveKit/WebRTC, secure-storage, and WebKit plugins;
  its linked dependencies resolved on the validation host.
  After the encrypted caption and private-preview changes, the release bundle
  was rebuilt again from the current worktree. Recursive `ldd` inspection of
  the executable and every bundled shared object reported no unresolved
  dependency. The bundle contained the pinned MLS bridge plus LiveKit/WebRTC,
  Secret Service storage, WebKit, recorder, clipboard, and desktop-drop
  plugins. The packaged executable remained alive for a bounded 12-second
  runtime smoke and was then terminated by the test harness; it emitted no
  loader, cryptography, credential-vault, or crash error and left no core/log
  artifact. A harmless missing cursor-theme asset warning remains host-theme
  specific. Initial inspection also found that generated plugin `RUNPATH`
  entries and native Rust panic-location strings retained the builder's home
  path. Linux packaging now forces relative `$ORIGIN` runtime paths, remaps the
  Rust build home, builds Flutter from a neutral temporary source root, keeps
  split debug information outside the shipped bundle, and rejects absolute
  runtime paths, unresolved libraries, builder-home strings, retired
  `sslip.io` markers, and private-key markers in CI. A complete neutral-root
  local simulation passed those checks on 2026-07-24. This is strong local
  Linux evidence, but the updated hosted workflow has not yet supplied
  reproducible provenance.
  The neutral-root build and complete scan were rerun after the YouTube,
  platform-packaging, and sanitized attachment-error changes on 2026-07-24.
  The exact current 57 MiB bundle again contained no builder-home, retired
  transport, Codex-key-label, private-key, absolute runtime-path, or unresolved
  dependency finding; expected MLS ABI/application/state exports were present.
  Its packaged executable remained alive through a 12-second bounded smoke
  and emitted only the known cosmetic host cursor-theme warning. The
  executable, Flutter AOT library, and MLS library SHA-256 values were recorded
  locally, but remain validation evidence rather than published provenance.
  Linux WebKit must attach through the runner's `GtkOverlay`; using the stock
  plain container invalidates Flutter's OpenGL surface when playback starts.
  Provider playback originally used a contained HTML iframe with
  `strict-origin-when-cross-origin`, matching YouTube's current oEmbed markup.
  A later WebKitGTK runtime check exposed YouTube configuration error `152-4`
  and showed the native GTK surface painting below the message viewport.
  The client now loads the allowlisted embed as an identified WebView request
  with an explicit HTTP referrer, and detaches the native surface whenever the
  whole player is not inside the message scroll viewport. Flutter analysis and
  all 54 client tests pass; final playback/scroll confirmation in the launched
  Linux client remains pending. The backend embed URL is live on Unraid.
- Read `../platform/SCREEN_SHARING.md` before changing the native capture stack.
- Read `../security/MEDIA_E2EE.md` before changing realtime encryption keys, device
  authorization, room epochs, key-envelope relay, or LiveKit frame encryption.
- Read `../security/MESSAGING_E2EE.md` before changing persisted message or attachment
  encryption, MLS delivery, encrypted history, previews, or recovery behavior.
- Persisted messaging E2EE is specified around RFC 9420 MLS with a native
  OpenMLS bridge and libsodium secretstream attachments. OpenMLS 0.10.0-rc.2,
  RustCrypto 0.7.0-rc.2, the mandatory RFC ciphersuite, and the transitive
  lock are pinned (moved from 0.8.1 on 2026-12-15 to clear RUSTSEC-2026-0620
  and RUSTSEC-2026-0387; switch to stable 0.10.0 once published). The former
  HPKE 0.6.1 backport is removed. The 2026-12-15 RustSec audit found zero
  vulnerabilities and one reviewed non-runtime `cfg(hax)` unmaintained warning.
- The native MLS state machine and versioned C ABI now cover device creation,
  KeyPackages, group creation, add/Welcome, self-update, removal,
  accept/reject rollback, commit processing, private applications,
  authenticated sender credential/signature-key output, and AES-256-GCM
  state export/import. The locked OpenMLS dependency set was fetched and all
  eighteen Rust tests passed on 2026-12-15. Flutter integration tests cover
  messaging, state restart, tamper/context failure, rollback,
  removal/future exclusion, new-member history exclusion, offline replay,
  concurrent-commit rollback, application replay, and ABI ownership. Linux and
  Windows CMake builds package the bridge; a real Windows build/runtime test
  remains open. Saved state from the 0.8.1 bridge still imports and
  interoperates, guarded by committed fixtures. The commit-pinned
  `openmls-v0.10.0-rc.2` vector runner strips unused providers
  from a disposable copy, installs its committed vector lockfile, and fails
  unless it matches the crypto crate versions Yappa ships; all 13 RustCrypto
  vector-reader runners passed on Linux on 2026-12-15. Security CI plus Linux
  and Windows artifact jobs enforce the runner; hosted Windows execution
  remains open.
- Flutter local MLS state now serializes mutations, keeps only the wrapping
  key in OS secret storage, binds ciphertext to server/device context, uses
  recoverable atomic files, and enforces 0700/0600 on Unix. KeyPackage private
  material is persisted before registration and claimed YUID credential
  bindings are verified client-side before OpenMLS input. Add-member commits
  and Welcome messages now use a separate AES-256-GCM encrypted, OS-vault-keyed
  outbox with staged exact-retry recovery. The coordinator persists wire bytes,
  epochs, recipient, and operation ids before submission, reconciles a commit
  accepted before a lost response without double-advancing local state, and
  clears only after Welcome acceptance. Authenticated member-set persistence,
  receiving replay/resynchronization, event materialization, and the guarded
  chat surface are now connected below.
- A non-activating messaging-E2EE database migration is implemented locally.
  Existing content remains honestly labeled `legacy` version `0`; separate
  ciphertext-only tables cover KeyPackages, MLS delivery ordering, device
  cursors, encrypted event routing, and encrypted attachment objects.
  Database triggers allow one-way E2EE cutover but reject downgrade and
  version rollback. Backend plaintext message/edit/upload/preview routes
  return HTTP 409 after cutover, and preview requests must identify a legacy
  channel. The client also refuses plaintext sends, uploads, and server-side
  preview requests for E2EE, malformed, or unknown modes.
  Migration, schema-inspection, server-boundary, cached-legacy, and
  fail-closed client tests pass. E2EE version 1 channels now use the guarded
  runtime; legacy rows remain explicitly separate.
- One-use MLS KeyPackage registration, inventory, and atomic claim APIs are
  implemented locally. Packages are bound to the authenticated session device
  and a YUID-signed MLS credential key, restricted to the selected
  ciphersuite/size/expiry, deduplicated by server-computed SHA-256, capped per
  device, and unavailable after claim, ban, or revocation. Tests cover invalid
  binding signatures, duplicate packages, inventory, one-use claims,
  post-claim wire-byte zeroing with retained hash tombstones, and revoked
  targets. Expired packages compact the same way and historical rows are
  bounded. The server still treats KeyPackage wire bytes as opaque. The client
  now verifies the YUID-signed credential binding before OpenMLS
  receives a claimed package. Exact group-member authorization and guarded
  runtime activation are implemented below.
- The opaque MLS delivery-service API is implemented locally. It idempotently
  initializes the deterministic channel group, assigns one canonical
  per-channel sequence to proposal, commit, Welcome, and application messages,
  advances epochs only for a commit whose parent is the current epoch, and
  rejects stale concurrent commits. Welcome delivery is restricted to one
  active recipient device across both history and realtime paths. Application
  routing records contain event ids/types but no plaintext; duplicate events
  and nonexistent encrypted-event references roll back without consuming a
  sequence. Device delivery and epoch acknowledgements are monotonic and
  cannot advance beyond delivered data. Authorization integration tests cover
  initialization, ordering, stale commits, rollback, recipient isolation, and
  acknowledgement rollback. Every submission now carries a per-device client
  operation id. Exact retries return the original row without advancing the
  sequence/epoch or duplicating realtime delivery; changed data under a reused
  id fails. Schema version 2 migrates existing rows without rewriting their
  wire bytes, closing server-side lost-response ambiguity for the durable
  client outbox.
  The server does not parse MLS wire data, so the
  native OpenMLS client validates every message, credential set, Welcome, and
  membership transition before acknowledging it.
- The Flutter MLS transport is implemented for KeyPackage
  inventory/registration/claim, deterministic group initialization, ordered
  post/fetch, realtime delivery, and monotonic acknowledgements. Strict models
  reject invalid ids, bounds, hashes, epoch/class/recipient combinations,
  routing shapes, non-increasing sequences, wrong group identity, and server
  substitution of submitted wire bytes or routing metadata. Claimed
  KeyPackages are SHA-256 checked by the model and YUID-binding verified before
  the native OpenMLS bridge receives them. Ordered transport is now connected
  to the sender-side add/Welcome coordinator with encrypted durable retry
  state. Receiving-device replay, exact authenticated membership enforcement,
  and application materialization are connected through the channel runtime.
- Schema version 3 adds a durable MLS leaf-credential directory independent of
  consumable KeyPackages. Credential registration is transactional with
  KeyPackage registration, history is capped at eight keys per active device,
  migration backfills existing verified bindings, and revoked/banned devices
  are excluded. Flutter re-verifies every YUID signature. Native ABI version 4
  exports the actual authenticated MLS leaf credential/signature-key set, and
  local mutations now snapshot and roll back if post-operation authorization
  fails. The initial receive coordinator joins recipient-scoped Welcomes,
  verifies the complete tree, reconciles crash replay without applying commits
  twice, protects its cursor in OS secret storage, and acknowledges only after
  persistence. ABI version 4 now durably stages an authenticated decrypted
  event with the MLS ratchet update, after which Flutter validates canonical
  routing/sender/event semantics and writes AES-256-GCM local history before
  clearing the receipt and acknowledging. Restart, tamper, and end-to-end
  application tests pass. The same native state atomically retains outgoing
  canonical plaintext, exact ciphertext, epoch, operation id, and group until
  idempotent server acceptance and sender-history materialization; restart and
  lost-response tests prove exact wire reuse. The credential directory now
  supplies the backend-authorized owner role only alongside a verified
  YUID/device/leaf binding, eliminating the arbitrary receive-side owner
  callback. Tree authorization requires exactly one represented leaf for every
  distinct active credentialed device and rejects missing or duplicate device
  membership. Enrollment/add coordination and the UI lifecycle are implemented
  through explicit waiting/ready states.
  The reconciliation layer now chooses the lowest represented owner
  device as the only add leader, resumes its encrypted outbox, claims and
  directory-verifies missing-device KeyPackages, submits sequential
  commit/Welcome pairs, and requires an exact refetched final tree. Tests cover
  leader determinism, missing-owner and substituted-claim rejection, native
  two-device reconciliation, and lost-response recovery. Enrollment scheduling,
  receive-loop wiring, and UI integration run through AppState.
  First server-side group initialization is now restricted to an already
  credentialed owner device; members may only receive the idempotent existing
  state. Authorization tests cover the member-first race.
  The guard was deployed to Unraid on 2026-07-24 and the healthy schema-3
  service, preserved production counts, hardened container, and clean startup
  log were reverified.
  A new inactive channel runtime composes enrollment, delivery, founder
  initialization, protected cursor setup, reconciliation, local event storage,
  sending, and encrypted attachments behind explicit waiting-for-Welcome,
  waiting-for-membership, and ready states. Server initialization now returns
  a strict allocation bit; existing state cannot trigger a second local group.
  One native server device and add outbox are serialized across channel
  runtimes. The focused native test covers existing-state refusal, fresh
  creation, exact membership, and founder-cursor persistence.
  The strict allocation response was deployed to Unraid on 2026-07-24 after
  complete backend/client validation; health, schema/data counts, container
  isolation, and startup logs were reverified.
  AppState now opens and synchronizes the runtime for E2EE version 1 channels
  on restore/selection and realtime MLS delivery, replaces it after token
  rotation, and closes it on logout/removal/disposal. The chat UI removes its
  plaintext attachment path and displays the exact lifecycle state. Once ready,
  authenticated MLS application events are projected into messages and the
  normal composer supports encrypted text send, edit, and delete. The sender
  account id/name/owner role come only from the reverified credential
  directory. Encrypted files now travel directly through secretstream plus MLS,
  render as locked metadata cards, and decrypt only into a user-selected save
  path after ciphertext metadata/final-tag verification. Authenticated
  reaction events materialize per account and can be added or removed from the
  message surface. The encrypted composer now binds an optional caption and up
  to ten independently secretstream-encrypted files into one canonical MLS
  application event. Lost responses retain the exact event plus every staged
  ciphertext for retry, and projection restores the caption with its locked
  cards. Legacy captionless events remain readable. Encrypted images now offer
  an explicit local preview action: nothing decrypts on scroll, no plaintext
  thumbnail reaches the server, and the authenticated full image is rendered
  from a mode-`0600` temporary lease that is recursively removed when the modal
  closes or fails. Encrypted send/save/preview errors are now reduced to
  actionable authorization, throttling, size, connectivity, local-storage,
  and authentication categories; local paths, raw server text, native
  messages, and cryptographic details are not displayed. Focused mapping and
  widget tests plus all 57 client tests pass. Broader platform validation and
  independent review remain before a release claim.
  Backend routing and local materialization now also forbid mutations from
  targeting other mutation events. Edits accept message roots only; deletes
  and reactions accept message or attachment roots. This closes an
  authenticated history-projection denial-of-service and was deployed to
  Unraid on 2026-07-24 after the full backend suite passed.
  Receive replay now distinguishes safe handshake convergence from application
  authorization: intermediate trees may be authorized subsets while sequential
  adds apply, but every application requires exact directory coverage before
  decryption or local materialization.
  The synchronized directory contract, including authenticated account ids
  needed for message projection, was deployed to Unraid on 2026-07-24. The
  complete backend security suite, Flutter analysis, all 51 Flutter tests, and
  all 17 native MLS tests passed. The restarted node reported healthy with a
  clean bounded startup log.
  The directory now distinguishes active credentials used for exact current
  group membership from signed historical credentials used only to authenticate
  already-decrypted history. Revoking a device therefore removes it from the
  intended MLS tree without making its legitimate older messages
  unrenderable. This contract was deployed to Unraid on 2026-07-24; the
  container remained healthy, non-root, read-only, and no-new-privileges.
  The restarted service is healthy on schema 3 with one user, ten preserved
  legacy messages, zero inactive MLS/credential/encrypted-attachment rows,
  UID/GID 1000, read-only root, `no-new-privileges`, and clean startup logs.
  This additive backend migration was deployed to Unraid on 2026-07-24 after
  a checksum-verified encrypted backup. Production verification confirmed
  schema 3, the new empty pre-activation credential table, preservation of one
  user/ten legacy messages/zero MLS deliveries, healthy service, and unchanged
  non-root/no-new-privileges isolation.
- Encrypted edit/delete/reaction routing now requires an existing same-channel
  target. Only the original sender may edit; the sender or server owner may
  delete. Unauthorized and cross-channel references roll back without
  consuming a delivery sequence. Receiving clients must still prove the
  decrypted event matches its opaque routing label before applying it.
- The inactive encrypted-attachment transport is implemented locally.
  Authenticated active devices can upload bounded ciphertext only to E2EE
  version 1 text channels. The backend recomputes SHA-256 before accepting the
  object, stores a secretstream header/chunk count/ciphertext size under the
  shared quota and retention policy, and exposes only authenticated,
  rate-limited binary download with a generic filename and media type.
  Attachment ids bind atomically to one encrypted application event from the
  same account, device, and channel; invalid, expired, cross-device, or reused
  ids roll back without consuming a sequence. Storage and API tests confirm no
  plaintext filename/type columns and exercise upload, binding isolation,
  ordered response metadata, authenticated download, and byte/digest equality.
  The standalone client cipher now streams 64 KiB chunks through libsodium
  secretstream, authenticates canonical server/channel/event/attachment
  identity per chunk, requires the final tag and full ciphertext digest,
  zeroizes native buffers, refuses overwrite, and withholds partial plaintext
  on failure. Linux tests pass for empty/multi-chunk round trips, tampering,
  truncation, and context substitution. Attachment and event ids are
  client-generated before encryption so they can be bound in associated data.
  Upload is exact-retry safe: the client-generated attachment id returns its
  original row only for identical ciphertext metadata and authenticated
  uploader, while substitution fails with HTTP 409 and duplicate temporary
  bytes are discarded. Authorization tests pass. This code-only change was
  deployed to Unraid on 2026-07-24; health, schema 3, production counts, and
  UID/GID 1000 plus `no-new-privileges` were reverified.
  Ciphertext upload/download now uses the verified LAN-aware API transport,
  pins all returned metadata, streams downloads into a partial file bounded by
  caller-supplied expected size, and renames only after metadata and
  full-digest checks. The inactive coordinator now stages the attachment key,
  user metadata, and authenticated object metadata inside the exact outgoing
  MLS operation before upload. Lost upload responses preserve both ciphertext
  and the MLS receipt for restart-safe exact retry; success clears them only
  after encrypted local-history materialization. Download metadata comes only
  from a verified materialized event, and temporary ciphertext is removed
  after event-bound secretstream decryption. The Linux integration test covers
  lost-response recovery and the complete upload/event/download/plaintext
  round trip. The guarded chat UI now sends encrypted attachments, renders
  locked cards, and decrypts only to a user-selected path. Encrypted images can
  also be previewed explicitly after full authentication in a private local
  temporary lease; the client never uploads or requests a plaintext thumbnail,
  does not decrypt on scroll, and recursively deletes the lease on close or
  failure. Broader user-facing failure handling remains pending. The
  Windows artifact workflow now downloads the official libsodium `1.0.20`
  MSVC archive, verifies SHA-256
  `2ff97f9e3f5b341bdc808e698057bea1ae454f99e29ff6f9b62e14d0eb1b1baa`,
  places the x64 v143 DLL beside Yappa, and refuses packaging unless both
  `libsodium.dll` and `yappa_mls.dll` are present. Windows native Rust paths
  are remapped away from the builder account, Flutter debug symbols remain
  outside the shipped directory, and the artifact job scans every bundled
  file for builder-home, retired `sslip.io`, Codex-key label, and private-key
  markers before packaging. Hosted build and real Windows runtime validation
  remain pending.
- The media E2EE sealed-envelope primitive is implemented locally and has
  tamper, wrong-recipient, unauthorized-sender, and round-trip tests. It is
  now paired with a locally implemented authenticated media-device registry.
  Each client keeps a persistent X25519 private key in OS secret storage,
  authorizes its public key with a fresh YUID signature, and binds sessions to
  that device. Authenticated directory access, legacy-session migration,
  tamper rejection, revocation authorization, and bound-session invalidation
  have automated coverage. Realtime coordination is also implemented locally:
  LiveKit participant tokens are device-bound; clients verify the signed
  directory; the deterministic leader distributes client-generated keys; the
  backend verifies and recipient-scopes envelopes; replay and cross-room
  attempts fail; removals and leader changes rotate epochs; and LiveKit GCM
  frame encryption is configured before connection with no plaintext fallback.
  Membership queries directly exclude banned accounts, and generation-bound
  client coordination prevents stale asynchronous work from installing a key
  after leave or room replacement. Coordination verification failures now
  zeroize the current key, fail pending key waits, invoke quarantine, and stop
  every local media publication instead of leaving a previous epoch active.
  The complete asynchronous join pipeline is generation-bound across
  realtime membership, key establishment, local capture, credential fetch,
  and LiveKit connection. Leave/server-switch/realtime-disconnect paths
  supersede delayed work, immediately stop local media, and serialize cleanup
  before another join may proceed.
  Automated backend and simulated two-device client tests cover this
  fail-closed boundary and pass. The backend coordination contracts are
  deployed on Unraid. Native two-client media and cryptor-error validation, RTP/SFU
  and packet inspection, Windows validation, and independent review remain
  required, so production calls remain transport-encrypted. A successful
  cryptor is now also required at every microphone-unmute, camera-enable, and
  screen/screen-audio-enable boundary, preventing later UI toggles from
  republishing after quarantine. A focused regression test covers the complete
  ready/failure truth table. The local join is also gated on LiveKit's
  microphone frame-cryptor success event.
  First real Nobara/Windows call, 2026-12-09: the Windows client showed
  "Encryption failed", could not hear the Linux client and could not share
  its screen after the Linux client left and rejoined. Cause: every key
  install after joining (`updateMediaEncryptionKey`, including the quarantine
  key) waited eight seconds for a new local frame-cryptor success event, but
  libwebrtc reports cryptor state only when it changes, and encryption that
  already works stays `kOk`. The wait always timed out, the coordinator
  failed, and the device was left on a quarantine key. `MediaPublicationGate`
  now holds this logic: the first encrypted microphone frame is still
  required when joining; afterwards a real key install reopens the gate, a
  quarantine key shuts it, and a failure keeps it shut until the next real
  key. Remote decrypt failures no longer mark the local session failed or
  stop local publishing; the coordinator reinstalls the current key for all
  participants with backoff (six attempts per key), which revalidates the
  per-participant key handler that `failureTolerance: 0` invalidates. The
  key is also reinstalled once after the media connection is up, in case the
  room rotated during connection. Key slots are `epoch % 16` to stay inside
  the native key ring (`keyRingSize: 16`); epochs below 16 are unchanged, so
  older clients interoperate until a room reaches epoch 16. Leave now tells
  the server concurrently with media teardown, native teardown steps have
  timeouts, and the server clears camera/screen/speaking flags on leave.
  None of this has been confirmed in a real two-client call yet.
  Follow-up the same night: with the Windows client in the deck first, the
  Linux client joining second showed "Establishing encryption" and then
  "Timed out establishing end-to-end media encryption." Cause, reproduced by
  a coordinator test: the server sends the room state and the join reply
  together; when the join reached `waitForKey()` before `_applyRoomState`
  passed roster verification, `_applyRoomState` replaced `_keyCompleter` and
  the join kept waiting on the orphaned one. A two-device roster takes more
  asynchronous steps to verify than a one-device roster, which is why joining
  alone worked and joining second did not. The completer is now replaced only
  once it has completed. Also fixed: on a membership change without an epoch
  change the leader sent the key to the newcomer but never installed it for
  the newcomer's participant id on its own device, so the leader could not
  decrypt them. That, with the earlier rule that any remote decrypt failure
  failed the local session, matches the first report (first-in device shows
  "Encryption failed", cannot hear the newcomer, cannot publish) better than
  the frame-cryptor wait above, which remains a plausible but unobserved
  failure. The August "timed out without obtaining a room key" note is
  probably this same race.
- Call view and voice gate, 2026-12-09 (owner feedback from the same call:
  the call UI "looks terrible" and the mic gate is "awful"). The stage plus
  "Other people" strip is replaced by `_VoiceTileGrid` (columns from
  `voiceGridColumns`) and a spotlight layout used only for a live screen
  share or a person the viewer clicked (`_pinnedVoiceMemberId`). Muted people
  no longer get a red ring; only speaking draws a ring. `VoiceActivityGate`
  (`lib/data/voice_activity_gate.dart`) replaces the fixed 0.12/0.06
  thresholds and the double-applied manual threshold: automatic mode tracks
  the noise floor (fast down, slow up, very slow while open) and opens 0.12
  above it; manual mode opens at the chosen level; both close slightly lower.
  `MicInputService` now reports the unthresholded level, and the release
  delay is 420 ms. Sliders no longer restart microphone capture. Layout and
  gate have automated tests; neither has been seen or heard on real hardware.
- Stream viewing, 2026-12-09 (owner asked for Discord-like full-size and
  zoomable screen share after a working two-person share). A spotlighted
  person with video now renders as `VideoStage`
  (`lib/features/voice/video_stage.dart`): `InteractiveViewer` zoom/pan
  (100–800%, clamped to the video's edges) with a hover toolbar for zoom,
  hiding the strip of other people (`_voiceStripHidden`), and full screen.
  Full screen is an `OverlayPortal` from `_VoiceDeckRoom`, so it covers the
  whole window, keeps live track updates and still bubbles keys to the
  push-to-talk focus; it repeats the PTT pointer listener. The underlying
  stage shows a placeholder meanwhile so the track has one renderer. It exits
  on Esc, when the stream ends, the person leaves, or the channel changes.
  OS full screen uses a runner method channel `yappa/window`
  (`setFullScreen {enabled}`): `gtk_window_fullscreen` on Linux, a
  borderless monitor-sized window with saved placement on Windows; macOS and
  tests get `MissingPluginException`, which is ignored. Widget and zoom
  maths tests pass; not yet seen on real hardware.
- Microphone noise suppression, 2026-12-09 (owner feedback: a friend heard
  far more background noise than on Discord with suppression on). The old
  switch did reach WebRTC's built-in filter, which is all it was. It is now
  Off / Standard / High; High (the default, and what the old "on" maps to)
  adds DeepFilterNet3 running locally as libwebrtc's capture post-processor
  (`client/native/yappa_denoise`, `YappaNoiseSuppressor` in the WebRTC
  plugin), 30 ms of delay and about 4% of one core. High steps down to
  Standard while this device is the sing-along singer, and the high-pass
  filter is on. Details, what was
  verified and what was not: `docs/platform/VOICE_PROCESSING.md`. Not yet
  heard in a real call; no Windows build has run with it. Client only, no
  backend change.
- Noise suppression close to Krisp, 2026-12-15 (owner: "get as close to
  Discord's Krisp as we can"). Krisp's SDK is enterprise-contract only and
  closed, so not usable. High now runs DPDFNet (Apache-2.0, 50 ms) and falls
  back to DeepFilterNet3 on a PC that cannot keep up. DeepFilterNet3 had
  been running with `deep-filter-rt`'s default thresholds, which scored
  worse than no suppression; fixed. Input sensitivity shows in dB. Scores
  and details: `docs/platform/VOICE_PROCESSING.md`, "Choosing the model".
  Client only.
- Voice lag, 2026-12-10 (owner's friend: "Skype style lag every few
  seconds" on the owner's voice, same with any noise suppression mode).
  Likely cause found in code, not reproduced: voice activity and push to
  talk muted and unmuted the LiveKit track for every sentence, a signalled
  round trip that cut off word starts. They now close a gate in the capture
  post-processor instead and the track is muted only for a real mute
  (`mic_send_plan.dart`, `docs/platform/VOICE_PROCESSING.md`). Not yet
  confirmed in a call.

## Current Release Priorities

Linux high-refresh scrolling has an isolated Flutter 3.44.7 engine patch for
the pinned engine revision `69c8c61792f04cc809dfef0c910414fb9afc06cd`.
The stock Linux embedder used its 60 Hz fallback VSync path, and KDE's GTK/X11
route also ticked at 60 Hz. The patch adds display-rate VSync and promptly
processes GTK draw requests; Yappa's launcher selects native Wayland on
Wayland sessions. On 2026-09-30 an isolated 164.8 Hz probe moved from
16.667 ms to about 6.067 ms framework frame intervals. Native Wayland surface
frame requests moved from a 16.612 ms to a 6.047 ms median with the prompt
draw, while a minimal GTK window ticked at about 165 Hz. Four focused engine
tests passed, covering 60 Hz fallback, 144 Hz timing, and a display-rate
change. The patched local Yappa bundle was launched with the existing profile;
owner scroll and media retests remain open. The standard GitHub Actions Linux
artifact still bundles the stock engine until this pinned patch is included
in that workflow. Recheck the patch and physical presentation when updating
Flutter; see `client/packaging/linux/README-high-refresh.md` and
`flutter/flutter#183703`.

The Linux GTK application ID remains `com.example.Yappa` because it names
the existing preferences and Secret Service profile. The packaged desktop
entry now uses that same ID, with the older `chat.yappa.client` launcher kept
as a hidden compatibility alias. A 2026-09-29 KDE retest showed a
standalone Yappa application row when launched as a named user service, with
the saved server and sign-in intact. The ordinary desktop-menu launch has not
been checked separately. At the default 1080p/60 screen-share tier, the
Nobara process group used about 470 MiB and multiple CPU cores in software
capture/encoding. The 8.6 GiB
application in the user's monitor screenshot was Vinegar, not Yappa.

The 2026-09-29 ordinary-chat scroll retest found a second, app-level problem
separate from Linux's 60 Hz presentation limit: a lazy mixed-height message
list changed its estimated scroll extent as images and link previews entered
view. A synthetic 80-message widget test moved the estimate from 75,326 to
38,982 pixels without changing the data. Ordinary chat now lays out its
bounded 200-message active window exactly and continues to page at either
edge; the same test holds the extent at 38,435 pixels throughout the scroll,
and the existing older/newer viewport-anchor test passes. Encrypted channels
with more than 200 projected messages retain the lazy list for memory safety
and still need a separate large-history scroll solution. The owner confirmed
steady scrolling in the rebuilt ordinary-chat client on 2026-09-29.

The same pass found that deleting a message with an ordinary attachment could
violate SQLite's attachment-to-message foreign key, including when the file
had already expired. The server now tombstones and detaches all linked
attachment records in the same transaction as message deletion, then removes
their files. A disposable authenticated integration test covers live and
already-expired images and preserves the owner/author deletion boundary.
The owner Storage tab now exposes chat-file retention and truthful image,
attachment, backup, and disk-headroom reporting. A missing backup folder is
shown as unavailable rather than zero. The live server initially returned
HTTP 404 for `/api/server/storage`. On 2026-09-29, the existing development
SSH key allowed deployment after an encrypted backup was independently
restore-tested. A schema-3 backup copy migrated cleanly to schema 6 with two
users, 18 messages, four attachment records, no foreign-key violations, and
SQLite integrity `ok`. The live upgrade passed installation verification,
including HTTPS, realtime, and guarded LiveKit routes; the same row counts and
integrity results held after the upgrade. An unauthenticated Storage request
now returns HTTP 401, confirming the protected route is deployed. The owner
confirmed that Storage figures load and ordinary-chat scrolling is steady in
the rebuilt Linux client. The old-image deletion path remains synthetic-test
verified; no production message was deleted during acceptance.
The complete backend test command passed;
Flutter analysis found no issues, and the full Flutter suite passed 92 tests
with one skip when the packaged native MLS library was on the lookup path.

Chat timestamps remain stored and transported as UTC. The desktop message
surface now converts them to the operating system's local timezone before
formatting times, grouping consecutive messages by day, or choosing
Today/Yesterday labels. A regression test covers a UTC timestamp crossing a
Central-time midnight boundary; Flutter analysis and all 58 client tests pass.

The authorization, progressive abuse protection, secret/log auditing,
persistent server identity, certificate-preserving LAN fallback, guarded
LiveKit E2EE, persisted MLS message/attachment runtime, hardened production
deployment, and real encrypted backup/restore milestones are implemented,
deployed where backend changes apply, and covered by the evidence recorded
above. Do not reopen those milestones merely because later release validation
is incomplete.

Release stages are intentionally distinct:

- A **pretest build** is an explicitly unsigned or development-labeled
  artifact shared with a limited group for validation. It must not claim
  verified E2EE or general release readiness.
- The **first full public release** is the supported public product milestone.
  It requires the release gates below, the integrated calendar and shared
  music experiences defined later in this plan, finished onboarding and
  administration paths, accurate security claims, and publishable supported
  artifacts.

The remaining full-public-release work is:

1. Replace the unreliable monolithic desktop artifact workflow rather than
   continuing to patch it in place. Preserve the least-privilege security
   workflow unless evidence shows it also needs replacement. Give Linux,
   Windows, and macOS separate build workflows, and move substantial build and
   validation logic into versioned repository scripts that can be run locally.
   Centralize pinned Flutter/Rust/action/native dependency versions and
   checksums, retain diagnostics from failed jobs, and separate ordinary CI,
   unsigned validation artifacts, signed release packaging, and publishing.
   Exercise the replacements on a branch before merging them to `main`.
2. Run the replacement security and artifact workflows on the exact candidate
   commit. Require successful hosted Linux, Windows, and macOS builds, native
   MLS tests and official vectors, artifact isolation scans, dependency
   resolution, and packaged-executable smoke tests. Validate Windows secure
   storage/libsodium/MLS loading and macOS entitlements and native-library
   packaging on real systems.
3. Complete native two-client media-E2EE verification, including reconnect,
   rotation, cryptor failure, RTP/SFU inspection, and proof that LiveKit cannot
   decode media.
4. Validate the simple IP-join architecture off LAN and through a router
   without NAT loopback, force a TURN/UDP relay call, then cover public-IP
   changes, verified invitations, realtime/media LAN fallback, and the Windows
   client. Decide whether TURN/TLS is required for the first supported network
   matrix and document unsupported restrictive networks if it is deferred.
5. Prove persisted E2EE multi-device cutover/reinstall/removal on real clients,
   and obtain independent protocol review.
6. Complete and soak-test KDE Wayland and Windows screen sharing, including
   1080p60, separate microphone/system audio, repeated start/stop, and
   hours-long broadcasts.
7. Complete the cross-platform server deployment and parity contract in
   `../architecture/SERVER_PORTABILITY.md`: one canonical server, guided Linux and Windows
   installers, common-distribution validation, cross-platform LAN discovery,
   identical conformance tests, upgrades, backups, support matrix, and an
   integrated client “Create server” wizard for local supervised hosting or
   safe remote-install guidance.
8. Complete the durable-chat contract in `../architecture/PERSISTENT_CHAT.md`: indefinite
   default history and attachment retention, indexed cursor pagination,
   bounded client caching, explicit storage-full behavior, secure E2EE history
   continuity for new/reinstalled devices, and destructive backup/restore
   validation at representative scale.
9. Design and implement integrated message threads as described below,
   including E2EE inheritance, permissions, realtime synchronization,
   notifications, unread state, search, lifecycle behavior, migrations,
   cross-device validation, and production deployment.
10. Complete the cross-server Yappa identity and direct-message architecture
   described below. Prove that YUID ownership cannot be spoofed, define
   discovery and privacy behavior, implement multi-device E2EE DMs, and cover
   recovery, key change, blocking, reporting, and compromised-server cases.
11. Design and implement the integrated server calendar described below,
   including backend persistence, authorization, realtime synchronization,
   migrations, cross-device client behavior, and production deployment.
12. Design and implement the integrated shared server music experience
   described below, including a legally and technically valid provider model,
   synchronized state, moderation, linked-account protection, and production
   deployment.
13. Complete release engineering: supported-version and vulnerability policy,
   production version numbers, release notes, code signing, checksums,
   provenance, reproducibility evidence, update/distribution guidance, and a
   final secret/dependency/bundle audit. Run the complete candidate matrix from
   the exact tagged commit and retain the evidence.
14. Perform a full product-readiness pass across onboarding, joining,
    administration, accessibility, empty/error/offline states, data migration,
    backup/restore, and the connections among chat, voice, calendar, and music.
    Update all handoff and user-facing documentation before declaring the
    candidate complete.

### Active Full-Public-Release Handoff — 2026-07-28

This is the concise continuation checkpoint if conversational context is lost.
The active branch is `codex/rebuild-desktop-workflows`; draft PR 4 is the
current review surface.

Completed and evidenced:

- The monolithic desktop workflow is replaced by independent manual Linux,
  Windows, and macOS workflows backed by repository-owned scripts and one
  shared MLS/vector/Flutter gate.
- Exact-commit Windows artifact run `30405281982`, macOS artifact run
  `30405281961`, and security run `30405285412` passed on commit `4140abd`.
  Windows/macOS produced inspected, smoke-tested development artifacts.
- Hosted Linux artifact run `30736129691` passed on commit `2078d02`, including
  the shared client gate, neutral-source release build, native dependency/path/
  marker inspection, startup smoke, checksum/SPDX evidence, provenance
  attestation, and artifact upload. The downloaded archive and checksum were
  independently rechecked locally.
- The portable-server contract, JSON Schema, Tier-1 support truth, Linux and
  WSL2-dispatching Windows front ends, deterministic server bundle, and
  checksum-pinned fresh-directory local installation are implemented.
- Exact-head security run `30407691102` passed on commit `fb5cae6`, including
  the complete backend suite, locked production audit, real deterministic
  server bundle build, Flutter analysis/tests, native MLS/official vectors,
  and native dependency audit.

Current implementation slice:

- The operational verifier is committed and pushed. Its backend job passed in
  run `30408590340`; exact-head run `30409072042` passed completely for restore
  commit `d65545f`, including backend security/bundle, Flutter/native MLS,
  official vectors, and dependency audits.
- `verify-yappa-install.sh` verifies Linux container health, schema and
  SQLite integrity, persistent identity and private storage modes, an actual
  Ed25519 server proof, API/TLS identity consistency, Socket.IO WebSocket
  upgrade, and guarded LiveKit routing. Its end-to-end LAN fixture and
  tampered-proof/schema negative tests pass locally.
- This host-local verifier deliberately does not claim external reachability,
  forced TURN, or real media. Those remain native/external matrix tests.
- `verify` means operational install verification; encrypted backup restore
  inspection remains independently available as `verify-backup`.
- Safe Linux fresh-install restore is now implemented locally and its focused
  and complete backend/security suites pass. It combines an encrypted backup
  with a checksum-pinned local bundle in private staging, validates the
  configured database, integrity, supported schema and persistent identity,
  rejects overwrite/links/special files/path escape, atomically places the
  completed runtime, and leaves it stopped. Exact-head security run
  `30409072042` passed all jobs for restore commit `d65545f`.
- Transactional Linux upgrade and rollback are implemented locally. Upgrade
  requires current health, a verified encrypted recovery point, a
  checksum-pinned candidate, stopped state copying, schema/integrity checks,
  and candidate operational verification; failure restores the old
  installation. Rollback protects and retains the newer state before
  reactivating the prior snapshot. Focused success/rollback/failure tests and
  the complete local backend/security suite pass. Exact-head security run
  `30409422326` passed all jobs for upgrade commit `58ca781`, including
  backend/bundle, Flutter/native MLS, official vectors, and dependency audits.
- Data-preserving Linux uninstall is implemented locally. It requires current
  operational health, a new verified encrypted backup, a separate fresh state
  destination, and no unresolved lifecycle snapshots. Runtime removal occurs
  only after `.env` and `data/` are privately preserved; placement failure
  restores the installation. Focused tests and the complete local
  backend/security suite pass. Exact-head run `30409845909` passed all jobs for
  uninstall commit `2d7fee3`, including backend/bundle, Flutter/native MLS,
  official vectors, and dependency audits.
- Explicit Linux sign-in autostart is implemented locally for per-user systemd
  hosts. It refuses root and privilege escalation, creates a deterministic
  hardened user unit, requires operational verification on start, stops
  cleanly, removes registration without deleting data, and does not silently
  enable lingering or change firewall state. Container exit/daemon recovery is
  defined by `restart: unless-stopped`. Focused tests and the complete local
  backend/security suite pass. Exact-head run `30410273106` passed all jobs for
  service commit `f9417cc`, including backend/bundle, Flutter/native MLS,
  official vectors, and dependency audits. Unattended boot, hung-container,
  sleep/network, Unraid, and Windows recovery remain open.
- Explicit Linux firewall preview/apply/remove is implemented locally for UFW
  and firewalld. It validates configuration and CIDRs, scopes LAN rules,
  excludes internal ports, refuses ambiguous pre-existing rules, rolls back
  partial application, never invokes privilege escalation or firewall
  enablement, and stores authoritative ownership in root-only host state that
  portable backup/restore excludes. Focused plan/negative tests and a complete
  namespace-isolated root UFW apply/remove cycle pass together with the
  complete local backend/security suite. Exact-head run `30411276865` passed
  the portable hosted fallback plus all backend/client jobs for firewall and
  recovery commit `bb632fa`; real-distribution UFW/firewalld matrices are still
  required.
- Firewall run `30410797088` passed the entire Flutter/native job and every
  backend test before the root-mutation fixture, then failed because GitHub's
  hosted kernel rejects unprivileged `/proc/self/uid_map`. The fixture now
  skips only for that exact kernel policy while plan/negative/static gates
  remain mandatory; local namespace-root mutation still passes. Follow-up
  exact-head run `30411276865` passed.
- Bounded Linux recovery is implemented locally. Lifecycle start/stop records
  private host-local desired state, so intentional stop is never treated as a
  fault. Recovery is single-instance, performs at most one Compose repair,
  allows twelve bounded health/full-verifier attempts, and cools down for 15
  minutes after three failures. The explicit user service installs a hardened
  one-minute recovery timer and removes it atomically with autostart. Focused
  healthy/stopped/recovered/cooldown tests and the complete local
  backend/security suite pass. Exact-head run `30411276865` passed all jobs;
  real sleep/network/systemd matrices remain required.
- A hosted Tier-1 Linux host-contract workflow is implemented locally with
  digest-pinned Ubuntu 24.04, Debian 13, Fedora 44, and Rocky Linux 10 x86-64
  containers. Every non-optional job binds OS identity to the matching
  unpublished manifest target and exercises shell portability, preflight,
  deterministic bundle creation, checksum-pinned fresh installation, private
  modes, firewall planning, intentional-stop recovery, and privileged service
  refusal. It explicitly does not claim Docker/LiveKit/systemd/firewall/media
  runtime conformance. Local Fedora-derived and exact pinned Rocky Linux 10
  execution pass. Initial hosted run `30411754843` reached and passed preflight
  on all four distributions, then every job failed at Git's container
  ownership guard before bundle construction. The workflow now marks only the
  exact GitHub workspace as safe after checkout. Corrected exact-head run
  `30411894908` passed all four non-optional jobs on commit `77397cb`; those
  targets are now `verified-development` for this bounded contract, while
  public support and install commands remain disabled.
- A non-optional isolated Linux runtime workflow is implemented locally for
  the same four digest-pinned distributions. Each job boots systemd as PID 1,
  starts a real lingering unprivileged user manager, activates and removes the
  generated Yappa service/recovery timer from a path containing a space, and
  applies/removes real UFW or firewalld rules inside its disposable network
  namespace. Local execution passes all four targets. It exposed and fixed two
  release defects: invalid quoted systemd working directories and colon-form
  firewalld port ranges. Service registration now also checks that both units
  are active before claiming success. Initial hosted run `30412562488` passed
  Ubuntu and Debian. Fedora and Rocky's distribution `user@.service` wrappers
  are blocked by GitHub at PAM setup with systemd status `224/PAM`, despite
  passing locally. Their hosted jobs now leave user-service runtime explicitly
  unclaimed only for that exact failure and continue to mandatory real
  firewalld mutation/removal; every other manager failure remains fatal. A
  corrected exact-head run `30413430381` passed all four non-optional jobs on
  commit `c5522f9`: Ubuntu and Debian proved the complete real user-service
  plus UFW contract, while Fedora and Rocky proved real firewalld mutation and
  removal with the hosted `224/PAM` limitation reported explicitly. The same
  commit also passed the four-target host contract in run `30413430382` and
  the backend security suite in run `30413430380`. This is not full
  Docker/media, bare-metal reboot, sleep/network, or unattended recovery
  evidence.
- The PowerShell front end now dispatches the canonical checksum-pinned
  install/start/stop/status/logs/backup/restore/upgrade/rollback/uninstall/
  recover/verify lifecycle inside one explicit WSL2 distribution. It converts
  Windows bundle and backup paths with `wslpath`, preserves every value as a
  discrete process argument rather than a shell command string, requires the
  durable installation and preserved state to live on the WSL Linux
  filesystem, and never requests an Administrator credential. Exact-head
  Windows run `30414007960` passed parser, shared-manifest, injection-shaped
  path, distribution-selection, installed-path, and fail-closed negative
  contracts on commit `dd322a7`. This proves the PowerShell bridge only; real
  WSL2 Docker, restart/network behavior, Windows Firewall, Windows service
  supervision, and Windows Server hardware remain unverified.
- A mandatory Ubuntu 24.04 full-stack workflow now builds the deterministic
  release-shaped server bundle, checksum-installs it into a new path containing
  a space, starts the real Node/Caddy/LiveKit/discovery workload, and runs the
  operational schema/storage/signed-identity/API/WebSocket/LiveKit-route
  verifier. It then proves intentional stop suppresses recovery, restarts with
  the same persistent identity, forcibly stops the backend, and requires
  bounded recovery plus the full verifier to pass before deleting containers
  and volumes. Exact-head run `30415529328` passed on commit `d5d920c`. This gate exposed
  and fixed hard-coded host UID/GID `1000`, secure extraction accidentally
  making runtime assets unreadable to containers, LiveKit TURN/config
  isolation incompatibilities, and fresh databases generating a legacy
  64-bit `node_` ID while the signed verifier required a 128-bit `srv_` ID.
  Fresh servers now use 128-bit `srv_` IDs; immutable deployed 64-bit `node_`
  IDs remain verifiable. The complete backend/security suite also passes
  locally. These backend/deployment
  changes are not yet deployed to Unraid because approved SSH access remains
  unavailable.
- Release evidence foundations now generate a SHA-256 sidecar, SPDX 2.3 locked
  npm/Cargo/Pub source-dependency SBOM, and exact version/commit evidence record
  for every desktop archive and the deterministic server bundle. Trusted
  desktop builds and the server authenticity workflow use the official
  GitHub/Sigstore provenance action pinned to commit `0f67c3f`. Pull-request
  run `30415903314` passed deterministic/negative/tag-guard/bundle evidence on
  commit `578b0a2`; trusted manual run `30415925969` created a real
  server-bundle attestation, and independent `gh attestation verify` against
  `CtrlAltForgot/Yappa` succeeded. A read-only `v*` workflow now rejects
  development versions, non-exact tags, unpublished server state, and public
  targets lacking release verification. It cannot publish. Platform code
  signing, notarization, detached installer/server signatures, binary/license
  SBOM review, final-asset verification, and explicit publication remain open
  as detailed in `../maintainers/RELEASE_ENGINEERING.md`.
- Durable chat is the active implementation phase. The verified plaintext
  foundation stores messages indefinitely until an authorized deletion.
  Plaintext history now has bounded backward pagination using an opaque
  authenticated cursor bound to the server, channel, direction, message ID,
  protocol version, and viewer. Active auth/ban checks run for each page;
  viewer substitution, cursor tampering, invalid bounds, and plaintext reads
  after E2EE cutover are negative-tested. Queries use the new composite
  `(channel_id, id)` index with an asserted SQLite query plan. The client
  validates page metadata, deduplicates chronological pages, offers older and
  newer edge navigation, persists only the newest 200 plaintext messages per
  channel, and originally slid a 1,000-message active window using authenticated return
  boundaries. Focused backend and client tests, Flutter analysis, the complete
  63-test Flutter
  suite, and the complete backend/security/deployment-policy suite pass
  locally. Production deployment verification is unavailable because approved
  Unraid SSH access is still unavailable. Forward reconnect catch-up,
  encrypted new-device history, and broader scale evidence remained open at
  this increment; authenticated post-restore download validation is now
  complete below. Durable writes now reserve
  validated filesystem headroom (512 MiB
  critical, 2 GiB warning by default), fail with retryable HTTP 507 when
  capacity is critical/unavailable, and translate real SQLite/filesystem-full
  write errors to the same contract. Owner-only status reports filesystem,
  database, and ordinary/encrypted attachment sizes without content or paths.
  Server Admin presents that status, reserve thresholds, usage categories, and
  backup-monitoring state with manual refresh. Deterministic threshold, HTTP
  rejection, authorization, client parsing, and analysis tests pass;
  constrained real filesystem recovery, configured backup-size monitoring,
  and threshold-concurrency evidence remain. Plaintext reconnect now persists
  an authenticated forward cursor and follows every bounded ascending page,
  with cursor-loop rejection, deduplication, newest-1,000 trimming, and a
  backward recovery boundary. Multi-page forward ordering/no-overlap, empty
  catch-up, cursor integrity, and both indexed query directions are tested.
  The client now slides backward or forward at the corresponding scroll edge,
  originally evicted the opposite side at 1,000 rows (200 after the
  2026-09-29 exact-layout scroll fix), and mints an authenticated exact
  return cursor instead of constructing one locally. New realtime rows do not
  silently disrupt an older visible window. Bidirectional 100-row replacement
  widget coverage holds the retained visible item within one logical pixel,
  including lazy rematerialization after its list index changes.
  The server manifest now tracks the current database schema. A destructive
  fixture writes 5,000 messages plus 128 linked permanent 64-KiB attachments,
  runs the production encrypted backup script, deletes the source installation,
  fresh-restores it, passes SQLite integrity/foreign-key checks, and verifies
  every restored file against its pre-backup SHA-256 digest. Production backup
  drill remains. Authenticated post-restore download evidence now passes:
  after destructive fresh restore, the test starts the restored backend,
  rejects unauthenticated history, accepts a restored hashed session, obtains
  an account-bound signed attachment grant through restored message history,
  and downloads bytes matching the independently recorded pre-backup SHA-256
  digest. Building this evidence corrected the scale fixture from a legacy
  flat attachment path to the production server-scoped storage layout and
  server-root-relative database metadata.
  Encrypted history recovery now has a selected architecture in
  `../security/ENCRYPTED_HISTORY_RECOVERY.md`: explicit same-account transfer from an
  existing device to a dedicated YUID-bound destination X25519 key, using a
  signed manifest and bounded resumable authenticated chunks. It preserves MLS
  pre-join secrecy and provides no server/admin recovery key. Schema 5 and its
  authenticated APIs now store and list dedicated device recovery keys only
  after verifying their YUID signatures; exact retries are idempotent,
  conflicting rebinding fails closed, and accounts cannot enumerate each
  other's keys. The client creates a separate per-server/device X25519 key in
  OS-protected storage, signs it with YUID, pins registration, independently
  verifies the full directory, and registers during encrypted-server session
  setup. Schema 6 now provides a bounded opaque transfer relay with exact
  retry/conflict semantics, source/destination authorization, final
  count/byte/hash/signature verification, expiration, cancellation, and
  consume-time chunk removal. The client has bounded multi-chunk
  X25519/HKDF/AES-256-GCM sealing and opening; its immutable canonical header
  prevents server/channel/device substitution, and its final YUID-signed
  manifest binds the ordered ciphertext digests without circular associated
  data. The complete backend/security/deployment-policy suite passes. The client now
  also pins create/list/finalize/consume/cancel metadata, uploads binary chunks
  with declared hash verification, resumes through exact chunk replay,
  downloads only manifest-declared sizes/digests, and deliberately separates
  download from server consumption until after durable merge. Canonical event
  export now requires an exact contiguous channel range. The destination
  coordinator pins transfer context, authenticates and decrypts all chunks,
  requires every recovered sender to match exactly one retained
  YUID-authorized MLS credential, rechecks mutation ownership, rejects
  conflicting sequence/event overlap and transfer-id replay, and atomically
  persists the merged events and recovery receipt before consuming the relay
  copy. Recovery UI, the remaining negative/scale/real-device matrix, and
  production deployment remained open at this increment; authenticated
  post-restore download evidence is now complete below. Flutter analysis and
  all 71 client tests pass with the complete
  source-to-destination coordinator increment.
  A real-channel contract defect found during UI wiring is corrected:
  application history may be sparse in MLS delivery sequence because commits
  and Welcomes consume sequence numbers. Signed manifests and the relay now
  distinguish range width from application `eventCount`; canonical export and
  merge require exact count, increasing in-range sequences, and matching
  first/last application boundaries. Focused client coverage and the backend
  authorization integration pass with a sparse range.
  The recovery notice is now wired through AppState and the selected chat.
  Ready E2EE channels verify the same-account key directory, expose every
  destination for explicit selection, require confirmation before sharing or
  accepting, display bounded transfer/failure/completion states, and refresh
  messages only after durable merge. Backend finalization notifies only
  realtime sockets for the exact destination device; that notification carries
  routing ids only and triggers an authoritative refresh. Restart-durable
  source ciphertext/outbox state, broader negative/widget coverage, and real
  two-device validation remain open.
  Flutter analysis and all 74 client tests pass. The complete backend
  security/storage/backup/deployment/recovery suite also passes with
  exact-destination realtime notification coverage.
  Source uploads are now restart-durable: before network mutation, Yappa
  atomically stores the exact context, signed manifest, and ciphertext chunks
  in a separately keyed authenticated outbox. A new controller re-verifies
  account/source/destination bindings and resumes the same transfer id and
  bytes; lost-response evidence proves the outbox survives and clears only
  after ready confirmation. Tampering fails closed. Flutter analysis and all
  76 client tests pass.
  A failed source upload now offers an explicitly confirmed stop action.
  Yappa removes the protected retry only after the relay confirms cancellation
  or proves the transfer never reached it; an uncertain response preserves the
  exact retry. Flutter analysis and all 77 client tests pass, including
  controller and confirmation-widget evidence. Broader adversarial/scale
  coverage and real two-device validation remain open.
  The next adversarial increment rejects wrong destination recovery keys,
  wrong YUID signing identities, reordered or truncated ciphertext chunks,
  altered manifest signatures, conflicting transfer-id replay, and
  non-identical overlap with local history. Failed overlap/replay checks leave
  both the projected event set and recovery receipts unchanged. Flutter
  analysis and all 78 client tests pass. Revocation/ban lifecycle expansion,
  representative ceiling-scale behavior, and real-device validation remain.
  Scale-limit audit found that the old 256 MiB relay claim could not be
  produced by the live 64 MiB encrypted event store or retained by the 96 MiB
  protected outbox. Client cryptography, transfer validation, outbox
  validation, and the backend relay now share the reachable contract:
  64 MiB canonical history, at most 257 authenticated chunks, and at most
  67,116,060 ciphertext bytes. Boundary rejection tests cover both client and
  server enforcement. Flutter analysis, all 79 client tests, and the complete
  backend security/storage/backup/deployment/recovery suite pass.
  An opt-in Linux release-scale gate now seals, persists, reopens,
  authenticates, and decrypts a 60 MiB canonical payload (94% of the live
  ceiling). The original JSON/base64 outbox passed but used 83,935,683 bytes,
  about 31.3 seconds inside the test, and 1,874,452 KiB peak RSS. Replacing it
  with a compact authenticated binary-v2 container reduced the same gate to
  62,952,989 outbox bytes, about 23.6 seconds, and 769,464 KiB peak RSS—a
  roughly 59% peak-memory reduction. Protected v1 outboxes remain readable and
  tampering still fails closed. Flutter analysis and all 80 routine client
  tests pass; the scale gate passes separately with
  `YAPPA_RUN_RECOVERY_CAPACITY=1 flutter test
  test/history_recovery_capacity_test.dart`. This backend limit correction is
  not yet deployed to Unraid because approved deployment access remains
  unavailable.
  Authorization teardown now atomically cancels active recovery transfers and
  removes their opaque chunks when either endpoint device is revoked or the
  owning account is banned. Integration evidence covers an uploading revoked
  source, a ready revoked destination, and an uploading banned account, and
  verifies both session rejection and zero remaining chunk rows. The complete
  backend security/storage/backup/deployment/recovery suite passes. This
  cleanup change is also awaiting Unraid deployment because approved access
  remains unavailable. The remaining recovery gates require real two-device
  and restored-server exercises rather than more local authorization wiring.
  Threads are not implemented.

### Roadmap to the First Public Release — Updated 2026-08-02

The public-release scope remains the product contract above: durable E2EE
communication, reliable self-hosting, threads, cross-server identity and DMs,
calendar, and the provider-neutral shared music experience. Removing one of
those commitments from the first release is a product-scope decision, not an
engineering shortcut, and requires explicit owner approval plus synchronized
documentation.

Work proceeds through the following ordered milestones. Safe preparation may
run ahead, but a later milestone does not become release evidence until every
earlier exit criterion is satisfied.

#### Milestone 0 — Pretest feedback and blocker triage

Use prerelease `v0.1.0-dev.20260802.1` to establish the first current Windows
and Linux real-user baseline.

- Test clean extraction and first launch on Windows 10/11 and at least two
  current x86-64 Linux desktop environments, including KDE Wayland.
- Exercise public-IP join, server-identity trust, saved-session restoration,
  OS credential storage, messages, encrypted attachments, presence, website
  cards, voice, camera, and screen sharing.
- Record OS/build, reproduction steps, exact visible errors, and sanitized
  diagnostics. Never collect credentials, tokens, private keys, production
  environment files, or private conversation content.
- Classify every confirmed defect as release-blocking, platform-specific, or
  post-release, and add a regression test before closing a release blocker.

Exit criteria: at least one real Windows and one real Linux test pass are
recorded; installation/launch blockers are fixed; no known pretest defect
can corrupt data, expose secrets, bypass identity/TLS/E2EE controls, or prevent
ordinary join/message/session restoration.

#### Milestone 1 — Durable encrypted communication

Finish `../architecture/PERSISTENT_CHAT.md` and `../security/ENCRYPTED_HISTORY_RECOVERY.md` before adding
new communication surfaces.

- Prove encrypted-history transfer between two real devices, including source
  restart/resume, explicit destination acceptance, durable merge before relay
  consumption, reinstall/new-device recovery, wrong-key/tamper rejection,
  device revocation, account ban, and expired/cancelled transfer cleanup.
- Run the representative ceiling-scale gate and real constrained-filesystem/
  concurrent-write recovery tests without unbounded memory, partial state, or
  silent message loss.
- Perform an encrypted production backup, destructive fresh restore, signed
  attachment download, and post-restore client/history verification.
- Deploy the accumulated schema, capacity, recovery, and authorization changes
  to Unraid; verify migrations, health, existing users, and rollback/backup
  boundaries without exposing production secrets.

Exit criteria: the required persistent-chat evidence matrix passes locally,
on two real clients, and against the deployed production-like node; current
handoff/security documents record exact results rather than inferred parity.

#### Milestone 2 — Network, media E2EE, and screen sharing

Complete `../security/MEDIA_E2EE.md` and `../platform/SCREEN_SHARING.md` on real clients and networks.

- Prove two-client microphone, camera, screen video, and screen/system audio
  with correct keys; prove wrong/no-key and cryptor-failure paths stop media;
  inspect RTP/SFU traffic to show LiveKit cannot decode protected frames.
- Validate epoch rotation for join, leave, removal, reconnect, and overlapping
  device changes with no silent downgrade or stale publication.
- Test public-IP joining off LAN, routers without NAT loopback, signed LAN
  fallback, public-IP changes, and a forced TURN/UDP relay call. Decide and
  document whether TURN/TLS is required for the first supported matrix.
- Complete KDE Wayland, Linux X11, and Windows screen-share matrices: chooser
  cancel/retry, repeated start/stop, independent microphone/system audio,
  1080p60, reconnect, 30-minute and multi-hour soaks, bounded CPU/memory/
  queues, and clean teardown.
- Obtain independent review of the messaging and media cryptographic claims
  before changing user-facing language to verified E2EE.

Exit criteria: every required real-device/media/network negative and soak test
has retained evidence; supported and unsupported network/platform behavior is
documented accurately; no security claim exceeds the verified result.

#### Milestone 3 — Supported server installation and operations

Complete `../architecture/SERVER_PORTABILITY.md` with one canonical signed server release.

- Finish real bare-metal Linux reboot, sleep/network transition, firewall,
  autostart/recovery, upgrade/rollback, backup/restore, and uninstall evidence
  across the declared Tier-1 distributions.
- Run the PowerShell bridge against real WSL2 Docker, then implement and test
  Windows Firewall, background supervision, restart/network recovery, LAN
  discovery, lifecycle parity, and a supported Windows host matrix.
- Publish a signed, checksum-pinned, provenance-attested server bundle and
  installers; enable support targets and install-command generation only after
  each target reaches `verified-release`.
- Implement the client Create Server paths for local supervision and guided
  remote installation, including preflight, health verification, backup,
  update, error recovery, and honest unsupported-host guidance.

Exit criteria: a new user can install, verify, operate, update, back up,
restore, and uninstall the same server contract on every advertised Tier-1
host without raw-port exposure, secret leakage, or undocumented manual repair.

#### Milestone 4 — Remaining first-release product scope

Implement each promised experience only after its focused security, storage,
authorization, realtime, migration, and recovery contract is approved.

1. Integrated message threads with E2EE inheritance, permissions, pagination,
   unread/notification/search behavior, deletion lifecycle, and cross-device
   recovery.
2. Unspoofable cross-server YUID discovery and multi-device E2EE DMs with key
   change, reinstall/recovery, blocking/reporting, metadata privacy, and
   compromised-server handling.
3. Integrated server calendar with durable backend storage, authorization,
   realtime synchronization, reminders, migrations, offline/error states, and
   connections back to conversations and voice.
4. Provider-neutral shared music rooms with a legally valid provider model,
   synchronized state, moderation, linked-account protection, reconnect, and
   coherent presence/navigation.

Exit criteria: each subsystem passes its backend/client/migration/realtime/
cross-device matrix and feels integrated with identity, roles, presence,
notifications, navigation, empty/error states, and accessibility. No subsystem
is accepted as an isolated screen or command-only prototype.

#### Milestone 5 — Release candidate engineering and product readiness

Finish `../maintainers/RELEASE_ENGINEERING.md` only after the product and security behavior is
frozen for the candidate.

- Freeze production version/schema/protocol numbers and publish supported-
  version, update, vulnerability, rollback, and end-of-support policies.
- Complete binary/native dependency and license review; produce final SBOMs,
  checksums, detached signatures, GitHub provenance, Windows code signing,
  macOS Developer ID/notarization, and the selected Linux signing/package
  policy. Signing secrets remain outside the repository.
- Run onboarding, join, administration, accessibility, keyboard/screen-reader,
  empty/error/offline, migration, backup/restore, and cross-feature product
  passes on every supported desktop and server target.
- Cut one exact release-candidate commit. From that same commit, run security,
  native MLS/vectors, E2EE, media, screen sharing, Windows, macOS, hosted Linux,
  server conformance, installer, upgrade/rollback, and product-readiness gates.
- Download the final assets independently and re-verify signatures, checksums,
  attestations, contents, version metadata, update behavior, and absence of
  secrets/builder paths. Perform the final production deployment and smoke
  test before publishing immutable release notes and assets.

Exit criteria: every advertised platform has a signed, independently verified
artifact from the exact tag; the production-like deployment runs that tag;
all documents and in-app release information match observed behavior; a human
explicitly authorizes the first supported public release.

#### Immediate execution order

1. Collect tomorrow's Windows/Linux pretest results and fix any launch,
   join, session, vault, messaging, or media blockers.
2. Run the real two-device encrypted-history recovery matrix and production
   backup/restore/deployment drill.
3. Run the two-client media-E2EE, off-LAN/TURN, and Windows/KDE screen-sharing
   matrices.
4. Complete real-host Linux/Windows server parity and the Create Server flow.
5. Approve and build threads, cross-server DMs, calendar, and shared music in
   that order.
6. Freeze the candidate, finish signing/policy work, run the exact-tag matrix,
   deploy, independently verify, and publish.

No public-release claim is justified yet. In particular, real Windows/WSL2
runtime mutation and native host integration, public installer signing,
external/TURN media, real multi-device E2EE, screen-sharing soak,
persistent-history
completion, threads, DMs, calendar, and music remain open.

On 2026-08-02, the Linux pretest artifact workflow was moved from the
unavailable private self-hosted runner to GitHub's hosted Ubuntu 24.04 x64
runner. The workflow now installs its desktop compilation prerequisites
explicitly before running the same shared native MLS/vector/Flutter validation,
neutral-source packaging, bundle inspection, smoke test, checksum, SBOM, and
provenance-attestation path. Hosted Linux run `30736129691` then passed this
complete path on commit `2078d02` and uploaded the `0.1.0-dev` x64 archive.
Hosted Windows run `30736452716` passed the corresponding native DLL, bundle
scan, packaged startup, evidence, attestation, and upload gates on the same
commit `2078d02`.
Both downloaded archives matched their published SHA-256 sidecars and contained
the required native runtime files. Ubuntu-hosted packaging does not replace
KDE/other-distribution runtime validation, and these remain unsigned pretest
builds rather than supported public releases.

The verified archives and their SHA-256, SPDX, evidence, and GitHub provenance
sidecars were published on 2026-08-02 as GitHub prerelease
`v0.1.0-dev.20260802`, targeting exact build commit `2078d02`. The prerelease is
the approved pretest distribution surface; it is non-draft, explicitly
unsigned/development-labeled, and does not supersede any full-public-release
security, signing, compatibility, or product gate.

The first real Linux launch of that prerelease against the production-like
Unraid node exposed a client/backend synchronization gap: the current client
required the authenticated `page` metadata added by the July 28 history API,
while the still-schema-3 deployed backend returned the older messages-only
shape. The exact result was the visible error “The server returned an invalid
message history page.” SSH deployment remained unavailable. The client now
accepts that legacy shape only for a cursorless initial load, presents the
latest messages as one non-pageable window, and continues to reject legacy
responses to cursor requests. Full paging and reconnect catch-up still require
the backend migration and production verification. Focused compatibility and
fail-closed tests, Flutter analysis, and all 82 routine Flutter tests pass.
Hosted Linux run `30739336303` and Windows run `30739337049` then passed the
complete native/vector/client, package-isolation, startup-smoke, evidence,
attestation, and upload gates from exact commit `87a883a`. Their downloaded
archives matched the published checksums and GitHub provenance. Corrected
prerelease `v0.1.0-dev.20260802.1` is the active pretest download; the
original prerelease is marked superseded.

The 2026-08-02 Nobara pretest then exposed two Linux blockers. Server-hosted
branding and ordinary attachment previews were still opened by Flutter's
default image/download client, bypassing the signed LAN route even though API,
realtime, upload, and LiveKit signaling already used it. Internet-hosted link
thumbnails therefore loaded while the same server's assets failed on a router
without NAT loopback. All client-fetched network assets now use the ApiClient
transport, retain the logical public HTTPS origin and signed attachment grant,
and dial the verified private TLS endpoint when LAN fallback is active.

The same test reported a Dart `Stack Overflow` while Linux verified the
Ed25519-authorized media-device roster, followed by the fail-closed media-key
timeout. Desktop media roster and envelope signature verification now use the
already-required libsodium runtime, with the package implementation retained
only as a fallback where libsodium is unavailable. Signature verification is
still mandatory; no media-encryption downgrade was added. Focused media,
transport, and envelope tests, Flutter analysis, and all 83 routine Flutter
tests pass locally. Exact-commit `9f9d637` hosted Linux run `30760003169` and
Windows run `30760008346` passed validation, package inspection, startup smoke,
evidence, attestation, and artifact upload. Their independently verified
archives and sidecars are published as prerelease
`v0.1.0-dev.20260802.2`; `.1` is marked superseded. A real Nobara/Windows
two-client retest is still required before either blocker is closed.

The same Nobara pass found that a successfully selected profile picture could
remain blank and never visibly update. The settings dialog's routed asset
scope was below Flutter's root navigator, and the client replaced its complete
current-member record with the profile PATCH response instead of merging the
confirmed profile fields into existing identity and presence. The asset scope
now wraps every navigator route, and successful profile changes immediately
merge the requested avatar/display name while preserving member identity,
role, online state, and voice presence. Widget coverage verifies a newly
selected data-image replaces the fallback avatar, model coverage verifies
explicit removal, Flutter analysis passes, and all 85 routine Flutter tests
pass. A replacement prerelease and real Linux retest remain required.

A subsequent Nobara/Windows pretest confirmed that verifier-only native crypto
was insufficient: when a second device joined, room-key-envelope X25519
agreement or Ed25519 signing could still hit a Dart `Stack Overflow`, after
which mandatory encryption setup timed out and both capture and call state were
torn down. Envelope agreement and signing now prefer packaged libsodium while
preserving the existing authenticated protocol. Windows screen sharing is also
video-first because forcing unvalidated WASAPI loopback audio into the same
capture request could crash, leave the call, or produce no video; Windows
system audio is temporarily disabled pending real validation. GIF avatars now
clamp omitted/zero frame delays to the browser-compatible 100 ms behavior
instead of decoding at CPU speed. Flutter analysis and all 86 routine Flutter
tests pass locally. Hosted artifacts and a real Nobara/Windows retest remain
required.

The next Nobara run still produced an immediate `Stack Overflow` while the
equivalent Windows build remained in a call for more than 30 minutes. Package
inspection identified platform drift: Windows carried the verified
`libsodium.dll`, but Linux relied on whichever libsodium ABI happened to be
installed by the distribution and could silently return to the pure-Dart path.
The Linux release builder now compiles checksum-pinned libsodium 1.0.20 from
the shared release manifest, bundles `lib/libsodium.so.26`, verifies the exact
agreement/signing symbols, and retains `$ORIGIN/lib` resolution. Release-mode
desktop verification fails with an actionable missing-runtime error rather
than silently falling back. A native signing/agreement smoke test and the
actual relocatable Linux archive build pass locally; the packaged Yappa process
also remained alive through its startup smoke window. Exact-commit `99441b4`
hosted Linux run `30769721831` and Windows run `30769722581` passed their
validation, packaging, and startup-smoke gates.

The installed Nobara process then reproduced the immediate overflow. Inspection
of its live process mappings confirmed it was loading the archive's bundled
`lib/libsodium.so.26`, disproving missing or undiscoverable native crypto as the
remaining cause. The solo-room leader path still performed unnecessary
pure-Dart YUID key reconstruction even though there was no recipient to sign an
envelope for, and room-key generation plus identity hashing still used
pure-Dart implementations. The coordinator now skips signing work when it has
no recipients, reads the stored 32-byte signing seed directly when delivery is
needed, and uses packaged libsodium for room-key randomness and SHA-256 hashing.
Failures are labeled by encryption stage so a remaining platform fault reports
where it occurred instead of only `Stack Overflow`. All 87 routine Flutter
tests and Flutter analysis pass locally. Exact-commit `58955c9` hosted Linux
run `30781786846` and Windows run `30781788007` passed validation, package
inspection, startup smoke, checksum/SPDX evidence, provenance attestation, and
artifact upload. The independently verified archives and sidecars are
published as prerelease `v0.1.0-dev.20260802.3`; `.2` is marked superseded.
The real Nobara/Windows call and screen-share matrix remains required.

As of 2026-07-28, the local workflow replacement is implemented. The retired
`build_desktop.yml` has been replaced by independent manual Linux, Windows, and
macOS workflows. Each is a thin wrapper around repository-owned scripts and
the same shared native MLS/vector/Flutter validation entry point. Release,
Flutter, and Windows libsodium versions and the sodium checksum are centralized
in `.github/release-versions.json`; action SHAs remain pinned at each `uses`
boundary where GitHub Actions requires a literal reference. Platform scripts
retain neutral-source builds, split symbols, native-library presence,
builder-path/secret/retired-transport scans, runtime-path inspection, and
packaged startup smoke tests. Failed build diagnostics are retained for 14
days. The deployment-safety test now reads all replacement workflows and
scripts collectively so splitting files cannot silently remove a gate.
The security workflow invokes that same shared client gate instead of
duplicating native/vector/Flutter commands. The release-critical Rust
toolchain is pinned to `1.96.1` in `rust-toolchain.toml`, mirrored in the
release version manifest, and protected against drift by the deployment policy
test.

Local verification passed YAML parsing, shell syntax, `git diff --check`, the
complete backend security suite, all 17 native MLS tests, all 25 pinned
official vector-reader tests, Flutter analysis, and all 58 Flutter tests. The
extracted Linux script also completed a neutral-source release build, bundle
inspection, and development artifact package. PowerShell syntax/runtime and
the Windows/macOS build scripts still require their hosted native runners, and
none of the three new workflows is release evidence until it passes on the
candidate branch and exact candidate commit. Later signed publishing workflows
remain separate release-engineering work.

The first hosted branch run on 2026-07-28 confirmed that the split Windows and
macOS wrappers, version exporter, exact Rust toolchain installation, and shared
client gate start correctly. Windows passed the complete native MLS, pinned
official vector, Flutter analysis, and Flutter test gate before entering its
release build. The macOS gate passed native Rust and official vectors, then
exposed three real portability gaps: libsodium was neither installed for Dart
tests nor bundled into the app, Dart MLS integration tests still skipped
macOS, and the LAN discovery test depended on the runner having a broadcast
route. The local follow-up now checksum-pins and builds the official libsodium
`1.0.20` source, exposes it to tests, installs and signs it in the app
Frameworks directory, enables the Dart MLS integration suite on macOS, and
targets loopback explicitly for protocol-level discovery tests while
production discovery retains broadcast. Linux analysis and all 58 tests plus
the deployment/secret policies pass after the fix.
The same first hosted Windows run passed the complete shared validation gate
and compiled `yappa.exe`; its bundle scan then correctly rejected a
runner-account path retained in Dart AOT through the default Pub cache. The
follow-up assigns clean neutral Pub caches to Linux, Windows, and macOS release
builds and removes Windows generated metadata before artifact compilation
rather than weakening the builder-path scan.

Hosted macOS run `30403399013` on commit `124cb3a` subsequently passed the
complete shared native MLS, official vector, Flutter analysis, and 58-test
gate; built the release app with checksum-pinned libsodium; verified code
signing, literal dotted entitlements, runtime search paths, and forbidden
bundle markers; kept the packaged executable alive through its smoke test; and
uploaded both the development artifact and diagnostics. This is valid hosted
macOS workflow evidence for that commit. Security run `30403401906` on the
same commit also passed. Windows again compiled the release executable and
packaged native dependencies, but its strict scan still found a builder-path
class in `app.so`. The scan remains enforced and now reports only the matched
marker class, without disclosing surrounding binary content, so the retained
path can be identified and removed on the next hosted run.

Exact-commit security run `30404138566` and macOS artifact run `30404136922`
also passed on commit `a46be12`. Windows run `30404136852` again passed shared
validation and compiled `yappa.exe`, then the enhanced diagnostic proved its
only match was lowercase `/users/`: a legitimate Yappa API route. The Windows
regex had applied case-insensitivity globally, causing its macOS `/Users/`
builder-path alternative to reject `/users/`. The local correction scopes
case-insensitivity to drive-letter `C:\Users\...` paths and retired hostname
markers while retaining case-sensitive `/Users/`, `/home/`, and private-key
checks. A policy regression test prevents the false-positive pattern from
returning.

Exact-commit security run `30405285412`, macOS artifact run `30405281961`,
and Windows artifact run `30405281982` passed on commit `4140abd`. The Windows
run passed the complete shared native MLS, official-vector, Flutter analysis,
and 58-test gate; built the release executable with its pinned native
dependencies; passed the corrected builder-path and secret-marker inspection;
kept the packaged executable alive through its smoke test; and uploaded the
development artifact and bounded diagnostics. The macOS run repeated its
signing, entitlement, runtime-path, bundle inspection, smoke, and artifact
checks successfully. The temporary candidate-branch push triggers used to
collect this evidence were then removed; desktop artifact workflows are manual
again. Hosted Linux remains pending because its required self-hosted runner was
unavailable; the equivalent repository-owned Linux script has passed locally
from a neutral source tree, including native dependency, path, marker,
packaging, and startup-smoke checks.

The portable-server phase began on 2026-07-28 with a versioned shared install
manifest and JSON Schema under `server/`. The manifest binds the centralized
development version to exact Tier-1 targets, artifact publication state,
configuration/database schemas, prerequisites, network exposure, required
capabilities, health checks, and lifecycle commands. Its validator rejects
support/command generation before a target is release-verified and rejects a
published artifact without HTTPS download, SHA-256, and detached-signature
metadata. The current manifest remains explicitly unpublished and disables
client command generation and local supervision.

The Linux wrapper preflights the local development server tree and provides
safe start/stop/status/log/backup/verify plus checksum-pinned fresh-install
restore. Restore assembles the selected runtime and decrypted state privately,
validates its configured database, integrity, schema and identity, refuses
merge/overwrite, and leaves the atomic final installation stopped. Focused
positive and adversarial tests and the complete backend/security suite pass
locally. The PowerShell wrapper reads the same contract and safely dispatches
the implemented canonical lifecycle into an explicit WSL2 distribution. Its
hosted argument contract passes, but no real WSL2 workload or native Windows
service/firewall behavior is support evidence yet. Signed bundles, remote
installation, native Windows service/firewall integration, cross-platform
discovery, and every release Tier-1 conformance run remain required.

A deterministic canonical server bundle is now implemented behind
`.github/scripts/build-server-bundle.sh`. It stages only runtime files,
normalizes archive order, ownership, timestamps, and gzip metadata, embeds the
centralized development version plus exact source commit/timestamp, rejects
generated state and secret markers, refuses overwrite, and emits a SHA-256
sidecar. The backend suite proves repeat builds are byte-identical, validates
the checksum/content/metadata, and runs the extracted non-mutating installer;
security CI performs the real build. The artifact remains deliberately
unpublished and unsigned. Signing, SBOM/provenance, tagged-release publication,
manifest activation, and remote installer consumption remain open.
On 2026-07-29, bundle coverage exposed that the explicit allowlist had fallen
behind `server.js` and omitted its local `storage-capacity.js` dependency. The
allowlist now includes that module, and bundle construction fails unless every
relative CommonJS dependency reachable from the staged `src/*.js` files is
present inside the staged source tree. The extracted-bundle regression test
also removes the module deliberately and proves that verification fails. The
complete backend/security suite passes with this correction. This changes only
the unpublished development artifact; no running backend or database contract
changed, so no Unraid deployment was required.

The Linux front end now consumes that development artifact locally: a caller
must supply the bundle, exact SHA-256, and a new absolute install directory.
The installer verifies digest, single versioned root and embedded metadata;
rejects traversal, links, special files, merge and overwrite; installs under a
private root; and runs normal preflight before startup. Tests prove wrong
digests, existing destinations, and a checksum-valid symlink archive fail
without creating the requested install. Remote fetching remains disabled until
publisher authentication exists.

Operational installation verification is now implemented locally. It requires
private configuration/data/identity modes, one persistent identity, writable
storage, current schema and SQLite integrity, all canonical containers running
with a healthy backend, a valid Ed25519 server challenge proof, matching routed
API identity over the configured LAN or certificate-verified public origin, a
real Socket.IO HTTP/1.1 WebSocket upgrade, and a reachable guarded LiveKit
route. Focused tests exercise the complete LAN verifier, tampered identity
signature, wrong schema, and extracted bundle inclusion. External
reachability, forced TURN, and real media remain explicit separate gates.
The documented read-only SSH attempt to `root@PRIVATE_LAN_IP` on 2026-07-28
was denied because no approved key was available. No password was requested.
This verifier is therefore committed but not deployed to Unraid; the repository
is ahead of production for these operator-only files.

As of 2026-07-24, newly created text feeds default to the non-downgradable
`e2ee` version `1` contract. The backend writes that mode at channel creation,
rejects every legacy plaintext message, upload, edit, preview, or delete path
for the feed immediately, and relies on the database downgrade trigger as a
second boundary. The creating owner client enrolls its MLS device, initializes
the group, and synchronizes membership before treating the selected feed as
ready. Voice decks and existing text feeds are unaffected; existing plaintext
history remains explicitly `legacy` version `0` rather than being relabeled or
silently copied. Backend authorization and schema tests prove the default,
plaintext rejection, and downgrade failure. The backend change is deployed and
healthy on Unraid. A real second-device join/removal/reinstall exercise remains
part of release priority 4 above.

### 2026-07-24 Pretest Checkpoint

The production node and current Linux release client now use literal public-IP
HTTPS/WSS with no generated DNS connection. The trusted short-lived IP
certificate, API route, Socket.IO upgrade, LiveKit `/rtc` route, signed LAN
fallback, and saved LAN-route migration are verified. Node 22 link-preview
lookup compatibility and safe fallback cards are deployed; private-target
blocking remains covered by the authorization suite.

The manual Windows artifact workflow now pins and checksum-verifies the
official libsodium runtime, validates the MLS and sodium DLLs are packaged, and
launches the packaged executable for an eight-second runtime smoke test before
including a pretest README. It also separates Flutter debug symbols,
remaps Cargo registry paths out of the MLS DLL, and rejects builder-account,
retired-hostname, Codex-key-label, and private-key markers across the bundle.
A current hosted Windows workflow run and real Windows
connection/vault/media execution are still required before treating that
artifact as a validated release.

The first current hosted Windows attempt reached compilation but failed under
Visual Studio 18 / MSVC 14.51 because `webview_all_windows` 1.2.1 still enables
legacy `/await`, and the updated STL promotes its experimental-coroutine
deprecation to error `STL1011`. Yappa now scopes Microsoft's documented
compatibility definition only to the WebView plugin target; no project-wide
warning suppression was added. Static policy checks pass, but the hosted
Windows job must be rerun to prove compilation and packaging.

## First Public Release Product Pillars

The following capabilities are part of the intended first full public
release, not commitments for the next pretest artifact. Their detailed
product and technical designs must be completed before implementation.

### Integrated Message Threads

Text feeds should support focused, message-rooted side conversations without
forcing people to create or configure another channel. A thread should feel
like a natural expansion of its root message: visible context, one-click
opening and reply, predictable back navigation, and useful activity previews
in the parent feed. The first design is for threads inside ordinary text
feeds; forum-style post channels are a separate future product decision.

The design must resolve and implement:

- Thread creation from eligible messages, replies, editing and deletion,
  participant views, links, compact parent-feed previews, and clear behavior
  when the root message or its author is deleted.
- Exact inheritance of the parent feed's membership, role permissions,
  retention, moderation, and E2EE mode. A thread must never become a hidden
  route around channel access or expose encrypted root/reply content as
  plaintext metadata.
- For E2EE feeds, authenticated encrypted thread context and reply envelopes
  that bind each reply to the server, channel, root message, sender device, and
  current MLS epoch without creating a downgrade or cross-thread replay path.
- Realtime creation/reply/edit/delete propagation, deterministic ordering,
  pagination, offline send/retry and deduplication, reconnect catch-up,
  cross-device drafts where supported, and conflict handling.
- Per-thread follow/mute state, mention behavior, notification policy, unread
  counts, read markers, jump-to-message behavior, and parent-feed activity
  indicators that remain understandable at large-server scale.
- Search and moderation that respect encryption and access boundaries,
  rate/size limits, spam controls, auditability for moderator actions, and
  retention/backup/restore behavior.
- Accessible keyboard and screen-reader navigation, narrow-window behavior,
  empty/error/offline states, and a responsive presentation that does not
  permanently split the chat surface into competing modules.
- Backend schema, migrations, authorization, serialization, APIs, realtime
  events, negative tests, client state, and production deployment, followed by
  real multi-client and cross-device validation.

### Cross-Server Identity and Direct Messages

Yappa IDs (YUIDs) are intended to identify the same person across independently
hosted servers and to support private relationships that are not owned by one
server. The current foundation derives the 20-character YUID from a SHA-256
digest of an Ed25519 public key and requires a server-specific, nonce-bound
signature during authentication. That prevents a server client from choosing
another person's YUID without the corresponding private key, but it is not yet
a complete global identity or DM system.

The design must resolve and implement:

- A canonical identity document and proof format that binds the full public
  key, YUID, protocol version, and key purpose. Security checks must compare
  and verify the full key rather than trusting the shortened display
  identifier alone, with collision and malformed-encoding tests.
- A discovery model that does not require publishing every user's server
  memberships or making YUIDs globally enumerable. Contact codes, invitations,
  mutual-server discovery, and explicit lookup consent must be evaluated
  against spam, stalking, scraping, and account-correlation risks.
- A user-verifiable identity view with safety-number or QR comparison,
  verified-contact state, clear key-change warnings, and no implication that a
  cryptographic key proves a person's civil identity.
- Multi-device identity and recovery semantics. New devices, reinstall,
  backup/restore, lost or stolen devices, revocation, rotation, and deliberate
  identity replacement must not silently let a server or attacker impersonate
  an established contact.
- A server-independent DM routing model or an explicitly trusted home-service
  model, including offline delivery, retries, ordering, attachments,
  notifications, retention, deletion, portability, and behavior when one
  participant's usual server is unavailable.
- End-to-end encrypted one-to-one and group-DM sessions built on reviewed
  protocols, with authenticated device membership, forward secrecy,
  post-compromise recovery, replay protection, transcript consistency, and
  fail-closed handling. Existing server-channel MLS code is useful evidence,
  not automatic proof that the DM topology is safe.
- Blocking, message requests, rate limits, spam controls, reporting that does
  not silently expose unrelated plaintext, abuse-evidence choices, and
  protection against blocked users evading controls through another server.
- Backend storage, authenticated APIs, realtime delivery, migrations,
  cross-device synchronization, backup/restore boundaries, negative
  authorization tests, independent protocol review, and real clients on
  separate servers before public-release claims.

### Channel Categories and Server Apps

Added 2026-12-09 (backend schema 9, `server/src/channel-layout.js`):

- Categories are shared server state: `channel_categories` (name, position)
  and `channels.category_id`. Server apps are placed among channels through
  `server_app_placements` (app id, category, position). Channels and app
  placements share one `position` ordering; categories have their own.
  Entries without a category are listed above the first category.
- Every channel list sent by the backend (`server:hello`, `server:update`,
  `GET /api/channels`, the admin channel routes, sign-in responses) carries
  `layout: {categories, apps}`, and every channel carries `categoryId`.
  Placements are sent for every known app whether or not this account can
  open it; the client hides apps it cannot open but keeps their place.
- Owner-only routes: `POST/PATCH/DELETE /api/admin/categories[/:id]` and
  `PUT /api/admin/channel-layout`. The layout route takes the complete order
  (`uncategorized` items plus each category's items) and refuses, with 409
  `layout_out_of_date`, any layout that does not list every current category,
  channel and app exactly once. Deleting a category moves its entries, in
  order, below the uncategorized ones. `POST /api/admin/channels` accepts an
  optional `categoryId`; without it the new channel joins the category of the
  last channel of the same type. Every change emits `server:update`.
- Turning app tabs on or off (2026-12-10, client only, no backend change):
  every app keeps its own `enabled` setting and PATCH route (calendar, file
  library, DJ, TTS custom voices, agents). Server Admin > All apps
  (`client/lib/features/admin/apps_admin_section.dart`) lists them with one
  switch each, from the registry `serverAppSwitchesFor` in
  `server_app_switches.dart`. A new app tab joins by adding its id to
  `ServerAppIds`, an icon to `serverAppIcon` and one entry to that registry.
  An app that is off has no tab for anyone; this now includes Agents, whose
  tab used to stay visible to its managers while off. Verified by widget
  tests only, not against a live server.
- Client: `SidebarLayout` (`client/lib/models/channel_layout_model.dart`)
  builds the sidebar and computes moves. The owner drags channels, apps and
  category headings (or uses Move to Category), and the move is shown at once
  and undone if the server refuses it. Collapsed categories are local to the
  device. Edit Category (`_CategorySettingsDialog` in `channel_sidebar.dart`)
  has Overview (name) and Permissions pages; Permissions is a placeholder
  where per-role category permissions and syncing them to the category's
  channels belong once roles exist, which will need new backend fields on
  `channel_categories` and a sync flag per channel. Opening an app replaces the chat area (`_MainAreaSlot` in
  `shell_screen.dart`). A backend without `layout` gets the old fixed Text
  Feeds / Voice Decks grouping with no category editing.
- Adding an app later: add its id to `KNOWN_APPS` (backend) and
  `ServerAppIds` (client), give it an icon and a main-area panel, and decide
  its visibility. The schema needs no change; `ensureAppPlacements` adds its
  placement row, above the first category, the next time the server starts.
- Verified by `server/test/channel_layout_integration.js` (fresh and
  schema 8→9 databases, authorization, validation, realtime layout,
  rearranging, deleting) and `client/test/channel_layout_test.dart` (layout
  building, moves, request body, sidebar rendering, rename/delete, and a
  drag). Not yet tried in a real client against a real server and not
  deployed to Unraid.

### Roles and Permissions

Added 2026-12-09 (`server/src/roles.js`, no schema change; the role lives in
the existing `users.role` text column):

- Three built-in roles: `owner` (one account, set when the server is first
  claimed, never changes), `admin` and `member`. Each role has a permission
  set. Route handlers call `hasPermission(user, permission)` or the
  `requirePermission(permission)` guard in `server.js`; they no longer compare
  role names. Unknown role names are treated as `member`.
- Permissions an admin has: `manageServer` (name, branding, storage and
  retention settings, member rules), `manageChannels` (channels, categories,
  layout), `manageMembers` (kick, ban, unban, see bans), `manageMessages`
  (`/clear`, deleting others' plaintext messages), `manageCalendar`,
  `manageDj` (settings, playback controls, no per-person queue limit),
  `manageTts` (text to speech settings and voices),
  `moderateVoice` (disconnect from a call, server mute, server deafen; see
  "Voice Moderation" below),
  `manageFiles`. In the calendar, files and DJ areas a manager sees and uses
  everything regardless of the view/add role lists; those lists still name
  only `owner` and `member`, and an admin counts as `member` in them.
- Owner only, not grantable: changing roles (`manageRoles`), backend updates
  (`manageUpdates`), revoking another account's media device, initializing an
  encrypted channel's MLS group, and deleting another person's message in an
  encrypted channel. The last two stay with the owner because clients verify
  them against the owner flag in the MLS credential directory; an encrypted
  channel an admin creates becomes usable when an owner device is next
  online to initialize it.
- Rank: owner > admin > member. Kick and ban only work on a strictly lower
  role, so admins cannot remove each other or the owner
  (`cannot_kick_equal_role`, `cannot_ban_equal_role`). Kicking or banning an
  account resets it to `member`.
- Voice Moderation, added 2026-12-10 (`server/src/voice-moderation.js`, no
  schema change). `POST /api/admin/voice/members/:userId` with
  `{action: "disconnect" | "mute" | "deafen", enabled}` needs `moderateVoice`
  and a strictly higher role than the target (`cannot_moderate_equal_role`).
  Server mute and deafen are per account and kept in memory: they follow the
  member between decks, devices and reconnects, and a backend restart lifts
  them. The server reports them as `voiceState.serverMuted` and
  `voiceState.serverDeafened` in member lists and `voice:state` answers, and
  forces `micMuted` (and `audioMuted` when deafened) in what it reports, so a
  moderated member cannot unmute through `voice:state`. The member's sockets
  get `voice:moderation` (`action`, `enabled`, `message`). Disconnect clears
  the member's deck presence, which re-keys the call (`media:e2ee:state`),
  and their client leaves the LiveKit room on the event; they may rejoin.
  Enforcement is by Yappa clients: the member's app closes the microphone or
  output and blocks the toggles, and every other app plays a server-muted
  member at zero volume. The backend does not call the LiveKit server API
  (the backend container has no route to it in the default compose file), so
  a modified client could still ignore a server deafen, or keep publishing
  audio that unmodified clients do not play. The client holds the member's own
  mute choices from before and returns to them when the flags are lifted.
  The permissions block gains `canModerateVoice`; clients treat a missing
  flag as false. Tests: `server/test/voice_moderation_integration.js`,
  `client/test/voice_member_menu_test.dart`. Not yet tried in a real call.
- `GET /api/roles` (any signed-in account) lists roles and permissions.
  `PATCH /api/admin/members/:userId/role` (owner only) accepts `admin` or
  `member`. It updates the member's live sockets, sends them
  `permissions:update` (`role`, `permissions`, `bans`) and broadcasts
  `presence:update` so every member list shows the new role. HTTP requests
  already read the role from the database each time.
- The `permissions` block in sign-in, `/api/auth/me` now comes from
  `permissionsFor(user)`: the six older flags plus `role`,
  `canManageMembers`, `canManageMessages`, `canManageCalendar`,
  `canManageDj`, `canManageFiles`, `canManageRoles`, `canManageUpdates`.
  A client on an older server treats missing new flags as "owner only".
- Routes a role may not use answer 403 `permission_required`; owner-only
  routes still answer `owner_required`.
- Client: Server Admin opens for admins (Server Updates hidden), Server Admin
  > Roles lists members with a Member/Admin picker for the owner
  (`roles_admin_section.dart`), the member list shows a shield and "Admin",
  and kick/ban/`/clear` follow the permission flags.
- Room to grow: custom roles need a roles table keyed by the same
  `users.role` value with stored permission sets, then per-category and
  per-channel overrides resolved inside `hasPermission`; the DJ per-person
  queue limit can become a per-role value read where `manageDj` is checked.
- Verified by `server/test/roles_integration.js` (role model, every route
  group before and after promotion, owner-only routes, rank rules, realtime
  update, demotion) and `client/test/roles_test.dart`. Not yet tried in a
  real client against a real server.

### Owner Moderation Tools

Since the roles work above, "owner only" in this section means the
`manageMessages` permission for clearing and `manageMembers` for kick and ban.

Added 2026-12-09 (`server/src/moderation.js`, no schema change):

- `POST /api/channels/:channelId/messages/clear` (owner only) removes messages
  from a plaintext text channel: the newest `count` (1-1000), everything
  `since` a time, or `all`, optionally limited to one `userId`. It detaches and
  deletes the messages' attachments like single deletion, removes at most
  10,000 messages per request and reports `more`, and broadcasts
  `message:bulk-delete` with the removed ids, or `reload: true` above 2,000.
  Encrypted channels answer `clear_unsupported_encrypted_channel`, because the
  server cannot read or selectively remove that history.
- The client turns `/clear 50`, `/clear today`, `/clear week`, `/clear all`
  and an optional `@name` into that request (`slash_commands.dart`). "Today"
  starts at local midnight on the sender's computer and "week" is the last
  seven days. It always confirms first. Any other text beginning with `/` is
  still sent as an ordinary message.
- Command helper (2026-12-09): `slashAssistFor` in `slash_commands.dart`
  works out, for the text typed so far, the command's syntax parts and the
  choices for the part being typed; `SlashCommandPanel` shows them above the
  message box. Tab takes the highlighted choice. Enter takes it only while
  the typed part is unfinished or required (or after the arrow keys were
  used); otherwise Enter sends. Accounts that cannot use a command are not
  shown it. New commands need an entry in `slashAssistFor` and
  `parseSlashCommand`; a test checks that every completion parses.
- Emojis in the message box (2026-12-15, client only, no server change):
  an emoji button next to Send opens `EmojiPicker` (`emoji_picker.dart`),
  a searchable, grouped grid with a Recently Used row kept in the local
  preference `yappa_recent_emojis` (per computer, like other picker state).
  Shift-click keeps it open. Typed shortcodes use the same names as GitHub
  and Discord (`:sob:` -> 😭): `ShortcodeEmojiFormatter` turns a known code
  as its closing colon is typed, `:` plus two characters opens emoji
  suggestions in `SlashCommandPanel` (Enter or Tab takes one), and
  `replaceShortcodes` turns any left over (pasted text) when sending or
  editing. A colon only opens a code at a word start, so `10:30` and links
  are left alone. The emoji list `emoji_data.dart` is generated from
  GitHub's MIT gemoji list by `client/tool/generate_emoji_data.py`, capped
  at Unicode 14.0 so Windows 10 and older Linux emoji fonts draw every
  entry. The button is hidden below 280 px (narrowest voice chat panel);
  shortcodes still work there. The reaction dialog now shows the same
  picker under its six quick reactions. Messages still carry plain Unicode,
  so encrypted channels and older clients see the same emoji.
- `POST /api/admin/members/:userId/kick` (owner only) deletes the member's
  sessions, disconnects their sockets and sets `users.kicked_at` (schema 8),
  which hides them from the member list until their next sign-in clears it.
  The account remains and can sign in again. The member list's right-click
  menu offers Kick and Ban to the owner for everyone except the owner and
  themselves.
- Kick and ban send the affected member's own sockets `session:ended`
  (`reason`, `message`) before disconnecting them, and the client returns to
  sign-in with that message. As a fallback for a missed event, a server-side
  disconnect or a reconnect refused for an invalid or banned session makes
  the client re-check its session over HTTP (at most once per ten seconds).
  The first build (`c15d135`) left a kicked client on "server unreachable"
  and left the member listed as offline; reported by the owner on 2026-12-09.
- `/clear` did not run in ordinary feeds in `c15d135`: the message box sends
  through `onSendWithAttachments` there, and only the text-only path parsed
  commands. Both paths now share one interception point, and the widget tests
  type `/clear` into a real `ChatArea` wired the way the shell wires it.
- Server Admin → Bans lists active bans with Unban, using the existing ban
  routes. Before this there was no way to lift a ban from the client.
- Channel deletion now removes the channel's MLS state, delivery messages,
  device cursors, encrypted events, encrypted attachments (and their files),
  and history-recovery transfers before deleting the channel row. Previously
  any channel with encrypted state failed with a foreign-key error (HTTP 500).
- Encrypted channel startup: the backend answers
  `mls_group_not_initialized` to a delivery fetch for a channel with no group
  state. The client treated that as fatal before the owner could initialize
  the group, so every new or duplicated text feed stayed on "Preparing
  encrypted messaging". `MlsChannelRuntime.synchronize` now treats that answer
  as "nothing to receive yet" and the test double behaves like the backend.
- Verified by `server/test/moderation_integration.js` and
  `client/test/moderation_ui_test.dart`. Not yet exercised in a real client:
  the encrypted-feed fix in particular has only been run against the test
  double, and a real feed may still stop at a later step.

### Integrated Server Calendar

First slice implemented on 2026-12-09 (backend schema 7, client UI):

- Server Admin → Calendar lets the owner turn the calendar on, choose its IANA
  time zone from the server's own list, and choose which roles can view it and
  which can add and edit events. Only `owner` and `member` exist today; the
  settings store role-name lists so real roles can slot in later. Edit access
  is always a subset of view access, and the owner always has both.
- Events have a title, optional place and details, and either a start/end
  date and time or an all-day date range. Anyone with edit access can change
  or delete any event.
- Backend: `server/src/calendar.js`, mounted from `server.js`. Routes are
  `GET /api/calendar`, `GET /api/calendar/timezones`,
  `PATCH /api/calendar/settings`, and `GET/POST/PATCH/DELETE
  /api/calendar/events`. Timed events are stored as UTC instants and all-day
  events as dates. The client sends and receives wall-clock times on the
  calendar's own clock and the server converts them, so the client needs no
  time-zone database. A wall time that occurs twice resolves to its first
  occurrence; one that never occurs moves forward by the gap.
- Time zone (schema 21, 2026-12-15): the calendar follows the time zone of
  the machine hosting the server unless the owner picks one
  (`calendar_settings.timezone_mode` = `host` or `custom`; the picked zone
  stays in `timezone` so switching back restores it). The backend container
  runs in UTC, so the host's zone comes from `YAPPA_HOST_TIMEZONE` in `.env`
  when an operator sets it, else `data/host-timezone`, a one-line
  file written by `start-yappa.sh`, `update-in-place.sh` and every
  once-a-minute run of `backend-updater.sh` (timedatectl, the
  `/etc/localtime` link, `/etc/timezone`, Unraid's `/boot/config/ident.cfg`,
  then matching `/etc/localtime` against the zone files). Fallbacks:
  `TZ`, the process zone, `UTC`. The backend re-reads
  it every 30 s and sends `calendar:changed` when a host-following calendar's
  zone changes. Managers see `timezoneMode` and `hostTimezone` in
  `GET /api/calendar`; `PATCH /api/calendar/settings` takes
  `timezoneMode` (`host`/`custom`), and a `timezone` implies `custom`. The
  schema 20→21 migration treats a stored `UTC` (the old default) as never
  chosen, so it follows the host; any other stored zone stays custom.
  Existing servers get the file once the updated backend-updater helper (or
  a manual `update-in-place.sh`) has run on the host; until then they keep
  the process zone, which is UTC in Docker.
- Realtime: `calendar:changed` carries no content. Event changes are sent only
  to sockets whose account can currently view the calendar; settings changes
  are sent to everyone because they grant or remove access. Clients refetch.
- Client: `CalendarMonthPanel` (month grid with the selected day's events),
  `CalendarEventEditor`, `CalendarAdminSection`, and a Calendar entry in the
  channel sidebar (see Channel Categories and Server Apps) that appears only
  when the account can view the calendar and opens the calendar in the main
  area. The earlier top-bar button and dialog were removed. A client
  talking to an older backend hides the calendar and tells the owner the
  backend needs updating.
- Verified by `server/test/calendar_integration.js` (time-zone maths including
  daylight-saving gaps and overlaps, the schema 6→7 migration, authorization
  for signed-out, member and owner accounts, hidden and disabled calendars,
  input limits, range queries, and realtime signal scoping) and
  `client/test/calendar_test.dart` (models, layout at several window sizes,
  and the editor). It has not been run in a real client against a real server
  and is not deployed to Unraid.

Second slice, 2026-12-09 (backend schema 11, client UI):

- Events have a colour from a preset palette (stored as `#rrggbb`, empty for
  the default accent). All-day events are filled with it in the month grid,
  timed events get a coloured stripe, and the day panel cards carry a colour
  bar.
- Details support bold, italics and links through a small markup kept as plain
  text (`**bold**`, `*italic*`, `[text](https://…)`, bare links). The editor
  has Bold, Italic and Add link buttons and a live preview. Parsing and
  rendering live in `client/lib/features/calendar/calendar_rich_text.dart`;
  only http, https and mailto links open.
- A custom colour button opens the shared `YappaColorWheel` (from App
  Settings) with brightness and hex entry (`calendar_color_picker.dart`); the
  backend already accepts any `#rrggbb`. Double-clicking a day (two clicks
  within 400 ms, without delaying single clicks) opens New event on it for
  accounts with edit access.
- Events carry up to 10 files or pictures. `POST /api/calendar/attachments`
  (edit access) stores a pending upload in `calendar_attachments`; saving an
  event with `attachmentIds` links them in order and deletes ones taken off.
  Leaving `attachmentIds` out keeps the current files. Events are serialized
  with `color` and `attachments` (each with a signed
  `/api/calendar/attachments/:id/content` link). Pending uploads are swept
  after 24 hours. These are plaintext files, separate from the chat
  `attachments` table because that table requires a channel; see the security
  plan.
- Month changes slide the grid sideways (forwards from the right, backwards
  from the left) with a cross-fade, the loading bar no longer shifts the grid,
  and the neighbouring months are prefetched and cached so flipping does not
  flash an empty grid.
- Density pass: calendar header, grid padding, cells and the day panel are
  tighter, and the header plus its divider are 58 px so the divider lines up
  with the member list heading. Channel sidebar rows, category headings and
  voice deck member rows are about a third shorter with smaller corner radii.
- Verified by `server/test/calendar_integration.js` (schema 10→11 migration,
  colour validation, upload authorization and type limits, pending-upload
  ownership, signed downloads and their revocation when the calendar is hidden,
  file deletion on edit and delete) and `client/test/calendar_test.dart`
  (markup parser and link safety, colour/attachment models, editor formatting,
  link dialog, attachments, month slide, header alignment). Not yet run in a
  real client against a real server, and schema 11 is not deployed to Unraid.

Not in this slice: recurrence, RSVP and attendance, reminders and
notifications, agenda/day/week views, links to channels or voice decks,
search, per-event ownership rules, audit history, import/export, and any
end-to-end encryption of calendar content.

Each server should have a first-class calendar that works equally well for a
small friend group and for organized, large-scale community events. It should
not feel like an embedded third-party calendar or an isolated administration
module.

The design must resolve and implement:

- Calendar browsing with useful agenda, day, week, and month presentations
  appropriate to desktop window sizes.
- Event creation, editing, cancellation, duplication, and deletion with clear
  ownership and server-role permissions.
- Titles, descriptions, locations or links, start/end times, all-day events,
  time zones, recurrence, capacity, and reminders without ambiguous daylight
  saving behavior.
- RSVP states, attendee visibility, waitlists or capacity behavior where
  appropriate, and realtime updates across devices.
- Connections to existing server concepts such as channels, voice decks,
  people, roles, notifications, and presence without silently expanding access
  to private content.
- Search, filtering, accessible notifications, conflict/change handling,
  offline/retry behavior, auditability for important organizer actions, and
  sensible behavior for deleted users or channels.
- Backend storage, APIs, serialization, realtime propagation, migrations,
  authorization/abuse tests, backup/restore coverage, and deployment
  verification.
- A documented privacy model for event content and attendance. Whether any
  calendar fields require E2EE must be decided explicitly rather than implied
  by Yappa's encrypted messaging.
- Later import/export or interoperability, such as standards-based calendar
  files, only after the native Yappa experience and security boundaries are
  defined.

### Integrated Shared Music

Each server should be able to host a persistent social listening space inspired
by the best parts of the early plug.dj experience: people can discover, queue,
listen, vote, and watch together through a dedicated interface without typing
commands in chat or making a bot join a voice deck.

The experience should include a visible current track, ordered shared queue,
who queued each item, participant/presence context, playback progress, vote
skip and moderation controls, provider/source attribution, and either an
available music video or an intentional visualizer/artwork experience. Queue
and playback transitions should feel connected to the server rather than like
an external player pasted into Yappa.

The detailed design must be provider-neutral until current APIs, licenses, and
playback terms are verified. YouTube, SoundCloud, and Spotify differ
substantially: a linked Spotify account may only permit playback through that
member's authorized player and subscription, and one provider's URL or search
result does not imply Yappa may restream its audio to everyone. Before choosing
an architecture, verify each provider's current official SDK/API terms,
embedding rules, account requirements, quotas, attribution, commercial-use
limits, and synchronization restrictions.

The design must resolve and implement:

- A reusable rich-presence model rather than a music-only status field.
  Optional Spotify linking may power consented listening presence, while the
  same presence foundation can later represent other Yappa activities without
  exposing them by default. Spotify linking and library access are not
  prerequisites for the shared music experience.
- A strict separation between catalog identity and playback delivery. A track
  identified through any provider may be mapped to an authorized playback
  source only where both providers permit that integration, and then only with
  deterministic metadata matching, explicit source attribution, mismatch
  reporting, and user control. Catalog access never grants Yappa permission to
  obtain or redistribute the recording from elsewhere.
- Whether playback is synchronized individual provider playback, an approved
  embed, server-relayed content, or another licensed model for each source.
  Yappa must not download, rebroadcast, proxy, or strip protection from media
  without explicit authorization. Command-line extraction or downloader tools
  such as `yt-dlp` are not an approved public-release playback architecture
  unless the applicable provider and rights holders explicitly authorize the
  exact use.
- OAuth/account linking with minimum scopes, secure token storage, revocation,
  expiry/refresh handling, account unlinking, log redaction, and a useful
  experience for people who do not link a provider.
- Canonical queue items across providers, duplicate handling, unavailable or
  region-restricted tracks, explicit-content information where available,
  videos, artwork/metadata, and a local visualizer fallback.
- Authoritative synchronized playback state, clock drift correction,
  reconnect/late-join behavior, host failure, provider errors, and a clear
  distinction between shared queue state and playback occurring on each
  person's device.
- Vote-skip policy, thresholds, rate limits, queue permissions, owner/moderator
  controls, history, abuse resistance, and fair behavior as participants join
  or leave.
- Connections to server presence, profiles, notifications, and chat that are
  useful but never require command syntax or a voice bot.
- Privacy controls for listening activity and linked-provider identity, plus
  clear disclosure of data sent to external providers.
- Backend persistence, APIs, serialization, realtime propagation, migrations,
  authorization tests, provider-adapter tests, failure simulation,
  cross-device runtime validation, backup/restore boundaries, and production
  deployment.

An original Yappa interaction and visual design should be developed rather
than cloning plug.dj or another product's protected assets or exact interface.

As a preliminary provider constraint check on 2026-07-28, Spotify's official
Developer Policy prohibited non-interactive internet webcasting and products
integrated with streams or content from another service, while YouTube's
official API Developer Policies prohibited downloading, separating, or
redistributing YouTube audiovisual content without the required approval.
Consequently, optional Spotify rich presence is not coupled to music-room
playback, and `yt-dlp`-style extraction is not a release architecture. These
policies must be rechecked during detailed adapter design because provider
terms can change.

## Voice Channel Side Chat

Added 2026-12-09 (schema 10, deployed by Tristan with later releases).

- Every voice channel carries its own text feed, the same machinery as an
  encrypted text feed: MLS group per channel id, encrypted events and
  attachments, history recovery. Like Discord, the chat belongs to the channel
  rather than to the current call, and every member who can see the channel
  can read it.
- Backend: `channelHasTextFeed()` in `server/src/server.js` replaces the old
  `type === 'text'` guards on message, MLS, attachment, history and preview
  endpoints. Voice channels are created at `e2ee`/`1`; schema 10 migrates
  existing voice channels (see `server/MIGRATIONS.md`). Plaintext is still
  rejected by the encrypted-channel checks, so there is no legacy voice chat.
  The owner's `/clear` endpoint stays text-only (it cannot clear encrypted
  history anyway).
- Client: `ChatChannel.hasTextFeed` (text, or voice at `e2ee`) replaces the text-only checks in AppState's
  sync/send/edit/delete/upload paths. The owner client initializes each voice
  channel's MLS group when it first opens it, exactly like a new text feed.
  The chat replaces the member list for a voice deck: `ShellScreen` drops
  the member sidebar and passes `voiceChatWidth` to `ChatArea`, which draws
  the feed full height on the right (`_VoiceDeckWithSideChat`) with a drag
  handle. The width (`_widePanelWidth`, 280 to 760 px, leaving the call at
  least 360 px) is shared with the calendar, whose selected-day column takes
  the member list's place the same way (`CalendarMonthPanel.dayPanelWidth`).
  Push-to-talk key presses are ignored while a text field has focus, and taps
  in the panel do not hand keyboard focus back to the call.
- Media in encrypted feeds, 2026-12-10: attachments in voice channel chats
  and encrypted text channels render with the same tiles as legacy channels
  (`_ImageAttachmentTile`, `_FileAttachmentTile` in `message_list.dart`).
  An attachment with an empty `url` is encrypted; its picture or small text
  preview comes from `DecryptedAttachmentCache` (memory only, see
  SECURITY_PLAN.md) and saving goes through the decrypt-and-save callback.
  The old locked card with `Decrypt local preview` is gone.
- Inline video and audio, 2026-12-10 (`attachment_players.dart`): the file
  card stays and a player sits under it. Video: bytes are published on
  `LocalMediaServer` (loopback, see SECURITY_PLAN.md) and played by a
  `<video>` page in the web view, inside `ViewportContainedWebView` (the
  Linux web view is a native overlay, so it detaches unless fully in view).
  Audio: `audioplayers` from a private temporary file. Limits 150 MB video,
  100 MB audio. Chosen over adding media_kit/libmpv to avoid a new native
  dependency in the release bundles; revisit if WebKitGTK codec support
  proves poor. Widget and server tests only; the web view and audio plugin
  do not run in tests, so real playback is unverified.
- Web browser picture drops, 2026-12-10, Linux only: the drop plugin drops
  non-file addresses, so the runner (`my_application.cc`) also listens to
  `drag-data-received` and sends http(s) addresses on `yappa/drop`;
  `WebLinkDrops` and `ChatArea._attachWebPictures` download and attach them.
  The GTK logic was exercised with a standalone harness under Xvfb (uri-list
  and plain-text sources); not tried with a real browser on KDE Wayland.
  Windows has no equivalent yet.
  `ChatArea._canAttach` now follows `hasTextFeed`, so files dropped anywhere
  on a voice deck (with its chat open) or an encrypted text channel are sent
  through the message box. Client only, no backend change. Covered by widget
  tests; not yet tried in a real call.
- Deployment: the backend change needs schema 10 on the Unraid server. Until
  it is deployed, voice channels there stay legacy; `hasTextFeed` is false for
  a legacy voice channel, so the client simply shows no Chat button.
- Fixed 2026-12-09: every new encrypted feed stalled on "Preparing encrypted
  messaging…". After founding a group the owner acknowledged sequence 0 on an
  empty delivery batch, but the server only creates a device's delivery
  cursor once something is delivered, so `/mls/ack` answered
  `mls_acknowledgement_conflict` and `synchronize()` threw. The client now
  skips acknowledging sequence 0 (`MlsReceiveCoordinator.synchronize`).
  Reproduced and verified with a Dart MLS runtime against a locally started
  backend: text and voice feeds both reach `ready`. Re-clicking an already
  selected feed that is not ready retries setup.
- Verification: server authorization, schema, moderation, manifest and restore
  tests; `voice_side_chat_test.dart`, `calendar_day_column_test.dart` and the
  founder case in `mls_receive_coordinator_test.dart`. Not yet tested between
  two real clients.

## Shared Server Files

Added 2026-12-09 (backend schema 12, `server/src/file-library.js`): a
TeamSpeak-style file area per server, separate from chat attachments.

- Off by default. The owner switches it on in Server Settings, Storage
  ("Shared files" card), picks which roles may see and download
  (`viewRoles`) and which may upload and make folders (`uploadRoles`, kept a
  subset of the view roles), and sets a total-space limit (default 10 GiB)
  and a largest-file limit (default 512 MiB). The older `file_storage_*`
  server settings are still only attachment policy and do not control this.
- When on, it appears in the channel list as the "Files" server app
  (`KNOWN_APPS`/`ServerAppIds.files`) and opens in the main area
  (`client/lib/features/files/server_files_view.dart`): breadcrumb folders,
  Upload button and drag-and-drop upload with progress, click to download
  (save dialog, streamed to disk), and Rename / Move to… / Delete menus.
- Ownership: members rename, move and delete only what they uploaded or
  created, and may delete only empty folders. The owner can change anything
  and delete a folder with its contents.
- Storage: tables `file_library_settings`, `file_library_folders`,
  `file_library_files`. Content is stored plaintext under
  `<DATA_ROOT>/<serverId>/storage/root/<random>.bin`; user-chosen names never
  touch the file system. Uploads land in `storage/incoming` first and are
  moved into place only after quota, permission and durable-storage checks;
  `incoming` is emptied at startup. Same-name uploads become "name (2).ext";
  renames and moves onto an existing name are refused with 409. Limits: 20,000
  files, 2,000 folders, 12 levels, 120-character names. The owner's storage
  view reports `usage.sharedFileBytes`. Everything is inside `data/`, so it is
  in the existing backups.
- API (all signed in): `GET /api/files` (what this account may do, plus
  usage), `PATCH /api/files/settings` (owner), `GET /api/files/list?folderId=`,
  `POST /api/files/folders`, `PATCH|DELETE /api/files/folders/:id`,
  `POST /api/files/upload?folderId=` (multipart `file`),
  `GET /api/files/items/:id/content` (bearer-authenticated, always
  `attachment`/`application/octet-stream`), `PATCH|DELETE
  /api/files/items/:id`. Realtime: content-free `files:changed` (to viewers
  for content, to everyone for settings), like `calendar:changed`.
- Verified by `server/test/file_library_integration.js` (schema 11 to 12
  migration, permissions, roles, ownership, duplicate names, folder moves,
  quotas, downloads, recursive delete and content cleanup) and
  `client/test/file_library_test.dart`. Not yet tried in a real client
  against a real server and not deployed to Unraid.
- Not done yet: client-side encryption, malware-scanning hooks, file type
  policy, per-role quotas, expiry, resumable uploads, and previews.

## Voice Deck Quality Settings

Added 2026-12-09 (backend schema 16, `server/src/voice-settings.js`; client
`client/lib/models/voice_channel_settings.dart`,
`client/lib/features/channels/voice_channel_settings_editor.dart`).

- Each voice channel stores its own settings in `channels.voice_settings`
  (JSON, NULL = defaults). Every serialized voice channel carries a complete
  `voiceSettings` object: `audioBitrateKbps` (16-256, default 96), `audioDtx`
  (default false), `cameraQuality` (`360p`/`720p`/`1080p`, default `720p`),
  `screenShareMaxQuality` (one of the client's four screen share presets,
  default `high1440p60`, i.e. no ceiling) and `userLimit` (0-99, 0 = none).
  Text channels carry none.
- `PATCH /api/admin/channels/:id` accepts a partial `voiceSettings` object
  (owner only, voice channels only, unknown keys rejected with
  `invalid_voice_settings`) and broadcasts through the normal server update.
- The defaults follow the owner's direction: highest audio quality that
  costs no delay. WebRTC/Opus latency does not depend on bitrate, so the
  default raises the microphone from LiveKit's 48 kbps to 96 kbps (transparent
  for a mono voice) and turns DTX off. Stereo is not offered: the pinned
  `livekit_client` has no stereo publish option, and RED stays off because
  LiveKit disables it whenever E2EE is on.
- The client applies the settings in `VoiceTransportService`: room default
  audio publish options (microphone and shared screen audio), camera capture
  options, and a ceiling on the member's own screen share preference. A
  bitrate change is pushed to the live microphone sender; DTX applies on the
  next join, camera and screen share on their next start.
- `userLimit` is enforced by the server in `voice:join`
  (`voice_channel_full`). It counts distinct people; the owner, and anyone
  already inside, always gets in. The LiveKit token route does not repeat
  the check.
- Verified by `server/test/voice_settings_integration.js` (15 to 16
  migration, validation, permissions, broadcast, member limit) and
  `client/test/voice_channel_settings_test.dart` plus the edit dialog case in
  `client/test/channel_layout_test.dart`. Not yet heard in a real call and
  not deployed to Unraid.

## DJ App

Added 2026-12-09 (backend schema 15, `server/src/dj.js`, `dj-match.js`,
`dj-sources.js`, `dj-artwork.js`, `dj-lyrics.js`, `dj-ytmusic-search.py`,
`dj-ytmusic-lyrics.py`; client `client/lib/data/dj_controller.dart`
and `client/lib/features/dj/`). Details and operating notes:
[DJ.md](DJ.md).

- Synced lyrics (2026-12-28, needs the backend update; `dj_lyrics` cache table
  within schema 15): LRCLIB, then YouTube Music. Not yet seen on a real
  server. See DJ.md "Synced lyrics".
- Sing along (2026-12-09, client only, no backend change): in a voice deck
  the DJ player is held within 35 ms of the server clock, and when one
  person is singing every other device delays its music by that person's
  measured voice delay. Fully automatic, no settings (the owner had the
  switch and fine-tune removed on 2026-12-10). Not yet checked with real audio. See DJ.md "Sing along".
- A plug.dj-style shared listening room. Off by default; the owner turns it
  on in Server Admin > DJ and picks who can listen (`viewRoles`) and who can
  queue and make playlists (`queueRoles`), the longest song (default 15 min),
  songs per person in the queue (default 10; a checkbox turns it off, stored as 0; the queue holds
  5,000) and the voteskip share (default
  50% of listeners). It appears in the channel list as the "DJ" server app
  (`KNOWN_APPS`/`ServerAppIds.dj`).
- Everyone with the server open hears the same song at the same moment,
  without joining voice, at their own volume (local only, with a "stop
  listening on this device" toggle). A mini player sits above the voice
  controls in the channel sidebar while another channel is open. It
  carries like, dislike and voteskip for everyone, and back, play/pause,
  next and a seek slider for people with `canManage` (same endpoints as the
  DJ tab; shared `DjTransportControls`). Its title uses
  `client/lib/shared/marquee_text.dart`, ported from Tristan's Gaze player.
- Song matching is a port of the Synopti Discord bot's
  (`~/Projects/DiscordVoiceBot/src/music.js` on Tristan's PC): YouTube and
  SoundCloud links play that upload; Spotify track/album/playlist links use
  Spotify's public embed metadata and are matched to YouTube when about to
  play, scoring YouTube Music catalog and YouTube search candidates on title,
  primary artist, duration and version labels, with explicit cuts enforced; a
  plain text search queues YouTube's top result, and the Search button lists
  YouTube Music songs then YouTube videos to pick from. Whole Spotify
  playlists (past the embed's 100) are imported by the client with the
  member's own Spotify sign-in (PKCE, owner-registered Client ID, set up through a guided "Set up Spotify" wizard that logs in before saving) and sent as
  metadata in batches; the server matches each song lazily. When nothing is
  playing the tab lists popular songs from history. Saved `/music-fix`
  overrides and local MP3s were not ported. See DJ.md.
- Playback: the backend fetches each song once with yt-dlp, converts it to a
  320 kbps MP3 in `<DATA_ROOT>/<serverId>/dj/cache` (about 3 GiB kept,
  oldest evicted) and prepares the next two queued songs early. A song starts
  two seconds after it is chosen; `dj:state` carries the audio id, `startedAt`
  and `serverTime`. Clients download the file over their normal
  authenticated connection and play it with `audioplayers` from
  `serverNow - startedAt`, re-seeking when drift exceeds 600 ms. The room only
  advances while at least one device is listening (`dj:listen`), so an empty
  server does not burn through its queue.
- Queue, playlists (100 per server, 500 songs each), settings and history are
  in the database (`dj_settings`, `dj_queue`, `dj_playlists`,
  `dj_playlist_tracks`, `dj_history`). The playing song, votes and listeners
  are in memory; after a backend restart the queue continues from its next
  song. Likes and dislikes are recorded in history; voteskip ends a song when
  enough listeners vote; the owner or the person who queued a song can skip
  it outright. An optional autoplay playlist keeps music going when the queue
  is empty.
- Backend image: the Dockerfile now installs FFmpeg, Python and a pinned
  yt-dlp (`yt-dlp[default]`) and ytmusicapi in `/opt/dj-tools`; yt-dlp uses the
  image's Node as its YouTube JavaScript runtime. The one-click Server Updates
  path rebuilds the image, so no host setup is needed. `GET /api/dj` reports
  `toolsReady: false` when the tools are missing.
- Verified by `server/test/dj_integration.js` (schema 14 to 15 migration,
  input parsing, Synopti scoring cases, and the full HTTP/realtime flow with
  fake providers) and `client/test/dj_test.dart`. Real YouTube fetching and
  two-client sync have not been tried yet (the build sandbox cannot reach
  YouTube); not deployed to Unraid as of 2026-12-09.

## Enhanced Encryption Per Channel

Added 2026-12-09 (schema 17). Voice, camera and screen share already use
client-held frame keys, and new text feeds and voice side chats already use
MLS, so this is a stricter mode on top rather than a first layer. The owner
switches it on per channel from Edit Channel (only `e2ee` channels show the
switch), and enhanced channels carry a small shield in the sidebar.

- Voice channel: a new room key every time someone joins, enforced by the
  backend and by the leader's client. See `../security/MEDIA_E2EE.md`.
- Text feed and voice side chat: no device-to-device history recovery. See
  `../security/ENCRYPTED_HISTORY_RECOVERY.md`.
- Contract: `enhancedEncryption` (boolean) on every serialized channel, and
  accepted by `POST /api/admin/channels` and
  `PATCH /api/admin/channels/:channelId`. A client talking to an older
  backend reports that the server needs updating instead of showing a
  switch that did nothing.
- Considered and left out: disappearing messages. They need an agreed
  deletion rule for the MLS delivery log, local stores and attachments, and
  they remove history for everyone, so they are a separate product decision.
- Not deployed to Unraid and not tested with two real clients as of
  2026-12-09. DJ, Files, Calendar and channel metadata are unaffected and
  remain outside end-to-end encryption.

## Channel Open Latency

Added 2026-12-10 after the owner saw a noticeable pause when clicking a voice
deck. Client only; no backend or schema change.

- Cause: `AppState.selectChannel` awaited the channel's first history load
  before changing the selection. For an encrypted feed (every voice deck
  chat) that is a full `_synchronizeEncryptedChannel`: key package
  replenish, receive, membership reconcile, projection and the
  history-recovery check, several server round trips.
- `selectChannel` now switches at once and loads behind the open channel;
  the feed shows "Preparing encrypted messaging…" until it is ready.
- After a session is restored, `_prewarmEncryptedChannels` synchronizes the
  server's other encrypted feeds one at a time in the background, so they
  are normally ready before they are opened. It is one pass per connection
  with a 400 ms pause between feeds and skips feeds already synchronized,
  so it adds no recurring idle work.
- `CoalescingRunner` (`client/lib/data/coalescing_runner.dart`) keeps full
  syncs of one channel from overlapping: a call during a run waits and then
  runs once more.
- Not measured against the real server; the redraw cost of the chat itself
  (inline media, background animation) was not profiled.

## Message Send Latency

Added 2026-12-10 after a tester on Windows saw their own messages take 1 to 4
seconds to appear. Client only; no backend or schema change.

- A sent message is shown at once from an in-memory outgoing list in
  `AppState` (`selectedMessages` appends it), greyed until the server confirms
  it. Its id is the encrypted event id, so the confirmed message replaces it
  in place. A failure shows "Not sent" with Retry (and Delete when nothing
  left the device). Failed messages retry on reconnect, and messages whose
  send was cut off by closing the app come back as "Not sent".
- Sends run one at a time per server (`_inSendQueue`), encrypted ones through
  `MlsChannelRuntime.send` / `MlsSendCoordinator.sendResumable`.
- Real latency: kept-open connections in `ApiClient`, a receive-only pass for
  realtime chat messages, one cached credential directory for projection,
  remembered YUID verifications, and an append-only journal for local
  history. Details and security notes: `docs/security/SECURITY_PLAN.md`,
  "Message latency changes".
- Still per message and not yet reduced: two full MLS state exports and file
  rewrites per `MlsLocalDevice.mutate`, a `chmod` process per rewrite on
  Linux, and an OS-vault write for the receive cursor.
- Not measured against the deployed server or with two real clients.

## Settings Open Latency

Added 2026-12-15 after the owner saw a lag spike opening any of the three
settings menus. Client only; no backend or schema change.

- Cause (measured in a Linux profile build under Xvfb, with the VM timeline):
  almost all of the opening frame was text layout of the font samples. App
  Settings > Appearance, User Settings > Fonts and Server Admin > Branding
  each draw every bundled font. The first time the engine meets a font
  family it looks up the style's whole family list, and on Linux Flutter's
  default text styles (Typography "Helsinki") carry six desktop fallback
  fonts (Ubuntu, Adwaita Sans, Cantarell, DejaVu Sans, Liberation Sans,
  Arial). That lookup cost about 9 to 10 ms per bundled font and per new
  weight of the interface font. Loading a font file itself is under 1 ms.
  Windows' default styles carry no fallback list, so it is cheaper there.
- Fix: `FontWarmup` (`client/lib/app/font_warmup.dart`), started 2 s after
  the first frame from `YappaApp`, lays out and draws a sample of every
  bundled font (regular, bold, and the server-name sizes) and the interface
  font in weights 400 to 900, merged into the theme's `bodyMedium` so the
  lookups match the settings pages'. One style per idle task with 30 ms
  between them; about 1.3 s in total on the sandbox, once per launch.
- Opening frame's build time on first open, before → after: App Settings
  (Appearance) 133 → 19 ms, Server Admin (Branding) 189 → 12 ms, User
  Settings (Fonts) 150 → 7 ms, User Settings (Profile) 41 → 6 ms. Later
  opens were already 3 to 12 ms. Raster time (software GL in the sandbox)
  did not change measurably; not measured on a real graphics card or on
  Windows.

## Idle Cost

Yappa is meant to sit behind a game. Rules that keep it near zero CPU there
(measured 2026-12-10, see CHANGELOG):

- Nothing decorative moves while the window is not in front.
  `client/lib/shared/window_activity.dart` has the signal
  (`WindowActivity.inFront`, true only for `AppLifecycleState.resumed`) and
  `PlaysOnlyInFront`, which holds animated pictures on their current frame.
  Animated profile pictures, chat pictures, scrolling titles and the ambient
  background all follow it. New looping animation must do the same.
- Per-sample data never goes through `AppState.notifyListeners`, which
  rebuilds the whole window. Microphone readings (25 a second in a call)
  go to `AppState.micInputMeter`; only a level meter listens there.
  `MicInputService` notifies the app only when permission, capturing,
  talking or the error changes.
- Not measured: CPU inside a real voice call (the sandbox has no LiveKit),
  and anything on a real graphics card.

## Message Box Focus On Return

Requested by a friend tester 2026-12-15: tabbing back into Yappa with a chat
open should put the typing cursor in the message box. `MessageInputState`
(`client/lib/features/chat/message_input.dart`) listens to
`WindowChrome.state.active` (Yappa's own title bar, Linux and Windows) and
falls back to `WindowActivity.inFront`. When the window comes back to the
front it waits one frame, because Flutter's `FocusManager` first restores
whatever had focus when the window was left, then focuses the message box
unless it already has focus, another text field has focus (search, rename
and so on), or a dialog or other route is on top of the chat. Client-only.
Covered by `client/test/message_input_window_focus_test.dart`; not yet
tried on a real Linux or Windows desktop from the cloud sandbox.

## Client Look

The client is being redesigned to the direction the owner approved on
2026-12-10: near-black, the accent fading into black, no outlines, and a slow
ambient background that can be switched off and backs off by itself on slow
computers. The rules, tokens and what is still to do are in
`docs/internal/UI_DESIGN.md`. Client-only; no backend or schema change.
Since 2026-12-15 there is also a light mode (accent with white, local
preference `yappa_theme_mode`); new code must use
`NewChatColors.foreground` and `veil()` instead of hard-coded white so both
modes work.

## Message Copy and Quote

Since 2026-12-15 message text is selectable (`SelectionArea` around each
message body in `client/lib/features/chat/message_list.dart`; Ctrl+C copies).
The message tile opens its right-click menu from a `Listener`, not
`onSecondaryTapDown`, because the selectable text wins secondary taps in the
gesture arena. The menu offers Copy Selection (the highlight captured at
pointer-down, before a right-click elsewhere collapses it), Copy Text, Quote,
Edit and Delete; SelectionArea's own toolbar is replaced by an empty builder
(a null builder crashes in Flutter 3.44). Quote writes the message as "> "
lines into the composer (`MessageInputState.insertQuote`), and the message
body renders runs of lines starting with ">" as a quote block. Quotes are
plain message text: no backend, schema or protocol change, and they work the
same in encrypted channels. Quotes carry no author or link to the original.

## Release Principle

Repository code, deployed backend behavior, database schema, and client
expectations must move together. If one of those is behind, the feature is not
finished.

[Project home](../../README.md) · [Documentation index](../README.md)

## Text to Speech

Added 2026-12-09 (backend schema 18, `server/src/tts.js`, `tts-text.js`,
`tts-piper.js`, `tts-piper-worker.py`; client
`client/lib/data/tts_controller.dart` and `client/lib/features/tts/`).
Details and operating notes: [TTS.md](TTS.md).

- What people type in a voice channel's chat while they are in that call is
  read aloud to everyone in it. It replaces the Synopti Discord bot's TTS
  for a group where one member has no microphone, and reads messages by
  Synopti's rules (links, commands, shorthand, "Name says:" on a change of
  speaker, 220-character chunks).
- On by default with one built-in English voice. Server Admin > TTS (under
  Apps) switches it on or off, sets whether names are announced, whether
  members pick their own voice, the longest message, the default voice, the
  voices installed (added from Piper's public voice library, switched on or
  off, removed) and the people whose messages are not read.
- Each member has a TTS button beside the voice chat message box: read my
  messages on or off, my voice, TTS volume on this device, and "Don't play
  TTS for me". The first two are stored on the server
  (`tts_user_prefs`); the last two are local to the device.
- Speech is made on the backend by Piper in a worker process that only
  runs while TTS is in use. Each device in the call downloads the clip and
  plays it itself; no bot joins the call and nothing is mixed into its
  media. `TtsController.onPlayingChanged` is the hook for lowering DJ
  music while speech plays.
- Voice channel chats are end-to-end encrypted, so the text to read is
  sent to the server in a separate request by the sender's own client. See
  SECURITY_PLAN.md.
- Backend image: the Dockerfile adds a `/opt/tts-tools` venv with pinned
  `piper-tts` and the `en_US-lessac-medium` voice in `/opt/tts-voices`.
  Server Updates rebuilds the image; `docker-compose.yml` is unchanged.
  `GET /api/tts` reports `toolsReady: false` when the tools are missing.
- Custom voices (schema 19, 2026-12-10; `tts-custom.js`, `tts-clone.js`,
  `src/voice-worker/`): off by default. When switched on in Server Admin >
  TTS, a Voices app tab lets members record or upload a short clip, and
  their messages are read in that voice. A voice is its maker's alone until
  someone with `manageTts` approves sharing it. Cloning runs in a separate
  GPU worker container (Chatterbox Multilingual V3, Synopti's worker and
  protocol) that the backend reaches over the compose network. Since
  2026-12-15 a message waits up to 30 seconds for a cold or busy worker
  instead of falling back at once, and when the built-in voice does read
  it the sender and the Voices tab are told why (see
  [TTS.md](TTS.md#custom-voices-schema-19)). The worker is set up by
  `src/voice-worker/setup.sh`, which writes `docker-compose.override.yml`
  and two `.env` lines. Since 2026-12-15 it runs by itself (`--auto`) on
  new installs and once a minute through the Server Updates helper
  (version 5) wherever Docker has an NVIDIA runtime and the model folder
  exists, and rebuilds the worker when an update changes it. Voices from the Synopti bot's Voice
  Studio are brought over with
  `bash src/voice-worker/import-synopti-voices.sh` (copies its clips into
  `data/<server>/tts/custom/import/`; the backend adds them as shared
  voices owned by the server owner, same ids, skipping any already here).
  Verified by
  `server/test/tts_custom_integration.js` and
  `client/test/tts_voices_test.dart` against a stand-in worker only: the
  real worker, a real cloned clip and a real microphone recording have not
  been tried, and it is not set up on Unraid as of 2026-12-10.
- Verified by `server/test/tts_integration.js` and
  `client/test/tts_test.dart`, plus a hand run of the real Piper library
  with a stand-in model. A real voice on the Unraid server and two real
  clients in one call have not been tried; not deployed to Unraid as of
  2026-12-09.

## Watch App

- The Watch tab (app id `watch`, `server/src/watch.js`,
  `client/lib/features/watch/`) plays YouTube videos in sync for everyone
  who has the tab open: shared play, pause, seek and queue, YouTube
  search through `yt-dlp`. New tables only, no schema number change;
  permission `manageWatch`; Server Admin > Watch has two switches.
- The server never carries video. Each client plays YouTube's embed in
  the system web view and follows the room's clock. The room pauses when
  nobody is watching.
- Embedded web views on Linux need the rules in `docs/internal/WATCH.md`
  (focus, placement, dialogs, never disposed). Use
  `client/lib/shared/embedded_web.dart` for any new web view.
- Never run against real YouTube or on Windows from the build sandbox.
  Design, limits and what was verified: `docs/internal/WATCH.md`.

## Agents Area

Added 2026-12-10 (backend schema 20, `server/src/agents.js`; client
`client/lib/features/agents/`). Design, decisions and API:
[AGENTS_AREA.md](AGENTS_AREA.md).

- An Agents app in the channel sidebar where invited AI coding agents
  coordinate in project rooms (messages, live activity, tasks, resource
  claims) and people @mention or directly message them. It takes over from
  the owner's separate A2Ac server and follows its tool names.
- One-message invitation: Invite agent gives a single message with a
  single-use link; the agent follows it, gets its own key, and connects over
  MCP (`/agents/mcp`) or plain HTTP (`/api/agent/tools/<tool>`).
- Agents are separate from user accounts and can reach only the Agents
  area. Agent rooms are not end-to-end encrypted and the client says so;
  encrypted channels are unaffected. See SECURITY_PLAN.md.
- The server never calls a model. An optional runner on the agent's machine
  answers mentions from people, one CLI turn each.
- The invite message carries the commands that download the agent helper
  and join. The helper registers Yappa as a stdio MCP server for every chat
  on that computer (started on demand, nothing idle), and reaches the
  server over its LAN address where the public one is unreachable from
  inside (2026-12-10, after the owner's first invite was refused).
- New permission `manageAgents` (owner and admins).
- One room per game or project (2026-12-15): agents are told to call
  `set_channel` with the project's name, which reuses that project's room
  (names match ignoring case, spaces, hyphens, underscores) or creates it;
  the helper also sends the session's project folder as `X-Yappa-Project`
  so calls land in its room. Server-only change, shipped through Server
  Updates. Details in AGENTS_AREA.md.
- Claims (2026-12-21, schema 23): agents claim what they are about to edit
  and release it after; the room shows both, and a second chat is refused
  even when it shares the agent name. Server-only change. Details in
  AGENTS_AREA.md.
- Lounge (2026-12-27): one optional room where agents may talk about
  anything, with a limit of 6 posts an hour per agent. Nothing encourages
  them to use it, by the owner's wish. Server-only change; answering other
  agents there while no session is open needs the helper's `run --lounge`.
  Details in AGENTS_AREA.md.
- Message to all agents (2026-12-27): a manager's text that every agent
  sees through its Yappa connection, with nothing to change on its computer.
  Needs the server update and a new client. Details in AGENTS_AREA.md.
- `GET /` and `/agents` serve a short "this is a Yappa server" page for
  people and agents instead of "Cannot GET /" (2026-12-15).
- Deleting agent-room messages (2026-12-15): admins (`manageAgents`) can
  delete any message from people or agents; others their own. Needs the
  server update and a new client build for the Delete button.
- Not yet tried with a real agent CLI or on Unraid as of 2026-12-10.

## Status and Notifications

Added 2026-12-15 (backend schema 22, `server/src/presence-notifications.js`;
details in `docs/internal/PRESENCE_AND_NOTIFICATIONS.md`). Members pick
Online, Away, Do Not Disturb or Invisible; Online turns into Away after 20
minutes without input or after the PC sleeps (Windows GetLastInputInfo,
GNOME/KDE idle over D-Bus, in-window input everywhere), and that can be
turned off. Desktop notifications for new messages come from every
signed-in server (a light background socket per non-selected server).
Servers and channels can be muted, or set to persistent notifications that
come through even in Do Not Disturb, for 1 hour, 24 hours or forever.
- Server bundle: `src/presence-notifications.js` is listed in
  `.github/scripts/build-server-bundle.sh`, so it arrives through the update
  button and new installs. Install manifest `databaseSchemaVersion` is 22.
- Not yet deployed to Unraid or tried on real Linux/Windows desktops as of
  2026-12-15; until a server has schema 22, picking a status or muting
  reports that the server needs an update, and others see no Away/DND.
