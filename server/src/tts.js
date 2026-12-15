'use strict';

// Text to speech for voice channels (schema 18).
//
// A member in a voice channel sends the text of a chat message here; the
// backend turns it into speech with Piper and tells every device in that
// voice channel to fetch and play the clip. Nothing joins the call as a bot
// and nothing is re-encoded into the call's media, so it costs one short
// synthesis per message and nothing while nobody is typing.
//
// Behaviour follows the Synopti bot the project owner's group used on
// Discord: see docs/internal/TTS.md.

const crypto = require('crypto');
const fs = require('fs');
const path = require('path');
const { Readable } = require('stream');
const { pipeline } = require('stream/promises');

const text = require('./tts-text');
const { PiperEngine, encodeMp3 } = require('./tts-piper');
const {
  CloneEngine,
  CustomVoices,
  createCustomVoiceTables,
  registerCustomVoiceRoutes,
} = require('./tts-custom');

const DEFAULT_VOICE_KEY = 'en_US-lessac-medium';
const DEFAULT_BUILTIN_DIR = '/opt/tts-voices';
const DEFAULT_CATALOG_URL = 'https://huggingface.co/rhasspy/piper-voices/resolve/main';
const VOICE_KEY_PATTERN = /^[a-z]{2,3}_[A-Z]{2}-[A-Za-z0-9_]{1,48}-(?:x_low|low|medium|high)$/;
const CHUNK_CHARS = 220;
const MAX_QUEUED_CHUNKS = 30;
const MAX_VOICE_BYTES = 256 * 1024 * 1024;
const MAX_INSTALLED_VOICES = 60;
const MAX_IGNORED_USERS = 100;
const CLIP_TTL_MS = 3 * 60 * 1000;
const CLIP_CACHE_BYTES = 48 * 1024 * 1024;
const CATALOG_TTL_MS = 12 * 60 * 60 * 1000;
const SPEAKER_MEMORY_MS = 10 * 60 * 1000;
// How long a message in a custom voice may wait for the cloning engine to
// load its model or finish another clip before the built-in voice reads it.
const CLONE_WAIT_MS = boundedInt(process.env.YAPPA_TTS_CLONE_WAIT_MS, 30 * 1000, 0, 120 * 1000);
const CLONE_POLL_MS = 1000;
// A loaded engine that reports the GPU as busy is waited for only briefly.
const CLONE_WARM_BUSY_WAIT_MS = 8 * 1000;
const FALLBACK_NOTICE_MS = 60 * 1000;
const PREVIEW_TEXT = 'Hello! This is how I sound when I read your messages out loud.';

function nowIso() {
  return new Date().toISOString();
}

function ttsError(status, code, message) {
  const error = new Error(message);
  error.tts = { status, code, message };
  return error;
}

function createTtsTables(db) {
  db.exec(`
  CREATE TABLE IF NOT EXISTS tts_settings (
    id INTEGER PRIMARY KEY CHECK (id = 1),
    enabled INTEGER NOT NULL DEFAULT 1,
    announce_names INTEGER NOT NULL DEFAULT 1,
    voice_choice INTEGER NOT NULL DEFAULT 1,
    max_chars INTEGER NOT NULL DEFAULT 1000,
    default_voice TEXT NOT NULL DEFAULT '${DEFAULT_VOICE_KEY}',
    ignored_users_json TEXT NOT NULL DEFAULT '[]',
    updated_at TEXT NOT NULL
  );
  CREATE TABLE IF NOT EXISTS tts_voices (
    key TEXT PRIMARY KEY,
    name TEXT NOT NULL,
    language TEXT NOT NULL DEFAULT '',
    language_name TEXT NOT NULL DEFAULT '',
    quality TEXT NOT NULL DEFAULT '',
    speakers INTEGER NOT NULL DEFAULT 1,
    source TEXT NOT NULL DEFAULT 'catalog',
    enabled INTEGER NOT NULL DEFAULT 1,
    size_bytes INTEGER NOT NULL DEFAULT 0,
    added_at TEXT NOT NULL
  );
  CREATE TABLE IF NOT EXISTS tts_user_prefs (
    user_id INTEGER PRIMARY KEY,
    voice_key TEXT,
    speaker INTEGER,
    speak INTEGER NOT NULL DEFAULT 1,
    updated_at TEXT NOT NULL
  );
  `);
  db.prepare('INSERT OR IGNORE INTO tts_settings (id, updated_at) VALUES (1, ?)').run(nowIso());
  // Schema 19: custom voices (tts-custom.js).
  createCustomVoiceTables(db);
}

// ---- Settings ----

function parseIdList(json) {
  try {
    const list = JSON.parse(json || '[]');
    if (!Array.isArray(list)) return [];
    return [...new Set(list.map(Number).filter((id) => Number.isInteger(id) && id > 0))];
  } catch {
    return [];
  }
}

function readSettings(db) {
  const row = db.prepare('SELECT * FROM tts_settings WHERE id = 1').get() || {};
  return {
    enabled: row.enabled !== 0,
    announceNames: row.announce_names !== 0,
    voiceChoice: row.voice_choice !== 0,
    maxChars: Number(row.max_chars) || 1000,
    defaultVoice: row.default_voice || DEFAULT_VOICE_KEY,
    ignoredUserIds: parseIdList(row.ignored_users_json),
    updatedAt: row.updated_at || null,
  };
}

