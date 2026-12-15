'use strict';

// Custom voices for text to speech (schema 19): members record or upload a
// short clip of a voice, and their messages are then read in that voice by
// the cloning engine (tts-clone.js). Piper stays the fallback whenever the
// engine is busy, cold or not set up.
//
// Rules:
// - The whole feature is off until someone who manages TTS switches it on.
// - A voice belongs to the member who added it and only they can use it.
// - A member can ask for their voice to be shared; it is shared with the
//   server only after someone who manages TTS has listened and approved.

const crypto = require('crypto');
const fs = require('fs');
const path = require('path');
const express = require('express');

const { CloneEngine, prepareReference } = require('./tts-clone');

const VOICE_ID_PATTERN = /^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/;
const MAX_UPLOAD_BYTES = 24 * 1024 * 1024;
const MAX_TOTAL_VOICES = 200;
const MAX_NAME_LENGTH = 40;
const KEEP_WARM_MS = 45 * 1000;
const MAX_IMPORT_WAV_BYTES = 2 * 1024 * 1024;
const MAX_IMPORT_VOICES = 100;
const PREVIEW_TEXT = 'Hello! This is how I sound when I read your messages out loud.';

function nowIso() {
  return new Date().toISOString();
}

function customError(status, code, message) {
  const error = new Error(message);
  error.tts = { status, code, message };
  return error;
}

function createCustomVoiceTables(db) {
  db.exec(`
  CREATE TABLE IF NOT EXISTS tts_custom_settings (
    id INTEGER PRIMARY KEY CHECK (id = 1),
    enabled INTEGER NOT NULL DEFAULT 0,
    per_member_limit INTEGER NOT NULL DEFAULT 3,
    updated_at TEXT NOT NULL
  );
  CREATE TABLE IF NOT EXISTS tts_custom_voices (
    id TEXT PRIMARY KEY,
    owner_user_id INTEGER NOT NULL,
    name TEXT NOT NULL,
    seconds REAL NOT NULL DEFAULT 0,
    share_state TEXT NOT NULL DEFAULT 'private',
    created_at TEXT NOT NULL
  );
  CREATE INDEX IF NOT EXISTS idx_tts_custom_voices_owner ON tts_custom_voices(owner_user_id);
  CREATE TABLE IF NOT EXISTS tts_custom_prefs (
    user_id INTEGER PRIMARY KEY,
    voice_id TEXT NOT NULL,
    updated_at TEXT NOT NULL
  );
  `);
  db.prepare('INSERT OR IGNORE INTO tts_custom_settings (id, updated_at) VALUES (1, ?)').run(nowIso());
}

function readCustomSettings(db) {
  const row = db.prepare('SELECT * FROM tts_custom_settings WHERE id = 1').get() || {};
  return {
    enabled: Number(row.enabled) === 1,
    perMemberLimit: Number(row.per_member_limit) || 3,
  };
}

function cleanName(raw) {
  return String(raw ?? '')
    // eslint-disable-next-line no-control-regex
    .replace(/[\u0000-\u001f\u007f​-‏‪-‮⁦-⁩]/g, ' ')
    .replace(/\s+/g, ' ')
    .trim()
    .slice(0, MAX_NAME_LENGTH);
}

class CustomVoices {
  constructor({ db, dataRoot, clone, voice, log = () => {}, notifyChanged = () => {}, prepare = prepareReference }) {
    this.db = db;
    this.clone = clone;
    this.voice = voice;
    this.log = log;
    this.notifyChanged = notifyChanged;
    this.prepare = prepare;
    this.root = path.resolve(dataRoot, 'tts', 'custom');
    this.tempRoot = path.join(this.root, 'incoming');
    this.keepingWarm = false;
    this.timer = null;
    this.importRoot = path.join(this.root, 'import');
    this.importing = null;
    // Anything left by an upload that was cut off.
    fs.rmSync(this.tempRoot, { recursive: true, force: true });
    // The import folder always exists so a host script can find it.
    try {
      fs.mkdirSync(this.importRoot, { recursive: true });
    } catch (error) {
      this.log('import folder could not be made', error?.message);
    }
  }

