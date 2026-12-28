'use strict';

// The DJ app: a shared listening room in the server sidebar, in the spirit of
// plug.dj. The owner switches it on in Server Admin > DJ. Everyone with the
// server open hears the same song at the same moment without joining voice,
// at their own volume. Members queue songs, like or dislike what is playing,
// vote to skip, and keep shared server playlists. Added in schema 15.
//
// How playback stays in sync: the backend matches each queued request to a
// YouTube or SoundCloud upload (dj-match.js, ported from the Synopti bot),
// fetches it once and stores a 320 kbps MP3 under `<server>/dj/cache`. When a
// song starts, the backend picks a start time a moment in the future and tells
// every client the song's audio id and start time. Each client downloads the
// file (usually before its turn, since the next songs are prepared early) and
// plays it from `now - startedAt`, correcting drift against the server clock.
//
// The queue, playlists, settings and play history live in the database. The
// song that is playing, its votes and the listener list are held in memory;
// after a backend restart the queue carries on from its next song.

const crypto = require('crypto');
const fs = require('fs');
const path = require('path');
const match = require('./dj-match');
const { accessRole, hasPermission } = require('./roles');

const DJ_ROLES = Object.freeze(['owner', 'member']);
const DEFAULT_VIEW_ROLES = Object.freeze(['owner', 'member']);
const DEFAULT_QUEUE_ROLES = Object.freeze(['owner', 'member']);
const DEFAULTS = Object.freeze({
  maxTrackSeconds: 15 * 60,
  maxQueuePerUser: 10,
  skipPercent: 50,
});
const LIMITS = Object.freeze({
  maxTrackSeconds: [60, 3 * 60 * 60],
  maxQueuePerUser: [0, 10000],
  skipPercent: [1, 100],
});
const MAX_QUEUE = 5000;
const SNAPSHOT_QUEUE_ITEMS = 100;
const MAX_CLIENT_TRACKS_PER_REQUEST = 250;
const POPULAR_HISTORY_WINDOW = 2000;
const POPULAR_LIMIT = 12;
const MAX_FAILURES_IN_A_ROW = 10;
const RESUME_LEAD_MS = 600;
const RESTART_THRESHOLD_MS = 5000;
const FAILURE_RETRY_MS = 15 * 1000;
const MAX_PLAYLISTS = 100;
const MAX_PLAYLIST_TRACKS = 5000;
const MAX_PLAYLIST_NAME = 60;
const START_LEAD_MS = 2000;
const PREFETCH_COUNT = 2;
const CACHE_MAX_BYTES = 3 * 1024 * 1024 * 1024;
const AUDIO_KEY_PATTERN = /^[a-f0-9]{32}$/;
const MAX_CANDIDATES_TRIED = 8;
const MAX_REPLACEMENTS_TRIED = 4;
// How long a song about to start waits for its cover lookup. A later answer
// still reaches listeners through a new dj:state.
const ART_WAIT_MS = 6000;
const ART_RETRY_MS = 7 * 24 * 60 * 60 * 1000;
const ART_BACKFILL_BATCH = 400;
const ART_BACKFILL_PAUSE_MS = 10 * 60 * 1000;
// Songs without timed lyrics are looked up again after a week, a failed
// lookup after half a minute.
const LYRICS_RETRY_MS = 7 * 24 * 60 * 60 * 1000;
const LYRICS_FAILURE_RETRY_MS = 30 * 1000;
const LYRICS_WAIT_MS = 20 * 1000;
const LYRICS_MAX_ROWS = 5000;

function createDjTables(db) {
  db.exec(`
  CREATE TABLE IF NOT EXISTS dj_settings (
    id INTEGER PRIMARY KEY CHECK (id = 1),
    enabled INTEGER NOT NULL DEFAULT 0,
    view_roles_json TEXT NOT NULL DEFAULT '["owner","member"]',
    queue_roles_json TEXT NOT NULL DEFAULT '["owner","member"]',
    max_track_seconds INTEGER NOT NULL DEFAULT ${DEFAULTS.maxTrackSeconds},
    max_queue_per_user INTEGER NOT NULL DEFAULT ${DEFAULTS.maxQueuePerUser},
    skip_percent INTEGER NOT NULL DEFAULT ${DEFAULTS.skipPercent},
    autoplay_playlist_id INTEGER,
    updated_at TEXT NOT NULL
  );

  CREATE TABLE IF NOT EXISTS dj_queue (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    position INTEGER NOT NULL,
    track_json TEXT NOT NULL,
    queued_by_user_id INTEGER,
    created_at TEXT NOT NULL,
    FOREIGN KEY (queued_by_user_id) REFERENCES users(id) ON DELETE SET NULL
  );

  CREATE TABLE IF NOT EXISTS dj_playlists (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    name TEXT NOT NULL,
    created_by_user_id INTEGER,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL,
    FOREIGN KEY (created_by_user_id) REFERENCES users(id) ON DELETE SET NULL
  );

  CREATE TABLE IF NOT EXISTS dj_playlist_tracks (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    playlist_id INTEGER NOT NULL,
    position INTEGER NOT NULL,
    track_json TEXT NOT NULL,
    added_by_user_id INTEGER,
    created_at TEXT NOT NULL,
    FOREIGN KEY (playlist_id) REFERENCES dj_playlists(id) ON DELETE CASCADE,
    FOREIGN KEY (added_by_user_id) REFERENCES users(id) ON DELETE SET NULL
  );

  CREATE TABLE IF NOT EXISTS dj_history (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    track_json TEXT NOT NULL,
    queued_by_user_id INTEGER,
    started_at TEXT NOT NULL,
    ended_at TEXT,
    likes INTEGER NOT NULL DEFAULT 0,
    dislikes INTEGER NOT NULL DEFAULT 0,
    end_reason TEXT,
    FOREIGN KEY (queued_by_user_id) REFERENCES users(id) ON DELETE SET NULL
  );

  CREATE INDEX IF NOT EXISTS idx_dj_queue_position ON dj_queue (position, id);
  CREATE INDEX IF NOT EXISTS idx_dj_queue_user ON dj_queue (queued_by_user_id);
  CREATE INDEX IF NOT EXISTS idx_dj_playlist_tracks_order
    ON dj_playlist_tracks (playlist_id, position, id);
  CREATE INDEX IF NOT EXISTS idx_dj_history_started ON dj_history (id DESC);
  `);
  // Added within schema 15 on 2026-12-09: the Spotify app Client ID members
  // sign in with to import their own playlists. Older schema-15 code ignores
  // the column, so it is added by structure without a version bump.
  // Added within schema 15 on 2026-12-09: album covers found for songs whose
  // source gave none (or only a video thumbnail), keyed like trackKey(). A
  // row with no artwork records "looked, nothing found" so the lookup is not
  // repeated for a week. Safe to empty; older code never reads it.
  db.exec(`
  CREATE TABLE IF NOT EXISTS dj_artwork (
    track_key TEXT PRIMARY KEY,
    artwork TEXT,
    source TEXT,
    checked_at TEXT NOT NULL
  );
  `);
  // Added within schema 15 on 2026-12-28: lyrics per upload (audioKeyFor),
  // since their times belong to one recording. A cache like dj_artwork.
  db.exec(`
  CREATE TABLE IF NOT EXISTS dj_lyrics (
    audio_key TEXT PRIMARY KEY,
    lyrics_json TEXT NOT NULL,
    checked_at TEXT NOT NULL
  );
  `);
  const columns = db.prepare('PRAGMA table_info(dj_settings)').all().map((c) => c.name);
  if (!columns.includes('spotify_client_id')) {
    db.exec('ALTER TABLE dj_settings ADD COLUMN spotify_client_id TEXT');
  }
  // Added within schema 15 on 2026-12-09: who rated each played song, so a
  // rating can be given or changed from History afterwards. Older schema-15
  // code ignores the table, so it is added by structure without a bump.
  db.exec(`
    CREATE TABLE IF NOT EXISTS dj_history_votes (
      history_id INTEGER NOT NULL,
      user_id INTEGER NOT NULL,
      vote TEXT NOT NULL CHECK (vote IN ('like', 'dislike')),
      PRIMARY KEY (history_id, user_id),
      FOREIGN KEY (history_id) REFERENCES dj_history(id) ON DELETE CASCADE,
      FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
    );
  `);
}

function nowIso() {
  return new Date().toISOString();
}

function djError(status, code, message) {
  const error = new Error(message);
  error.dj = { status, code, message };
  return error;
}

// ---- Settings and access ----

function normalizeRoles(input) {
  if (!Array.isArray(input)) return null;
  const roles = new Set(['owner']);
  for (const value of input) {
    const role = String(value || '').trim().toLowerCase();
    if (!DJ_ROLES.includes(role)) return null;
    roles.add(role);
  }
  return DJ_ROLES.filter((role) => roles.has(role));
}

function parseRoles(json, fallback) {
  try {
    return normalizeRoles(JSON.parse(json)) || [...fallback];
  } catch {
    return [...fallback];
  }
}

function readSettings(db) {
  let row = db.prepare('SELECT * FROM dj_settings WHERE id = 1').get();
  if (!row) {
    db.prepare('INSERT OR IGNORE INTO dj_settings (id, updated_at) VALUES (1, ?)').run(nowIso());
    row = db.prepare('SELECT * FROM dj_settings WHERE id = 1').get();
  }
  const viewRoles = parseRoles(row.view_roles_json, DEFAULT_VIEW_ROLES);
  const queueRoles = parseRoles(row.queue_roles_json, DEFAULT_QUEUE_ROLES)
    .filter((role) => viewRoles.includes(role));
  return {
    enabled: Number(row.enabled) === 1,
    viewRoles,
    queueRoles,
    maxTrackSeconds: Number(row.max_track_seconds),
    maxQueuePerUser: Number(row.max_queue_per_user),
    skipPercent: Number(row.skip_percent),
    autoplayPlaylistId: row.autoplay_playlist_id == null ? null : Number(row.autoplay_playlist_id),
    spotifyClientId: /^[a-f0-9]{32}$/.test(String(row.spotify_client_id || '')) ? row.spotify_client_id : null,
    updatedAt: row.updated_at,
  };
}