function applySettingsPatch(db, body) {
  if (!body || typeof body !== 'object' || Array.isArray(body)) {
    throw ttsError(400, 'tts_invalid_settings', 'Those TTS settings could not be read.');
  }
  const sets = [];
  const params = [];
  for (const [key, column] of [['enabled', 'enabled'], ['announceNames', 'announce_names'], ['voiceChoice', 'voice_choice']]) {
    if (body[key] === undefined) continue;
    if (typeof body[key] !== 'boolean') {
      throw ttsError(400, 'tts_invalid_settings', `${key} must be on or off.`);
    }
    sets.push(`${column} = ?`);
    params.push(body[key] ? 1 : 0);
  }
  if (body.maxChars !== undefined) {
    const value = Number(body.maxChars);
    if (!Number.isInteger(value) || value < 50 || value > 2000) {
      throw ttsError(400, 'tts_invalid_settings', 'The message length limit must be between 50 and 2,000 characters.');
    }
    sets.push('max_chars = ?');
    params.push(value);
  }
  if (body.defaultVoice !== undefined) {
    const key = String(body.defaultVoice || '');
    const voice = db.prepare('SELECT key, enabled FROM tts_voices WHERE key = ?').get(key);
    if (!voice || !voice.enabled) {
      throw ttsError(400, 'tts_voice_not_found', 'Choose a voice that is installed and switched on.');
    }
    sets.push('default_voice = ?');
    params.push(key);
  }
  if (body.ignoredUserIds !== undefined) {
    if (!Array.isArray(body.ignoredUserIds) || body.ignoredUserIds.length > MAX_IGNORED_USERS) {
      throw ttsError(400, 'tts_invalid_settings', `Up to ${MAX_IGNORED_USERS} people can be muted for TTS.`);
    }
    const ids = [...new Set(body.ignoredUserIds.map(Number))];
    if (ids.some((id) => !Number.isInteger(id) || id <= 0)) {
      throw ttsError(400, 'tts_invalid_settings', 'That list of people could not be read.');
    }
    sets.push('ignored_users_json = ?');
    params.push(JSON.stringify(ids));
  }
  if (sets.length > 0) {
    sets.push('updated_at = ?');
    params.push(nowIso());
    db.prepare(`UPDATE tts_settings SET ${sets.join(', ')} WHERE id = 1`).run(...params);
  }
  return readSettings(db);
}

// ---- Voices ----

function serializeVoice(row) {
  return {
    key: row.key,
    name: row.name,
    language: row.language,
    languageName: row.language_name,
    quality: row.quality,
    speakers: Number(row.speakers) || 1,
    source: row.source,
    enabled: row.enabled !== 0,
    sizeBytes: Number(row.size_bytes) || 0,
  };
}

function titleCase(value) {
  return String(value || '')
    .split(/[_\s]+/)
    .filter(Boolean)
    .map((word) => word.charAt(0).toUpperCase() + word.slice(1))
    .join(' ');
}

/** Name, language and quality from a key such as "en_US-lessac-medium". */
function describeVoiceKey(key) {
  const match = /^([a-z]{2,3}_[A-Z]{2})-(.+)-(x_low|low|medium|high)$/.exec(key);
  if (!match) return { name: key, language: '', quality: '' };
  return { name: titleCase(match[2]), language: match[1], quality: match[3] };
}

class TtsRuntime {
  constructor({ db, io, dataRoot, engine, encode, voice, log, builtinDir, catalogUrl, fetchImpl, clone = null }) {
    this.db = db;
    this.io = io;
    this.engine = engine;
    this.clone = clone;
    this.custom = null;
    this.encode = encode;
    this.voice = voice;
    this.log = log;
    this.voicesRoot = path.resolve(dataRoot, 'tts', 'voices');
    this.builtinDir = builtinDir;
    this.catalogUrl = catalogUrl.replace(/\/+$/, '');
    this.fetch = fetchImpl;
    this.toolsReady = null;
    this.clips = new Map();
    this.clipBytes = 0;
    this.channels = new Map();
    this.jobs = [];
    this.working = false;
    this.installs = new Map();
    this.catalog = null;
    this.catalogAt = 0;
    this.sequence = 0;
    this.cloneWaitMs = CLONE_WAIT_MS;
    this.clonePollMs = CLONE_POLL_MS;
    this.cloneWarmBusyWaitMs = CLONE_WARM_BUSY_WAIT_MS;
    this.fallbackNoticeAt = new Map();
  }

  async checkTools() {
    this.toolsReady = await this.engine.available().catch(() => false);
    return this.toolsReady;
  }

  // -- Voice files --

  modelPath(row) {
    const root = row.source === 'builtin' ? this.builtinDir : this.voicesRoot;
    return path.join(root, `${row.key}.onnx`);
  }

  voiceRow(key) {
    if (!VOICE_KEY_PATTERN.test(String(key || ''))) return null;
    return this.db.prepare('SELECT * FROM tts_voices WHERE key = ?').get(key) || null;
  }

  usableVoice(key) {
    const row = this.voiceRow(key);
    if (!row || !row.enabled) return null;
    const model = this.modelPath(row);
    return fs.existsSync(model) && fs.existsSync(`${model}.json`) ? row : null;
  }