  // -- Importing voices made elsewhere --

  /**
   * A reference clip that is already in the form the cloning engine takes
   * (mono 16-bit 24 kHz WAV, 6 to 15.5 seconds) is kept byte for byte, so
   * an imported voice sounds exactly as it did where it came from.
   */
  static readyMadeSeconds(wav) {
    if (wav.length < 44 || wav.length > MAX_IMPORT_WAV_BYTES) return null;
    if (wav.toString('ascii', 0, 4) !== 'RIFF' || wav.toString('ascii', 8, 12) !== 'WAVE') return null;
    let offset = 12;
    let format = null;
    while (offset + 8 <= wav.length) {
      const id = wav.toString('ascii', offset, offset + 4);
      const size = wav.readUInt32LE(offset + 4);
      if (id === 'fmt ' && size >= 16 && offset + 24 <= wav.length) {
        format = {
          pcm: wav.readUInt16LE(offset + 8) === 1,
          channels: wav.readUInt16LE(offset + 10),
          rate: wav.readUInt32LE(offset + 12),
          bits: wav.readUInt16LE(offset + 22),
        };
      } else if (id === 'data') {
        if (!format || !format.pcm || format.channels !== 1 || format.rate !== 24000 || format.bits !== 16) return null;
        const bytes = Math.min(size, wav.length - offset - 8);
        const seconds = bytes / 2 / 24000;
        return seconds >= 6 && seconds <= 15.5 ? Math.round(seconds * 100) / 100 : null;
      }
      offset += 8 + size + (size % 2);
    }
    return null;
  }

  importWaiting() {
    try {
      return fs.readdirSync(this.importRoot).some((name) => name.endsWith('.json'));
    } catch {
      return false;
    }
  }

  /**
   * Takes in voices a host script left in the import folder: a manifest
   * `*.json` holding `{ voices: [{ id, name }] }` beside `<id>.wav` files
   * (the layout of the Synopti bot's Voice Studio). They become shared
   * voices owned by the server owner, who can rename, unshare or delete
   * them. Running it again skips voices that are already here.
   */
  importPending() {
    if (this.importing) return this.importing;
    if (!this.importWaiting()) return Promise.resolve({ imported: 0, skipped: 0 });
    this.importing = this.runImport()
      .catch((error) => {
        this.log('voice import failed', error?.message);
        return { imported: 0, skipped: 0 };
      })
      .finally(() => {
        this.importing = null;
      });
    return this.importing;
  }

  async runImport() {
    const owner = this.db.prepare("SELECT id FROM users WHERE role = 'owner' ORDER BY id ASC LIMIT 1").get();
    let imported = 0;
    let skipped = 0;
    const manifests = fs.readdirSync(this.importRoot).filter((name) => name.endsWith('.json'));
    for (const manifestName of manifests) {
      const manifestPath = path.join(this.importRoot, manifestName);
      let voices = [];
      try {
        if (fs.statSync(manifestPath).size > 4 * 1024 * 1024) throw new Error('manifest too large');
        const parsed = JSON.parse(fs.readFileSync(manifestPath, 'utf8'));
        voices = Array.isArray(parsed?.voices) ? parsed.voices.slice(0, MAX_IMPORT_VOICES) : [];
      } catch (error) {
        this.log('voice import manifest unreadable', error?.message);
      }
      if (!owner) {
        // Nobody to own them yet; leave everything for a later start.
        this.log('voice import waiting', 'the server has no owner account yet');
        return { imported, skipped };
      }
      for (const entry of voices) {
        const id = String(entry?.id || '').toLowerCase();
        const name = cleanName(entry?.name);
        if (!VOICE_ID_PATTERN.test(id) || !name) {
          skipped += 1;
          continue;
        }
        const source = path.join(this.importRoot, `${id}.wav`);
        try {
          if (this.row(id) || this.db.prepare('SELECT COUNT(*) AS n FROM tts_custom_voices').get().n >= MAX_TOTAL_VOICES) {
            skipped += 1;
            continue;
          }
          const stat = fs.statSync(source);
          if (!stat.isFile() || stat.size > MAX_UPLOAD_BYTES) throw new Error('clip missing or too large');
          const raw = fs.readFileSync(source);
          let wav = raw;
          let seconds = CustomVoices.readyMadeSeconds(raw);
          if (seconds == null) {
            const prepared = await this.prepare(source);
            wav = prepared.wav;
            seconds = prepared.seconds;
          }
          await fs.promises.writeFile(this.referencePath(id), wav, { mode: 0o600 });
          this.db.prepare(`
            INSERT INTO tts_custom_voices (id, owner_user_id, name, seconds, share_state, created_at)
            VALUES (?, ?, ?, ?, 'shared', ?)
          `).run(id, owner.id, name, seconds, nowIso());
          imported += 1;
        } catch (error) {
          skipped += 1;
          this.log('voice not imported', name, error?.message);
        } finally {
          fs.rmSync(source, { force: true });
        }
      }
      fs.rmSync(manifestPath, { force: true });
    }
    // Clips that no manifest named.
    for (const name of fs.readdirSync(this.importRoot)) {
      if (name.endsWith('.wav')) fs.rmSync(path.join(this.importRoot, name), { force: true });
    }
    if (imported > 0 || skipped > 0) this.log('voices imported', `${imported} added, ${skipped} skipped`);
    if (imported > 0) this.notifyChanged();
    return { imported, skipped };
  }

