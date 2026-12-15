# Yappa UI Design

The look of the client, as approved by the project owner on 2026-12-10 after
four rounds on an interactive mockup. Read this before changing anything
visible. The owner is the frontend designer: visible changes need his eyes.

## What he asked for

- iOS-like: smooth, sleek, modern. Parts of the window should melt into each
  other, not sit as outlined boxes.
- Near-black, about as dark as Discord. The only color is the member's chosen
  accent, and it only ever fades into black. No multi-color or hue-shifting
  gradients (rejected as "way too much").
- No visible edges on any fade. He notices where a gradient stops, a thin
  highlight line, or an outline. Use long, bell-shaped falloffs.
- Soft fade-ins and responsive motion, but the app must stay lightweight.
  Motion that costs performance is not wanted, and must be switchable.

## Tokens (`client/lib/app/theme.dart`)

- Neutrals in `NewChatColors`: `background` 040405, `panel` 0C0C0F,
  `panelAlt` 121216, `surface` 17171C, `surfaceSoft` 202027, `outline`
  24242B. `chrome` is clear and is the fill of the main window's fixed parts
  so the ambient background shows through. `hairline` and `hover` are faint
  white overlays. Menus and dialogs stay opaque (`panel`).
- Accent: the existing three shades (`accent`, `accentSoft`, `accentGlow`)
  from the preset or the color wheel. `yappaAccentGradient()` is the filled
  look (accent into black); `yappaRowDecoration()` is every list row
  (clear, faint hover, accent fading out to the right when selected, never
  an outline).
- `yappaPanelDecoration()` is a soft panel: a very faint white veil with
  round corners and no outline. The channel list, member list and voice
  side chat are panels, set `yappaPanelGap` (8) apart. The owner asked for
  this on 2026-12-10 after the first pass: the areas should read as
  separate, without lines.
- `YappaRadii` (row 12, control 16, card 22, sheet 28) and `YappaMotion`
  (feedback 120 ms, enter 220 ms, ease-out cubic).

## Light mode

Added 2026-12-15 at the owner's request: "the UI is your chosen color and
white instead of your chosen color and black". App Settings > Appearance >
Mode (Dark / Light), local preference `yappa_theme_mode`, default dark.
Client-only, like the accent.

- `YappaAppearance.setThemeMode` swaps the neutrals in `NewChatColors`
  (background F6F6F8, panel FFFFFF, surface F0F0F3, outline DCDCE2, muted
  text 5F5B67) and sets `NewChatColors.foreground` to 16161A. `isLight`
  tells code which mode is on; `buildYappaTheme()` switches to a light
  `ColorScheme` and `Brightness.light`.
- Rules for new code: text and icons on a neutral use
  `NewChatColors.foreground`, never `Colors.white`; faint overlays use
  `NewChatColors.veil(alpha)` (white on dark, black on light), and
  `hairline` and `hover` already follow the mode. White stays white on an
  accent fill, a picture, a video or a black scrim. `accentTint` is a
  surface with a touch of the accent for selected chips and cards.
- On white the light accent shade is too pale for text, icons and focus
  rings, so in light mode `accentGlow` is the middle shade darkened until
  its luminance is at most 0.25 (about 3.5:1 on white). `accentLight`
  keeps the undarkened light shade for the background glow. The background
  glow uses the middle shade instead of the dark one, which turned grey on
  white. `yappaAccentGradient()` brightens toward its corner instead of
  sinking into black; `yappaPanelDecoration()` is mostly-white panels.
- Many widgets read `NewChatColors` directly and some are const, so on a
  mode change `app.dart` marks every element for rebuild once after the
  frame. Open dialogs keep their state.
- Checked 2026-12-15 by rendering the channel list, chat and Appearance
  page in both modes in widget tests with real fonts; dark looked the same
  as before. Not yet seen in a real build. Screens listed under "Not done"
  below, and anything with hard-coded dark hex colors (some connect screen
  and DJ details, video and picture viewers on purpose), may still show
  dark patches in light mode.

## Ambient background (`client/lib/app/ambient_background.dart`)

One painted layer behind the whole window: the accent fading in from the left
edge, plus two faint pools of it drifting on slow paths (64 s and 82 s
loops). Modeled on the owner's gaze project.

- No blur anywhere. Three radial gradients with a seven-step falloff.
- Redraws 10 times a second in its own repaint boundary; stops while the
  window is not in front or the system asks for no animations. Ten is
  enough: the glow is so faint and soft that a pixel changes by at most
  about ten brightness steps a second, and every redraw recomposes the
  whole window.
- App Settings > Appearance > Moving background turns the drift off (local
  preference `yappa_moving_background`, default on).
- App Settings > Appearance > Glow sets how strong the background is (local
  preference `yappa_glow_level`, 0 to 1, default 0.35). Above the default
  the color also moves toward the lightest accent shade. The owner asked
  for a lighter option on 2026-12-10.
- It measures frame times while moving. If the typical frame is slower than
  8 ms for three windows of 30 frames in a row, it halves its pace (10, 5)
  and then stops until the next start.

Measured 2026-12-10 in the build sandbox, which has no graphics card
(software rendering, 1440x900): moving cost most of one CPU core at first,
the guard stepped it down and stopped it within about 70 seconds, and still
it cost 0%. Not yet measured on a computer with a graphics card.

## Done and not done

- Done (first pass): tokens, ambient background, clear shell chrome, server
  rail buttons, channel/app/voice rows, softer dividers, round dialogs.
- Done (second pass): soft panels, glow slider, pill message box with an
  accent glow when focused, day marker as a pill, member rows without
  boxes, voice side chat and the empty call card, and the call controls
  under the call view (`client/lib/features/voice/call_control_bar.dart`:
  Join when outside the call; microphone, sound, camera, screen share, call
  time and Leave when in it). The speaking ring is now painted over the
  tile, so tile content no longer covers its corners.
- The call bar and the ring fix were not seen in a live call: the build
  sandbox has no voice server. Widget tests cover the bar.
- Not done: device pickers on the call bar's microphone and sound buttons,
  the DJ panel, settings and admin screens, entrance animations, the
  connect screen's layout. Many screens still have outlined cards; they
  inherit the new colors only.