  /** Registers the voices that ship in the image and drops rows whose files are gone. */
  syncVoices() {
    const found = new Map();
    for (const [source, dir] of [['builtin', this.builtinDir], ['catalog', this.voicesRoot]]) {
      let names = [];
      try {
        names = fs.readdirSync(dir);
      } catch {
        continue;
      }
      for (const name of names) {
        if (!name.endsWith('.onnx')) continue;
        const key = name.slice(0, -'.onnx'.length);
        if (!VOICE_KEY_PATTERN.test(key) || found.has(key)) continue;
        const model = path.join(dir, name);
        if (!fs.existsSync(`${model}.json`)) continue;
        let speakers = 1;
        let languageName = '';
        try {
          const config = JSON.parse(fs.readFileSync(`${model}.json`, 'utf8'));
          speakers = Math.max(1, Number(config.num_speakers) || 1);
          languageName = String(config.language?.name_english || '').slice(0, 60);
          const country = String(config.language?.country_english || '').slice(0, 60);
          if (languageName && country) languageName = `${languageName} (${country})`;
        } catch {
          continue;
        }
        found.set(key, { source, speakers, languageName, sizeBytes: fs.statSync(model).size });
      }
    }
    const existing = new Map(this.db.prepare('SELECT * FROM tts_voices').all().map((row) => [row.key, row]));
    for (const [key, info] of found) {
      const meta = describeVoiceKey(key);
      const row = existing.get(key);
      if (!row) {
        this.db.prepare(`
          INSERT INTO tts_voices (key, name, language, language_name, quality, speakers, source, enabled, size_bytes, added_at)
          VALUES (?, ?, ?, ?, ?, ?, ?, 1, ?, ?)
        `).run(key, meta.name, meta.language, info.languageName, meta.quality, info.speakers, info.source, info.sizeBytes, nowIso());
      } else if (row.source !== info.source || Number(row.size_bytes) !== info.sizeBytes || Number(row.speakers) !== info.speakers) {
        this.db.prepare('UPDATE tts_voices SET source = ?, size_bytes = ?, speakers = ?, language_name = CASE WHEN language_name = \'\' THEN ? ELSE language_name END WHERE key = ?')
          .run(info.source, info.sizeBytes, info.speakers, info.languageName, key);
      }
    }
    for (const key of existing.keys()) {
      if (!found.has(key) && !this.installs.has(key)) {
        this.db.prepare('DELETE FROM tts_voices WHERE key = ?').run(key);
      }
    }
    // Keep the default pointing at something that can speak.
    const settings = readSettings(this.db);
    if (!this.usableVoice(settings.defaultVoice)) {
      const fallback = this.db.prepare('SELECT key FROM tts_voices WHERE enabled = 1 ORDER BY (key = ?) DESC, key ASC').get(DEFAULT_VOICE_KEY);
      if (fallback) {
        this.db.prepare('UPDATE tts_settings SET default_voice = ?, updated_at = ? WHERE id = 1').run(fallback.key, nowIso());
      }
    }
  }

  listVoices({ includeDisabled = false } = {}) {
    const rows = this.db.prepare('SELECT * FROM tts_voices ORDER BY language ASC, name ASC, quality ASC').all();
    return rows.filter((row) => includeDisabled || row.enabled).map(serializeVoice);
  }

  // -- Per-person choices --

  prefsFor(userId) {
    const row = this.db.prepare('SELECT * FROM tts_user_prefs WHERE user_id = ?').get(userId);
    return {
      voiceKey: row?.voice_key || null,
      speaker: Number.isInteger(row?.speaker) ? row.speaker : null,
      speak: row ? row.speak !== 0 : true,
      customVoiceId: this.custom?.chosenId(userId) || null,
    };
  }

  setPrefs(userId, body, settings) {
    if (!body || typeof body !== 'object' || Array.isArray(body)) {
      throw ttsError(400, 'tts_invalid_prefs', 'Those TTS choices could not be read.');
    }
    const current = this.prefsFor(userId);
    const next = { ...current };
    if (body.customVoiceId !== undefined && this.custom) {
      this.custom.setChoice(userId, body.customVoiceId, settings);
    } else if (body.voiceKey !== undefined && this.custom) {
      // Picking a built-in voice (or the server's) ends a custom choice.
      this.custom.setChoice(userId, null, settings);
    }
    if (body.speak !== undefined) {
      if (typeof body.speak !== 'boolean') throw ttsError(400, 'tts_invalid_prefs', 'speak must be on or off.');
      next.speak = body.speak;
    }
    if (body.voiceKey !== undefined) {
      if (body.voiceKey === null || body.voiceKey === '') {
        next.voiceKey = null;
        next.speaker = null;
      } else {
        if (!settings.voiceChoice) {
          throw ttsError(403, 'tts_voice_choice_off', 'This server uses one voice for everyone.');
        }
        const row = this.usableVoice(body.voiceKey);
        if (!row) throw ttsError(400, 'tts_voice_not_found', 'That voice is not available on this server.');
        if (row.key !== current.voiceKey) next.speaker = null;
        next.voiceKey = row.key;
      }
    }
    if (body.speaker !== undefined) {
      if (body.speaker === null) next.speaker = null;
      else {
        const row = next.voiceKey ? this.voiceRow(next.voiceKey) : null;
        const value = Number(body.speaker);
        if (!row || !Number.isInteger(value) || value < 0 || value >= Math.max(1, Number(row.speakers))) {
          throw ttsError(400, 'tts_invalid_prefs', 'That voice does not have that speaker.');
        }
        next.speaker = value;
      }
    }
    this.db.prepare(`
      INSERT INTO tts_user_prefs (user_id, voice_key, speaker, speak, updated_at) VALUES (?, ?, ?, ?, ?)
      ON CONFLICT(user_id) DO UPDATE SET voice_key = excluded.voice_key, speaker = excluded.speaker,
        speak = excluded.speak, updated_at = excluded.updated_at
    `).run(userId, next.voiceKey, next.speaker, next.speak ? 1 : 0, nowIso());
    return { ...next, customVoiceId: this.custom?.chosenId(userId) || null };
  }

  /**
   * The voice a person's messages are read in: their custom voice when they
   * chose one, else their built-in choice, else the server default. A
   * custom voice keeps the built-in one beside it as its fallback.
   */
  voiceFor(userId, settings) {
    const prefs = this.prefsFor(userId);
    const custom = this.custom?.voiceFor(userId, settings) || null;
    if (settings.voiceChoice && prefs.voiceKey) {
      const chosen = this.usableVoice(prefs.voiceKey);
      if (chosen) return { row: chosen, speaker: prefs.speaker, custom };
    }
    const fallback = this.usableVoice(settings.defaultVoice);
    if (fallback) return { row: fallback, speaker: null, custom };
    return custom ? { row: null, speaker: null, custom } : null;
  }