function accessFor(user, settings) {
  const role = accessRole(user);
  // Managers of this area see and use all of it whatever the lists say.
  const owner = hasPermission(user, 'manageDj');
  const canView = settings.enabled && (owner || settings.viewRoles.includes(role));
  const canQueue = canView && (owner || settings.queueRoles.includes(role));
  return { canManage: owner, canView, canQueue };
}

function describeFor(user, settings, { toolsReady, autoplayPlaylist }) {
  const access = accessFor(user, settings);
  const shared = {
    maxTrackSeconds: settings.maxTrackSeconds,
    maxQueuePerUser: settings.maxQueuePerUser,
    skipPercent: settings.skipPercent,
    audioBitrateKbps: 320,
    // Tells clients this backend has GET /api/dj/lyrics.
    lyrics: true,
    // A Spotify app Client ID is public (PKCE needs no secret); clients use
    // it to let members sign in and import their own playlists.
    spotifyClientId: access.canQueue ? settings.spotifyClientId : null,
  };
  if (access.canManage) {
    return {
      enabled: settings.enabled,
      viewRoles: settings.viewRoles,
      queueRoles: settings.queueRoles,
      availableRoles: [...DJ_ROLES],
      autoplayPlaylist,
      toolsReady,
      ...shared,
      ...access,
    };
  }
  if (access.canView) return { enabled: true, toolsReady, ...shared, ...access };
  return { enabled: false, canManage: false, canView: false, canQueue: false };
}

function parseBoundedInteger(value, key) {
  const [min, max] = LIMITS[key];
  const numeric = Number(value);
  if (!Number.isSafeInteger(numeric) || numeric < min || numeric > max) {
    throw djError(400, 'invalid_dj_settings', `That setting must be a whole number from ${min} to ${max}.`);
  }
  return numeric;
}

function applySettingsPatch(db, body) {
  const next = { ...readSettings(db) };
  if (body?.enabled !== undefined) {
    if (typeof body.enabled !== 'boolean') {
      throw djError(400, 'invalid_dj_settings', 'The DJ can only be turned on or off.');
    }
    next.enabled = body.enabled;
  }
  for (const key of ['viewRoles', 'queueRoles']) {
    if (body?.[key] === undefined) continue;
    const roles = normalizeRoles(body[key]);
    if (!roles) throw djError(400, 'invalid_dj_roles', 'One of those roles does not exist on this server.');
    next[key] = roles;
  }
  for (const key of Object.keys(LIMITS)) {
    if (body?.[key] !== undefined) next[key] = parseBoundedInteger(body[key], key);
  }
  if (body?.autoplayPlaylistId !== undefined) {
    if (body.autoplayPlaylistId === null || body.autoplayPlaylistId === '') {
      next.autoplayPlaylistId = null;
    } else {
      const id = parseId(body.autoplayPlaylistId);
      if (id == null || !db.prepare('SELECT id FROM dj_playlists WHERE id = ?').get(id)) {
        throw djError(404, 'dj_playlist_not_found', 'That playlist could not be found.');
      }
      next.autoplayPlaylistId = id;
    }
  }
  if (body?.spotifyClientId !== undefined) {
    const value = String(body.spotifyClientId ?? '').trim().toLowerCase();
    if (value && !/^[a-f0-9]{32}$/.test(value)) {
      throw djError(400, 'invalid_dj_spotify_client_id', 'A Spotify Client ID is 32 letters and numbers from the Spotify developer dashboard.');
    }
    next.spotifyClientId = value || null;
  }
  next.queueRoles = next.queueRoles.filter((role) => next.viewRoles.includes(role));
  db.prepare(`
    UPDATE dj_settings
    SET enabled = ?, view_roles_json = ?, queue_roles_json = ?,
        max_track_seconds = ?, max_queue_per_user = ?, skip_percent = ?,
        autoplay_playlist_id = ?, spotify_client_id = ?, updated_at = ?
    WHERE id = 1
  `).run(
    next.enabled ? 1 : 0,
    JSON.stringify(next.viewRoles),
    JSON.stringify(next.queueRoles),
    next.maxTrackSeconds,
    next.maxQueuePerUser,
    next.skipPercent,
    next.autoplayPlaylistId,
    next.spotifyClientId,
    nowIso(),
  );
  return readSettings(db);
}

function parseId(raw) {
  const value = String(raw ?? '').trim();
  if (!/^\d{1,15}$/.test(value)) return null;
  const id = Number(value);
  return Number.isSafeInteger(id) && id > 0 ? id : null;
}

// ---- Tracks ----

const TRACK_TEXT_FIELDS = ['title', 'artist', 'source', 'spotifyTitle', 'spotifyIsrc', 'spotifyUrl', 'url', 'artwork'];

// Only fields the matcher produced are ever stored, each bounded, so a stored
// track can always be fed back into the matcher.
function sanitizeTrack(track) {
  const clean = {};
  for (const key of TRACK_TEXT_FIELDS) {
    if (typeof track?.[key] === 'string' && track[key].trim()) clean[key] = track[key].trim().slice(0, 500);
  }
  if (clean.url) {
    try {
      const parsed = match.parseMusicInput(clean.url);
      if (parsed.kind !== 'youtube' && parsed.kind !== 'soundcloud') delete clean.url;
      else clean.url = parsed.url;
    } catch {
      delete clean.url;
    }
  }
  if (clean.artwork) {
    const artwork = match.safeArtwork(clean.artwork);
    if (artwork && artwork.length <= 500) clean.artwork = artwork;
    else delete clean.artwork;
  }
  if (Array.isArray(track?.spotifyArtists)) {
    clean.spotifyArtists = track.spotifyArtists.filter((a) => typeof a === 'string' && a.trim()).slice(0, 10).map((a) => a.trim().slice(0, 120));
  }
  if (typeof track?.spotifyExplicit === 'boolean') clean.spotifyExplicit = track.spotifyExplicit;
  const duration = Number(track?.duration);
  clean.duration = Number.isFinite(duration) && duration > 0 ? Math.round(duration * 1000) / 1000 : 0;
  if (!clean.title) clean.title = 'Untitled track';
  if (!clean.url && !(clean.spotifyTitle && clean.spotifyArtists?.length)) {
    throw djError(400, 'dj_track_unplayable', 'That track cannot be played.');
  }
  return clean;
}

function parseTrackJson(json) {
  try {
    return sanitizeTrack(JSON.parse(json));
  } catch {
    return null;
  }
}

function trackKey(track) {
  const identity = track.url || `spotify:${track.spotifyIsrc || ''}:${track.spotifyTitle}:${(track.spotifyArtists || []).join(',')}:${track.spotifyExplicit}`;
  return crypto.createHash('sha256').update(identity, 'utf8').digest('hex').slice(0, 32);
}

function audioKeyFor(url) {
  return crypto.createHash('sha256').update(`yappa-dj-audio-v1.${url}`, 'utf8').digest('hex').slice(0, 32);
}

// `artFor` (DjRuntime.artFor) swaps in a found album cover for songs stored
// without one.
function publicTrack(track, artFor) {
  return {
    title: track.title,
    artist: track.artist || null,
    artwork: (artFor ? artFor(track) : track.artwork) || null,
    duration: track.duration || 0,
    source: track.source || null,
    link: track.url || track.spotifyUrl || null,
  };
}

function person(id, username, displayName) {
  if (id == null) return null;
  return { id: String(id), displayName: displayName || username || '' };
}

// ---- Runtime ----

class DjRuntime {
  constructor({ db, io, cacheRoot, workRoot, providers, log = () => {} }) {
    this.db = db;
    this.io = io;
    this.cacheRoot = cacheRoot;
    this.workRoot = workRoot;
    this.providers = providers;
    this.log = log;
    this.listeners = new Map();
    this.current = null;
    this.status = 'idle';
    this.timer = null;
    this.chain = Promise.resolve();
    this.preparing = new Map();
    this.ready = new Map();
    this.toolsReady = null;
    this.recentKeys = [];
    this.artMemo = new Map();
    this.artLookups = new Map();
    this.artTimer = null;
    this.artBackfilling = false;
    this.lyricsLookups = new Map();
    this.lyricsFailedAt = new Map();
    // The cover to show for a track: its own album cover, else one found
    // for it earlier, else whatever it was stored with (a video thumbnail).
    this.artFor = (track) => {
      if (track.artwork && !match.isVideoThumbnail(track.artwork)) return track.artwork;
      return this.artRow(trackKey(track))?.artwork || track.artwork || null;
    };
    fs.mkdirSync(cacheRoot, { recursive: true });
    fs.mkdirSync(workRoot, { recursive: true });
    for (const name of fs.readdirSync(workRoot)) {
      try {
        fs.rmSync(path.join(workRoot, name), { force: true, recursive: true });
      } catch {}
    }
  }

  async checkTools() {
    this.toolsReady = await this.providers.toolsAvailable().catch(() => false);
    return this.toolsReady;
  }

  settings() {
    return readSettings(this.db);
  }

  // Serialises every change to what is playing.
  enqueueWork(task) {
    const run = this.chain.then(task, task);
    this.chain = run.catch((error) => this.log('dj work failed', error?.message));
    return run;
  }

  // -- listeners

  listenerUserIds() {
    return [...new Set(this.listeners.values())];
  }

