# Yappa Screen Sharing

## Purpose

This is the architecture, status, and handoff document for desktop capture,
desktop audio, LiveKit publication, and screen-sharing UI state. Read it before
changing any of those areas and update it whenever behavior or plans change.

Last updated: 2026-12-10.

Realtime media E2EE is specified in `../security/MEDIA_E2EE.md` and its device registry,
room-key coordination, signed envelope relay, epoch rotation, and LiveKit GCM
activation are implemented locally. Screen video and screen/system audio use
the same mandatory client-held room epoch key as microphone and camera media
because the encryption provider is installed on the LiveKit room before any
track publication. Frames are discarded when a cryptor lacks a key, and epoch
changes first install a temporary quarantine key rather than continuing with a
key known to a removed device. Any coordination verification failure also
zeroizes the room key and disables every local publication, including screen
video and system audio. Delayed join work is generation-bound, so leaving,
switching servers, or losing realtime coordination cannot later revive a
screen or system-audio publication. Native two-client screen video/system-audio
validation, wrong/no-key tests, packet inspection, deployment, and independent
review remain incomplete, so this is not yet a verified E2EE claim.

A 2026-08-02 Nobara/Windows voice test reached encrypted-room coordination but
the Linux client reported a Dart `Stack Overflow` while verifying the signed
device roster and then timed out without obtaining a room key. Desktop roster
and media-envelope Ed25519 verification now use the packaged libsodium runtime
and retain a pure-Dart fallback. Automated coordination, tamper-rejection, and
publication-gate tests pass. The exact fix commit passed hosted Linux and
Windows packaging/smoke gates and is available in prerelease
`v0.1.0-dev.20260802.2`, but it still requires the same real Nobara/Windows
two-client call before the Linux defect is considered closed.

A later Nobara/Windows pretest showed that the remaining pure-Dart X25519 and
Ed25519-signing operations used to create and open room-key envelopes could
still overflow the desktop Dart stack when a second device joined. Media
envelope agreement and signing now prefer the packaged libsodium runtime while
retaining the existing authenticated envelope wire format and fail-closed
verification. The automated two-device share/rotation test passes through the
native path on Linux; a real Nobara/Windows call is still required.

The same pretest found Windows source selection could crash, leave the caller,
or create no visible stream while experimental WASAPI loopback capture was
forced into the same native request. Windows screen sharing is now video-first:
display/window video is established without system audio. Windows system audio
is temporarily unavailable until its native capture path passes repeated
start/stop and two-client tests. Linux portal video/system audio behavior is
unchanged.

The following Nobara retest still overflowed immediately while Windows stayed
connected for more than 30 minutes. Linux packaging, unlike Windows packaging,
had not carried its own libsodium runtime and could silently use the pure-Dart
fallback when the distribution ABI was absent or undiscoverable. Linux
archives now bundle checksum-pinned libsodium 1.0.20 under `lib/`, verify its
required symbols, and load it through the executable-relative path. Release
desktop builds fail closed if native crypto is unavailable. Local native
agreement/signing, complete archive construction, symbol/RPATH inspection, and
packaged startup smoke pass; Nobara/Windows call and screen-share confirmation
is still pending.

The subsequent Nobara run still overflowed immediately. `/proc` inspection of
the running release client confirmed that its mapped sodium library was the
archive-relative `lib/libsodium.so.26`, so the packaged runtime was present and
active. The remaining solo-leader setup path has now been reduced further:
room-key randomness and YUID identity hashing use packaged libsodium, no YUID
signing key is reconstructed when a room has no envelope recipients, and
multi-device delivery reads the stored signing seed directly. Encryption setup
errors now retain their fail-closed behavior while naming room-state
verification, key generation, installation, or delivery. All 87 routine
Flutter tests and analysis pass. Exact-commit `58955c9` hosted Linux run
`30781786846` and Windows run `30781788007` passed complete packaging and
startup-smoke gates, and the independently verified artifacts are published in
prerelease `v0.1.0-dev.20260802.3`. A packaged Nobara/Windows retest is still
required before call or screen-sharing behavior is considered fixed.

