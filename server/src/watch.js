'use strict';

// Watch app: one shared YouTube room per server.
//
// The server never touches video. Each client plays YouTube's own embedded
// player and the server keeps the shared facts: what is on, whether it is
// playing, where it is, and what comes next. A position is stored as
// "positionMs was true at anchorAt (server clock)", so a client works out
// where the video should be from its own estimate of the server clock, the
// same way the DJ does.
//
// The room only moves while someone has the Watch tab open ("watching").
// When the last person leaves, it pauses where it was and carries on when
// someone comes back.
//
// New tables only (created on every start), so there is no schema number
// change. Design notes: docs/internal/WATCH.md.

const { hasPermission } = require('./roles');

const VIDEO_ID = /^[\w-]{11}$/;
const PLAYLIST_ID = /^[\w-]{10,100}$/;
const YOUTUBE_HOSTS = Object.freeze([
  'youtube.com', 'www.youtube.com', 'm.youtube.com', 'music.youtube.com',
  'youtu.be', 'www.youtube-nocookie.com',
]);
const MAX_INPUT = 500;
const MAX_QUEUE = 200;
const MAX_PLAYLIST_ITEMS = 50;
const SEARCH_RESULTS = 10;
const MAX_DURATION_MS = 24 * 60 * 60 * 1000;
// A video ends this long after its last moment, so the slowest viewer sees
// the end before the next one loads.
const END_GRACE_MS = 1500;
// A viewer's "it ended" is believed this close to the known end.
const ENDED_TOLERANCE_MS = 8000;
// How far a viewer's own reading of the position may differ from the
// server's and still be taken as the more exact one.
const REPORT_TOLERANCE_MS = 5000;
const SAVE_EVERY_MS = 30 * 1000;
const KNOWN_VIDEOS = 500;

function nowIso() {
  return new Date().toISOString();
}

function watchError(status, code, message) {
  const error = new Error(message);
  error.watch = { status, code, message };
  return error;
}

function cleanText(value, max = 200) {
  return String(value ?? '').replace(/[\u0000-\u001f\u007f]/g, ' ').replace(/\s+/g, ' ').trim().slice(0, max);
}

function createWatchTables(db) {
  db.exec(`
  CREATE TABLE IF NOT EXISTS watch_settings (
    id INTEGER PRIMARY KEY CHECK (id = 1),
    enabled INTEGER NOT NULL DEFAULT 1 CHECK (enabled IN (0, 1)),
    member_control INTEGER NOT NULL DEFAULT 1 CHECK (member_control IN (0, 1)),
    updated_at TEXT NOT NULL
  );

  CREATE TABLE IF NOT EXISTS watch_queue (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    video_id TEXT NOT NULL,
    title TEXT NOT NULL,
    channel TEXT,
    duration_ms INTEGER NOT NULL DEFAULT 0,
    live INTEGER NOT NULL DEFAULT 0,
    added_by_user_id INTEGER,
    added_by_name TEXT,
    position INTEGER NOT NULL,
    created_at TEXT NOT NULL
  );
  CREATE INDEX IF NOT EXISTS idx_watch_queue_position ON watch_queue (position, id);

  CREATE TABLE IF NOT EXISTS watch_state (
    id INTEGER PRIMARY KEY CHECK (id = 1),
    current_json TEXT,
    playing INTEGER NOT NULL DEFAULT 0,
    position_ms INTEGER NOT NULL DEFAULT 0,
    play_counter INTEGER NOT NULL DEFAULT 0,
    updated_at TEXT NOT NULL
  );
  `);
}

// ---- Settings and access ----

function readSettings(db) {
  let row = db.prepare('SELECT * FROM watch_settings WHERE id = 1').get();
  if (!row) {
    db.prepare('INSERT OR IGNORE INTO watch_settings (id, updated_at) VALUES (1, ?)').run(nowIso());
    row = db.prepare('SELECT * FROM watch_settings WHERE id = 1').get();
  }
  return {
    enabled: Number(row.enabled) === 1,
    memberControl: Number(row.member_control) === 1,
    updatedAt: row.updated_at,
  };
}