  setListening(socketId, userId, listening) {
    const before = this.listeners.size;
    if (listening) this.listeners.set(socketId, String(userId));
    else this.listeners.delete(socketId);
    if (this.listeners.size !== before || listening) {
      if (listening && this.status === 'idle') this.enqueueWork(() => this.advance(null));
      else this.broadcast();
    }
  }

  dropSocket(socketId) {
    if (this.listeners.delete(socketId)) {
      this.checkSkipThreshold();
      this.broadcast();
    }
  }

  // -- queue reads

  queueRows(limit = MAX_QUEUE) {
    return this.db.prepare(`
      SELECT q.*, u.username, u.display_name
      FROM dj_queue q LEFT JOIN users u ON u.id = q.queued_by_user_id
      ORDER BY q.position ASC, q.id ASC LIMIT ?
    `).all(limit);
  }

  queueLength() {
    return Number(this.db.prepare('SELECT COUNT(*) AS value FROM dj_queue').get().value);
  }

  queueItems(limit = SNAPSHOT_QUEUE_ITEMS) {
    return this.queueRows(limit).map((row) => {
      const track = parseTrackJson(row.track_json);
      if (!track) return null;
      return {
        id: String(row.id),
        ...publicTrack(track, this.artFor),
        queuedBy: person(row.queued_by_user_id, row.username, row.display_name),
        ready: this.ready.has(trackKey(track)),
      };
    }).filter(Boolean);
  }

  playlistName(id) {
    if (id == null) return null;
    const row = this.db.prepare('SELECT id, name FROM dj_playlists WHERE id = ?').get(id);
    return row ? { id: String(row.id), name: row.name } : null;
  }

  snapshot() {
    const settings = this.settings();
    const listeners = this.listenerUserIds();
    const current = this.current;
    return {
      status: this.status,
      serverTime: Date.now(),
      paused: current?.pausedAt != null,
      listeners,
      skipNeeded: this.skipNeeded(settings),
      autoplayPlaylist: this.playlistName(settings.autoplayPlaylistId),
      current: current ? {
        playId: current.playId,
        audioKey: current.audioKey,
        ...publicTrack(current.track, this.artFor),
        matchedTitle: current.matchedTitle || null,
        durationMs: current.durationMs,
        startedAt: current.startedAt,
        pausedAt: current.pausedAt ?? null,
        queuedBy: current.queuedBy,
        autoplay: current.autoplay,
        likes: [...current.likes],
        dislikes: [...current.dislikes],
        skipVotes: [...current.skips],
      } : null,
      upNext: this.upNextKeys(),
      queue: this.queueItems(),
      queueLength: this.queueLength(),
    };
  }

  // Audio ids clients may fetch ahead of time.
  upNextKeys() {
    const keys = [];
    for (const row of this.queueRows(PREFETCH_COUNT)) {
      const track = parseTrackJson(row.track_json);
      const ready = track && this.ready.get(trackKey(track));
      if (ready) keys.push(ready.audioKey);
    }
    return keys;
  }

  servableKey(key) {
    if (!AUDIO_KEY_PATTERN.test(String(key || ''))) return null;
    if (this.current?.audioKey === key) return path.join(this.cacheRoot, `${key}.mp3`);
    if (this.upNextKeys().includes(key)) return path.join(this.cacheRoot, `${key}.mp3`);
    return null;
  }

  broadcast() {
    if (!this.io) return;
    const settings = this.settings();
    const roleLookup = this.db.prepare('SELECT role FROM users WHERE id = ?');
    let payload = null;
    for (const socket of this.io.sockets.sockets.values()) {
      if (!socket.user) continue;
      const account = roleLookup.get(socket.user.id);
      if (!account || !accessFor(account, settings).canView) continue;
      payload ||= this.snapshot();
      socket.emit('dj:state', payload);
    }
  }

  notice(message) {
    if (!this.io) return;
    const settings = this.settings();
    const roleLookup = this.db.prepare('SELECT role FROM users WHERE id = ?');
    for (const socket of this.io.sockets.sockets.values()) {
      if (!socket.user) continue;
      const account = roleLookup.get(socket.user.id);
      if (account && accessFor(account, settings).canView) socket.emit('dj:notice', { message });
    }
  }

  // -- cover art

  artRow(key) {
    if (this.artMemo.has(key)) return this.artMemo.get(key);
    const row = this.db.prepare('SELECT artwork, checked_at FROM dj_artwork WHERE track_key = ?').get(key);
    const entry = row
      ? { artwork: row.artwork ? match.safeArtwork(row.artwork) : null, checkedAt: Date.parse(row.checked_at) || 0 }
      : null;
    if (this.artMemo.size >= 20000) this.artMemo.delete(this.artMemo.keys().next().value);
    this.artMemo.set(key, entry);
    return entry;
  }

  saveArt(key, artwork, source) {
    const at = nowIso();
    this.db.prepare(`
      INSERT INTO dj_artwork (track_key, artwork, source, checked_at) VALUES (?, ?, ?, ?)
      ON CONFLICT(track_key) DO UPDATE SET artwork = excluded.artwork, source = excluded.source, checked_at = excluded.checked_at
    `).run(key, artwork || null, source || null, at);
    this.artMemo.delete(key);
    this.artMemo.set(key, { artwork: artwork || null, checkedAt: Date.parse(at) });
  }

  // True when the track has no album cover and none was looked for lately.
  needsArt(track) {
    if (track.artwork && !match.isVideoThumbnail(track.artwork)) return false;
    const row = this.artRow(trackKey(track));
    return !row || (!row.artwork && Date.now() - row.checkedAt > ART_RETRY_MS);
  }

  // Finds and remembers the album cover for a track. `candidate` is the
  // upload chosen for it, when there is one: a YouTube Music catalog match
  // already carries the album cover.
  async resolveArt(track, candidate) {
    const key = trackKey(track);
    const fallback = () => this.artFor(track) || candidate?.videoArtwork || candidate?.artwork || null;
    if (!this.needsArt(track)) return fallback();
    if (candidate?.catalogArtwork) {
      this.saveArt(key, candidate.catalogArtwork, 'ytmusic');
      return candidate.catalogArtwork;
    }
    if (!this.providers.findArtwork) return fallback();
    if (!this.artLookups.has(key)) {
      const song = match.guessSong(track);
      const lookup = Promise.resolve()
        .then(() => (song ? this.providers.findArtwork(song) : { artwork: null, complete: true }))
        .then((found) => {
          const artwork = found?.artwork ? match.safeArtwork(found.artwork) : null;
          // A failed lookup service is not "no cover exists": leave it unrecorded.
          if (artwork || found?.complete) this.saveArt(key, artwork, artwork ? found.source : null);
          return artwork;
        })
        .catch(() => null)
        .finally(() => this.artLookups.delete(key));
      this.artLookups.set(key, lookup);
    }
    return (await this.artLookups.get(key)) || fallback();
  }

  // Looks up covers for stored songs that have none: the queue, recent
  // history and every playlist. One song at a time, in the background.
  scheduleArtBackfill(delayMs = 5000) {
    if (!this.providers.findArtwork || this.artTimer || this.artBackfilling) return;
    this.artTimer = setTimeout(() => {
      this.artTimer = null;
      this.backfillArt().catch((error) => this.log('dj cover backfill failed', error?.message));
    }, delayMs);
    this.artTimer.unref?.();
  }

  async backfillArt() {
    if (this.artBackfilling || !this.providers.findArtwork || !this.settings().enabled) return;
    this.artBackfilling = true;
    let again = null;
    try {
      const pending = new Map();
      for (const sql of [
        'SELECT track_json FROM dj_queue ORDER BY position ASC, id ASC LIMIT 300',
        'SELECT track_json FROM dj_history ORDER BY id DESC LIMIT 300',
        'SELECT track_json FROM dj_playlist_tracks ORDER BY id ASC',
      ]) {
        for (const row of this.db.prepare(sql).all()) {
          if (pending.size >= ART_BACKFILL_BATCH) break;
          const track = parseTrackJson(row.track_json);
          if (track && this.needsArt(track)) pending.set(trackKey(track), track);
        }
      }
      if (pending.size >= ART_BACKFILL_BATCH) again = 5000;
      let unanswered = 0;
      let lastBroadcast = Date.now();
      let found = 0;
      for (const [key, track] of pending) {
        await this.resolveArt(track, null);
        const row = this.artRow(key);
        if (row?.artwork) found += 1;
        // Still unrecorded: the lookup services are failing. Try later.
        unanswered = this.needsArt(track) ? unanswered + 1 : 0;
        if (unanswered >= 5) {
          again = ART_BACKFILL_PAUSE_MS;
          break;
        }
        if (found && Date.now() - lastBroadcast > 5000) {
          found = 0;
          lastBroadcast = Date.now();
          this.broadcast();
        }
      }
      if (unanswered && again == null) again = ART_BACKFILL_PAUSE_MS;
      if (found) this.broadcast();
    } finally {
      this.artBackfilling = false;
    }
    if (again != null) this.scheduleArtBackfill(again);
  }

  // -- lyrics

  lyricsRow(audioKey) {
    const row = this.db.prepare('SELECT lyrics_json, checked_at FROM dj_lyrics WHERE audio_key = ?').get(audioKey);
    if (!row) return null;
    try {
      return { lyrics: JSON.parse(row.lyrics_json), checkedAt: Date.parse(row.checked_at) || 0 };
    } catch {
      return null;
    }
  }

  saveLyrics(audioKey, lyrics) {
    this.db.prepare(`
      INSERT INTO dj_lyrics (audio_key, lyrics_json, checked_at) VALUES (?, ?, ?)
      ON CONFLICT(audio_key) DO UPDATE SET lyrics_json = excluded.lyrics_json, checked_at = excluded.checked_at
    `).run(audioKey, JSON.stringify(lyrics), nowIso());
    this.db.prepare(`
      DELETE FROM dj_lyrics WHERE audio_key IN (
        SELECT audio_key FROM dj_lyrics ORDER BY checked_at DESC LIMIT -1 OFFSET ${LYRICS_MAX_ROWS}
      )
    `).run();
  }

