'use strict';

// Custom text to speech voices (schema 19): reference clip rules, the
// cloning engine client against a stand-in worker speaking the real
// protocol, and the HTTP flow (switch, upload, choosing, sharing with
// approval, speaking with the built-in fallback, keeping the engine warm).

const assert = require('assert');
const fs = require('fs');
const http = require('http');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');
const express = require('express');

const { createDb, CURRENT_SCHEMA_VERSION } = require('../src/db');
const tts = require('../src/tts');
const clone = require('../src/tts-clone');
const { readCustomSettings } = require('../src/tts-custom');

const testDir = fs.mkdtempSync(path.join(os.tmpdir(), 'yappa-tts-custom-test-'));
const RATE = clone.REFERENCE_RATE;

/** `seconds` of a tone, with `lead` seconds of silence in front. */
function tonePcm(seconds, { lead = 0, amplitude = 8000 } = {}) {
  const pcm = Buffer.alloc(Math.round((lead + seconds) * RATE) * 2);
  for (let i = Math.round(lead * RATE); i < pcm.length / 2; i += 1) {
    pcm.writeInt16LE(Math.round(amplitude * Math.sin((2 * Math.PI * 220 * i) / RATE)), i * 2);
  }
  return pcm;
}

function checkMigration() {
  const dbPath = path.join(testDir, 'schema18.db');
  const defaults = { serverName: 'TTS', serverDescription: 'Schema 18' };
  let db = createDb(dbPath, defaults);
  db.exec(`
    DROP TABLE tts_custom_settings; DROP TABLE tts_custom_voices; DROP TABLE tts_custom_prefs;
    DELETE FROM schema_migrations WHERE version >= 19;
    INSERT OR IGNORE INTO schema_migrations (version, applied_at) VALUES (18, '2026-12-09T00:00:00.000Z');
  `);
  db.close();
  db = createDb(dbPath, defaults);
  try {
    assert.ok(CURRENT_SCHEMA_VERSION >= 19);
    assert.equal(db.prepare('SELECT MAX(version) AS v FROM schema_migrations').get().v, CURRENT_SCHEMA_VERSION);
    // Off until someone switches it on.
    assert.deepEqual(readCustomSettings(db), { enabled: false, perMemberLimit: 3 });
  } finally {
    db.close();
  }
}

async function checkReference() {
  // Starts where the sound starts and keeps at most 15 seconds.
  let chosen = clone.selectReference(tonePcm(20, { lead: 2 }));
  assert.equal(chosen.seconds, 15);
  assert.ok(Math.abs(chosen.pcm.readInt16LE(RATE * 0.2 * 2)) > 0 || Math.abs(chosen.pcm.readInt16LE(RATE * 0.2 * 2 + 20)) > 0);
  chosen = clone.selectReference(tonePcm(8));
  assert.equal(chosen.seconds, 8);
  // Speech near the end still leaves a clip long enough.
  chosen = clone.selectReference(tonePcm(4, { lead: 5 }));
  assert.ok(chosen.seconds >= 6);
  assert.throws(() => clone.selectReference(tonePcm(3)), /at least 6 seconds/);
  assert.throws(() => clone.selectReference(Buffer.alloc(RATE * 2 * 10)), /silent/);
  assert.throws(() => clone.selectReference(tonePcm(10, { amplitude: 40 })), /silent|quiet/);
  assert.throws(() => clone.selectReference(tonePcm(1, { lead: 9 })), /mostly silence/);
  assert.throws(() => clone.selectReference(Buffer.alloc(RATE * 2 * 301)), /5 minutes/);
  const wav = clone.wavFromPcm(chosen.pcm);
  assert.equal(wav.toString('ascii', 0, 4), 'RIFF');
  assert.equal(wav.readUInt32LE(24), RATE);
  assert.equal(wav.readUInt32LE(40), chosen.pcm.length);

  // With FFmpeg present, a real file goes through the whole preparation.
  if (spawnSync('ffmpeg', ['-version']).status === 0) {
    const file = path.join(testDir, 'voice.wav');
    fs.writeFileSync(file, clone.wavFromPcm(tonePcm(9, { lead: 1 })));
    const prepared = await clone.prepareReference(file);
    assert.ok(prepared.seconds > 8.5 && prepared.seconds <= 10);
    assert.equal(prepared.wav.readUInt16LE(22), 1);
    fs.writeFileSync(file, 'this is not audio');
    await assert.rejects(clone.prepareReference(file), (error) => error.reference === true);
  }
}