function accessFor(user, settings) {
  const canManage = hasPermission(user, 'manageWatch');
  const canView = settings.enabled;
  return {
    canManage,
    canView,
    // Play, pause, seek, skip and reorder for everyone in the room.
    canControl: canView && (canManage || settings.memberControl),
  };
}

function describeFor(user, settings) {
  const access = accessFor(user, settings);
  if (!access.canView && !access.canManage) {
    return { enabled: false, canManage: false, canView: false, canControl: false };
  }
  return { enabled: settings.enabled, memberControl: settings.memberControl, ...access };
}

function applySettingsPatch(db, body) {
  const next = { ...readSettings(db) };
  for (const key of ['enabled', 'memberControl']) {
    if (body?.[key] === undefined) continue;
    if (typeof body[key] !== 'boolean') {
      throw watchError(400, 'invalid_watch_settings', 'That setting can only be turned on or off.');
    }
    next[key] = body[key];
  }
  db.prepare('UPDATE watch_settings SET enabled = ?, member_control = ?, updated_at = ? WHERE id = 1')
    .run(next.enabled ? 1 : 0, next.memberControl ? 1 : 0, nowIso());
  return readSettings(db);
}

// ---- What someone typed ----

// Returns { videoId }, { playlistId } or { query }. Only YouTube links are
// understood; anything else is treated as words to search for.
function parseWatchInput(input) {
  const text = String(input ?? '').trim();
  if (!text || text.length > MAX_INPUT) {
    throw watchError(400, 'invalid_watch_input', 'Paste a YouTube link or type something to search for.');
  }
  if (VIDEO_ID.test(text) && /[\d_-]/.test(text)) return { videoId: text };
  if (/^https?:\/\//i.test(text)) {
    let url;
    try {
      url = new URL(text);
    } catch {
      throw watchError(400, 'invalid_watch_input', 'That link could not be read.');
    }
    const host = url.hostname.toLowerCase();
    if (url.protocol !== 'https:' || !YOUTUBE_HOSTS.includes(host)) {
      throw watchError(400, 'watch_not_youtube', 'Only YouTube links can be watched together.');
    }
    const parts = url.pathname.split('/').filter(Boolean);
    let id = null;
    if (host === 'youtu.be') id = parts[0];
    else if (['shorts', 'embed', 'live', 'v'].includes(parts[0])) id = parts[1];
    else id = url.searchParams.get('v');
    if (id && VIDEO_ID.test(id)) return { videoId: id };
    const list = url.searchParams.get('list');
    if (list && PLAYLIST_ID.test(list)) return { playlistId: list };
    throw watchError(400, 'invalid_watch_input', 'That YouTube link does not point at a video.');
  }
  return { query: text };
}

function videoFromEntry(entry) {
  if (!entry?.id || !VIDEO_ID.test(String(entry.id))) return null;
  const live = entry.is_live === true || entry.live_status === 'is_live' || entry.live_status === 'is_upcoming';
  const seconds = Number(entry.duration);
  const durationMs = !live && Number.isFinite(seconds) && seconds > 0
    ? Math.min(Math.round(seconds * 1000), MAX_DURATION_MS)
    : 0;
  return {
    videoId: String(entry.id),
    title: cleanText(entry.title || 'YouTube video') || 'YouTube video',
    channel: cleanText(entry.channel || entry.uploader || '', 120) || null,
    durationMs,
    live,
  };
}

function thumbnailFor(videoId) {
  return `https://i.ytimg.com/vi/${videoId}/mqdefault.jpg`;
}

function publicVideo(video) {
  return {
    videoId: video.videoId,
    title: video.title,
    channel: video.channel || null,
    durationMs: video.durationMs || 0,
    live: video.live === true,
    thumbnail: thumbnailFor(video.videoId),
  };
}

