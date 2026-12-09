# Changelog

This project is pre-alpha. Entries summarize user-visible release history from
repository tags and recorded GitHub release evidence; older tags did not follow
a complete semantic-versioning policy.

## Unreleased

- Server calendar: an optional per-server calendar with a server time zone,
  role-based view and edit permissions, timed and all-day events, a month
  view, and realtime refresh. Requires backend schema 7.
- `server/update-in-place.sh` for one-command backend updates of an in-place
  Compose deployment.

## Current pre-alpha prerelease

### v0.1.0-dev.20261208 — 2026-12-08

- Linux and Windows development artifacts built from `main` with the
  September fixes: the Linux call-join stack overflow in the
  secure LAN route, clean shutdown during a screen share, steady chat
  scrolling, deleted and expired attachment handling, and the Server Admin
  storage page.
- Yappa now rejoins a voice deck automatically after the connection to the
  server drops and returns, keeping mute and deafen choices.
- One-click in-app updates: from this build onward Yappa offers newer
  releases itself and installs them with a single button.
- Server dependency advisories resolved, and an optional
  `ACCOUNT_REGISTRATION=closed` setting that stops new sign-ups.
- Builds remain unsigned, unsupported, and not independently security
  reviewed. A two-person Windows/Linux call has not yet been confirmed on
  these builds.

See [GitHub Releases](https://github.com/CtrlAltForgot/Yappa/releases) for
assets, checksums, and exact revision notes.

## Superseded pretests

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