  // -- Clips --

  storeClip(buffer, mime) {
    const key = crypto.randomBytes(18).toString('base64url');
    this.pruneClips();
    this.clips.set(key, { buffer, mime, expires: Date.now() + CLIP_TTL_MS });
    this.clipBytes += buffer.length;
    while (this.clipBytes > CLIP_CACHE_BYTES && this.clips.size > 1) {
      const [oldest, clip] = this.clips.entries().next().value;
      this.clips.delete(oldest);
      this.clipBytes -= clip.buffer.length;
    }
    return key;
  }

  pruneClips() {
    const now = Date.now();
    for (const [key, clip] of this.clips) {
      if (clip.expires > now) continue;
      this.clips.delete(key);
      this.clipBytes -= clip.buffer.length;
    }
  }

  clip(key) {
    const found = this.clips.get(String(key || ''));
    if (!found || found.expires <= Date.now()) return null;
    return found;
  }

  async render({ row, speaker, words, custom = null, userId = null }) {
    if (custom) {
      try {
        return await this.renderCustom({ custom, words, quick: true });
      } catch (error) {
        if (!row) throw error;
        // Not set up, out of GPU memory, still loading after the wait, or
        // failed: this clip is read by the built-in voice, and the person
        // is told why so a missing voice is not a mystery.
        this.log('custom voice fell back', error?.clone || '', error?.message);
        this.noticeFallback(userId, error);
      }
    }
    const wav = await this.engine.synthesize({ model: this.modelPath(row), text: words, speaker });
    return this.finishClip(wav, words);
  }

  noticeFallback(userId, error) {
    if (userId == null || !this.voice?.socketIdsForUser) return;
    const now = Date.now();
    if (now - (this.fallbackNoticeAt.get(userId) || 0) < FALLBACK_NOTICE_MS) return;
    this.fallbackNoticeAt.set(userId, now);
    const why = String(error?.message || '').replace(/\.$/, '');
    const message = error?.clone === 'unconfigured'
      ? 'Your custom voice is not used yet: this server has no voice cloning engine set up, so the built-in voice read your message.'
      : `Your custom voice could not read your message${why ? ` (${why})` : ''}, so the built-in voice did.`;
    for (const socketId of this.voice.socketIdsForUser(userId)) {
      this.io?.to(socketId).emit('tts:notice', { message });
    }
  }

  /**
   * Waits until the cloning engine has its model loaded and room to work,
   * telling a cold engine to load. A message is held for at most
   * `cloneWaitMs`; an engine that cannot load at all (no GPU memory, not
   * reachable) is not waited for.
   */
  async awaitCloneReady(deadline) {
    let status = await this.clone.status();
    let nudged = false;
    let warmBusySince = null;
    for (;;) {
      if (status.available && status.warm) return;
      if (!status.warm && !status.busy && !status.available) {
        throw cloneUnready('busy', status.reason || 'the voice cloning engine is not ready');
      }
      if (!status.warm && !nudged) {
        nudged = true;
        void this.clone.activity(true);
      }
      if (status.warm && !status.busy) {
        warmBusySince ??= Date.now();
        if (Date.now() - warmBusySince >= this.cloneWarmBusyWaitMs) {
          throw cloneUnready('busy', status.reason || 'the voice cloning engine is busy');
        }
      }
      if (Date.now() >= deadline) {
        throw status.warm
          ? cloneUnready('busy', 'the voice cloning engine stayed busy')
          : cloneUnready('cold', 'the voice cloning engine is still loading its model');
      }
      await sleep(this.clonePollMs);
      status = await this.clone.status({ fresh: true });
    }
  }

  /**
   * Speaks in a cloned voice. With `quick` (a message in a call), a cold or
   * busy engine is told to get ready and waited for up to `cloneWaitMs`
   * before the caller falls back to the built-in voice.
   */
  async renderCustom({ custom, words, quick = false }) {
    if (!this.clone?.configured) throw cloneUnready('unconfigured', 'no voice cloning engine is set up');
    const deadline = Date.now() + this.cloneWaitMs;
    for (let attempt = 0; ; attempt += 1) {
      if (quick) await this.awaitCloneReady(deadline);
      try {
        const said = text.endSentence(words);
        const wav = await this.clone.synthesize({ text: said, voiceId: custom.id, referencePath: custom.referencePath });
        // Cloned voices sometimes run on past the text with made-up words.
        return this.finishClip(text.trimWav(wav, text.clonedSpeechLimitSeconds(said)), words);
      } catch (error) {
        if (!quick || error?.clone !== 'busy' || attempt >= 3 || Date.now() >= deadline) throw error;
        await sleep(this.clonePollMs);
      }
    }
  }

  async finishClip(wav, words) {
    const seconds = text.wavDurationSeconds(wav);
    if (seconds == null) throw new Error('The speech engine returned something that is not audio.');
    if (seconds > text.speechDurationLimitSeconds(words) * 2 + 10) {
      throw new Error('The speech engine returned a runaway clip.');
    }
    const mp3 = await this.encode(wav);
    return {
      audioKey: this.storeClip(mp3 || wav, mp3 ? 'audio/mpeg' : 'audio/wav'),
      mime: mp3 ? 'audio/mpeg' : 'audio/wav',
      durationMs: Math.round(seconds * 1000),
    };
  }

  // -- Speaking --