// Title and channel straight from YouTube, for servers whose yt-dlp is
// missing or failing. It gives no length; a viewer's player reports that.
async function youtubeOembed(videoId) {
  const target = new URL('https://www.youtube.com/oembed');
  target.searchParams.set('url', `https://www.youtube.com/watch?v=${videoId}`);
  target.searchParams.set('format', 'json');
  const res = await fetch(target, {
    headers: { Accept: 'application/json' },
    signal: AbortSignal.timeout(8000),
    redirect: 'error',
  });
  if (!res.ok) throw new Error(`oembed_http_${res.status}`);
  const text = await res.text();
  if (text.length > 256 * 1024) throw new Error('oembed_too_large');
  return JSON.parse(text);
}

// ---- The room ----

class WatchRuntime {
  constructor({ db, io, providers, log, now }) {
    this.db = db;
    this.io = io;
    this.providers = providers || {};
    this.log = log || (() => {});
    this.now = now || (() => Date.now());
    this.current = null;
    this.playing = false;
    this.positionMs = 0;
    this.anchorAt = this.now();
    // Set when the room stopped only because nobody was left watching.
    this.resumeWhenWatched = false;
    this.revision = 0;
    this.playCounter = 0;
    this.lastAction = null;
    this.watchers = new Map();
    // Sockets that only look at the room (tab open, not joined): they get
    // its state but do not count as viewers and do not keep it moving.
    this.observers = new Set();
    this.known = new Map();
    this.endTimer = null;
    this.saveTimer = null;
    this.load();
  }

  settings() {
    return readSettings(this.db);
  }

  load() {
    const row = this.db.prepare('SELECT * FROM watch_state WHERE id = 1').get();
    if (!row) return;
    this.playCounter = Number(row.play_counter) || 0;
    try {
      const current = row.current_json ? JSON.parse(row.current_json) : null;
      if (current && VIDEO_ID.test(String(current.videoId || '')) && Number.isSafeInteger(current.playId)) {
        this.current = current;
        this.positionMs = Math.max(0, Number(row.position_ms) || 0);
        this.resumeWhenWatched = Number(row.playing) === 1;
      }
    } catch {
      this.current = null;
    }
  }

  save() {
    this.db.prepare(`
      INSERT INTO watch_state (id, current_json, playing, position_ms, play_counter, updated_at)
      VALUES (1, ?, ?, ?, ?, ?)
      ON CONFLICT(id) DO UPDATE SET current_json = excluded.current_json, playing = excluded.playing,
        position_ms = excluded.position_ms, play_counter = excluded.play_counter, updated_at = excluded.updated_at
    `).run(
      this.current ? JSON.stringify(this.current) : null,
      this.playing || this.resumeWhenWatched ? 1 : 0,
      Math.round(this.position()),
      this.playCounter,
      nowIso(),
    );
  }

  position(at = this.now()) {
    if (!this.current) return 0;
    let value = this.positionMs + (this.playing ? Math.max(0, at - this.anchorAt) : 0);
    if (this.current.durationMs > 0) value = Math.min(value, this.current.durationMs);
    return Math.max(0, value);
  }

  queueRows() {
    return this.db.prepare('SELECT * FROM watch_queue ORDER BY position, id').all();
  }

  person(userId) {
    const row = this.db.prepare('SELECT id, username, display_name FROM users WHERE id = ?').get(userId);
    if (!row) return null;
    return { id: String(row.id), name: cleanText(row.display_name || row.username, 64) };
  }

  viewers() {
    const seen = new Set();
    const list = [];
    for (const userId of this.watchers.values()) {
      if (seen.has(userId)) continue;
      seen.add(userId);
      const who = this.person(userId);
      if (who) list.push(who);
    }
    return list;
  }