  settings() {
    return readCustomSettings(this.db);
  }

  /** Custom voices can be chosen and spoken right now. */
  active(ttsSettings) {
    return ttsSettings.enabled && ttsSettings.voiceChoice && this.settings().enabled;
  }

  applySettingsPatch(body) {
    if (!body || typeof body !== 'object' || Array.isArray(body)) {
      throw customError(400, 'tts_invalid_settings', 'Those settings could not be read.');
    }
    const sets = [];
    const params = [];
    if (body.enabled !== undefined) {
      if (typeof body.enabled !== 'boolean') throw customError(400, 'tts_invalid_settings', 'enabled must be on or off.');
      sets.push('enabled = ?');
      params.push(body.enabled ? 1 : 0);
    }
    if (body.perMemberLimit !== undefined) {
      const value = Number(body.perMemberLimit);
      if (!Number.isInteger(value) || value < 1 || value > 10) {
        throw customError(400, 'tts_invalid_settings', 'Each member can keep between 1 and 10 voices.');
      }
      sets.push('per_member_limit = ?');
      params.push(value);
    }
    if (sets.length > 0) {
      sets.push('updated_at = ?');
      params.push(nowIso());
      this.db.prepare(`UPDATE tts_custom_settings SET ${sets.join(', ')} WHERE id = 1`).run(...params);
    }
    this.schedule();
    return this.settings();
  }

  // -- Voices --

  referencePath(id) {
    return path.join(this.root, `${id}.wav`);
  }

  row(id) {
    if (!VOICE_ID_PATTERN.test(String(id || ''))) return null;
    return this.db.prepare('SELECT * FROM tts_custom_voices WHERE id = ?').get(id) || null;
  }

  canUse(row, userId) {
    return Boolean(row) && (Number(row.owner_user_id) === Number(userId) || row.share_state === 'shared');
  }

  serialize(row, userId, manager) {
    const mine = Number(row.owner_user_id) === Number(userId);
    const owner = this.db.prepare('SELECT display_name, username FROM users WHERE id = ?').get(row.owner_user_id);
    return {
      id: row.id,
      name: row.name,
      seconds: Number(row.seconds) || 0,
      ownerId: String(row.owner_user_id),
      ownerName: owner?.display_name || owner?.username || 'Former member',
      mine,
      shareState: mine || manager ? row.share_state : 'shared',
    };
  }

  /** The voices a person sees: their own and shared ones; managers see all. */
  list(userId, manager) {
    return this.db.prepare('SELECT * FROM tts_custom_voices ORDER BY name COLLATE NOCASE ASC, created_at ASC').all()
      .filter((row) => manager || this.canUse(row, userId))
      .map((row) => this.serialize(row, userId, manager));
  }