On 2026-09-29, the installed prerelease still overflowed during a real Nobara
voice join. A diagnostic local build located the failure in LiveKit signaling,
after room-key coordination had completed. The certificate-preserving LAN
override constructed `HttpClient` inside its own `createHttpClient` callback,
recursing until stack overflow. A temporary single-client workaround reached
signaling but failed after LiveKit's preparation request closed that reused
client. The client now subclasses `HttpOverrides` and calls the base
`createHttpClient` implementation, providing a fresh certificate-validating
client for each preparation and WebSocket request. A regression test covers
the prepare-close-connect sequence. A subsequent real Nobara join stayed
connected; logs confirmed signaling, microphone enablement, and the local
LiveKit frame-encryption-ready event. In the same session the KDE screen-share
chooser opened and Yappa displayed a local preview. This verifies one local
Linux join and local capture preview only. Remote screen reception, a second
client, reconnection, long-running media, and off-LAN routing still need real
tests.

Closing the first test window during an active share produced a native Linux
segmentation fault in the NVIDIA EGL / Flutter raster path. Yappa now handles
the Linux app-exit request by awaiting local LiveKit and portal-capture
teardown before Flutter destroys its GL view. A repeat Nobara share ran for
several minutes and closed normally with exit code 0. One successful shutdown
does not cover repeated start/stop or long-duration capture. While sharing at
the default 1080p/60 tier, the test process group used roughly 470 MiB and
several CPU cores; the busiest threads were GStreamer capture/conversion and
WebRTC software encoders. NVIDIA reported no Yappa hardware video-encoder use.

## Product Requirements

Screen sharing is a community-broadcast feature, not a short-call
afterthought:

- There must be no intentional duration cutoff. A stream should be able to run
  for 10 minutes, several hours, or 24+ hours while the network, machine,
  portal session, and server remain available.
- 1080p at 60 FPS is a required quality tier.
- Lower-cost tiers must remain available for weaker computers and connections.
- A selected tier is a ceiling, not a promise to saturate the connection.
  WebRTC congestion control must lower actual bitrate under pressure instead
  of ending the stream.
- Higher source tiers such as 1440p and 4K may be exposed when encoder,
  network, and server testing proves them sustainable.
- Capture queues must remain bounded so a slow encoder drops old frames rather
  than accumulating latency or memory indefinitely.
- Long-running streams need health metrics, recovery from transient transport
  interruptions, and explicit user-visible failure reasons.

## Why the Linux Path Was Rebuilt

The stock `flutter_webrtc` Linux Wayland path used two independent native
desktop capturers:

1. `desktopCapturer.getSources()` created a PipeWire capturer to enumerate a
   source, opening KDE's portal chooser.
2. `getDisplayMedia()` created another capturer for the selected source,
   opening a second KDE chooser.

It also returned a video-track object before the portal produced frames.
Cancellation left source/session state in a condition that often prevented a
new chooser from opening.

Dart-side retries and UI guards could not repair that native ownership model.
Yappa therefore replaced only the Linux Wayland capture adapter while keeping
LiveKit publication, remote playback, and the Windows path.

## Current Architecture

### Dependency foundation

- `flutter_webrtc`: local 1.5.2 fork at
  `client/packages/flutter_webrtc_yappa`.
- `livekit_client`: `2.9.0-dev.0`, the release aligned with
  `flutter_webrtc` 1.5.2.
- The root client uses a `dependency_overrides` path for the local WebRTC fork.
- Linux CMake forces `<cstdint>` into C++ translation units because the
  upstream 1.5.2 libwebrtc headers omit it in a header that uses `uint32_t`.
- macOS release builds require the checksum-pinned libsodium `1.0.20` source
  installed by the hosted workflow. Xcode bundles and ad-hoc signs
  `libsodium.dylib` beside `libyappa_mls.dylib` in the app Frameworks
  directory; missing sodium fails the build rather than producing an
  attachment-encryption runtime failure.