  // The lyrics for a prepared song, or null when a lookup service failed.
  async resolveLyrics(track, ready) {
    const { audioKey } = ready;
    const known = this.lyricsRow(audioKey);
    if (known && (known.lyrics.synced || known.lyrics.instrumental || Date.now() - known.checkedAt < LYRICS_RETRY_MS)) {
      return known.lyrics;
    }
    const fallback = known?.lyrics || null;
    if (!this.providers.findLyrics) return fallback;
    if (!this.lyricsLookups.has(audioKey)) {
      if (Date.now() - (this.lyricsFailedAt.get(audioKey) || 0) < LYRICS_FAILURE_RETRY_MS) return fallback;
      const song = match.guessSong(track) || match.guessSong(ready.candidate);
      const videoId = /^https:\/\/www\.youtube\.com\/watch\?v=([\w-]{11})$/.exec(ready.candidate?.url || '')?.[1] || null;
      const lookup = Promise.resolve()
        .then(() => this.providers.findLyrics({
          song: song ? { ...song, duration: ready.durationMs / 1000 } : null,
          videoId,
        }))
        .then((found) => {
          const lyrics = {
            synced: found?.synced === true,
            instrumental: found?.instrumental === true,
            lines: found?.lines || [],
            source: found?.source || null,
          };
          if (found?.complete) {
            this.lyricsFailedAt.delete(audioKey);
            this.saveLyrics(audioKey, lyrics);
            return lyrics;
          }
          this.lyricsFailedAt.set(audioKey, Date.now());
          return lyrics.lines.length ? lyrics : fallback;
        })
        .catch((error) => {
          this.log('dj lyrics lookup failed', error?.message);
          this.lyricsFailedAt.set(audioKey, Date.now());
          return fallback;
        })
        .finally(() => {
          this.lyricsLookups.delete(audioKey);
          if (this.lyricsFailedAt.size > 200) this.lyricsFailedAt.delete(this.lyricsFailedAt.keys().next().value);
        });
      this.lyricsLookups.set(audioKey, lookup);
    }
    return this.lyricsLookups.get(audioKey);
  }

  // Lyrics for the playing song or one of the next two, like the audio.
  // Null while they are still being looked up.
  async lyricsForKey(audioKey) {
    const candidates = this.queueRows(PREFETCH_COUNT).map((row) => parseTrackJson(row.track_json)).filter(Boolean)
      .map((track) => ({ track, ready: this.ready.get(trackKey(track)) }));
    if (this.current) candidates.unshift({ track: this.current.track, ready: this.current.ready });
    const song = candidates.find(({ ready }) => ready?.audioKey === audioKey);
    if (!song) throw djError(404, 'dj_lyrics_not_found', 'That song is not playing any more.');
    let timer;
    const wait = new Promise((resolve) => {
      timer = setTimeout(() => resolve(null), LYRICS_WAIT_MS);
      timer.unref?.();
    });
    try {
      return await Promise.race([this.resolveLyrics(song.track, song.ready), wait]);
    } finally {
      clearTimeout(timer);
    }
  }

  // -- preparation

  prepare(track) {
    const key = trackKey(track);
    if (this.ready.has(key)) {
      const ready = this.ready.get(key);
      if (fs.existsSync(path.join(this.cacheRoot, `${ready.audioKey}.mp3`))) return Promise.resolve(ready);
      this.ready.delete(key);
    }
    if (this.preparing.has(key)) return this.preparing.get(key);
    const settings = this.settings();
    const promise = (async () => {
      let candidates;
      try {
        candidates = await match.matchCandidates(track, this.providers);
      } catch (error) {
        throw djError(502, 'dj_match_failed', error?.djMatch?.message || 'This song could not be looked up.');
      }
      if (!candidates.length) {
        throw djError(404, 'dj_no_match', 'No YouTube upload of this song could be found. Try an exact YouTube link.');
      }
      const attempt = async (list) => {
        for (const candidate of list) {
          if (candidate.duration && candidate.duration > settings.maxTrackSeconds) continue;
          const audioKey = audioKeyFor(candidate.url);
          try {
            const result = await this.providers.prepareAudio(candidate.url, {
              cacheRoot: this.cacheRoot,
              workRoot: this.workRoot,
              key: audioKey,
              maxSeconds: settings.maxTrackSeconds,
            });
            return { audioKey, durationMs: result.durationMs, candidate, artwork: candidate.artwork || null };
          } catch (error) {
            this.log('dj prepare failed', error?.message);
          }
        }
        return null;
      };
      let ready = await attempt(candidates.slice(0, MAX_CANDIDATES_TRIED));
      if (!ready && track.url) {
        // The stored link no longer plays: look for the same song elsewhere.
        const others = await match.alternativeCandidates(track, this.providers).catch(() => []);
        ready = await attempt(others.slice(0, MAX_REPLACEMENTS_TRIED));
      }
      if (!ready) {
        throw djError(502, 'dj_fetch_failed', 'The song could not be fetched. It may be unavailable, too long, or blocked for this server.');
      }
      // In the background: a song never waits for its lyrics.
      this.resolveLyrics(track, ready).catch(() => {});
      const art = this.resolveArt(track, ready.candidate).then((artwork) => {
        if (!artwork) return;
        ready.artwork = artwork;
        const current = this.current;
        if (current && current.key === key && current.track.artwork !== artwork) {
          current.track = { ...current.track, artwork };
          this.broadcast();
        }
      }).catch(() => {});
      await Promise.race([art, new Promise((resolve) => {
        const timer = setTimeout(resolve, ART_WAIT_MS);
        timer.unref?.();
      })]);
      this.ready.set(key, ready);
      if (this.ready.size > 400) this.ready.delete(this.ready.keys().next().value);
      return ready;
    })();
    this.preparing.set(key, promise);
    promise.then(() => this.broadcast(), () => {}).finally(() => this.preparing.delete(key));
    return promise;
  }

  prefetch() {
    for (const row of this.queueRows(PREFETCH_COUNT)) {
      const track = parseTrackJson(row.track_json);
      if (track) this.prepare(track).catch(() => {});
    }
  }

  // -- playback

  skipNeeded(settings = this.settings()) {
    return Math.max(1, Math.ceil(this.listenerUserIds().length * settings.skipPercent / 100));
  }

  finishCurrent(reason) {
    if (this.timer) clearTimeout(this.timer);
    this.timer = null;
    const current = this.current;
    if (!current) return;
    this.current = null;
    this.db.prepare(`
      UPDATE dj_history SET ended_at = ?, likes = ?, dislikes = ?, end_reason = ?
      WHERE id = ?
    `).run(nowIso(), current.likes.size, current.dislikes.size, reason, current.historyId);
    this.saveVotes(current);
  }

  // Keeps who voted next to the totals, so History can show each person
  // their own rating and let them change it later.
  saveVotes(current) {
    const remember = this.db.prepare(`
      INSERT OR REPLACE INTO dj_history_votes (history_id, user_id, vote)
      SELECT ?, id, ? FROM users WHERE id = ?
    `);
    for (const id of current.likes) remember.run(current.historyId, 'like', Number(id));
    for (const id of current.dislikes) remember.run(current.historyId, 'dislike', Number(id));
  }

  // A rating given from History. The playing song takes it as a live vote.
  // Totals move by the change in this person's vote, which also keeps the
  // totals of songs played before votes were remembered per person.
  rateHistory(userId, historyId, vote) {
    const current = this.current;
    if (current && Number(current.historyId) === historyId) return this.vote(userId, vote);
    const row = this.db.prepare('SELECT id FROM dj_history WHERE id = ?').get(historyId);
    if (!row) throw djError(404, 'dj_history_not_found', 'That song could not be found.');
    const previous = this.db.prepare(
      'SELECT vote FROM dj_history_votes WHERE history_id = ? AND user_id = ?',
    ).get(historyId, userId)?.vote || 'none';
    if (previous === vote) return undefined;
    if (vote === 'none') {
      this.db.prepare('DELETE FROM dj_history_votes WHERE history_id = ? AND user_id = ?').run(historyId, userId);
    } else {
      this.db.prepare(
        'INSERT OR REPLACE INTO dj_history_votes (history_id, user_id, vote) VALUES (?, ?, ?)',
      ).run(historyId, userId, vote);
    }
    const change = (kind) => (vote === kind ? 1 : 0) - (previous === kind ? 1 : 0);
    this.db.prepare(`
      UPDATE dj_history SET likes = MAX(0, likes + ?), dislikes = MAX(0, dislikes + ?) WHERE id = ?
    `).run(change('like'), change('dislike'), historyId);
    return undefined;
  }

  takeNext(settings) {
    const row = this.db.prepare(`
      SELECT q.*, u.username, u.display_name
      FROM dj_queue q LEFT JOIN users u ON u.id = q.queued_by_user_id
      ORDER BY q.position ASC, q.id ASC LIMIT 1
    `).get();
    if (row) {
      this.db.prepare('DELETE FROM dj_queue WHERE id = ?').run(row.id);
      const track = parseTrackJson(row.track_json);
      if (!track) return this.takeNext(settings);
      return {
        track,
        queuedById: row.queued_by_user_id,
        queuedBy: person(row.queued_by_user_id, row.username, row.display_name),
        autoplay: false,
      };
    }
    if (settings.autoplayPlaylistId == null) return null;
    const rows = this.db.prepare(`
      SELECT id, track_json FROM dj_playlist_tracks WHERE playlist_id = ?
    `).all(settings.autoplayPlaylistId);
    if (!rows.length) return null;
    const fresh = rows.filter((r) => {
      const t = parseTrackJson(r.track_json);
      return t && !this.recentKeys.includes(trackKey(t));
    });
    const pool = fresh.length ? fresh : rows;
    const pick = pool[crypto.randomInt(pool.length)];
    const track = parseTrackJson(pick.track_json);
    return track ? { track, queuedById: null, queuedBy: null, autoplay: true } : null;
  }