  chosenId(userId) {
    return this.db.prepare('SELECT voice_id FROM tts_custom_prefs WHERE user_id = ?').get(userId)?.voice_id || null;
  }

  /** The custom voice a person's messages are read in, or null. */
  voiceFor(userId, ttsSettings) {
    if (!this.active(ttsSettings) || !this.clone.configured) return null;
    const row = this.row(this.chosenId(userId));
    if (!this.canUse(row, userId)) return null;
    const referencePath = this.referencePath(row.id);
    if (!fs.existsSync(referencePath)) return null;
    return { id: row.id, referencePath };
  }

  setChoice(userId, rawId, ttsSettings) {
    if (rawId === null || rawId === '') {
      this.db.prepare('DELETE FROM tts_custom_prefs WHERE user_id = ?').run(userId);
      this.schedule();
      return;
    }
    if (!this.active(ttsSettings)) {
      throw customError(403, 'tts_custom_off', 'Custom voices are switched off on this server.');
    }
    const row = this.row(rawId);
    if (!this.canUse(row, userId)) {
      throw customError(404, 'tts_voice_not_found', 'That voice is not available to you.');
    }
    this.db.prepare(`
      INSERT INTO tts_custom_prefs (user_id, voice_id, updated_at) VALUES (?, ?, ?)
      ON CONFLICT(user_id) DO UPDATE SET voice_id = excluded.voice_id, updated_at = excluded.updated_at
    `).run(userId, row.id, nowIso());
    this.schedule();
    void this.tick();
  }

  async add(user, { name, confirmed, audio, manager }, ttsSettings) {
    if (!this.active(ttsSettings)) {
      throw customError(403, 'tts_custom_off', 'Custom voices are switched off on this server.');
    }
    if (confirmed !== true) {
      throw customError(400, 'tts_voice_consent', 'Confirm that this is your own voice, or that you have the person\'s permission.');
    }
    const cleaned = cleanName(name);
    if (!cleaned) throw customError(400, 'tts_voice_name', 'Give the voice a name.');
    if (!Buffer.isBuffer(audio) || audio.length < 1024) {
      throw customError(400, 'tts_voice_audio', 'That recording is empty.');
    }
    const limit = this.settings().perMemberLimit;
    const mine = this.db.prepare('SELECT COUNT(*) AS n FROM tts_custom_voices WHERE owner_user_id = ?').get(user.id).n;
    if (!manager && mine >= limit) {
      throw customError(409, 'tts_voice_limit', `You can keep up to ${limit} voices here. Delete one first.`);
    }
    if (this.db.prepare('SELECT COUNT(*) AS n FROM tts_custom_voices').get().n >= MAX_TOTAL_VOICES) {
      throw customError(409, 'tts_voice_limit', 'This server has as many custom voices as it can keep.');
    }
    const id = crypto.randomUUID();
    await fs.promises.mkdir(this.tempRoot, { recursive: true });
    const incoming = path.join(this.tempRoot, `${id}.upload`);
    let prepared;
    try {
      await fs.promises.writeFile(incoming, audio, { mode: 0o600 });
      prepared = await this.prepare(incoming);
    } catch (error) {
      if (error?.reference) throw customError(400, 'tts_voice_audio', error.message);
      this.log('reference clip failed', error?.message);
      throw customError(500, 'tts_voice_audio', 'That recording could not be read on the server.');
    } finally {
      await fs.promises.rm(incoming, { force: true }).catch(() => {});
    }
    await fs.promises.writeFile(this.referencePath(id), prepared.wav, { mode: 0o600 });
    this.db.prepare(`
      INSERT INTO tts_custom_voices (id, owner_user_id, name, seconds, share_state, created_at)
      VALUES (?, ?, ?, ?, 'private', ?)
    `).run(id, user.id, cleaned, prepared.seconds, nowIso());
    return this.row(id);
  }

  dropOtherChoices(row) {
    this.db.prepare('DELETE FROM tts_custom_prefs WHERE voice_id = ? AND user_id != ?').run(row.id, row.owner_user_id);
  }