  snapshot() {
    const at = this.now();
    return {
      serverTime: at,
      revision: this.revision,
      current: this.current
        ? {
          playId: this.current.playId,
          ...publicVideo(this.current),
          addedBy: this.current.addedBy || null,
        }
        : null,
      playing: this.playing,
      positionMs: Math.round(this.position(at)),
      anchorAt: at,
      queue: this.queueRows().map((row) => ({
        id: row.id,
        ...publicVideo({
          videoId: row.video_id,
          title: row.title,
          channel: row.channel,
          durationMs: Number(row.duration_ms) || 0,
          live: Number(row.live) === 1,
        }),
        addedBy: row.added_by_user_id == null
          ? null
          : { id: String(row.added_by_user_id), name: row.added_by_name || '' },
      })),
      viewers: this.viewers(),
      lastAction: this.lastAction,
    };
  }

  // Only people who joined or have the tab open get the room; everyone
  // else gets the short `watch:activity` line the sidebar shows.
  broadcast() {
    if (!this.io) return;
    let payload = null;
    for (const socket of this.io.sockets.sockets.values()) {
      if (!socket.user) continue;
      if (!this.watchers.has(socket.id) && !this.observers.has(socket.id)) continue;
      payload ||= this.snapshot();
      socket.emit('watch:state', payload);
    }
    this.announceActivity();
  }

  activity() {
    const enabled = this.settings().enabled;
    return {
      active: enabled && !!this.current,
      playing: enabled && this.playing,
      title: enabled && this.current ? this.current.title : null,
      viewers: enabled ? new Set(this.watchers.values()).size : 0,
    };
  }

  announceActivity() {
    if (!this.io) return;
    const next = this.activity();
    const key = JSON.stringify(next);
    if (key === this.lastActivityKey) return;
    this.lastActivityKey = key;
    for (const socket of this.io.sockets.sockets.values()) {
      if (socket.user) socket.emit('watch:activity', next);
    }
  }

  armTimers() {
    clearTimeout(this.endTimer);
    clearInterval(this.saveTimer);
    this.endTimer = null;
    this.saveTimer = null;
    if (!this.current || !this.playing) return;
    if (this.current.durationMs > 0) {
      const left = this.current.durationMs - this.position() + END_GRACE_MS;
      this.endTimer = setTimeout(() => this.advance('ended'), Math.max(0, left));
      this.endTimer.unref?.();
    }
    // A long film changes nothing for an hour; keep its place across a
    // backend restart.
    this.saveTimer = setInterval(() => this.save(), SAVE_EVERY_MS);
    this.saveTimer.unref?.();
  }

  // Every change of what is on, whether it plays, or where it is.
  commit({ playing, positionMs, action, by }) {
    const at = this.now();
    let nextPosition = positionMs == null ? this.position(at) : positionMs;
    if (this.current?.durationMs > 0) nextPosition = Math.min(nextPosition, this.current.durationMs);
    this.positionMs = Math.max(0, Math.round(nextPosition));
    this.anchorAt = at;
    const wanted = !!this.current && playing === true;
    const watched = this.watchers.size > 0;
    this.playing = wanted && watched;
    this.resumeWhenWatched = wanted && !watched;
    this.revision += 1;
    if (action) this.lastAction = { kind: action, by: by || null, at };
    this.save();
    this.armTimers();
    this.broadcast();
  }

  // -- who is watching

  setWatching(socketId, userId, watching, observing = false) {
    const had = this.watchers.has(socketId);
    const looked = this.observers.has(socketId);
    if (observing) this.observers.add(socketId);
    else this.observers.delete(socketId);
    if (observing && !looked && had === watching) this.sendTo(socketId);
    if (watching) this.watchers.set(socketId, Number(userId));
    else this.watchers.delete(socketId);
    if (had === watching) {
      // A reconnect asks again; answer it with the room as it is.
      if (watching) this.sendTo(socketId);
      return;
    }
    if (watching && this.watchers.size === 1 && this.resumeWhenWatched) {
      this.commit({ playing: true });
      return;
    }
    if (!watching && this.watchers.size === 0 && this.playing) {
      // commit() sees the empty room and keeps the wish to resume.
      this.commit({ playing: true });
      return;
    }
    this.revision += 1;
    this.broadcast();
  }

  sendTo(socketId) {
    const socket = this.io?.sockets.sockets.get(socketId);
    if (socket?.user) socket.emit('watch:state', this.snapshot());
  }