  channelState(channelId) {
    let state = this.channels.get(channelId);
    if (!state) {
      state = { queued: 0, lastUserId: null, lastAt: 0 };
      this.channels.set(channelId, state);
    }
    return state;
  }

  /**
   * Queues a typed message to be read to everyone in the sender's voice
   * channel. Returns `{ spoken, reason }`; a message that is skipped on
   * purpose (TTS off, nothing to say) is not an error.
   */
  speak(user, body) {
    const settings = readSettings(this.db);
    if (!settings.enabled) return { spoken: false, reason: 'tts_off' };
    if (this.toolsReady === false) return { spoken: false, reason: 'tools_missing' };
    if (settings.ignoredUserIds.includes(Number(user.id))) return { spoken: false, reason: 'muted' };
    if (!this.prefsFor(user.id).speak) return { spoken: false, reason: 'speak_off' };
    const channelId = this.voice.channelForUser(user.id);
    if (!Number.isInteger(channelId)) return { spoken: false, reason: 'not_in_voice' };
    if (body?.channelId != null && Number(body.channelId) !== channelId) {
      return { spoken: false, reason: 'not_in_voice' };
    }
    // A channel with enhanced encryption keeps its text on its members'
    // devices, so nothing typed there is sent to be read aloud.
    if (this.voice.enhancedEncryption?.(channelId)) return { spoken: false, reason: 'enhanced_encryption' };
    if (typeof body?.text !== 'string' || body.text.length > 8000) {
      throw ttsError(400, 'tts_invalid_text', 'That message could not be read.');
    }
    const words = text.speechText(body.text, { hasImage: body.hasImage === true, maxChars: settings.maxChars });
    if (!words) return { spoken: false, reason: 'nothing_to_say' };
    const chosen = this.voiceFor(user.id, settings);
    if (!chosen) return { spoken: false, reason: 'no_voice' };
    if (!chosen.custom && this.custom?.chosenId(user.id) && this.custom.active(settings)) {
      // They picked a custom voice in the Voices tab, but it cannot be used.
      this.noticeFallback(user.id, this.clone?.configured
        ? cloneUnready('missing', 'its recording is missing on the server')
        : cloneUnready('unconfigured', 'no voice cloning engine is set up'));
    }

    const state = this.channelState(channelId);
    const remembered = Date.now() - state.lastAt < SPEAKER_MEMORY_MS ? state.lastUserId : null;
    const prefix = text.speakerPrefix(user.id, this.voice.displayName(user), remembered, settings.announceNames);
    const parts = text.splitSpeech(`${prefix}${words}`, CHUNK_CHARS);
    if (state.queued + parts.length > MAX_QUEUED_CHUNKS) {
      throw ttsError(429, 'tts_queue_full', 'TTS is still catching up. Try again in a moment.');
    }
    state.queued += parts.length;
    state.lastUserId = user.id;
    state.lastAt = Date.now();
    const messageId = crypto.randomBytes(9).toString('base64url');
    parts.forEach((part, index) => {
      this.jobs.push({
        channelId, userId: user.id, words: part, chosen, messageId, index, last: index === parts.length - 1,
      });
    });
    void this.work();
    return { spoken: true, chunks: parts.length };
  }

  async work() {
    if (this.working) return;
    this.working = true;
    try {
      while (this.jobs.length > 0) {
        const job = this.jobs.shift();
        const state = this.channelState(job.channelId);
        state.queued = Math.max(0, state.queued - 1);
        const listeners = this.voice.socketIdsIn(job.channelId);
        // Nobody left to hear it: do not spend CPU on it.
        if (listeners.length === 0) continue;
        const started = Date.now();
        try {
          const clip = await this.render({
            row: job.chosen.row, speaker: job.chosen.speaker, words: job.words, custom: job.chosen.custom, userId: job.userId,
          });
          const payload = {
            id: `${job.messageId}:${job.index}`,
            sequence: ++this.sequence,
            channelId: String(job.channelId),
            userId: String(job.userId),
            audioKey: clip.audioKey,
            mime: clip.mime,
            durationMs: clip.durationMs,
            last: job.last,
          };
          for (const socketId of this.voice.socketIdsIn(job.channelId)) {
            this.io?.to(socketId).emit('tts:speak', payload);
          }
          const took = Date.now() - started;
          if (took >= 5000) this.log('slow speech', `${took}ms for ${job.words.length} characters`);
        } catch (error) {
          this.log('speech failed', error?.message);
          // Drop the rest of that message rather than read it with a gap.
          this.jobs = this.jobs.filter((other) => {
            if (other.messageId !== job.messageId) return true;
            state.queued = Math.max(0, state.queued - 1);
            return false;
          });
          for (const socketId of this.voice.socketIdsForUser(job.userId)) {
            this.io?.to(socketId).emit('tts:notice', {
              message: 'TTS could not read your message. The server owner can check Server Admin > TTS.',
            });
          }
        }
      }
    } finally {
      this.working = false;
    }
  }

  /** Stops reading in a voice channel: drops what is queued and tells clients to go quiet. */
  silence(channelId) {
    const state = this.channelState(channelId);
    this.jobs = this.jobs.filter((job) => job.channelId !== channelId);
    state.queued = 0;
    state.lastUserId = null;
    for (const socketId of this.voice.socketIdsIn(channelId)) {
      this.io?.to(socketId).emit('tts:stop', { channelId: String(channelId) });
    }
  }

  // -- Catalogue (Piper's published voices) --