Do not edit the global Pub cache. All reproducible native changes belong in
the local fork.

### Linux Wayland video flow

Relevant files:

- `client/lib/data/voice_transport_service.dart`
- `client/packages/flutter_webrtc_yappa/common/cpp/include/yappa_portal_capture.h`
- `client/packages/flutter_webrtc_yappa/common/cpp/src/yappa_portal_capture.cc`
- `client/packages/flutter_webrtc_yappa/common/cpp/src/flutter_screen_capture.cc`
- `client/packages/flutter_webrtc_yappa/lib/yappa_portal_capture.dart`

Flow:

1. Yappa passes the reserved source id `yappa-portal`.
2. The local WebRTC fork recognizes that id and bypasses desktop-source
   enumeration.
3. `YappaPortalCapture` creates one
   `org.freedesktop.portal.ScreenCast` session.
4. KDE owns the single source-selection window.
5. Yappa opens the returned PipeWire remote and selected node.
6. GStreamer converts and scales the stream to the selected quality ceiling,
   then rate-limits it to that preset's FPS.
7. Frames are injected into libwebrtc's custom `RTCVideoSource`.
8. LiveKit publishes the resulting ordinary local screen-video track.

The GStreamer pipeline uses a two-frame leaky queue. Old frames are dropped
instead of building latency. The PipeWire file descriptor remains open for the
entire capture session and is closed during explicit teardown.

### Quality ceilings

Screen-share quality is local device state persisted through
`YappaVideoPreferences`. The current presets are:

| Preset | Capture ceiling | Publish ceiling |
| --- | --- | --- |
| Efficient | 1280×720 at 30 FPS | 3 Mbps |
| Balanced | 1920×1080 at 30 FPS | 5 Mbps |
| Smooth (default) | 1920×1080 at 60 FPS | 8 Mbps |
| High | 2560×1440 at 60 FPS | 14 Mbps |

The selected dimensions and frame rate are applied both to native capture and
LiveKit publication. Publication enables simulcast and uses balanced WebRTC
degradation, allowing congestion control and receivers to use a less expensive
representation without treating bandwidth pressure as a reason to stop the
stream. A preset is a maximum, not a guaranteed measured output.

A voice deck can also set a ceiling (`voiceSettings.screenShareMaxQuality`,
backend schema 16, default `high1440p60` = none). When a share starts, the
member's own preference is lowered to the deck's ceiling if it is above it;
it is never raised. Shared screen audio is published with the deck's audio
bitrate and DTX setting. Not yet runtime-validated.

### Go-live dialog (2026-12-10)

Pressing the share button always opens
`client/lib/features/voice/screen_share_go_live_dialog.dart` first, on every
platform. It replaced the source-only picker and the need to visit settings.

- Windows, macOS and Linux X11: lists sources with thumbnails (Screens and
  Windows tabs where both exist, a refresh button). A lone screen is
  preselected; otherwise Go live waits for a choice. Double-click starts.
- Linux Wayland: no source list. The dialog says the desktop chooser comes
  next; its button is "Choose screen", then the single portal chooser opens.
- Stream quality: the four presets as tiles. Presets above the voice deck's
  ceiling are locked, and starting at a ceiling does not overwrite a higher
  saved preference.
- "Share computer sound": new local preference
  `YappaVideoPreferences.screenShareAudio` (default on). It feeds
  `captureScreenAudio`. On Windows the switch is disabled and system audio
  stays off, as before.
- Choices are saved when the member confirms, so the next share starts from
  them. App Settings > Screen share shows the same quality and sound
  controls on every platform (the Windows placeholder page is gone) plus
  the Linux capture options on Linux.
- Cancel shares nothing and saves nothing. The Linux "disabled" backend
  modes refuse before the dialog opens.

Verified by widget tests only
(`client/test/voice_screen_share_settings_test.dart`). Not yet run on real
Windows or KDE hardware; turning sound off on Linux has not been heard from
a second client.

### Capture/UI state

The intended state progression is:

```text
idle -> selecting -> capturing frames -> publishing -> stopped
```