  update(user, rawId, body, manager) {
    const row = this.row(rawId);
    const mine = row && Number(row.owner_user_id) === Number(user.id);
    if (!row || (!mine && !manager)) throw customError(404, 'tts_voice_not_found', 'That voice does not exist.');
    if (!body || typeof body !== 'object' || Array.isArray(body)) {
      throw customError(400, 'tts_invalid_settings', 'That change could not be read.');
    }
    if (body.name !== undefined) {
      const cleaned = cleanName(body.name);
      if (!cleaned) throw customError(400, 'tts_voice_name', 'Give the voice a name.');
      this.db.prepare('UPDATE tts_custom_voices SET name = ? WHERE id = ?').run(cleaned, row.id);
    }
    if (body.shared !== undefined) {
      if (typeof body.shared !== 'boolean') throw customError(400, 'tts_invalid_settings', 'shared must be on or off.');
      // Only someone who manages TTS can put a voice in front of everyone.
      const next = !body.shared ? 'private' : manager ? 'shared' : row.share_state === 'shared' ? 'shared' : 'requested';
      this.db.prepare('UPDATE tts_custom_voices SET share_state = ? WHERE id = ?').run(next, row.id);
      if (next !== 'shared') this.dropOtherChoices(row);
    }
    return this.row(row.id);
  }

  remove(user, rawId, manager) {
    const row = this.row(rawId);
    const mine = row && Number(row.owner_user_id) === Number(user.id);
    if (!row || (!mine && !manager)) throw customError(404, 'tts_voice_not_found', 'That voice does not exist.');
    this.db.prepare('DELETE FROM tts_custom_voices WHERE id = ?').run(row.id);
    this.db.prepare('DELETE FROM tts_custom_prefs WHERE voice_id = ?').run(row.id);
    fs.rmSync(this.referencePath(row.id), { force: true });
    this.schedule();
  }

  // -- Keeping the engine ready --

  /** Someone whose messages are read in a custom voice is in a voice channel. */
  wanted() {
    if (!this.clone.configured || !this.settings().enabled) return false;
    const rows = this.db.prepare('SELECT user_id FROM tts_custom_prefs').all();
    return rows.some((row) => Number.isInteger(this.voice.channelForUser(row.user_id)));
  }

  /**
   * Loading the cloning model takes a while, so the worker is told while a
   * custom voice may be needed and loads it ahead of the first message.
   */
  async tick() {
    const wanted = this.wanted();
    if (wanted) {
      this.keepingWarm = true;
      await this.clone.activity(true);
    } else if (this.keepingWarm) {
      this.keepingWarm = false;
      await this.clone.activity(false);
    }
  }

  schedule() {
    const needed = this.clone.configured && this.settings().enabled
      && this.db.prepare('SELECT COUNT(*) AS n FROM tts_custom_prefs').get().n > 0;
    if (needed && !this.timer) {
      this.timer = setInterval(() => void this.tick(), KEEP_WARM_MS);
      this.timer.unref?.();
    } else if (!needed && this.timer) {
      clearInterval(this.timer);
      this.timer = null;
      void this.tick();
    }
  }

  describe(user, manager, ttsSettings) {
    const settings = this.settings();
    const status = this.clone.lastStatus;
    return {
      enabled: settings.enabled,
      active: this.active(ttsSettings),
      engineReady: this.clone.configured && status.available,
      // Everyone may see why their custom voice is not being used.
      engineConfigured: this.clone.configured,
      engineReason: this.clone.configured ? (status.available ? null : status.reason) : 'Not set up',
      perMemberLimit: settings.perMemberLimit,
      voices: settings.enabled || manager ? this.list(user.id, manager) : [],
      ...(manager
        ? {
            engine: {
              configured: this.clone.configured,
              available: status.available,
              warm: status.warm,
              model: status.model,
              reason: status.reason,
            },
          }
        : {}),
    };
  }
}