/** A worker that speaks the Synopti protocol and remembers voices by id. */
function startWorker() {
  const state = {
    token: 'secret-token', available: true, warm: true, known: new Set(),
    requests: [], activity: [], failNext: false, busyNext: false, loading: false, loadTicks: 0, reason: 'GPU is busy', freeMiB: null,
  };
  const server = http.createServer((req, res) => {
    const chunks = [];
    req.on('data', (chunk) => chunks.push(chunk));
    req.on('end', () => {
      const send = (status, body, type = 'application/json') => {
        const data = type === 'application/json' ? Buffer.from(JSON.stringify(body)) : body;
        res.writeHead(status, { 'content-type': type, 'content-length': data.length });
        res.end(data);
      };
      if (req.headers.authorization !== `Bearer ${state.token}`) return send(401, { error: 'Unauthorized' });
      if (req.method === 'GET' && req.url === '/status') {
        // A loading model: busy for a few status checks, then warm.
        if (state.loading && state.loadTicks > 0) {
          state.loadTicks -= 1;
          if (state.loadTicks === 0) { state.loading = false; state.warm = true; }
        }
        return send(200, {
          available: state.available && !state.loading, warm: state.warm, busy: state.loading,
          model: 'Chatterbox Multilingual V3', reason: state.available && !state.loading ? null : state.reason,
          ...(state.freeMiB == null ? {} : { freeMiB: state.freeMiB }),
        });
      }
      const body = JSON.parse(Buffer.concat(chunks).toString() || '{}');
      if (req.url === '/activity') {
        assert.match(body.guildId, /^\d{17,22}$/);
        state.activity.push(body.active);
        if (body.active && !state.warm && state.loadTicks > 0) state.loading = true;
        else if (body.active) state.warm = true;
        return send(200, { ok: true });
      }
      if (req.url === '/synthesize') {
        state.requests.push({ text: body.text, voiceId: body.voiceId, hasReference: Boolean(body.reference) });
        assert.deepEqual(body.speechSettings, { temperature: 0.6, top_p: 0.9 });
        assert.match(body.voiceId, /^[a-f0-9-]{36}$/);
        assert.ok(body.text.length >= 1 && body.text.length <= 450);
        if (state.busyNext) { state.busyNext = false; return send(429, { error: 'Worker busy' }); }
        if (state.failNext) { state.failNext = false; return send(500, { error: 'failed' }); }
        if (!state.known.has(body.voiceId)) {
          if (!body.reference) return send(409, { error: 'Voice conditioning cache miss' });
          const reference = Buffer.from(body.reference, 'base64');
          assert.equal(reference.toString('ascii', 0, 4), 'RIFF');
          state.known.add(body.voiceId);
        }
        return send(200, clone.wavFromPcm(tonePcm(1)), 'audio/wav');
      }
      return send(404, {});
    });
  });
  return new Promise((resolve) => {
    server.listen(0, '127.0.0.1', () => resolve({ server, state, url: `http://127.0.0.1:${server.address().port}` }));
  });
}