  // Ends whatever is playing (if `reason` is given) and starts the next song.
  async advance(reason) {
    if (reason) this.finishCurrent(reason);
    else if (this.current) return;
    const settings = this.settings();
    let failures = 0;
    while (true) {
      if (!settings.enabled || this.toolsReady === false || this.listeners.size === 0) break;
      const next = this.takeNext(settings);
      if (!next) break;
      this.status = 'preparing';
      this.broadcast();
      let ready;
      try {
        ready = await this.prepare(next.track);
      } catch (error) {
        failures += 1;
        this.notice(`Skipped "${next.track.title}": ${error?.dj?.message || 'it could not be played.'}`);
        if (failures >= MAX_FAILURES_IN_A_ROW) {
          // A long import can have a run of songs with no match. Pause
          // briefly instead of giving up on the rest of the queue.
          this.scheduleRetry();
          break;
        }
        continue;
      }
      const startedAt = Date.now() + START_LEAD_MS;
      const ownArt = next.track.artwork && !match.isVideoThumbnail(next.track.artwork) ? next.track.artwork : null;
      const artwork = ownArt || ready.artwork || this.artFor(next.track) || ready.candidate.artwork || undefined;
      const historyId = this.db.prepare(`
        INSERT INTO dj_history (track_json, queued_by_user_id, started_at) VALUES (?, ?, ?)
      `).run(JSON.stringify({ ...next.track, ...(artwork ? { artwork } : {}) }), next.queuedById, new Date(startedAt).toISOString()).lastInsertRowid;
      this.current = {
        playId: crypto.randomBytes(9).toString('base64url'),
        key: trackKey(next.track),
        audioKey: ready.audioKey,
        ready,
        track: {
          ...next.track,
          duration: ready.durationMs / 1000,
          artwork,
        },
        matchedTitle: next.track.url && !ready.candidate.match?.replacement ? null : ready.candidate.matchedTitle,
        durationMs: ready.durationMs,
        startedAt,
        queuedBy: next.queuedBy,
        queuedById: next.queuedById == null ? null : String(next.queuedById),
        autoplay: next.autoplay,
        likes: new Set(),
        dislikes: new Set(),
        skips: new Set(),
        historyId,
      };
      this.recentKeys = [trackKey(next.track), ...this.recentKeys].slice(0, 20);
      this.status = 'playing';
      this.armTimer();
      this.prefetch();
      this.evictCache();
      this.broadcast();
      return;
    }
    this.status = 'idle';
    this.broadcast();
  }

  // Ends the current song when it runs out, from its (possibly moved) start.
  armTimer() {
    if (this.timer) clearTimeout(this.timer);
    this.timer = null;
    const current = this.current;
    if (!current || current.pausedAt != null) return;
    const playId = current.playId;
    const wait = Math.max(0, current.startedAt + current.durationMs + 500 - Date.now());
    this.timer = setTimeout(() => {
      this.enqueueWork(() => (this.current?.playId === playId ? this.advance('finished') : undefined));
    }, wait);
    this.timer.unref?.();
  }

  positionMs(current = this.current) {
    if (!current) return 0;
    if (current.pausedAt != null) return current.pausedAt;
    return Math.max(0, Math.min(current.durationMs, Date.now() - current.startedAt));
  }

  // Owner controls. Pausing keeps the position; resuming moves the start so
  // every client picks up from the same spot.
  setPaused(paused) {
    return this.enqueueWork(() => {
      const current = this.current;
      if (!current) throw djError(409, 'dj_nothing_playing', 'Nothing is playing right now.');
      if (paused && current.pausedAt == null) {
        current.pausedAt = this.positionMs(current);
        this.status = 'paused';
      } else if (!paused && current.pausedAt != null) {
        current.startedAt = Date.now() + RESUME_LEAD_MS - current.pausedAt;
        current.pausedAt = null;
        this.status = 'playing';
      }
      this.armTimer();
      this.broadcast();
    });
  }

  seek(positionMs) {
    return this.enqueueWork(() => {
      const current = this.current;
      if (!current) throw djError(409, 'dj_nothing_playing', 'Nothing is playing right now.');
      const target = Math.round(Number(positionMs));
      if (!Number.isFinite(target)) throw djError(400, 'invalid_dj_position', 'That position is not valid.');
      const clamped = Math.max(0, Math.min(current.durationMs - 1000, target));
      if (current.pausedAt != null) current.pausedAt = clamped;
      else current.startedAt = Date.now() + RESUME_LEAD_MS - clamped;
      this.armTimer();
      this.broadcast();
    });
  }

  // Back: restarts the song when it is more than a few seconds in, otherwise
  // plays the song before it again (the current one goes back to the front
  // of the queue).
  previous() {
    return this.enqueueWork(async () => {
      const current = this.current;
      if (current && this.positionMs(current) > RESTART_THRESHOLD_MS) {
        if (current.pausedAt != null) current.pausedAt = 0;
        else current.startedAt = Date.now() + RESUME_LEAD_MS;
        this.armTimer();
        this.broadcast();
        return;
      }
      const row = this.db.prepare(`
        SELECT track_json, queued_by_user_id FROM dj_history
        WHERE ended_at IS NOT NULL ${current ? 'AND id < ?' : ''}
        ORDER BY id DESC LIMIT 1
      `).get(...(current ? [current.historyId] : []));
      const earlier = row && parseTrackJson(row.track_json);
      if (!earlier) throw djError(409, 'dj_no_previous', 'There is no earlier song to go back to.');
      const first = Number(this.db.prepare('SELECT COALESCE(MIN(position), 1) AS value FROM dj_queue').get().value);
      const insert = this.db.prepare('INSERT INTO dj_queue (position, track_json, queued_by_user_id, created_at) VALUES (?, ?, ?, ?)');
      const at = nowIso();
      this.db.transaction(() => {
        if (current) {
          const { duration, artwork, ...rest } = current.track;
          insert.run(first - 1, JSON.stringify(sanitizeTrack({ ...rest, duration, artwork })), current.queuedById, at);
        }
        insert.run(first - 2, JSON.stringify(earlier), row.queued_by_user_id, at);
      })();
      await this.advance(current ? 'previous' : null);
    });
  }

  stop() {
    return this.enqueueWork(() => {
      this.finishCurrent('stopped');
      this.status = 'idle';
      this.broadcast();
    });
  }

  liveVotes() {
    const current = this.current;
    return current
      ? { historyId: Number(current.historyId), likes: current.likes, dislikes: current.dislikes }
      : null;
  }

  vote(userId, vote) {
    const current = this.current;
    if (!current) throw djError(409, 'dj_nothing_playing', 'Nothing is playing right now.');
    const id = String(userId);
    current.likes.delete(id);
    current.dislikes.delete(id);
    if (vote === 'like') current.likes.add(id);
    else if (vote === 'dislike') current.dislikes.add(id);
    this.broadcast();
  }

  skipVote(userId, wantsSkip) {
    const current = this.current;
    if (!current) throw djError(409, 'dj_nothing_playing', 'Nothing is playing right now.');
    if (wantsSkip) current.skips.add(String(userId));
    else current.skips.delete(String(userId));
    if (!this.checkSkipThreshold()) this.broadcast();
  }

  checkSkipThreshold() {
    const current = this.current;
    if (!current || current.skips.size === 0) return false;
    if (current.skips.size >= this.skipNeeded()) {
      const playId = current.playId;
      this.notice(`"${current.track.title}" was voted off.`);
      this.enqueueWork(() => (this.current?.playId === playId ? this.advance('voteskip') : undefined));
      return true;
    }
    return false;
  }

  skip(user) {
    const current = this.current;
    if (!current) throw djError(409, 'dj_nothing_playing', 'Nothing is playing right now.');
    if (!hasPermission(user, 'manageDj') && current.queuedById !== String(user.id)) {
      throw djError(403, 'dj_skip_forbidden', 'Only the owner or the person who queued this song can skip it outright. Vote to skip instead.');
    }
    const playId = current.playId;
    return this.enqueueWork(() => (this.current?.playId === playId ? this.advance('skipped') : undefined));
  }

  scheduleRetry() {
    if (this.retryTimer) return;
    this.retryTimer = setTimeout(() => {
      this.retryTimer = null;
      this.kick();
    }, FAILURE_RETRY_MS);
    this.retryTimer.unref?.();
  }

  // Play button: starts the queue (or autoplay) when the room is idle.
  start() {
    if (this.retryTimer) clearTimeout(this.retryTimer);
    this.retryTimer = null;
    if (!this.settings().enabled) throw djError(409, 'dj_disabled', 'The DJ is turned off.');
    if (this.current) return this.current.pausedAt != null ? this.setPaused(false) : Promise.resolve();
    // With nobody listening yet, the next dj:listen starts it.
    if (this.listeners.size === 0) return Promise.resolve();
    return this.enqueueWork(() => this.advance(null));
  }

  kick() {
    if (this.status === 'idle' && this.listeners.size > 0) this.enqueueWork(() => this.advance(null));
  }