  async loadCatalog() {
    if (this.catalog && Date.now() - this.catalogAt < CATALOG_TTL_MS) return this.catalog;
    let response;
    try {
      response = await this.fetch(`${this.catalogUrl}/voices.json`, { signal: AbortSignal.timeout(20000) });
    } catch {
      response = null;
    }
    if (!response?.ok) {
      if (this.catalog) return this.catalog;
      throw ttsError(502, 'tts_catalog_unavailable', 'The voice list could not be downloaded. Check the server\'s internet connection and try again.');
    }
    const raw = await response.json().catch(() => null);
    if (!raw || typeof raw !== 'object') {
      throw ttsError(502, 'tts_catalog_unavailable', 'The voice list could not be read.');
    }
    const catalog = new Map();
    for (const [key, entry] of Object.entries(raw)) {
      if (!VOICE_KEY_PATTERN.test(key) || !entry || typeof entry !== 'object') continue;
      const files = Object.entries(entry.files || {});
      const model = files.find(([name]) => name.endsWith(`${key}.onnx`));
      const config = files.find(([name]) => name.endsWith(`${key}.onnx.json`));
      if (!model || !config) continue;
      const safePath = (name) => /^[A-Za-z0-9_\-./]+$/.test(name) && !name.includes('..') && !name.startsWith('/');
      if (!safePath(model[0]) || !safePath(config[0])) continue;
      const sizeBytes = Number(model[1]?.size_bytes) || 0;
      if (sizeBytes <= 0 || sizeBytes > MAX_VOICE_BYTES) continue;
      const language = entry.language || {};
      let languageName = String(language.name_english || '').slice(0, 60);
      if (languageName && language.country_english) languageName += ` (${String(language.country_english).slice(0, 60)})`;
      catalog.set(key, {
        key,
        name: titleCase(entry.name || describeVoiceKey(key).name).slice(0, 60),
        language: String(language.code || describeVoiceKey(key).language).slice(0, 12),
        languageName,
        quality: String(entry.quality || describeVoiceKey(key).quality).slice(0, 12),
        speakers: Math.max(1, Number(entry.num_speakers) || 1),
        sizeBytes,
        modelPath: model[0],
        modelMd5: /^[a-f0-9]{32}$/.test(String(model[1]?.md5_digest)) ? model[1].md5_digest : null,
        configPath: config[0],
      });
    }
    if (catalog.size === 0) throw ttsError(502, 'tts_catalog_unavailable', 'The voice list came back empty.');
    this.catalog = catalog;
    this.catalogAt = Date.now();
    return catalog;
  }

  async catalogList() {
    const catalog = await this.loadCatalog();
    const installed = new Set(this.db.prepare('SELECT key FROM tts_voices').all().map((row) => row.key));
    return [...catalog.values()].map((voice) => ({
      key: voice.key,
      name: voice.name,
      language: voice.language,
      languageName: voice.languageName,
      quality: voice.quality,
      speakers: voice.speakers,
      sizeBytes: voice.sizeBytes,
      installed: installed.has(voice.key),
    }));
  }

  installStates() {
    return [...this.installs.entries()].map(([key, state]) => ({ key, ...state }));
  }

  notifyChanged() {
    this.io?.emit('tts:changed', {});
  }

  async startInstall(rawKey) {
    const key = String(rawKey || '');
    if (!VOICE_KEY_PATTERN.test(key)) throw ttsError(400, 'tts_voice_not_found', 'That is not a voice from the list.');
    if (this.voiceRow(key)) throw ttsError(409, 'tts_voice_installed', 'That voice is already installed.');
    if (this.installs.get(key)?.state === 'downloading') return;
    if (this.db.prepare('SELECT COUNT(*) AS n FROM tts_voices').get().n >= MAX_INSTALLED_VOICES) {
      throw ttsError(409, 'tts_too_many_voices', `Remove a voice first: a server keeps up to ${MAX_INSTALLED_VOICES}.`);
    }
    const voice = (await this.loadCatalog()).get(key);
    if (!voice) throw ttsError(404, 'tts_voice_not_found', 'That voice is not in the list any more.');
    this.installs.set(key, { state: 'downloading', receivedBytes: 0, totalBytes: voice.sizeBytes, error: null });
    this.notifyChanged();
    this.install(voice).then(
      () => {
        this.installs.delete(key);
        this.syncVoices();
        this.notifyChanged();
      },
      (error) => {
        this.log('voice download failed', key, error?.message);
        this.installs.set(key, {
          state: 'failed', receivedBytes: 0, totalBytes: voice.sizeBytes,
          error: 'The download failed. Check the server\'s internet connection and try again.',
        });
        this.notifyChanged();
      },
    );
  }

  async install(voice) {
    await fs.promises.mkdir(this.voicesRoot, { recursive: true });
    const model = path.join(this.voicesRoot, `${voice.key}.onnx`);
    const config = `${model}.json`;
    const partModel = `${model}.part`;
    const partConfig = `${config}.part`;
    const state = this.installs.get(voice.key);
    try {
      const configResponse = await this.fetch(`${this.catalogUrl}/${voice.configPath}`, { signal: AbortSignal.timeout(30000) });
      if (!configResponse.ok) throw new Error(`config HTTP ${configResponse.status}`);
      const configText = await configResponse.text();
      if (configText.length > 4 * 1024 * 1024) throw new Error('config too large');
      const parsed = JSON.parse(configText);
      if (!parsed || typeof parsed !== 'object' || !parsed.audio || !parsed.phoneme_id_map) throw new Error('config invalid');
      await fs.promises.writeFile(partConfig, configText);

      const response = await this.fetch(`${this.catalogUrl}/${voice.modelPath}`, { signal: AbortSignal.timeout(30 * 60 * 1000) });
      if (!response.ok || !response.body) throw new Error(`model HTTP ${response.status}`);
      const hash = crypto.createHash('md5');
      let received = 0;
      let lastNotice = 0;
      const self = this;
      await pipeline(
        Readable.fromWeb(response.body),
        async function* measure(source) {
          for await (const chunk of source) {
            received += chunk.length;
            if (received > MAX_VOICE_BYTES) throw new Error('model too large');
            hash.update(chunk);
            if (state) state.receivedBytes = received;
            if (Date.now() - lastNotice > 1500) {
              lastNotice = Date.now();
              self.notifyChanged();
            }
            yield chunk;
          }
        },
        fs.createWriteStream(partModel),
      );
      if (received !== voice.sizeBytes) throw new Error('model size mismatch');
      if (voice.modelMd5 && hash.digest('hex') !== voice.modelMd5) throw new Error('model checksum mismatch');
      await fs.promises.rename(partConfig, config);
      await fs.promises.rename(partModel, model);
    } catch (error) {
      await fs.promises.rm(partModel, { force: true }).catch(() => {});
      await fs.promises.rm(partConfig, { force: true }).catch(() => {});
      throw error;
    }
  }