async function checkEngine(worker) {
  const off = new clone.CloneEngine({ url: '', token: '' });
  assert.equal(off.configured, false);
  assert.equal((await off.status()).available, false);
  await assert.rejects(off.synthesize({ text: 'hi', voiceId: 'x' }), (error) => error.clone === 'unconfigured');
  assert.equal(new clone.CloneEngine({ url: 'file:///etc/passwd', token: 'x' }).configured, false);

  const wrong = new clone.CloneEngine({ url: worker.url, token: 'nope' });
  assert.match((await wrong.status()).reason, /token/);

  const engine = new clone.CloneEngine({ url: `${worker.url}/`, token: worker.state.token });
  const status = await engine.status();
  assert.deepEqual(status, { configured: true, available: true, warm: true, busy: false, model: 'Chatterbox Multilingual V3', reason: null });

  const reference = path.join(testDir, 'reference.wav');
  fs.writeFileSync(reference, clone.wavFromPcm(tonePcm(7)));
  const voiceId = '11111111-2222-3333-4444-555555555555';
  let wav = await engine.synthesize({ text: 'hello', voiceId, referencePath: reference });
  assert.equal(wav.toString('ascii', 0, 4), 'RIFF');
  // First without the clip, then again with it once the worker asks.
  assert.deepEqual(worker.state.requests.map((r) => r.hasReference), [false, true]);
  wav = await engine.synthesize({ text: 'x'.repeat(900), voiceId, referencePath: reference });
  assert.equal(worker.state.requests.length, 3);
  assert.equal(worker.state.requests[2].text.length, 450);
  worker.state.busyNext = true;
  await assert.rejects(engine.synthesize({ text: 'hi', voiceId, referencePath: reference }), (error) => error.clone === 'busy');
  worker.state.failNext = true;
  await assert.rejects(engine.synthesize({ text: 'hi', voiceId, referencePath: reference }), (error) => error.clone === 'failed');
  await engine.activity(true);
  assert.deepEqual(worker.state.activity, [true]);

  const gone = new clone.CloneEngine({ url: 'http://127.0.0.1:9', token: 'x' });
  assert.match((await gone.status()).reason, /reached/);
  await assert.rejects(gone.synthesize({ text: 'hi', voiceId, referencePath: reference }), (error) => error.clone === 'unreachable');
  worker.state.requests.length = 0;
  worker.state.activity.length = 0;
  worker.state.known.clear();
}

