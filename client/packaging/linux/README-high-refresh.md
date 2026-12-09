# Linux high refresh build

Flutter 3.44.7's stock Linux engine schedules animation frames at 60 Hz even
when GTK reports a faster monitor. Yappa carries a source patch for that exact
engine revision. The patch makes VSync follow the display refresh rate and
flushes Flutter's GTK draw request promptly; the launcher selects native
Wayland when a Wayland session is available. On KDE, its X11 path still uses a
60 Hz frame clock.

The patch is based on Flutter's in-progress
[Linux refresh-rate PR](https://github.com/flutter/flutter/pull/192342), with
a small synchronous GTK draw step for Flutter 3.44.7's older rendering path.
The upstream work is not yet included in stable Flutter. Keep this patch
pinned to engine `69c8c61792f04cc809dfef0c910414fb9afc06cd`; revisit it
when updating Flutter.

## Build and install locally

Prepare an isolated Flutter engine checkout at the pinned revision, with the
dependencies fetched by Chromium `gclient`. Do not apply the patch to the
installed Flutter SDK or use a mismatched engine version. The engine checkout
needs `.gclient` copied from `engine/scripts/standard.gclient` and a completed
`gclient sync --no-history`. `gn`, Ninja, GTK development headers, and the
Flutter Linux build dependencies must be available.

First build the Yappa release bundle as usual. Then run:

```bash
PATH=/path/to/depot_tools:$PATH \
  client/packaging/linux/build-high-refresh-engine.sh \
  /path/to/pinned/flutter-engine-checkout \
  client/build/linux/x64/release/bundle
```

The script checks the engine revision, applies the patch once, builds the
Linux engine and focused native tests, and replaces only the bundle's
`libflutter_linux_gtk.so`. It does not change the global Flutter installation.
The packaged `run-yappa.sh` should be copied into the bundle after a normal
`flutter build linux`, since Flutter does not copy Yappa's supplemental
launcher. `YAPPA_NINJA_BIN=/usr/bin/ninja` selects the system Ninja when
Chromium's depot-tools wrapper fails.

The normal GitHub Actions Linux artifact still contains the stock Flutter
engine until the custom engine is built and supplied in that workflow. A
plain `flutter build linux` also replaces this patched library. Verify the
bundle engine hash after every rebuild. For an isolated local release-package
build, `build-linux.sh` accepts the absolute path to this tested library as
`YAPPA_FLUTTER_ENGINE_LIBRARY`; it still runs the normal dependency and
artifact-inspection gates. The hosted workflow does not set that variable.

## Measurements and limits

On the Nobara KDE workstation with a 164.8 Hz display, a disposable animation
probe reported a 16.667 ms frame interval with the stock engine and about
6.067 ms after the VSync patch. Native Wayland's GTK frame clock ticked at
about 165 Hz, while its X11 route ticked at about 60 Hz. In a Wayland protocol
trace, the Flutter probe's surface frame requests changed from a 16.612 ms
median to a 6.047 ms median after the prompt draw step. These measurements
show the app can submit frames above 60 Hz; real conversation scrolling and
screen sharing still need owner validation because rendering cost can cause
missed refresh slots. A simple continuous animation used about 5.6 CPU seconds
over 12 seconds with the patch versus about 3.0 CPU seconds with the stock
engine, which is expected from producing more frames and should be monitored
on lower-power hardware.