  dropSocket(socketId) {
    this.observers.delete(socketId);
    if (this.watchers.has(socketId)) this.setWatching(socketId, null, false);
  }

  // -- controls

  requireCurrent() {
    if (!this.current) throw watchError(409, 'watch_nothing_playing', 'Nothing is playing right now.');
  }

  // A viewer's own reading is more exact than the server's guess, as long
  // as it is close to it.
  reported(positionMs) {
    const value = Number(positionMs);
    if (!Number.isFinite(value) || value < 0) return null;
    return Math.abs(value - this.position()) <= REPORT_TOLERANCE_MS ? value : null;
  }

  play(user, positionMs) {
    this.requireCurrent();
    if (this.playing) return;
    let from = this.reported(positionMs);
    // Play on a finished video starts it again.
    if (this.current.durationMs > 0 && this.position() >= this.current.durationMs - 500) from = 0;
    this.commit({ playing: true, positionMs: from, action: 'play', by: user });
  }

  pause(user, positionMs) {
    this.requireCurrent();
    if (!this.playing && !this.resumeWhenWatched) return;
    this.commit({ playing: false, positionMs: this.reported(positionMs), action: 'pause', by: user });
  }

  seek(user, positionMs) {
    this.requireCurrent();
    const value = Number(positionMs);
    if (!Number.isFinite(value) || value < 0 || value > MAX_DURATION_MS) {
      throw watchError(400, 'invalid_watch_position', 'That is not a place in the video.');
    }
    if (this.current.live) return;
    this.commit({
      playing: this.playing || this.resumeWhenWatched,
      positionMs: value,
      action: 'seek',
      by: user,
    });
  }

  startVideo(video, { action, by }) {
    this.playCounter += 1;
    this.current = {
      playId: this.playCounter,
      videoId: video.videoId,
      title: video.title,
      channel: video.channel || null,
      durationMs: video.durationMs || 0,
      live: video.live === true,
      addedBy: video.addedBy || null,
    };
    this.commit({ playing: true, positionMs: 0, action, by });
  }

  takeRow(row) {
    this.db.prepare('DELETE FROM watch_queue WHERE id = ?').run(row.id);
    return {
      videoId: row.video_id,
      title: row.title,
      channel: row.channel,
      durationMs: Number(row.duration_ms) || 0,
      live: Number(row.live) === 1,
      addedBy: row.added_by_user_id == null
        ? null
        : { id: String(row.added_by_user_id), name: row.added_by_name || '' },
    };
  }

  // The next video in line, or an empty room.
  advance(action, by) {
    const next = this.db.prepare('SELECT * FROM watch_queue ORDER BY position, id LIMIT 1').get();
    if (next) {
      this.startVideo(this.takeRow(next), { action, by });
      return;
    }
    this.current = null;
    this.commit({ playing: false, positionMs: 0, action, by });
  }

  skip(user) {
    this.requireCurrent();
    this.advance('skip', user);
  }

  playQueued(user, rawId) {
    const row = this.queueRow(rawId);
    this.startVideo(this.takeRow(row), { action: 'jump', by: user });
  }

  ended(playId) {
    if (!this.current || this.current.playId !== Number(playId) || !this.playing) return false;
    if (this.current.live) return false;
    if (this.current.durationMs > 0 && this.position() < this.current.durationMs - ENDED_TOLERANCE_MS) {
      return false;
    }
    this.advance('ended');
    return true;
  }

  // Fills in a length the server could not look up itself.
  reportDuration(playId, durationMs) {
    const value = Math.round(Number(durationMs));
    if (!this.current || this.current.playId !== Number(playId)) return false;
    if (this.current.live || this.current.durationMs > 0) return false;
    if (!Number.isSafeInteger(value) || value < 1000 || value > MAX_DURATION_MS) return false;
    this.current.durationMs = value;
    this.commit({ playing: this.playing || this.resumeWhenWatched });
    return true;
  }

  // -- queue