Yappa must not announce or display screen sharing merely because a native
track object exists. It waits until WebRTC sender stats report at least one
sent frame. The local screen-sharing UI additionally requires:

- selection is no longer pending;
- server voice presence says screen sharing is enabled; and
- the local screen-video track exists.

Cancellation is normal, returns to idle, and must permit an immediate retry.
Stopping calls the fork's `stopYappaPortalCapture` method so the GStreamer
pipeline, PipeWire descriptor, portal session, and source are released.

## Backend Voice-State Fix

The server receives partial `voice:state` patches. Before 2026-07-23 it merged
them like this conceptually:

```text
existing state + every possible key, including undefined values
```

Sanitization converted undefined values to `false`. A later `speaking` update
therefore reset `screenShareEnabled`, even though native capture continued.

`server/src/server.js` now uses `mergeVoiceMediaState`, applying only patch
keys whose values are actual booleans. This fix was deployed to Unraid and the
health endpoint was verified.

## Confirmed Test Results

On Nobara KDE Wayland:

- One KDE chooser appears: confirmed.
- Cancelling the chooser and immediately retrying: confirmed.
- Sharing does not appear active before frames flow: confirmed.
- PipeWire descriptor lifetime fix improved stability: confirmed.
- Native 15 FPS diagnostic throttle worked: confirmed by frame logs. Before
  throttling,
  approximately 133 FPS entered WebRTC; afterward frame counts matched 15 FPS.
- The fixed throttle has been replaced in source with user-selected
  capture/publish ceilings, including 1080p60. The new presets compile, but
  their measured frame rate and long-running behavior still require runtime
  validation.
- A 55-second apparent cutoff occurred while PipeWire continued delivering
  frames. This led to the backend partial-state merge fix described above.
- Sustained sharing after the deployed backend fix still requires a new soak
  test.

## Current Diagnostics

Debug builds log:

- the first delivered PipeWire frame and every 300th frame;
- GStreamer errors, warnings, and EOS;
- the first WebRTC sender frame;
- unexpected local LiveKit screen-track unpublishing; and
- client-side clearing of screen-share presence.

Keep these diagnostics until the Linux soak test is consistently successful.
After stabilization, reduce periodic frame logging but retain actionable
errors and lifecycle transitions.

## Desktop Audio Status

The Linux desktop-audio path is implemented and awaiting two-client runtime
validation.

- The native Linux loopback capturer uses GStreamer's `pulsesrc` against
  `@DEFAULT_MONITOR@`. On Nobara this is provided by PipeWire's PulseAudio
  compatibility service.
- Audio is converted to interleaved 48 kHz, 16-bit stereo PCM and fed into a
  custom WebRTC audio source.
- Echo cancellation, automatic gain control, and noise suppression are
  disabled for system audio.
- LiveKit receives it as a distinct `screenShareAudio` track, leaving
  microphone audio independent.
- Explicit portal teardown stops both the video capture and system-audio
  pipeline. If loopback initialization fails, screen video continues and the
  native client logs the audio failure.
- `flutter_webrtc` 1.5.2 also provides a Windows WASAPI loopback implementation,
  but Yappa temporarily disables it because real pretesting found it could
  destabilize the combined Windows display-capture request.

Do not call Linux desktop audio confirmed until a second client hears it,
microphone audio remains independent, and repeated start/stop is clean.

## Required Test Matrix

### Nobara KDE Wayland

- Select each physical display.
- Select a window if the portal offers it.
- Cancel, retry, stop, and restart repeatedly.
- Share continuously for 1, 5, and 30 minutes.
- Change mic mute, speaker mute, camera, and speaking state during sharing.
- Disconnect/reconnect LiveKit during sharing.
- Close Yappa while sharing and confirm the portal/PipeWire session disappears.
- Verify CPU, memory, frame rate, latency, and no unbounded queue growth.
- Verify desktop audio from a second client once implemented.

### Linux X11

- Confirm the legacy source picker still selects screens reliably.
- Confirm cancellation and restart.
- Confirm Linux packaging states its runtime GStreamer requirements.