function registerCustomVoiceRoutes({
  app, runtime, custom, clone, readTtsSettings, describe, handle,
  authRequired, managerOnly, canManage, settingsRateLimit, lookupRateLimit, apiError, log,
}) {
  const uploadBody = express.raw({ type: () => true, limit: MAX_UPLOAD_BYTES });

  app.patch('/api/tts/custom-settings', authRequired, managerOnly, settingsRateLimit, handle(async (req) => {
    custom.applySettingsPatch(req.body);
    await clone.status({ fresh: true });
    runtime.notifyChanged();
    return { tts: describe(req.auth.user) };
  }));

  // The body is the audio file itself; its name and the consent tick ride
  // in the query string.
  app.post('/api/tts/custom-voices', authRequired, settingsRateLimit, (req, res, next) => {
    uploadBody(req, res, (error) => {
      if (error) {
        apiError(res, 413, 'tts_voice_audio', 'That file is too large. Use a recording under 24 MB.');
        return;
      }
      next();
    });
  }, handle(async (req) => {
    const row = await custom.add(req.auth.user, {
      name: req.query.name,
      confirmed: req.query.confirmed === '1',
      audio: req.body,
      manager: canManage(req.auth.user),
    }, readTtsSettings());
    runtime.notifyChanged();
    return { voiceId: row.id, tts: describe(req.auth.user) };
  }));

  app.patch('/api/tts/custom-voices/:id', authRequired, settingsRateLimit, handle(async (req) => {
    custom.update(req.auth.user, req.params.id, req.body, canManage(req.auth.user));
    runtime.notifyChanged();
    return { tts: describe(req.auth.user) };
  }));

  app.delete('/api/tts/custom-voices/:id', authRequired, settingsRateLimit, handle(async (req) => {
    custom.remove(req.auth.user, req.params.id, canManage(req.auth.user));
    runtime.notifyChanged();
    return { tts: describe(req.auth.user) };
  }));

  // The clip a voice was made from, so its owner can check it and whoever
  // manages TTS can listen before sharing it with the server.
  app.get('/api/tts/custom-voices/:id/reference', authRequired, lookupRateLimit, (req, res) => {
    const row = custom.row(req.params.id);
    const allowed = row && (Number(row.owner_user_id) === Number(req.auth.user.id) || canManage(req.auth.user));
    const file = allowed ? custom.referencePath(row.id) : null;
    if (!file || !fs.existsSync(file)) {
      return apiError(res, 404, 'tts_voice_not_found', 'That voice does not exist.');
    }
    const buffer = fs.readFileSync(file);
    res.setHeader('Content-Type', 'audio/wav');
    res.setHeader('X-Content-Type-Options', 'nosniff');
    res.setHeader('Cache-Control', 'private, no-store');
    res.setHeader('Content-Length', String(buffer.length));
    return res.end(buffer);
  });

  app.post('/api/tts/custom-voices/:id/preview', authRequired, lookupRateLimit, handle(async (req) => {
    const manager = canManage(req.auth.user);
    const row = custom.row(req.params.id);
    if (!row || !(custom.canUse(row, req.auth.user.id) || manager)) {
      throw customError(404, 'tts_voice_not_found', 'That voice is not available to you.');
    }
    if (!custom.settings().enabled && !manager) {
      throw customError(403, 'tts_custom_off', 'Custom voices are switched off on this server.');
    }
    if (!clone.configured) {
      throw customError(503, 'tts_clone_unavailable', 'This server has no voice cloning engine set up yet.');
    }
    try {
      const clip = await runtime.renderCustom({
        custom: { id: row.id, referencePath: custom.referencePath(row.id) },
        words: PREVIEW_TEXT,
      });
      return { audioKey: clip.audioKey, mime: clip.mime, durationMs: clip.durationMs };
    } catch (error) {
      log('custom voice preview failed', error?.message);
      const busy = error?.clone === 'busy';
      throw customError(503, 'tts_clone_unavailable', busy
        ? 'The voice cloning engine is busy. Try again in a moment.'
        : 'The voice cloning engine could not make that sample.');
    }
  }));
}

module.exports = {
  CloneEngine,
  CustomVoices,
  VOICE_ID_PATTERN,
  createCustomVoiceTables,
  readCustomSettings,
  registerCustomVoiceRoutes,
};