  queueRow(rawId) {
    const id = Number(rawId);
    const row = Number.isSafeInteger(id) && id > 0
      ? this.db.prepare('SELECT * FROM watch_queue WHERE id = ?').get(id)
      : null;
    if (!row) throw watchError(404, 'watch_item_not_found', 'That video is no longer in the queue.');
    return row;
  }

  add(videos, user) {
    const who = this.person(user.id);
    const count = this.db.prepare('SELECT COUNT(*) AS n FROM watch_queue').get().n;
    const room = MAX_QUEUE - count;
    if (room <= 0) throw watchError(409, 'watch_queue_full', `The queue is full (${MAX_QUEUE} videos).`);
    const accepted = videos.slice(0, room);
    let first = null;
    if (!this.current && accepted.length > 0) first = accepted.shift();
    const insert = this.db.prepare(`
      INSERT INTO watch_queue (video_id, title, channel, duration_ms, live, added_by_user_id, added_by_name, position, created_at)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
    `);
    this.db.transaction(() => {
      let position = this.db.prepare('SELECT COALESCE(MAX(position), 0) AS p FROM watch_queue').get().p;
      for (const video of accepted) {
        position += 1;
        insert.run(video.videoId, video.title, video.channel || null, video.durationMs || 0,
          video.live ? 1 : 0, user.id, who?.name || null, position, nowIso());
      }
    })();
    if (first) {
      this.startVideo({ ...first, addedBy: who }, { action: 'start', by: who });
    } else {
      this.lastAction = { kind: 'add', by: who, at: this.now() };
      this.revision += 1;
      this.broadcast();
    }
    return { added: accepted.length + (first ? 1 : 0), startedNow: !!first };
  }

  remove(rawId) {
    const row = this.queueRow(rawId);
    this.db.prepare('DELETE FROM watch_queue WHERE id = ?').run(row.id);
    this.revision += 1;
    this.broadcast();
  }

  move(rawId, toIndex) {
    const row = this.queueRow(rawId);
    const index = Number(toIndex);
    if (!Number.isSafeInteger(index) || index < 0) {
      throw watchError(400, 'invalid_watch_position', 'That is not a place in the queue.');
    }
    const ids = this.queueRows().map((r) => r.id).filter((id) => id !== row.id);
    ids.splice(Math.min(index, ids.length), 0, row.id);
    const update = this.db.prepare('UPDATE watch_queue SET position = ? WHERE id = ?');
    this.db.transaction(() => ids.forEach((id, i) => update.run(i + 1, id)))();
    this.revision += 1;
    this.broadcast();
  }

  clear() {
    this.db.prepare('DELETE FROM watch_queue').run();
    this.revision += 1;
    this.broadcast();
  }

  // The whole room, when the app is turned off.
  stop() {
    this.db.prepare('DELETE FROM watch_queue').run();
    this.current = null;
    this.commit({ playing: false, positionMs: 0 });
  }

  // -- looking videos up

  remember(video) {
    this.known.delete(video.videoId);
    if (this.known.size >= KNOWN_VIDEOS) this.known.delete(this.known.keys().next().value);
    this.known.set(video.videoId, video);
  }

  async lookup(videoId) {
    const known = this.known.get(videoId);
    // Search results carry no word on embedding, so a full lookup is still
    // wanted for those; `checked` marks a video that had one.
    if (known?.checked) return known;
    let data = null;
    try {
      data = await this.providers.metadata(`https://www.youtube.com/watch?v=${videoId}`, false);
    } catch (error) {
      this.log('lookup failed', error?.message);
    }
    if (data) {
      if (data.playable_in_embed === false) {
        throw watchError(422, 'watch_not_embeddable', 'The owner of this video only allows it to be played on YouTube itself.');
      }
      if (Number(data.age_limit) >= 18) {
        throw watchError(422, 'watch_age_restricted', 'Age-restricted videos need a YouTube sign-in and cannot be played here.');
      }
      const video = videoFromEntry({ ...data, id: data.id || videoId });
      if (video) {
        const checked = { ...video, checked: true };
        this.remember(checked);
        return checked;
      }
    }
    if (known) return known;
    try {
      const basic = await this.providers.oembed(videoId);
      const video = {
        videoId,
        title: cleanText(basic?.title || 'YouTube video') || 'YouTube video',
        channel: cleanText(basic?.author_name || '', 120) || null,
        durationMs: 0,
        live: false,
      };
      this.remember(video);
      return video;
    } catch (error) {
      this.log('basic lookup failed', error?.message);
      throw watchError(502, 'watch_lookup_failed', 'YouTube could not be reached for that video. It may be private or removed.');
    }
  }