### Windows

- Yappa owns the Windows source picker; Windows does not provide the
  Linux-portal-style chooser used by KDE.
- The picker enumerates both displays and application windows and requests
  320×180 source thumbnails. It always waits for an explicit selection, even
  when only one source is available, and cancellation leaves sharing idle.
- The selected native source id is passed directly to `getDisplayMedia`; Yappa
  then uses the same quality ceiling, LiveKit simulcast, balanced degradation,
  first-frame gate, and explicit teardown path as other desktop platforms.
- The local `flutter_webrtc` fork contains a Windows WASAPI
  `ApplicationLoopbackCapturer`. Display sharing captures system output while
  window sharing attempts to restrict audio to the selected window's process.
  Application loopback requires Windows 10 version 2004/build 19041 or newer.
- The repository's separate `build_windows.yml` workflow invokes the shared
  client validation gate and a locally runnable PowerShell build/package
  script. It verifies the MLS and libsodium DLLs, scans the bundle, and
  smoke-launches the packaged executable before artifact upload. This
  replacement is implemented locally as of 2026-07-28 but still requires a
  successful hosted Windows run. A successful compile and smoke launch do not
  replace hardware capture and playback testing.

- Test monitor and window selection.
- Verify source thumbnails and names for multiple monitors and applications.
- Test cancellation and immediate retry.
- Close the selected window or disconnect the selected monitor while live,
  then verify a clear failure and a clean retry.
- Test continuous sharing for at least 30 minutes.
- Test 1080p60 locally and from a second client, including motion and text.
- Verify desktop/system audio from a second client.
- Verify window sharing does not leak unrelated application audio where
  per-process loopback is supported.
- Verify microphone and desktop audio remain separate tracks.

### Cross-client

- A second client sees sharing only after frames flow.
- Viewing (added 2026-12-09, untested on hardware): zoom with wheel and
  buttons stays sharp enough to read text at 1080p60, dragging pans,
  hiding other people works, full screen fills the monitor on KDE Wayland,
  X11 and Windows, Esc and the button restore the previous window size and
  position, and full screen closes by itself when the sharer stops.
- Push-to-talk (keyboard and mouse button) still works while full screen.
- Remote playback disappears promptly when capture ends.
- Presence does not reset when speaking, mute, or camera updates occur.
- Reconnect does not leave a ghost share.

## Build Dependencies

The current Nobara development host has:

```text
gstreamer1-devel
gstreamer1-plugins-base-devel
```

The Linux plugin links GStreamer core, app, and video libraries. Packaging must
declare compatible runtime dependencies. The full desktop build additionally
needs Nobara's `webkit2gtk4.1-devel` for the inline link-preview webview. That
package and its development dependencies were installed through the
authenticated system package manager on 2026-07-24; the current Linux debug
and release bundles then built successfully, and the release binary launched.
Bundle inspection confirmed the WebRTC/LiveKit and WebKit plugins with
resolved linked dependencies on the validation host. Build with:

```bash
cd client
flutter pub get
flutter analyze
flutter build linux --debug --no-pub
```

## Next Steps

1. Runtime-validate every quality preset, including measured 1080p60 capture
   and remote playback on a second client.
2. Run a sustained Wayland share while toggling speaking and mute state.
3. Add 10-minute, 1-hour, and overnight/24-hour soak procedures with bounded
   memory, stable latency, and reconnect observations.
4. If capture stops, classify it using the existing diagnostics before making
   another change.
5. Fix shutdown/teardown races; one prior interrupted diagnostic process
   exited with status 139, so native cleanup deserves stress testing.
6. Validate Linux desktop audio from a second client, including repeated
   start/stop and simultaneous microphone capture.
7. Run the Windows CI release build, then validate capture and loopback audio
   on real Windows 10 2004+ and Windows 11 hardware.
8. Reduce debug logging only after the test matrix is stable.

[Project home](../../README.md) · [Documentation index](../README.md) · [Media encryption](../security/MEDIA_E2EE.md)