  removeVoice(rawKey) {
    const row = this.voiceRow(rawKey);
    if (!row) throw ttsError(404, 'tts_voice_not_found', 'That voice is not installed.');
    if (row.source === 'builtin') {
      throw ttsError(409, 'tts_voice_builtin', 'The built-in voice cannot be removed. Switch it off instead.');
    }
    const model = path.join(this.voicesRoot, `${row.key}.onnx`);
    fs.rmSync(model, { force: true });
    fs.rmSync(`${model}.json`, { force: true });
    this.db.prepare('DELETE FROM tts_voices WHERE key = ?').run(row.key);
    this.db.prepare('UPDATE tts_user_prefs SET voice_key = NULL, speaker = NULL WHERE voice_key = ?').run(row.key);
    // The worker may still hold the file; a fresh one will not.
    this.engine.stop?.();
    this.syncVoices();
  }

  setVoiceEnabled(rawKey, enabled) {
    const row = this.voiceRow(rawKey);
    if (!row) throw ttsError(404, 'tts_voice_not_found', 'That voice is not installed.');
    if (typeof enabled !== 'boolean') throw ttsError(400, 'tts_invalid_settings', 'enabled must be on or off.');
    if (!enabled && this.db.prepare('SELECT COUNT(*) AS n FROM tts_voices WHERE enabled = 1 AND key != ?').get(row.key).n === 0) {
      throw ttsError(409, 'tts_last_voice', 'Keep at least one voice switched on, or switch TTS off instead.');
    }
    this.db.prepare('UPDATE tts_voices SET enabled = ? WHERE key = ?').run(enabled ? 1 : 0, row.key);
    this.syncVoices();
  }
}

function boundedInt(raw, fallback, min, max) {
  const value = Number.parseInt(String(raw ?? ''), 10);
  return Number.isInteger(value) && value >= min && value <= max ? value : fallback;
}

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

function cloneUnready(kind, message) {
  return Object.assign(new Error(message), { clone: kind });
}