  async playlist(playlistId) {
    let data;
    try {
      data = await this.providers.metadata(`https://www.youtube.com/playlist?list=${playlistId}`, true);
    } catch {
      throw watchError(502, 'watch_lookup_failed', 'That playlist could not be loaded. Try adding its videos one at a time.');
    }
    const videos = (Array.isArray(data?.entries) ? data.entries : [])
      .map(videoFromEntry)
      .filter(Boolean)
      .slice(0, MAX_PLAYLIST_ITEMS);
    if (videos.length === 0) {
      throw watchError(404, 'watch_playlist_empty', 'That playlist has no videos that can be played.');
    }
    return videos;
  }

  async search(query) {
    const text = cleanText(query, 120);
    if (text.length < 2) return [];
    let data;
    try {
      data = await this.providers.metadata(`ytsearch${SEARCH_RESULTS}:${text}`, true);
    } catch {
      throw watchError(502, 'watch_search_failed', 'Search is not available right now. Paste a YouTube link instead.');
    }
    const videos = (Array.isArray(data?.entries) ? data.entries : []).map(videoFromEntry).filter(Boolean);
    for (const video of videos) {
      if (!this.known.get(video.videoId)?.checked) this.remember(video);
    }
    return videos;
  }
}

// ---- Routes ----

