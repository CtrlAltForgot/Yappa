# Status, automatic Away and desktop notifications

Added 2026-12-15 (backend schema 22). Code: `server/src/presence-notifications.js`,
`client/lib/data/presence_notifications_controller.dart`,
`client/lib/data/idle_monitor.dart`, `client/lib/data/desktop_notifications.dart`,
`client/lib/models/notification_preferences.dart`. Tests:
`server/test/presence_notifications_integration.js`,
`client/test/presence_notifications_test.dart`.

## Status

- A member picks Online, Away, Do Not Disturb or Invisible from the
  profile button (avatar and name) at the top left: its menu lists the four
  statuses, a divider, then Profile Settings. A status dot overlaps the
  avatar's bottom-right corner, like Discord. Also in App Settings >
  Notifications. It is shared
  state: `users.presence_status` (NULL = online), set with
  `PUT /api/users/me/status {status}` on every signed-in server at once.
- Every member payload carries `presence`: `online`, `away`, `dnd` or
  `offline`. Invisible members are serialized as `offline` with
  `isOnline: false` (a member in a voice deck is still listed in the deck,
  like Discord). Older clients ignore `presence` and keep using `isOnline`.
- Automatic Away is not stored. Each realtime socket reports
  `presence:idle {idle}`; a member set to Online shows as `away` only while
  all of their connected sockets are idle. The client repeats an idle state
  after reconnecting.
- The member's own status and notification settings come in
  `server:hello` `me.presenceStatus` / `me.notificationPreferences`, and
  `me:preferences` reaches every socket of that member after a change.

## Idle and sleep detection (client)

`IdleMonitor` polls every 15 seconds; idle means 20 minutes without input.
- Windows: the runner answers `idleMillis` on the `yappa/window` channel with
  `GetLastInputInfo`.
- Linux: session D-Bus, first `org.gnome.Mutter.IdleMonitor.GetIdletime`
  (GNOME), then `org.freedesktop.ScreenSaver.GetSessionIdleTime` (KDE and
  others). The latter's unit differs between desktops, so its answer is used
  only after two growing readings show seconds or milliseconds.
- Everywhere: pointer and key input in Yappa's own window (global pointer
  route and keyboard handler). The smaller idle time wins.
- Sleep: a wall-clock jump of more than 75 seconds between polls marks the
  computer idle until input is seen again. While it is fully asleep the
  sockets drop, so others see the member offline; on wake they show Away
  until the computer is used.
- App Settings > Notifications > "Go Away automatically" turns it off
  (local pref `yappa_auto_away`).

## Mute and persistent notifications

- Table `notification_preferences(user_id, scope, mode, until, updated_at)`,
  scope `server` or `channel:<id>`, mode `mute` or `persistent`, `until`
  NULL for forever. One setting per scope; setting one replaces the other.
- `GET /api/users/me/notifications`, `PUT /api/users/me/notifications
  {channelId?, mode: 'mute'|'persistent'|null, durationMinutes: 60|1440|null}`.
  Expired rows are deleted when read; a deleted channel's rows go with it.
- Client UI: right-click a server icon or a channel. A bell badge on the
  server icon shows a muted or persistent server. The old local-only
  channel mute and "@mentions/@everyone" placeholder dialogs were removed.

## Desktop notifications

- `flutter_local_notifications` 23.x: freedesktop notifications over D-Bus
  on Linux, Windows toasts (AUMID `CtrlAltForgot.Yappa`, group
  "Yappa messages") on Windows. Clicking one brings the window forward
  (`activate` on `yappa/window`) and opens the channel.
- Rule (`shouldNotifyForMessage`): never for your own messages or the
  channel you are looking at with the window in front; the channel setting
  beats the server setting; persistent notifies even in Do Not Disturb;
  mute never notifies; otherwise Do Not Disturb blocks. Messages older than
  two minutes when they arrive are history and never notify.
- Sources: the selected server's main connection (plain `message:new`, and
  new messages found after an encrypted channel syncs), plus one light
  background socket per other signed-in server that listens for
  `message:new` and MLS application deliveries. Background sockets also make
  the member show online on those servers, like Discord.
- Encrypted channels never put message text in a notification ("New
  encrypted message"), because the system's notification history is outside
  Yappa's protection.
- App Settings > Notifications: on/off (local pref
  `yappa_desktop_notifications`) and "Send a test notification".

## Not done / known limits

- No @mention notifications or unread badges yet.
- Linux desktops without a notification service, or Wayland compositors
  without either idle interface, fall back to in-window input only.
