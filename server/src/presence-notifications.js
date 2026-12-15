'use strict';

// Member status (Online, Away, Do Not Disturb, Invisible) and per-member
// notification settings (mute and persistent notifications for the whole
// server or one channel). Schema 22.
//
// The chosen status is stored on the user so every device of theirs shows
// the same one. "Away because idle" is not stored: each connected device
// says whether its computer is idle, and a member set to Online shows as
// Away only while every connected device is idle.

const PRESENCE_STATUSES = Object.freeze(['online', 'away', 'dnd', 'invisible']);
const NOTIFICATION_MODES = Object.freeze(['mute', 'persistent']);
// Minutes a mute or persistent setting lasts; null is forever.
const NOTIFICATION_DURATIONS = Object.freeze([60, 1440, null]);
const SERVER_SCOPE = 'server';

function createPresenceNotificationTables(db) {
  db.exec(`
  CREATE TABLE IF NOT EXISTS notification_preferences (
    user_id INTEGER NOT NULL,
    scope TEXT NOT NULL,
    mode TEXT NOT NULL CHECK (mode IN ('mute', 'persistent')),
    until TEXT,
    updated_at TEXT NOT NULL,
    PRIMARY KEY (user_id, scope),
    FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
  )
  `);
}

function migratePresenceColumns(db, hasColumn) {
  if (!hasColumn(db, 'users', 'presence_status')) {
    db.exec('ALTER TABLE users ADD COLUMN presence_status TEXT');
  }
}

function parsePresenceStatus(value) {
  if (typeof value !== 'string') return { ok: false };
  const cleaned = value.trim().toLowerCase();
  if (!PRESENCE_STATUSES.includes(cleaned)) return { ok: false };
  return { ok: true, value: cleaned };
}

function storedPresenceStatus(value) {
  const parsed = parsePresenceStatus(value);
  return parsed.ok ? parsed.value : 'online';
}

/// What other people see: online, away, dnd or offline.
function effectivePresence({ chosen, connected, allIdle }) {
  if (!connected) return 'offline';
  const status = storedPresenceStatus(chosen);
  if (status === 'invisible') return 'offline';
  if (status === 'dnd') return 'dnd';
  if (status === 'away') return 'away';
  return allIdle ? 'away' : 'online';
}

function scopeKey(channelId) {
  return channelId == null ? SERVER_SCOPE : `channel:${channelId}`;
}

/// Reads `{ channelId?, mode, durationMinutes? }` from a request body.
/// `mode: null` clears the setting.
function parseNotificationPreference(body) {
  if (!body || typeof body !== 'object') {
    return { ok: false, message: 'Expected a JSON object.' };
  }
  let channelId = null;
  if (body.channelId !== undefined && body.channelId !== null) {
    const parsed = Number(body.channelId);
    if (!Number.isInteger(parsed) || parsed <= 0) {
      return { ok: false, message: 'channelId must be a channel id.' };
    }
    channelId = parsed;
  }
  const mode = body.mode;
  if (mode !== null && !NOTIFICATION_MODES.includes(mode)) {
    return { ok: false, message: 'mode must be "mute", "persistent" or null.' };
  }
  let durationMinutes = null;
  if (mode !== null) {
    const raw = body.durationMinutes === undefined ? null : body.durationMinutes;
    if (!NOTIFICATION_DURATIONS.includes(raw)) {
      return {
        ok: false,
        message: 'durationMinutes must be 60, 1440 or null (forever).',
      };
    }
    durationMinutes = raw;
  }
  return { ok: true, value: { channelId, mode, durationMinutes } };
}

function serializePreference(row) {
  const isServer = row.scope === SERVER_SCOPE;
  return {
    scope: isServer ? 'server' : 'channel',
    channelId: isServer ? null : row.scope.slice('channel:'.length),
    mode: row.mode,
    until: row.until || null,
  };
}

function listNotificationPreferences(db, userId, now = new Date()) {
  const nowIso = now.toISOString();
  db.prepare(
    'DELETE FROM notification_preferences WHERE user_id = ? AND until IS NOT NULL AND until <= ?',
  ).run(userId, nowIso);
  return db
    .prepare(
      'SELECT scope, mode, until FROM notification_preferences WHERE user_id = ? ORDER BY scope ASC',
    )
    .all(userId)
    .map(serializePreference);
}

function setNotificationPreference(db, userId, preference, now = new Date()) {
  const scope = scopeKey(preference.channelId);
  if (preference.mode === null) {
    db.prepare(
      'DELETE FROM notification_preferences WHERE user_id = ? AND scope = ?',
    ).run(userId, scope);
    return;
  }
  const until =
    preference.durationMinutes == null
      ? null
      : new Date(now.getTime() + preference.durationMinutes * 60000).toISOString();
  db.prepare(`
  INSERT INTO notification_preferences (user_id, scope, mode, until, updated_at)
  VALUES (?, ?, ?, ?, ?)
  ON CONFLICT (user_id, scope) DO UPDATE SET
    mode = excluded.mode,
    until = excluded.until,
    updated_at = excluded.updated_at
  `).run(userId, scope, preference.mode, until, now.toISOString());
}

function removeChannelNotificationPreferences(db, channelId) {
  db.prepare('DELETE FROM notification_preferences WHERE scope = ?').run(
    scopeKey(channelId),
  );
}

module.exports = {
  NOTIFICATION_DURATIONS,
  NOTIFICATION_MODES,
  PRESENCE_STATUSES,
  createPresenceNotificationTables,
  effectivePresence,
  listNotificationPreferences,
  migratePresenceColumns,
  parseNotificationPreference,
  parsePresenceStatus,
  removeChannelNotificationPreferences,
  setNotificationPreference,
  storedPresenceStatus,
};