async function checkFlow(worker) {
  const db = createDb(path.join(testDir, 'flow.db'), { serverName: 'TTS', serverDescription: 'flow' });
  const insert = db.prepare("INSERT INTO users (username, username_normalized, password_hash, role, display_name, created_at) VALUES (?, ?, 'x', ?, ?, '2026-12-09T00:00:00.000Z')");
  const users = {
    owner: { id: Number(insert.run('owner', 'owner', 'owner', 'Tristan').lastInsertRowid), role: 'owner', username: 'owner' },
    ajax: { id: Number(insert.run('ajax', 'ajax', 'member', 'Ajax').lastInsertRowid), role: 'member', username: 'ajax' },
    other: { id: Number(insert.run('other', 'other', 'member', null).lastInsertRowid), role: 'member', username: 'other' },
  };
  const builtinDir = path.join(testDir, 'builtin');
  fs.mkdirSync(builtinDir, { recursive: true });
  fs.writeFileSync(path.join(builtinDir, 'en_US-lessac-medium.onnx'), 'model');
  fs.writeFileSync(path.join(builtinDir, 'en_US-lessac-medium.onnx.json'), JSON.stringify({ num_speakers: 1, language: { name_english: 'English' } }));
  process.env.YAPPA_TTS_BUILTIN_DIR = builtinDir;

  const presence = new Map([[users.ajax.id, 7], [users.other.id, 7]]);
  const voice = {
    enhancedEncryption: () => false,
    channelForUser: (id) => presence.get(Number(id)) ?? null,
    socketIdsIn: (channelId) => [...presence].filter(([, channel]) => channel === channelId).map(([id]) => `s-${id}`),
    socketIdsForUser: (id) => [`s-${id}`],
    displayName: (user) => user.username,
  };
  const piper = [];
  const engine = { available: async () => true, stop: () => {}, synthesize: async (request) => { piper.push(request.text); return clone.wavFromPcm(tonePcm(1)); } };
  const emitted = [];
  const io = { emit: (event) => emitted.push(event), to: (id) => ({ emit: (event, payload) => emitted.push({ id, event, payload }) }) };

  const app = express();
  app.use(express.json());
  const authRequired = (req, res, next) => {
    const who = users[req.headers['x-user']];
    if (!who) return res.status(401).json({ ok: false });
    req.auth = { user: who };
    return next();
  };
  const managerOnly = (req, res, next) => (req.auth.user.role === 'owner' ? next() : res.status(403).json({ ok: false, error: { code: 'owner_required' } }));
  const pass = (req, res, next) => next();
  const apiError = (res, status, code, message) => res.status(status).json({ ok: false, error: { code, message } });
  const dataRoot = path.join(testDir, 'data');
  // Stands in for FFmpeg: uploads in this test are already 24 kHz WAV.
  const prepareReference = async (file) => {
    const raw = fs.readFileSync(file);
    if (raw.toString('ascii', 0, 4) !== 'RIFF') throw Object.assign(new Error('That file is not audio Yappa can read.'), { reference: true });
    const chosen = clone.selectReference(raw.subarray(44));
    return { wav: clone.wavFromPcm(chosen.pcm), seconds: chosen.seconds };
  };
  const cloneEngine = new clone.CloneEngine({ url: worker.url, token: worker.state.token });
  const runtime = tts.registerTtsRoutes({
    app, db, io, dataRoot, authRequired, managerOnly, canManage: (user) => user.role === 'owner',
    settingsRateLimit: pass, contentRateLimit: pass, lookupRateLimit: pass, downloadRateLimit: pass,
    apiError, voice, engine, encode: async () => null, log: () => {}, clone: cloneEngine, prepareReference,
  });
  const server = app.listen(0);
  await new Promise((resolve) => server.once('listening', resolve));
  const base = `http://127.0.0.1:${server.address().port}`;
  const call = async (who, method, url, body) => {
    const raw = Buffer.isBuffer(body);
    const res = await fetch(`${base}${url}`, {
      method,
      headers: { 'x-user': who, 'content-type': raw ? 'audio/wav' : 'application/json' },
      body: body === undefined ? undefined : raw ? body : JSON.stringify(body),
    });
    const type = res.headers.get('content-type') || '';
    return { status: res.status, body: type.includes('json') ? await res.json() : Buffer.from(await res.arrayBuffer()) };
  };
  const settle = async () => {
    for (let i = 0; i < 200; i += 1) {
      await new Promise((resolve) => setTimeout(resolve, 10));
      if (!runtime.working && runtime.jobs.length === 0) return;
    }
  };
  const upload = (who, name, audio, confirmed = '1') =>
    call(who, 'POST', `/api/tts/custom-voices?name=${encodeURIComponent(name)}&confirmed=${confirmed}`, audio);
  const goodClip = clone.wavFromPcm(tonePcm(9, { lead: 1 }));

  try {
    await settle();
    // Off by default: nothing can be added or chosen, and only managers see the engine.
    let r = await call('ajax', 'GET', '/api/tts');
    assert.deepEqual(r.body.tts.custom, { enabled: false, active: false, engineReady: true, engineConfigured: true, engineReason: null, perMemberLimit: 3, voices: [] });
    assert.equal(r.body.tts.me.customVoiceId, null);
    r = await call('owner', 'GET', '/api/tts');
    assert.deepEqual(r.body.tts.custom.engine, { configured: true, available: true, warm: true, model: 'Chatterbox Multilingual V3', reason: null });
    assert.equal((await upload('ajax', 'Mine', goodClip)).body.error.code, 'tts_custom_off');
    assert.equal((await call('ajax', 'PATCH', '/api/tts/custom-settings', { enabled: true })).status, 403);
    assert.equal((await call('owner', 'PATCH', '/api/tts/custom-settings', { perMemberLimit: 0 })).status, 400);
    r = await call('owner', 'PATCH', '/api/tts/custom-settings', { enabled: true, perMemberLimit: 2 });
    assert.equal(r.body.tts.custom.active, true);
    assert.equal(r.body.tts.custom.perMemberLimit, 2);

    // Adding a voice: consent, a name and a usable recording are required.
    assert.equal((await upload('ajax', 'Mine', goodClip, '0')).body.error.code, 'tts_voice_consent');
    assert.equal((await upload('ajax', '   ', goodClip)).body.error.code, 'tts_voice_name');
    assert.equal((await upload('ajax', 'Mine', Buffer.alloc(4000, 1))).body.error.code, 'tts_voice_audio');
    r = await upload('ajax', 'Mine', clone.wavFromPcm(tonePcm(3)));
    assert.equal(r.status, 400);
    assert.match(r.body.error.message, /at least 6 seconds/);
    r = await upload('ajax', '  My\u0000 real   voice  ', goodClip);
    assert.equal(r.status, 200);
    const voiceId = r.body.voiceId;
    assert.match(voiceId, /^[a-f0-9-]{36}$/);
    const mine = r.body.tts.custom.voices[0];
    assert.equal(mine.name, 'My real voice');
    assert.equal(mine.seconds, 9.1);
    assert.deepEqual([mine.mine, mine.shareState, mine.ownerName, mine.ownerId], [true, 'private', 'Ajax', String(users.ajax.id)]);
    const stored = path.join(dataRoot, 'tts', 'custom', `${voiceId}.wav`);
    assert.ok(fs.existsSync(stored));
    assert.deepEqual(fs.readdirSync(path.join(dataRoot, 'tts', 'custom', 'incoming')), []);

    // The limit is per member.
    assert.equal((await upload('ajax', 'Second', goodClip)).status, 200);
    r = await upload('ajax', 'Third', goodClip);
    assert.equal(r.body.error.code, 'tts_voice_limit');

    // A private voice is its owner's alone.
    assert.deepEqual((await call('other', 'GET', '/api/tts')).body.tts.custom.voices, []);
    assert.equal((await call('other', 'PATCH', '/api/tts/me', { customVoiceId: voiceId })).status, 404);
    assert.equal((await call('other', 'GET', `/api/tts/custom-voices/${voiceId}/reference`)).status, 404);
    assert.equal((await call('other', 'POST', `/api/tts/custom-voices/${voiceId}/preview`)).status, 404);
    assert.equal((await call('other', 'DELETE', `/api/tts/custom-voices/${voiceId}`)).status, 404);
    assert.equal((await call('other', 'PATCH', `/api/tts/custom-voices/${voiceId}`, { name: 'Stolen' })).status, 404);
    assert.equal((await call('ajax', 'GET', '/api/tts/custom-voices/..%2f..%2fx/reference')).status, 404);
    r = await call('ajax', 'GET', `/api/tts/custom-voices/${voiceId}/reference`);
    assert.equal(r.status, 200);
    assert.equal(r.body.toString('ascii', 0, 4), 'RIFF');
    // Whoever manages TTS sees every voice and can listen to its clip.
    r = await call('owner', 'GET', '/api/tts');
    assert.equal(r.body.tts.custom.voices.length, 2);
    assert.equal((await call('owner', 'GET', `/api/tts/custom-voices/${voiceId}/reference`)).status, 200);

    // Preview speaks through the cloning engine.
    r = await call('ajax', 'POST', `/api/tts/custom-voices/${voiceId}/preview`);
    assert.equal(r.status, 200);
    assert.equal((await call('ajax', 'GET', `/api/tts/audio/${r.body.audioKey}`)).body.toString('ascii', 0, 4), 'RIFF');
    assert.deepEqual(worker.state.requests.map((q) => q.hasReference), [false, true]);
    worker.state.requests.length = 0;

    // Choosing it: messages are read in the cloned voice.
    r = await call('ajax', 'PATCH', '/api/tts/me', { customVoiceId: voiceId });
    assert.equal(r.body.tts.me.customVoiceId, voiceId);
    await new Promise((resolve) => setTimeout(resolve, 30));
    assert.deepEqual(worker.state.activity, [true]);
    r = await call('ajax', 'POST', '/api/tts/speak', { text: 'hello from my own voice' });
    assert.equal(r.body.spoken, true);
    await settle();
    assert.deepEqual(worker.state.requests, [{ text: 'ajax says: hello from my own voice.', voiceId, hasReference: false }]);
    assert.deepEqual(piper, []);
    assert.deepEqual(emitted.filter((e) => e.event === 'tts:speak').map((e) => e.id).sort(), [`s-${users.ajax.id}`, `s-${users.other.id}`].sort());

    // A worker that is busy for a moment is waited for, not skipped.
    runtime.clonePollMs = 5;
    runtime.cloneWarmBusyWaitMs = 60;
    worker.state.busyNext = true;
    worker.state.requests.length = 0;
    await call('ajax', 'POST', '/api/tts/speak', { text: 'one' });
    await settle();
    assert.deepEqual(piper, []);
    assert.equal(worker.state.requests.length, 2);
    // A failure: the built-in voice reads that clip, and the sender is told why.
    emitted.length = 0;
    worker.state.failNext = true;
    await call('ajax', 'POST', '/api/tts/speak', { text: 'two' });
    await settle();
    assert.deepEqual(piper, ['two']);
    const notices = emitted.filter((e) => e.event === 'tts:notice');
    assert.equal(notices.length, 1);
    assert.match(notices[0].payload.message, /custom voice could not read your message .*answered 500.*built-in voice did/);
    runtime.fallbackNoticeAt.clear();
    // A cold engine is told to load, and the message waits for it instead
    // of being read by the built-in voice.
    worker.state.warm = false;
    worker.state.loadTicks = 3;
    cloneEngine.statusAt = 0;
    worker.state.requests.length = 0;
    worker.state.activity.length = 0;
    await call('ajax', 'POST', '/api/tts/speak', { text: 'three' });
    await settle();
    assert.deepEqual(piper, ['two']);
    assert.deepEqual(worker.state.activity, [true]);
    assert.deepEqual(worker.state.requests.map((q) => q.text), ['three.']);
    // One that takes longer than the wait: the built-in voice reads it.
    runtime.cloneWaitMs = 40;
    worker.state.warm = false;
    worker.state.loadTicks = 1000;
    cloneEngine.statusAt = 0;
    emitted.length = 0;
    await call('ajax', 'POST', '/api/tts/speak', { text: 'four' });
    await settle();
    assert.deepEqual(piper, ['two', 'four']);
    assert.match(emitted.find((e) => e.event === 'tts:notice').payload.message, /still loading its model/);
    runtime.fallbackNoticeAt.clear();
    worker.state.loading = false;
    worker.state.loadTicks = 0;
    worker.state.warm = true;
    runtime.cloneWaitMs = 2000;
    // Not enough GPU memory to load: no wait, and the numbers are shown.
    worker.state.warm = false;
    worker.state.available = false;
    worker.state.reason = 'GPU memory is low';
    worker.state.freeMiB = 3100;
    cloneEngine.statusAt = 0;
    emitted.length = 0;
    const started = Date.now();
    await call('ajax', 'POST', '/api/tts/speak', { text: 'five' });
    await settle();
    assert.ok(Date.now() - started < 1000);
    assert.equal(piper.at(-1), 'five');
    assert.match(emitted.find((e) => e.event === 'tts:notice').payload.message, /GPU memory is low \(3100 MB free; loading the model needs about 5000 MB\)/);
    r = await call('ajax', 'GET', '/api/tts');
    assert.equal(r.body.tts.custom.engineReason, 'GPU memory is low (3100 MB free; loading the model needs about 5000 MB)');
    // Told at most once a minute.
    emitted.length = 0;
    await call('ajax', 'POST', '/api/tts/speak', { text: 'six' });
    await settle();
    assert.equal(emitted.filter((e) => e.event === 'tts:notice').length, 0);
    runtime.fallbackNoticeAt.clear();
    worker.state.available = true;
    worker.state.warm = true;
    worker.state.reason = 'GPU is busy';
    worker.state.freeMiB = null;
    cloneEngine.statusAt = 0;
    worker.state.requests.length = 0;
    await call('ajax', 'POST', '/api/tts/speak', { text: 'seven' });
    await settle();
    assert.equal(worker.state.requests.length, 1);

    // Someone else's messages keep the built-in voice.
    await call('other', 'POST', '/api/tts/speak', { text: 'plain' });
    await settle();
    assert.equal(piper.at(-1), 'other says: plain');

    // Keeping the engine loaded follows who is in a voice channel.
    worker.state.activity.length = 0;
    assert.equal(runtime.custom.wanted(), true);
    await runtime.custom.tick();
    presence.delete(users.ajax.id);
    await runtime.custom.tick();
    await runtime.custom.tick();
    assert.deepEqual(worker.state.activity, [true, false]);
    presence.set(users.ajax.id, 7);

    // Sharing needs approval from whoever manages TTS.
    r = await call('ajax', 'PATCH', `/api/tts/custom-voices/${voiceId}`, { shared: true });
    assert.equal(r.body.tts.custom.voices.find((v) => v.id === voiceId).shareState, 'requested');
    assert.deepEqual((await call('other', 'GET', '/api/tts')).body.tts.custom.voices, []);
    r = await call('owner', 'PATCH', `/api/tts/custom-voices/${voiceId}`, { shared: true });
    assert.equal(r.body.tts.custom.voices.find((v) => v.id === voiceId).shareState, 'shared');
    r = await call('other', 'GET', '/api/tts');
    assert.deepEqual(r.body.tts.custom.voices.map((v) => [v.name, v.mine, v.shareState, v.ownerName]), [['My real voice', false, 'shared', 'Ajax']]);
    assert.equal((await call('other', 'PATCH', '/api/tts/me', { customVoiceId: voiceId })).status, 200);
    assert.equal((await call('other', 'GET', `/api/tts/custom-voices/${voiceId}/reference`)).status, 404);
    assert.equal((await call('other', 'DELETE', `/api/tts/custom-voices/${voiceId}`)).status, 404);
    // Taking it back ends everyone else's use of it.
    await call('ajax', 'PATCH', `/api/tts/custom-voices/${voiceId}`, { shared: false });
    assert.equal((await call('other', 'GET', '/api/tts')).body.tts.me.customVoiceId, null);
    assert.equal((await call('ajax', 'GET', '/api/tts')).body.tts.me.customVoiceId, voiceId);

    // Picking a built-in voice ends the custom choice; so does the server default.
    r = await call('ajax', 'PATCH', '/api/tts/me', { voiceKey: 'en_US-lessac-medium' });
    assert.equal(r.body.tts.me.customVoiceId, null);
    await call('ajax', 'PATCH', '/api/tts/me', { customVoiceId: voiceId });
    r = await call('ajax', 'PATCH', '/api/tts/me', { customVoiceId: null });
    assert.deepEqual([r.body.tts.me.customVoiceId, r.body.tts.me.voiceKey], [null, 'en_US-lessac-medium']);
    await call('ajax', 'PATCH', '/api/tts/me', { customVoiceId: voiceId });

    // Switched off: voices stay stored but nothing is cloned.
    await call('owner', 'PATCH', '/api/tts/custom-settings', { enabled: false });
    worker.state.requests.length = 0;
    await call('ajax', 'POST', '/api/tts/speak', { text: 'off now' });
    await settle();
    assert.deepEqual(worker.state.requests, []);
    assert.deepEqual((await call('ajax', 'GET', '/api/tts')).body.tts.custom.voices, []);
    assert.equal((await call('ajax', 'POST', `/api/tts/custom-voices/${voiceId}/preview`)).status, 403);
    await call('owner', 'PATCH', '/api/tts/custom-settings', { enabled: true });

    // A manager can remove anyone's voice; its file and choices go too.
    assert.equal((await call('owner', 'DELETE', `/api/tts/custom-voices/${voiceId}`)).status, 200);
    assert.equal(fs.existsSync(stored), false);
    assert.equal((await call('ajax', 'GET', '/api/tts')).body.tts.me.customVoiceId, null);
    assert.equal(db.prepare('SELECT COUNT(*) AS n FROM tts_custom_voices').get().n, 1);

    // Voices a host script left in the import folder (Synopti's layout).
    const importDir = path.join(dataRoot, 'tts', 'custom', 'import');
    assert.ok(fs.existsSync(importDir));
    const ids = {
      ready: '11111111-2222-4333-8444-555555555555',
      long: '22222222-2222-4333-8444-555555555555',
      missing: '33333333-2222-4333-8444-555555555555',
      broken: '44444444-2222-4333-8444-555555555555',
    };
    const readyClip = clone.wavFromPcm(tonePcm(15));
    const leaveImport = () => {
      fs.writeFileSync(path.join(importDir, `${ids.ready}.wav`), readyClip);
      // Not in the engine's form (too long): goes through the usual preparation.
      fs.writeFileSync(path.join(importDir, `${ids.long}.wav`), clone.wavFromPcm(tonePcm(20)));
      fs.writeFileSync(path.join(importDir, `${ids.broken}.wav`), 'not audio');
      fs.writeFileSync(path.join(importDir, 'stray.wav'), readyClip);
      fs.writeFileSync(path.join(importDir, 'synopti.json'), JSON.stringify({
        voices: [
          { id: ids.ready, name: 'Morgan', seconds: 15, speechSettings: { exaggeration: 0.7 } },
          { id: ids.long, name: '  Long\u0000 one ' },
          { id: ids.missing, name: 'No clip' },
          { id: ids.broken, name: 'Broken' },
          { id: '../../escape', name: 'Bad id' },
          { id: ids.ready, name: 'Twice' },
          { name: 'No id' },
        ],
        assignments: { '1:2': ids.ready },
        fallback: 'piper',
      }));
    };
    leaveImport();
    // A member looking changes nothing; whoever manages TTS brings them in.
    await call('ajax', 'GET', '/api/tts');
    assert.equal(db.prepare('SELECT COUNT(*) AS n FROM tts_custom_voices').get().n, 1);
    emitted.length = 0;
    r = await call('owner', 'GET', '/api/tts');
    const brought = r.body.tts.custom.voices.filter((v) => v.id === ids.ready || v.id === ids.long);
    assert.deepEqual(
      brought.map((v) => [v.name, v.shareState, v.ownerId, v.seconds]).sort(),
      [['Long one', 'shared', String(users.owner.id), 15], ['Morgan', 'shared', String(users.owner.id), 15]],
    );
    assert.equal(db.prepare('SELECT COUNT(*) AS n FROM tts_custom_voices').get().n, 3);
    // A clip already in the engine's form is kept byte for byte.
    assert.ok(fs.readFileSync(path.join(dataRoot, 'tts', 'custom', `${ids.ready}.wav`)).equals(readyClip));
    assert.equal(fs.readFileSync(path.join(dataRoot, 'tts', 'custom', `${ids.long}.wav`)).length, 44 + 15 * RATE * 2);
    assert.deepEqual(fs.readdirSync(importDir), []);
    assert.ok(emitted.length > 0);
    // Everyone can pick an imported voice, and it speaks through the engine.
    r = await call('other', 'GET', '/api/tts');
    assert.ok(r.body.tts.custom.voices.some((v) => v.id === ids.ready && !v.mine));
    assert.equal((await call('other', 'PATCH', '/api/tts/me', { customVoiceId: ids.ready })).status, 200);
    worker.state.requests.length = 0;
    await call('other', 'POST', '/api/tts/speak', { text: 'imported' });
    await settle();
    assert.equal(worker.state.requests.at(-1).voiceId, ids.ready);
    // Running the import again adds nothing and keeps a rename.
    await call('owner', 'PATCH', `/api/tts/custom-voices/${ids.ready}`, { name: 'Renamed' });
    leaveImport();
    await runtime.custom.importPending();
    assert.equal(db.prepare('SELECT COUNT(*) AS n FROM tts_custom_voices').get().n, 3);
    assert.equal(db.prepare('SELECT name FROM tts_custom_voices WHERE id = ?').get(ids.ready).name, 'Renamed');
    assert.deepEqual(fs.readdirSync(importDir), []);
    // A manifest that is not JSON is dropped without harm.
    fs.writeFileSync(path.join(importDir, 'bad.json'), '{nope');
    await runtime.custom.importPending();
    assert.deepEqual(fs.readdirSync(importDir), []);
    assert.equal((await call('owner', 'DELETE', `/api/tts/custom-voices/${ids.ready}`)).status, 200);
    assert.equal((await call('owner', 'DELETE', `/api/tts/custom-voices/${ids.long}`)).status, 200);

    // Without an engine, voices can be kept but previews say so and speech stays built-in.
    runtime.clone.url = '';
    r = await call('ajax', 'GET', '/api/tts');
    assert.equal(r.body.tts.custom.engineReady, false);
    const second = r.body.tts.custom.voices[0].id;
    assert.equal((await call('ajax', 'POST', `/api/tts/custom-voices/${second}/preview`)).body.error.code, 'tts_clone_unavailable');
    await call('ajax', 'PATCH', '/api/tts/me', { customVoiceId: second });
    const before = piper.length;
    await call('ajax', 'POST', '/api/tts/speak', { text: 'still works' });
    await settle();
    assert.equal(piper.length, before + 1);
  } finally {
    if (runtime.custom.timer) clearInterval(runtime.custom.timer);
    await new Promise((resolve) => server.close(resolve));
    db.close();
  }
}

(async () => {
  const worker = await startWorker();
  try {
    checkMigration();
    await checkReference();
    await checkEngine(worker);
    await checkFlow(worker);
    console.log('Custom TTS voice checks passed.');
  } finally {
    worker.server.close();
    fs.rmSync(testDir, { recursive: true, force: true });
  }
})().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