  evictCache() {
    let entries;
    try {
      entries = fs.readdirSync(this.cacheRoot)
        .filter((name) => /^[a-f0-9]{32}\.mp3$/.test(name))
        .map((name) => {
          const file = path.join(this.cacheRoot, name);
          const stat = fs.statSync(file);
          return { name, file, size: stat.size, mtime: stat.mtimeMs };
        });
    } catch {
      return;
    }
    let total = entries.reduce((sum, e) => sum + e.size, 0);
    if (total <= CACHE_MAX_BYTES) return;
    const keep = new Set([this.current?.audioKey, ...this.upNextKeys()].filter(Boolean));
    for (const entry of entries.sort((a, b) => a.mtime - b.mtime)) {
      if (total <= CACHE_MAX_BYTES) break;
      if (keep.has(entry.name.slice(0, 32))) continue;
      try {
        fs.rmSync(entry.file, { force: true });
        total -= entry.size;
      } catch {}
    }
    for (const [key, value] of this.ready) {
      if (!fs.existsSync(path.join(this.cacheRoot, `${value.audioKey}.mp3`))) this.ready.delete(key);
    }
  }
}

// ---- Queue and playlist writes ----

function nextPosition(db, table, where = '', params = []) {
  return Number(db.prepare(`SELECT COALESCE(MAX(position), 0) AS value FROM ${table} ${where}`).get(...params).value) + 1;
}

function addToQueue(db, { tracks, user, settings }) {
  const total = Number(db.prepare('SELECT COUNT(*) AS value FROM dj_queue').get().value);
  if (total + tracks.length > MAX_QUEUE) {
    throw djError(409, 'dj_queue_full', `The queue holds at most ${MAX_QUEUE} songs.`);
  }
  if (!hasPermission(user, 'manageDj') && settings.maxQueuePerUser > 0) {
    const mine = Number(db.prepare('SELECT COUNT(*) AS value FROM dj_queue WHERE queued_by_user_id = ?').get(user.id).value);
    if (mine + tracks.length > settings.maxQueuePerUser) {
      throw djError(409, 'dj_queue_limit', `You can have at most ${settings.maxQueuePerUser} songs waiting in the queue.`);
    }
  }
  const tooLong = tracks.find((t) => t.duration > settings.maxTrackSeconds);
  if (tooLong) {
    throw djError(400, 'dj_track_too_long', `"${tooLong.title}" is longer than this server's ${Math.round(settings.maxTrackSeconds / 60)} minute limit.`);
  }
  const insert = db.prepare(`
    INSERT INTO dj_queue (position, track_json, queued_by_user_id, created_at) VALUES (?, ?, ?, ?)
  `);
  let position = nextPosition(db, 'dj_queue');
  const createdAt = nowIso();
  db.transaction(() => {
    for (const track of tracks) insert.run(position++, JSON.stringify(sanitizeTrack(track)), user.id, createdAt);
  })();
}

// Songs a client already looked up itself (a Spotify playlist it read with
// the user's own sign-in). Only metadata is kept: the YouTube match happens
// lazily on the server just before each song plays, like any Spotify link.
function clientTracks(raw) {
  if (!Array.isArray(raw) || !raw.length) {
    throw djError(400, 'dj_tracks_required', 'Send at least one song.');
  }
  if (raw.length > MAX_CLIENT_TRACKS_PER_REQUEST) {
    throw djError(413, 'dj_too_many_tracks', `Send at most ${MAX_CLIENT_TRACKS_PER_REQUEST} songs at a time.`);
  }
  const tracks = [];
  for (const item of raw) {
    if (!item || typeof item !== 'object') continue;
    const { url, ...rest } = item;
    try {
      tracks.push(sanitizeTrack({ ...rest, source: 'Spotify match' }));
    } catch {
      // Songs without a title and artist are skipped, not fatal.
    }
  }
  if (!tracks.length) throw djError(400, 'dj_tracks_unplayable', 'None of those songs had a title and artist to match.');
  return tracks;
}

// Trims a batch to what fits: the queue cap, the per-person cap (0 = no
// limit) and the length limit. Used for imports where a partial add is better
// than refusing everything.
function fitToQueue(db, tracks, user, settings) {
  let fitted = tracks.filter((t) => !(t.duration > settings.maxTrackSeconds));
  if (!hasPermission(user, 'manageDj') && settings.maxQueuePerUser > 0) {
    const mine = Number(db.prepare('SELECT COUNT(*) AS value FROM dj_queue WHERE queued_by_user_id = ?').get(user.id).value);
    fitted = fitted.slice(0, Math.max(0, settings.maxQueuePerUser - mine));
  }
  const room = MAX_QUEUE - Number(db.prepare('SELECT COUNT(*) AS value FROM dj_queue').get().value);
  return fitted.slice(0, Math.max(0, room));
}

function moveQueueItem(db, id, toIndex) {
  const rows = db.prepare('SELECT id FROM dj_queue ORDER BY position ASC, id ASC').all().map((r) => r.id);
  const from = rows.indexOf(id);
  if (from < 0) throw djError(404, 'dj_queue_item_not_found', 'That song is no longer in the queue.');
  const target = Math.max(0, Math.min(rows.length - 1, Number(toIndex)));
  if (!Number.isInteger(target)) throw djError(400, 'invalid_dj_position', 'That queue position is not valid.');
  rows.splice(from, 1);
  rows.splice(target, 0, id);
  const update = db.prepare('UPDATE dj_queue SET position = ? WHERE id = ?');
  db.transaction(() => rows.forEach((rowId, index) => update.run(index + 1, rowId)))();
}

function playlistRow(db, id) {
  return db.prepare(`
    SELECT p.*, u.username, u.display_name,
      (SELECT COUNT(*) FROM dj_playlist_tracks t WHERE t.playlist_id = p.id) AS track_count
    FROM dj_playlists p LEFT JOIN users u ON u.id = p.created_by_user_id
    WHERE p.id = ?
  `).get(id);
}

function serializePlaylist(row, user) {
  const mine = row.created_by_user_id != null && Number(row.created_by_user_id) === Number(user.id);
  return {
    id: String(row.id),
    name: row.name,
    trackCount: Number(row.track_count) || 0,
    createdBy: person(row.created_by_user_id, row.username, row.display_name),
    createdAt: row.created_at,
    updatedAt: row.updated_at,
    canChange: hasPermission(user, 'manageDj') || mine,
  };
}

function cleanPlaylistName(value) {
  const name = String(value ?? '').replace(/[\u0000-\u001f\u007f]/g, '').replace(/\s+/g, ' ').trim();
  if (!name || name.length > MAX_PLAYLIST_NAME) {
    throw djError(400, 'invalid_dj_playlist_name', `Playlist names need 1 to ${MAX_PLAYLIST_NAME} characters.`);
  }
  return name;
}

function requirePlaylist(db, rawId, user, { change = false } = {}) {
  const id = parseId(rawId);
  const row = id == null ? null : playlistRow(db, id);
  if (!row) throw djError(404, 'dj_playlist_not_found', 'That playlist could not be found.');
  if (change && !hasPermission(user, 'manageDj') && Number(row.created_by_user_id) !== Number(user.id)) {
    throw djError(403, 'dj_playlist_forbidden', 'Only the owner or the playlist creator can change it.');
  }
  return row;
}

function playlistTracks(db, playlistId, artFor) {
  return db.prepare(`
    SELECT t.*, u.username, u.display_name
    FROM dj_playlist_tracks t LEFT JOIN users u ON u.id = t.added_by_user_id
    WHERE t.playlist_id = ? ORDER BY t.position ASC, t.id ASC
  `).all(playlistId).map((row) => {
    const track = parseTrackJson(row.track_json);
    return track ? {
      id: String(row.id),
      ...publicTrack(track, artFor),
      addedBy: person(row.added_by_user_id, row.username, row.display_name),
      _track: track,
    } : null;
  }).filter(Boolean);
}

function addToPlaylist(db, playlistId, tracks, user) {
  const count = Number(db.prepare('SELECT COUNT(*) AS value FROM dj_playlist_tracks WHERE playlist_id = ?').get(playlistId).value);
  if (count + tracks.length > MAX_PLAYLIST_TRACKS) {
    throw djError(409, 'dj_playlist_full', `A playlist holds at most ${MAX_PLAYLIST_TRACKS} songs.`);
  }
  const insert = db.prepare(`
    INSERT INTO dj_playlist_tracks (playlist_id, position, track_json, added_by_user_id, created_at)
    VALUES (?, ?, ?, ?, ?)
  `);
  let position = nextPosition(db, 'dj_playlist_tracks', 'WHERE playlist_id = ?', [playlistId]);
  const at = nowIso();
  db.transaction(() => {
    for (const track of tracks) insert.run(playlistId, position++, JSON.stringify(sanitizeTrack(track)), user.id, at);
    db.prepare('UPDATE dj_playlists SET updated_at = ? WHERE id = ?').run(at, playlistId);
  })();
}

// ---- Routes ----