function registerTtsRoutes({
  app,
  db,
  io,
  dataRoot,
  authRequired,
  managerOnly,
  canManage = (user) => user?.role === 'owner',
  settingsRateLimit,
  contentRateLimit,
  lookupRateLimit,
  downloadRateLimit,
  apiError,
  voice,
  log = () => {},
  engine = new PiperEngine({ log }),
  encode = encodeMp3,
  fetchImpl = (...args) => fetch(...args),
  clone = new CloneEngine({ log }),
  prepareReference,
}) {
  const runtime = new TtsRuntime({
    db,
    io,
    dataRoot,
    engine,
    encode,
    voice,
    log,
    builtinDir: process.env.YAPPA_TTS_BUILTIN_DIR || DEFAULT_BUILTIN_DIR,
    catalogUrl: process.env.YAPPA_TTS_CATALOG_URL || DEFAULT_CATALOG_URL,
    fetchImpl,
    clone,
  });
  const custom = new CustomVoices({
    db, dataRoot, clone, voice, log,
    notifyChanged: () => runtime.notifyChanged(),
    ...(prepareReference ? { prepare: prepareReference } : {}),
  });
  runtime.custom = custom;
  void custom.importPending();
  custom.schedule();
  if (clone.configured) void clone.status().then(() => runtime.notifyChanged());
  runtime.syncVoices();
  runtime.checkTools().then(() => runtime.notifyChanged());

  function describe(user) {
    const settings = readSettings(db);
    const owner = canManage(user);
    const prefs = runtime.prefsFor(user.id);
    const voices = runtime.listVoices({ includeDisabled: owner });
    const usable = voices.some((entry) => entry.enabled);
    return {
      enabled: settings.enabled,
      toolsReady: runtime.toolsReady !== false,
      ready: settings.enabled && runtime.toolsReady !== false && usable,
      announceNames: settings.announceNames,
      voiceChoice: settings.voiceChoice,
      maxChars: settings.maxChars,
      defaultVoice: settings.defaultVoice,
      muted: settings.ignoredUserIds.includes(Number(user.id)),
      voices,
      me: prefs,
      custom: custom.describe(user, owner, settings),
      canManage: owner,
      ...(owner
        ? {
            ignoredUserIds: settings.ignoredUserIds.map(String),
            installs: runtime.installStates(),
          }
        : {}),
    };
  }

  const handle = (fn) => async (req, res) => {
    try {
      const result = await fn(req, res);
      if (!res.headersSent) res.json({ ok: true, ...(result || {}) });
    } catch (error) {
      if (res.headersSent) return;
      if (error?.tts) {
        apiError(res, error.tts.status, error.tts.code, error.tts.message);
        return;
      }
      log('tts route failed', error?.message);
      apiError(res, 500, 'tts_failed', 'TTS could not do that.');
    }
  };

  app.get('/api/tts', authRequired, async (req, res) => {
    // Voices a host script left to be imported show up as soon as someone
    // who manages TTS looks.
    if (canManage(req.auth.user) && custom.importWaiting()) await custom.importPending();
    if (clone.configured && custom.settings().enabled) {
      // Fresh enough for the Voices tab to say whether cloning works now.
      await Promise.race([clone.status(), new Promise((resolve) => setTimeout(resolve, 2000))]);
    }
    res.json({ ok: true, tts: describe(req.auth.user) });
  });

  app.patch('/api/tts/settings', authRequired, managerOnly, settingsRateLimit, handle(async (req) => {
    const before = readSettings(db);
    const after = applySettingsPatch(db, req.body);
    if (before.enabled && !after.enabled) {
      for (const channelId of [...runtime.channels.keys()]) runtime.silence(channelId);
    }
    if (after.enabled && runtime.toolsReady === false) await engine.recheck?.().then((ok) => { runtime.toolsReady = ok; });
    runtime.notifyChanged();
    return { tts: describe(req.auth.user) };
  }));

  app.patch('/api/tts/me', authRequired, settingsRateLimit, handle(async (req) => {
    runtime.setPrefs(req.auth.user.id, req.body, readSettings(db));
    return { tts: describe(req.auth.user) };
  }));

  app.post('/api/tts/speak', authRequired, contentRateLimit, handle(async (req) => runtime.speak(req.auth.user, req.body)));

  // Stops what is being read in the caller's own voice channel.
  app.post('/api/tts/stop', authRequired, contentRateLimit, handle(async (req) => {
    const channelId = voice.channelForUser(req.auth.user.id);
    if (!Number.isInteger(channelId)) throw ttsError(409, 'tts_not_in_voice', 'Join a voice channel first.');
    runtime.silence(channelId);
    return {};
  }));

  app.post('/api/tts/preview', authRequired, lookupRateLimit, handle(async (req) => {
    const settings = readSettings(db);
    const owner = canManage(req.auth.user);
    if (!settings.enabled && !owner) throw ttsError(403, 'tts_off', 'TTS is switched off on this server.');
    if (runtime.toolsReady === false) throw ttsError(503, 'tts_tools_missing', 'The speech tools are not installed on this server yet.');
    const row = owner ? runtime.voiceRow(req.body?.voiceKey) : runtime.usableVoice(req.body?.voiceKey);
    if (!row || !fs.existsSync(runtime.modelPath(row))) {
      throw ttsError(404, 'tts_voice_not_found', 'That voice is not available on this server.');
    }
    let speaker = null;
    if (req.body?.speaker != null) {
      speaker = Number(req.body.speaker);
      if (!Number.isInteger(speaker) || speaker < 0 || speaker >= Math.max(1, Number(row.speakers))) {
        throw ttsError(400, 'tts_invalid_prefs', 'That voice does not have that speaker.');
      }
    }
    const words = typeof req.body?.text === 'string'
      ? text.speechText(req.body.text, { maxChars: 200 })
      : '';
    try {
      const clip = await runtime.render({ row, speaker, words: words || PREVIEW_TEXT });
      return { audioKey: clip.audioKey, mime: clip.mime, durationMs: clip.durationMs };
    } catch (error) {
      log('preview failed', row.key, error?.message);
      throw ttsError(502, 'tts_speech_failed', 'That voice could not speak. Try again, or remove it and add it again.');
    }
  }));

  app.get('/api/tts/audio/:audioKey', authRequired, downloadRateLimit, (req, res) => {
    const clip = runtime.clip(req.params.audioKey);
    if (!clip) return apiError(res, 404, 'tts_audio_not_found', 'That clip has already been played.');
    res.setHeader('Content-Type', clip.mime);
    res.setHeader('X-Content-Type-Options', 'nosniff');
    res.setHeader('Cache-Control', 'private, no-store');
    res.setHeader('Content-Length', String(clip.buffer.length));
    return res.end(clip.buffer);
  });

  app.get('/api/tts/catalog', authRequired, managerOnly, lookupRateLimit, handle(async () => ({
    voices: await runtime.catalogList(),
  })));

  app.post('/api/tts/voices', authRequired, managerOnly, settingsRateLimit, handle(async (req) => {
    await runtime.startInstall(req.body?.key);
    return { tts: describe(req.auth.user) };
  }));

  app.patch('/api/tts/voices/:key', authRequired, managerOnly, settingsRateLimit, handle(async (req) => {
    runtime.setVoiceEnabled(req.params.key, req.body?.enabled);
    runtime.notifyChanged();
    return { tts: describe(req.auth.user) };
  }));

  app.delete('/api/tts/voices/:key', authRequired, managerOnly, settingsRateLimit, handle(async (req) => {
    if (runtime.installs.has(req.params.key) && !runtime.voiceRow(req.params.key)) {
      // Clears a failed download from the list.
      if (runtime.installs.get(req.params.key).state === 'downloading') {
        throw ttsError(409, 'tts_voice_downloading', 'That voice is still downloading.');
      }
      runtime.installs.delete(req.params.key);
    } else {
      runtime.removeVoice(req.params.key);
    }
    runtime.notifyChanged();
    return { tts: describe(req.auth.user) };
  }));

  registerCustomVoiceRoutes({
    app, runtime, custom, clone, describe, handle,
    readTtsSettings: () => readSettings(db),
    authRequired, managerOnly, canManage, settingsRateLimit, lookupRateLimit, apiError, log,
  });

  return runtime;
}

module.exports = {
  DEFAULT_VOICE_KEY,
  VOICE_KEY_PATTERN,
  createTtsTables,
  readSettings,
  applySettingsPatch,
  describeVoiceKey,
  registerTtsRoutes,
  TtsRuntime,
};