function registerWatchRoutes({
  app,
  db,
  io,
  authRequired,
  managerOnly,
  settingsRateLimit,
  contentRateLimit,
  lookupRateLimit,
  apiError,
  providers,
  log = () => {},
  now,
}) {
  const runtime = new WatchRuntime({ db, io, providers, log, now });

  function requireAccess(kind) {
    return (req, res, next) => {
      const access = accessFor(req.auth.user, readSettings(db));
      if (!access.canView) {
        return apiError(res, 403, 'watch_unavailable', 'Watch is turned off on this server.');
      }
      if (kind === 'control' && !access.canControl) {
        return apiError(res, 403, 'watch_control_forbidden', 'Only people who manage Watch can control the video here.');
      }
      req.watchAccess = access;
      next();
    };
  }

  const handle = (fn) => async (req, res) => {
    try {
      const result = await fn(req, res);
      if (!res.headersSent) res.json({ ok: true, ...(result || {}) });
    } catch (error) {
      if (res.headersSent) return;
      if (error?.watch) return apiError(res, error.watch.status, error.watch.code, error.watch.message);
      log('route failed', error?.message);
      apiError(res, 500, 'watch_failed', 'Watch could not do that.');
    }
  };

  const actor = (req) => runtime.person(req.auth.user.id);

  app.get('/api/watch', authRequired, (req, res) => {
    const settings = readSettings(db);
    res.json({
      ok: true,
      watch: describeFor(req.auth.user, settings),
      activity: runtime.activity(),
    });
  });

  app.patch('/api/watch/settings', authRequired, managerOnly, settingsRateLimit, handle(async (req) => {
    const before = readSettings(db);
    const settings = applySettingsPatch(db, req.body);
    if (before.enabled && !settings.enabled) runtime.stop();
    io?.emit('watch:changed', {});
    runtime.broadcast();
    return { watch: describeFor(req.auth.user, settings) };
  }));

  app.get('/api/watch/state', authRequired, requireAccess('view'), (req, res) => {
    res.json({ ok: true, state: runtime.snapshot() });
  });

  app.get('/api/watch/search', authRequired, requireAccess('view'), lookupRateLimit, handle(async (req) => {
    const results = await runtime.search(String(req.query.q || ''));
    return { results: results.map(publicVideo) };
  }));

  app.post('/api/watch/queue', authRequired, requireAccess('view'), lookupRateLimit, handle(async (req) => {
    const parsed = req.body?.videoId !== undefined
      ? (VIDEO_ID.test(String(req.body.videoId)) ? { videoId: String(req.body.videoId) } : null)
      : parseWatchInput(req.body?.input);
    if (!parsed) throw watchError(400, 'invalid_watch_input', 'That is not a YouTube video.');
    if (parsed.query) {
      throw watchError(400, 'watch_link_required', 'Pick a search result or paste a YouTube link.');
    }
    const videos = parsed.playlistId
      ? await runtime.playlist(parsed.playlistId)
      : [await runtime.lookup(parsed.videoId)];
    return runtime.add(videos, req.auth.user);
  }));

  app.post('/api/watch/queue/clear', authRequired, requireAccess('control'), contentRateLimit, handle(async () => {
    runtime.clear();
  }));

  app.post('/api/watch/queue/:itemId/play', authRequired, requireAccess('control'), contentRateLimit, handle(async (req) => {
    runtime.playQueued(actor(req), req.params.itemId);
  }));

  app.patch('/api/watch/queue/:itemId', authRequired, requireAccess('control'), contentRateLimit, handle(async (req) => {
    runtime.move(req.params.itemId, req.body?.toIndex);
  }));

  app.delete('/api/watch/queue/:itemId', authRequired, requireAccess('view'), contentRateLimit, handle(async (req) => {
    const row = runtime.queueRow(req.params.itemId);
    const mine = Number(row.added_by_user_id) === Number(req.auth.user.id);
    if (!mine && !req.watchAccess.canControl) {
      throw watchError(403, 'watch_control_forbidden', 'You can only remove videos you added.');
    }
    runtime.remove(row.id);
  }));

  app.post('/api/watch/play', authRequired, requireAccess('control'), contentRateLimit, handle(async (req) => {
    runtime.play(actor(req), req.body?.positionMs);
  }));

  app.post('/api/watch/pause', authRequired, requireAccess('control'), contentRateLimit, handle(async (req) => {
    runtime.pause(actor(req), req.body?.positionMs);
  }));

  app.post('/api/watch/seek', authRequired, requireAccess('control'), contentRateLimit, handle(async (req) => {
    runtime.seek(actor(req), req.body?.positionMs);
  }));

  app.post('/api/watch/skip', authRequired, requireAccess('control'), contentRateLimit, handle(async (req) => {
    runtime.skip(actor(req));
  }));

  // From a viewer's player, not a person: the video reached its end, or how
  // long a video with no known length turned out to be.
  app.post('/api/watch/ended', authRequired, requireAccess('view'), contentRateLimit, handle(async (req) => {
    return { advanced: runtime.ended(req.body?.playId) };
  }));

  app.post('/api/watch/duration', authRequired, requireAccess('view'), contentRateLimit, handle(async (req) => {
    return { accepted: runtime.reportDuration(req.body?.playId, req.body?.durationMs) };
  }));

  return runtime;
}

function registerWatchSocket(socket, runtime, db) {
  socket.on('watch:watching', (payload = {}) => {
    const account = db.prepare('SELECT role FROM users WHERE id = ?').get(socket.user.id);
    const canView = !!account && accessFor(account, readSettings(db)).canView;
    runtime.setWatching(
      socket.id,
      socket.user.id,
      canView && payload?.watching === true,
      canView && payload?.observing === true,
    );
  });
  socket.on('disconnect', () => runtime.dropSocket(socket.id));
}

module.exports = {
  WatchRuntime,
  accessFor,
  createWatchTables,
  parseWatchInput,
  readSettings,
  registerWatchRoutes,
  registerWatchSocket,
  videoFromEntry,
  youtubeOembed,
};