function registerDjRoutes({
  app,
  db,
  io,
  dataRoot,
  authRequired,
  managerOnly,
  settingsRateLimit,
  contentRateLimit,
  lookupRateLimit,
  downloadRateLimit,
  apiError,
  providers,
  log,
}) {
  providers.setLogger?.(log);
  const runtime = new DjRuntime({
    db,
    io,
    // Absolute, because res.sendFile refuses relative paths and the default
    // install uses DB_PATH=./data/newchat.db (so dataRoot is relative).
    cacheRoot: path.resolve(dataRoot, 'dj', 'cache'),
    workRoot: path.resolve(dataRoot, 'dj', 'work'),
    providers,
    log,
  });
  runtime.checkTools().then(() => runtime.broadcast());
  runtime.scheduleArtBackfill(30000);

  function fail(res, error) {
    const info = error?.dj || error?.djMatch;
    if (info) return apiError(res, info.status, info.code, info.message);
    throw error;
  }

  function describe(user) {
    const settings = readSettings(db);
    return describeFor(user, settings, {
      toolsReady: runtime.toolsReady !== false,
      autoplayPlaylist: runtime.playlistName(settings.autoplayPlaylistId),
    });
  }

  function requireAccess(kind) {
    return (req, res, next) => {
      const settings = readSettings(db);
      const access = accessFor(req.auth.user, settings);
      if (!access.canView) {
        return apiError(res, 403, 'dj_unavailable', 'The DJ is not available to you on this server.');
      }
      if (kind === 'queue' && !access.canQueue) {
        return apiError(res, 403, 'dj_queue_forbidden', 'You can listen here but not add songs.');
      }
      req.djSettings = settings;
      next();
    };
  }

  const handle = (fn) => async (req, res) => {
    try {
      const result = await fn(req, res);
      if (!res.headersSent) res.json({ ok: true, ...(result || {}) });
    } catch (error) {
      if (res.headersSent) return;
      try {
        fail(res, error);
      } catch (unexpected) {
        log('dj route failed', unexpected?.message);
        apiError(res, 500, 'dj_failed', 'The DJ could not do that.');
      }
    }
  };

  app.get('/api/dj', authRequired, (req, res) => {
    res.json({ ok: true, dj: describe(req.auth.user) });
  });

  app.patch('/api/dj/settings', authRequired, managerOnly, settingsRateLimit, handle(async (req) => {
    const before = readSettings(db);
    const settings = applySettingsPatch(db, req.body);
    io?.emit('dj:changed', {});
    if (!settings.enabled && before.enabled) await runtime.stop();
    else runtime.kick();
    runtime.broadcast();
    return { dj: describe(req.auth.user) };
  }));

  app.get('/api/dj/state', authRequired, requireAccess('view'), (req, res) => {
    res.json({ ok: true, state: runtime.snapshot() });
  });

  app.get('/api/dj/search', authRequired, requireAccess('queue'), lookupRateLimit, handle(async (req) => {
    const results = await match.searchCatalog(String(req.query.q || ''), providers);
    return { results: results.map((t) => ({ ...publicTrack(t), explicit: t.explicit === true })) };
  }));

  // Typed requests need a catalog lookup; imports and history re-queues do not.
  const queueRateLimit = (req, res, next) => {
    const cheap = Array.isArray(req.body?.tracks) || req.body?.fromHistoryId != null;
    return (cheap ? contentRateLimit : lookupRateLimit)(req, res, next);
  };

  app.post('/api/dj/queue', authRequired, requireAccess('queue'), queueRateLimit, handle(async (req) => {
    let tracks;
    let note = '';
    let skipped = 0;
    if (Array.isArray(req.body?.tracks)) {
      const all = clientTracks(req.body.tracks);
      tracks = fitToQueue(db, all, req.auth.user, req.djSettings);
      skipped = req.body.tracks.length - tracks.length;
      if (!tracks.length) throw djError(409, 'dj_queue_limit', 'The queue has no room for more of your songs right now.');
    } else if (req.body?.fromHistoryId != null) {
      tracks = [historyTrack(req.body.fromHistoryId)];
    } else {
      ({ tracks, note } = await match.resolveRequest(String(req.body?.input || ''), providers));
    }
    addToQueue(db, { tracks, user: req.auth.user, settings: req.djSettings });
    runtime.scheduleArtBackfill();
    runtime.prefetch();
    runtime.kick();
    runtime.broadcast();
    return { added: tracks.length, skipped, note };
  }));

  function historyTrack(rawId) {
    const id = parseId(rawId);
    const history = id == null ? null : db.prepare('SELECT track_json FROM dj_history WHERE id = ?').get(id);
    const track = history && parseTrackJson(history.track_json);
    if (!track) throw djError(404, 'dj_history_not_found', 'That song could not be found.');
    return track;
  }

  app.patch('/api/dj/queue/:itemId', authRequired, requireAccess('view'), managerOnly, contentRateLimit, handle(async (req) => {
    const id = parseId(req.params.itemId);
    if (id == null) throw djError(404, 'dj_queue_item_not_found', 'That song is no longer in the queue.');
    moveQueueItem(db, id, req.body?.index);
    runtime.prefetch();
    runtime.broadcast();
  }));

  app.delete('/api/dj/queue/:itemId', authRequired, requireAccess('view'), contentRateLimit, handle(async (req) => {
    const id = parseId(req.params.itemId);
    const row = id == null ? null : db.prepare('SELECT * FROM dj_queue WHERE id = ?').get(id);
    if (!row) throw djError(404, 'dj_queue_item_not_found', 'That song is no longer in the queue.');
    if (!hasPermission(req.auth.user, 'manageDj') && Number(row.queued_by_user_id) !== Number(req.auth.user.id)) {
      throw djError(403, 'dj_queue_forbidden', 'You can only remove songs you queued.');
    }
    db.prepare('DELETE FROM dj_queue WHERE id = ?').run(id);
    runtime.prefetch();
    runtime.broadcast();
  }));

  app.post('/api/dj/queue/clear', authRequired, requireAccess('view'), managerOnly, contentRateLimit, handle(async () => {
    db.prepare('DELETE FROM dj_queue').run();
    runtime.broadcast();
  }));

  app.post('/api/dj/vote', authRequired, requireAccess('view'), contentRateLimit, handle(async (req) => {
    const vote = String(req.body?.vote || 'none');
    if (!['like', 'dislike', 'none'].includes(vote)) throw djError(400, 'invalid_dj_vote', 'Vote like, dislike or none.');
    runtime.vote(req.auth.user.id, vote);
  }));

  app.post('/api/dj/history/:id/vote', authRequired, requireAccess('view'), contentRateLimit, handle(async (req) => {
    const vote = String(req.body?.vote || 'none');
    if (!['like', 'dislike', 'none'].includes(vote)) throw djError(400, 'invalid_dj_vote', 'Vote like, dislike or none.');
    const historyId = /^\d{1,15}$/.test(req.params.id) ? Number(req.params.id) : null;
    if (historyId == null) throw djError(404, 'dj_history_not_found', 'That song could not be found.');
    runtime.rateHistory(req.auth.user.id, historyId, vote);
  }));

  app.post('/api/dj/skip-vote', authRequired, requireAccess('view'), contentRateLimit, handle(async (req) => {
    runtime.skipVote(req.auth.user.id, req.body?.skip !== false);
  }));

  app.post('/api/dj/skip', authRequired, requireAccess('view'), contentRateLimit, handle(async (req) => {
    await runtime.skip(req.auth.user);
  }));

  app.post('/api/dj/start', authRequired, requireAccess('queue'), contentRateLimit, handle(async () => {
    await runtime.start();
  }));

  app.post('/api/dj/pause', authRequired, requireAccess('view'), managerOnly, contentRateLimit, handle(async (req) => {
    await runtime.setPaused(req.body?.paused !== false);
  }));

  app.post('/api/dj/seek', authRequired, requireAccess('view'), managerOnly, contentRateLimit, handle(async (req) => {
    await runtime.seek(req.body?.positionMs);
  }));

  app.post('/api/dj/previous', authRequired, requireAccess('view'), managerOnly, contentRateLimit, handle(async () => {
    await runtime.previous();
    runtime.prefetch();
  }));

  app.post('/api/dj/stop', authRequired, requireAccess('view'), managerOnly, contentRateLimit, handle(async () => {
    await runtime.stop();
  }));

  app.get('/api/dj/audio/:audioKey', authRequired, downloadRateLimit, requireAccess('view'), (req, res) => {
    const file = runtime.servableKey(req.params.audioKey);
    if (!file || !fs.existsSync(file)) {
      return apiError(res, 404, 'dj_audio_not_found', 'That song is not playing any more.');
    }
    res.setHeader('Content-Type', 'audio/mpeg');
    res.setHeader('X-Content-Type-Options', 'nosniff');
    res.setHeader('Cache-Control', 'private, max-age=3600');
    return res.sendFile(path.resolve(file), { dotfiles: 'deny' }, (error) => {
      if (error && !res.headersSent) apiError(res, 500, 'dj_audio_failed', 'The song file could not be sent.');
    });
  });

  // `lyrics` is null while they are still being looked up; ask again.
  app.get('/api/dj/lyrics/:audioKey', authRequired, downloadRateLimit, requireAccess('view'), handle(async (req) => (
    { lyrics: await runtime.lyricsForKey(String(req.params.audioKey)) }
  )));

  // Cover art goes through the backend, so clients never contact YouTube,
  // Spotify or SoundCloud themselves. Only the image hosts the matcher
  // accepts are fetched, redirects are refused, and results are cached.
  const artworkCache = new Map();
  app.get('/api/dj/artwork', authRequired, downloadRateLimit, requireAccess('view'), async (req, res) => {
    const url = match.safeArtwork(String(req.query.u || ''));
    if (!url) return apiError(res, 404, 'dj_artwork_not_found', 'That cover art is not available.');
    let entry = artworkCache.get(url);
    if (!entry) {
      try {
        const response = await fetch(url, { redirect: 'error', signal: AbortSignal.timeout(10000) });
        const type = String(response.headers.get('content-type') || '').split(';')[0].trim().toLowerCase();
        if (!response.ok || !['image/jpeg', 'image/png', 'image/webp'].includes(type)) throw new Error('bad');
        const length = Number(response.headers.get('content-length') || 0);
        if (length > 2 * 1024 * 1024) throw new Error('large');
        const body = Buffer.from(await response.arrayBuffer());
        if (body.length > 2 * 1024 * 1024) throw new Error('large');
        entry = { type, body };
        if (artworkCache.size >= 200) artworkCache.delete(artworkCache.keys().next().value);
        artworkCache.set(url, entry);
      } catch {
        return apiError(res, 404, 'dj_artwork_not_found', 'That cover art is not available.');
      }
    }
    res.setHeader('Content-Type', entry.type);
    res.setHeader('X-Content-Type-Options', 'nosniff');
    res.setHeader('Cache-Control', 'private, max-age=86400');
    return res.end(entry.body);
  });

  app.get('/api/dj/history', authRequired, requireAccess('view'), (req, res) => {
    const rows = db.prepare(`
      SELECT h.*, u.username, u.display_name, v.vote AS my_vote
      FROM dj_history h LEFT JOIN users u ON u.id = h.queued_by_user_id
      LEFT JOIN dj_history_votes v ON v.history_id = h.id AND v.user_id = ?
      ORDER BY h.id DESC LIMIT 50
    `).all(req.auth.user.id);
    const live = runtime.liveVotes();
    res.json({
      ok: true,
      history: rows.map((row) => {
        const track = parseTrackJson(row.track_json);
        return track ? {
          id: String(row.id),
          ...publicTrack(track, runtime.artFor),
          queuedBy: person(row.queued_by_user_id, row.username, row.display_name),
          startedAt: row.started_at,
          // The playing song's votes are still in memory, not in the row.
          likes: live?.historyId === row.id ? live.likes.size : Number(row.likes),
          dislikes: live?.historyId === row.id ? live.dislikes.size : Number(row.dislikes),
          myVote: live?.historyId === row.id
            ? (live.likes.has(String(req.auth.user.id)) ? 'like'
              : live.dislikes.has(String(req.auth.user.id)) ? 'dislike' : 'none')
            : row.my_vote || 'none',
          endReason: row.end_reason,
        } : null;
      }).filter(Boolean),
    });
  });

  // Most loved songs from recent history, for the idle DJ tab. Score is
  // likes twice, plays once, minus dislikes; songs only disliked drop out.
  app.get('/api/dj/popular', authRequired, requireAccess('view'), (req, res) => {
    const rows = db.prepare('SELECT id, track_json, likes, dislikes FROM dj_history ORDER BY id DESC LIMIT ?')
      .all(POPULAR_HISTORY_WINDOW);
    const byKey = new Map();
    for (const row of rows) {
      const track = parseTrackJson(row.track_json);
      if (!track) continue;
      const key = trackKey(track);
      let entry = byKey.get(key);
      if (!entry) {
        entry = { historyId: String(row.id), track, plays: 0, likes: 0, dislikes: 0 };
        byKey.set(key, entry);
      }
      entry.plays += 1;
      entry.likes += Number(row.likes) || 0;
      entry.dislikes += Number(row.dislikes) || 0;
    }
    const popular = [...byKey.values()]
      .map((e) => ({ ...e, score: e.likes * 2 + e.plays - e.dislikes }))
      .filter((e) => e.score > 0)
      .sort((a, b) => b.score - a.score || b.plays - a.plays || Number(b.historyId) - Number(a.historyId))
      .slice(0, POPULAR_LIMIT)
      .map((e) => ({
        historyId: e.historyId,
        ...publicTrack(e.track, runtime.artFor),
        plays: e.plays,
        likes: e.likes,
        dislikes: e.dislikes,
      }));
    res.json({ ok: true, popular });
  });

  // -- playlists

  app.get('/api/dj/playlists', authRequired, requireAccess('view'), (req, res) => {
    const rows = db.prepare(`
      SELECT p.*, u.username, u.display_name,
        (SELECT COUNT(*) FROM dj_playlist_tracks t WHERE t.playlist_id = p.id) AS track_count
      FROM dj_playlists p LEFT JOIN users u ON u.id = p.created_by_user_id
      ORDER BY p.name COLLATE NOCASE ASC, p.id ASC
    `).all();
    res.json({ ok: true, playlists: rows.map((row) => serializePlaylist(row, req.auth.user)) });
  });

  app.post('/api/dj/playlists', authRequired, requireAccess('queue'), contentRateLimit, handle(async (req, res) => {
    const name = cleanPlaylistName(req.body?.name);
    const count = Number(db.prepare('SELECT COUNT(*) AS value FROM dj_playlists').get().value);
    if (count >= MAX_PLAYLISTS) throw djError(409, 'dj_playlists_full', `A server can keep at most ${MAX_PLAYLISTS} playlists.`);
    const at = nowIso();
    const id = db.prepare(`
      INSERT INTO dj_playlists (name, created_by_user_id, created_at, updated_at) VALUES (?, ?, ?, ?)
    `).run(name, req.auth.user.id, at, at).lastInsertRowid;
    io?.emit('dj:playlists', {});
    res.status(201);
    return { playlist: serializePlaylist(playlistRow(db, id), req.auth.user) };
  }));

  app.get('/api/dj/playlists/:playlistId', authRequired, requireAccess('view'), handle(async (req) => {
    const row = requirePlaylist(db, req.params.playlistId, req.auth.user);
    return {
      playlist: serializePlaylist(row, req.auth.user),
      tracks: playlistTracks(db, row.id, runtime.artFor).map(({ _track, ...rest }) => rest),
    };
  }));

  app.patch('/api/dj/playlists/:playlistId', authRequired, requireAccess('queue'), contentRateLimit, handle(async (req) => {
    const row = requirePlaylist(db, req.params.playlistId, req.auth.user, { change: true });
    db.prepare('UPDATE dj_playlists SET name = ?, updated_at = ? WHERE id = ?').run(cleanPlaylistName(req.body?.name), nowIso(), row.id);
    io?.emit('dj:playlists', {});
    runtime.broadcast();
    return { playlist: serializePlaylist(playlistRow(db, row.id), req.auth.user) };
  }));

  app.delete('/api/dj/playlists/:playlistId', authRequired, requireAccess('queue'), contentRateLimit, handle(async (req) => {
    const row = requirePlaylist(db, req.params.playlistId, req.auth.user, { change: true });
    db.transaction(() => {
      db.prepare('UPDATE dj_settings SET autoplay_playlist_id = NULL WHERE autoplay_playlist_id = ?').run(row.id);
      db.prepare('DELETE FROM dj_playlists WHERE id = ?').run(row.id);
    })();
    io?.emit('dj:playlists', {});
    runtime.broadcast();
  }));

  // Adds songs from a typed request, from what is playing now, or from one
  // of the recently played songs.
  app.post('/api/dj/playlists/:playlistId/tracks', authRequired, requireAccess('queue'), queueRateLimit, handle(async (req) => {
    const row = requirePlaylist(db, req.params.playlistId, req.auth.user);
    let tracks;
    let note = '';
    if (req.body?.fromCurrent === true) {
      if (!runtime.current) throw djError(409, 'dj_nothing_playing', 'Nothing is playing right now.');
      const { duration, ...track } = runtime.current.track;
      tracks = [{ ...track, duration }];
    } else if (req.body?.fromHistoryId != null) {
      tracks = [historyTrack(req.body.fromHistoryId)];
    } else if (Array.isArray(req.body?.tracks)) {
      tracks = clientTracks(req.body.tracks);
    } else {
      ({ tracks, note } = await match.resolveRequest(String(req.body?.input || ''), providers));
    }
    addToPlaylist(db, row.id, tracks, req.auth.user);
    runtime.scheduleArtBackfill();
    io?.emit('dj:playlists', {});
    return { added: tracks.length, note };
  }));

  app.delete('/api/dj/playlists/:playlistId/tracks/:trackId', authRequired, requireAccess('queue'), contentRateLimit, handle(async (req) => {
    const row = requirePlaylist(db, req.params.playlistId, req.auth.user);
    const id = parseId(req.params.trackId);
    const track = id == null ? null : db.prepare('SELECT * FROM dj_playlist_tracks WHERE id = ? AND playlist_id = ?').get(id, row.id);
    if (!track) throw djError(404, 'dj_playlist_track_not_found', 'That song is not in this playlist.');
    const mineList = Number(row.created_by_user_id) === Number(req.auth.user.id);
    const mineTrack = Number(track.added_by_user_id) === Number(req.auth.user.id);
    if (!hasPermission(req.auth.user, 'manageDj') && !mineList && !mineTrack) {
      throw djError(403, 'dj_playlist_forbidden', 'You can only remove songs you added, unless the playlist is yours.');
    }
    db.prepare('DELETE FROM dj_playlist_tracks WHERE id = ?').run(id);
    db.prepare('UPDATE dj_playlists SET updated_at = ? WHERE id = ?').run(nowIso(), row.id);
    io?.emit('dj:playlists', {});
  }));

  // Queues a whole playlist, optionally shuffled.
  app.post('/api/dj/playlists/:playlistId/queue', authRequired, requireAccess('queue'), contentRateLimit, handle(async (req) => {
    const row = requirePlaylist(db, req.params.playlistId, req.auth.user);
    let tracks = playlistTracks(db, row.id).map((t) => t._track);
    if (!tracks.length) throw djError(409, 'dj_playlist_empty', 'This playlist has no songs yet.');
    if (req.body?.shuffle === true) {
      for (let i = tracks.length - 1; i > 0; i -= 1) {
        const j = crypto.randomInt(i + 1);
        [tracks[i], tracks[j]] = [tracks[j], tracks[i]];
      }
    }
    const settings = req.djSettings;
    tracks = fitToQueue(db, tracks, req.auth.user, settings);
    if (!tracks.length) throw djError(409, 'dj_queue_limit', 'The queue has no room for more of your songs right now.');
    addToQueue(db, { tracks, user: req.auth.user, settings });
    runtime.prefetch();
    runtime.kick();
    runtime.broadcast();
    return { added: tracks.length };
  }));

  return runtime;
}

// Called from the Socket.IO connection handler.
function registerDjSocket(socket, runtime, db) {
  socket.on('dj:listen', (payload = {}) => {
    const account = db.prepare('SELECT role FROM users WHERE id = ?').get(socket.user.id);
    const listening = payload?.listening === true &&
      !!account && accessFor(account, readSettings(db)).canView;
    runtime.setListening(socket.id, socket.user.id, listening);
  });
  socket.on('disconnect', () => runtime.dropSocket(socket.id));
}

module.exports = {
  DJ_ROLES,
  DjRuntime,
  accessFor,
  createDjTables,
  readSettings,
  registerDjRoutes,
  registerDjSocket,
  sanitizeTrack,
};
