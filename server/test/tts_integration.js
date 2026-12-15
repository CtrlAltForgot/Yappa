'use strict';

// Text to speech: schema 18, the Synopti text rules, the Piper worker
// protocol (against a stand-in worker, so it runs without Piper), and the
// HTTP and realtime flow (speaking into a voice channel, voices, per-person
// choices, catalogue downloads) with a fake speech engine.

const assert = require('assert');
const crypto = require('crypto');
const fs = require('fs');
const os = require('os');
const path = require('path');
const express = require('express');

const { createDb, CURRENT_SCHEMA_VERSION } = require('../src/db');
const tts = require('../src/tts');
const text = require('../src/tts-text');
const { PiperEngine, encodeMp3 } = require('../src/tts-piper');

const testDir = fs.mkdtempSync(path.join(os.tmpdir(), 'yappa-tts-test-'));

function wav(seconds = 1, rate = 8000) {
  const data = Buffer.alloc(Math.round(seconds * rate) * 2);
  const header = Buffer.alloc(44);
  header.write('RIFF', 0); header.writeUInt32LE(36 + data.length, 4); header.write('WAVE', 8);
  header.write('fmt ', 12); header.writeUInt32LE(16, 16); header.writeUInt16LE(1, 20); header.writeUInt16LE(1, 22);
  header.writeUInt32LE(rate, 24); header.writeUInt32LE(rate * 2, 28); header.writeUInt16LE(2, 32); header.writeUInt16LE(16, 34);
  header.write('data', 36); header.writeUInt32LE(data.length, 40);
  return Buffer.concat([header, data]);
}

function checkMigration() {
  const dbPath = path.join(testDir, 'schema17.db');
  const defaults = { serverName: 'TTS test', serverDescription: 'Schema 17' };
  let db = createDb(dbPath, defaults);
  db.exec(`
    DROP TABLE tts_settings; DROP TABLE tts_voices; DROP TABLE tts_user_prefs;
    DELETE FROM schema_migrations WHERE version >= 18;
    INSERT OR IGNORE INTO schema_migrations (version, applied_at) VALUES (17, '2026-12-09T00:00:00.000Z');
  `);
  db.close();
  db = createDb(dbPath, defaults);
  try {
    assert.ok(CURRENT_SCHEMA_VERSION >= 18);
    assert.equal(db.prepare('SELECT MAX(version) AS v FROM schema_migrations').get().v, CURRENT_SCHEMA_VERSION);
    const settings = tts.readSettings(db);
    assert.equal(settings.enabled, true);
    assert.equal(settings.announceNames, true);
    assert.equal(settings.maxChars, 1000);
    assert.equal(settings.defaultVoice, 'en_US-lessac-medium');
    assert.deepEqual(settings.ignoredUserIds, []);
  } finally {
    db.close();
  }
}

function checkText() {
  // Synopti's rules.
  assert.equal(text.speechText('brb, idk tbh'), 'be right back, I don\'t know to be honest');
  assert.equal(text.speechText('look https://example.com/page now'), 'look link now');
  assert.equal(text.speechText('https://example.com/cat.png'), 'sent an image');
  assert.equal(text.speechText('', { hasImage: true }), 'sent an image');
  assert.equal(text.speechText('nice', { hasImage: true }), 'nice sent an image');
  assert.equal(text.speechText('```js\nlet x = 1;\n```'), 'code block');
  assert.equal(text.speechText('/clear 50'), '');
  assert.equal(text.speechText('!play song'), '');
  assert.equal(text.speechText('   '), '');
  assert.equal(text.speechText('?'), 'what?');
  assert.equal(text.speechText('i <3 this'), 'i heart this');
  assert.equal(text.speechText('ok :)'), 'ok smiley face');
  assert.equal(text.speechText('that costs 1,250,000 gold'), 'that costs 1.3 Million gold');
  assert.equal(text.speechText('join 192.168.1.20'), 'join one nine two dot one six eight dot one dot two zero');
  assert.equal(text.speechText('a\u0000b\nc'), 'a b c');
  assert.equal(text.speechText('x'.repeat(3000)).length, 1000);
  assert.equal(text.speechText('x'.repeat(3000), { maxChars: 120 }).length, 120);

  assert.equal(text.speakerPrefix(1, 'Ajax', null), 'Ajax says: ');
  assert.equal(text.speakerPrefix(1, 'Ajax', 1), '');
  assert.equal(text.speakerPrefix(1, 'Ajax', 2, false), '');
  assert.equal(text.speakerPrefix(1, '@*_', 2), 'Someone says: ');

  const long = Array.from({ length: 120 }, (_, i) => `word${i}`).join(' ');
  const parts = text.splitSpeech(long, 220);
  assert.ok(parts.length >= 4);
  assert.ok(parts.every((part) => part.length <= 220 && part.length > 0));
  assert.equal(parts.join(' '), long);
  assert.deepEqual(text.splitSpeech('short'), ['short']);

  assert.equal(text.wavDurationSeconds(wav(2)), 2);
  assert.equal(text.wavDurationSeconds(Buffer.from('not audio at all, not even close to a wave file')), null);
  assert.equal(text.speechDurationLimitSeconds('hi'), 8);
  assert.ok(text.speechDurationLimitSeconds(long) > 90);

  // Emoji are said by their shortcode; skin tones and repeats are dropped.
  assert.equal(text.speechText('lol 😭😭😭'), 'lol sob');
  assert.equal(text.speechText('😂'), 'joy');
  assert.equal(text.speechText('👍🏽 ok'), 'thumbs up ok');
  assert.equal(text.speechText('I ❤️ you ❤'), 'I heart you heart');
  assert.equal(text.speechText('🇯🇵'), 'flag of Japan');
  assert.equal(text.speechText('😭 then 😭'), 'sob then sob');
  assert.equal(text.speechText('a 👨‍👩‍👧 b'), 'a family man woman girl b');

  // Cloned voices: a full stop at the end, and run-on audio cut off.
  assert.equal(text.endSentence('hello there'), 'hello there.');
  assert.equal(text.endSentence('really?'), 'really?');
  assert.equal(text.endSentence('he said "go!"'), 'he said "go!"');
  assert.equal(text.clonedSpeechLimitSeconds('hi.'), 2.5);
  assert.ok(text.clonedSpeechLimitSeconds(long) > 60);
  const noisy = wav(6);
  for (let i = 44; i < noisy.length; i += 2) noisy.writeInt16LE(10000, i);
  const cut = text.trimWav(noisy, 2.5);
  assert.equal(text.wavDurationSeconds(cut), 2.5);
  assert.equal(cut.readUInt32LE(40), 2.5 * 8000 * 2);
  assert.equal(cut.readUInt32LE(4), cut.length - 8);
  assert.equal(cut.readInt16LE(cut.length - 2), 0);
  assert.equal(cut.readInt16LE(100), 10000);
  assert.equal(text.trimWav(wav(1), 2.5).length, wav(1).length);
  assert.equal(text.trimWav(Buffer.from('nope'), 1).toString(), 'nope');
}

// A stand-in for the Python worker that speaks the same stdio protocol.
async function checkWorkerProtocol() {
  const fake = path.join(testDir, 'fake-python');
  fs.writeFileSync(fake, `#!${process.execPath}
const readline = require('readline');
const rl = readline.createInterface({ input: process.stdin });
rl.on('line', (line) => {
  const request = JSON.parse(line);
  if (request.op === 'ping') { process.stdout.write(JSON.stringify({ id: request.id, ok: true, bytes: 0 }) + '\\n'); return; }
  if (request.text === 'crash') process.exit(3);
  if (request.text === 'refuse') { process.stdout.write(JSON.stringify({ id: request.id, ok: false, error: 'ValueError' }) + '\\n'); return; }
  const audio = Buffer.from('RIFF' + request.text + '|' + request.model + '|' + request.speaker);
  process.stdout.write(JSON.stringify({ id: request.id, ok: true, bytes: audio.length }) + '\\n');
  // Split the reply to prove the reader reassembles it.
  process.stdout.write(audio.subarray(0, 3));
  setTimeout(() => process.stdout.write(audio.subarray(3)), 5);
});
`, { mode: 0o755 });
  const before = process.env.YAPPA_TTS_PYTHON;
  process.env.YAPPA_TTS_PYTHON = fake;
  const engine = new PiperEngine();
  try {
    assert.equal(await engine.available(), true);
    const [a, b] = await Promise.all([
      engine.synthesize({ model: '/v/a.onnx', text: 'one', speaker: 2 }),
      engine.synthesize({ model: '/v/b.onnx', text: 'two' }),
    ]);
    assert.equal(a.toString(), 'RIFFone|/v/a.onnx|2');
    assert.equal(b.toString(), 'RIFFtwo|/v/b.onnx|null');
    await assert.rejects(engine.synthesize({ model: '/v/a.onnx', text: 'refuse' }), /could not say/);
    await assert.rejects(engine.synthesize({ model: '/v/a.onnx', text: 'crash' }), /stopped/);
    // A crashed worker is replaced on the next request.
    assert.equal((await engine.synthesize({ model: '/v/a.onnx', text: 'again' })).toString(), 'RIFFagain|/v/a.onnx|null');
  } finally {
    engine.stop();
    process.env.YAPPA_TTS_PYTHON = '/nonexistent/python3';
    const missing = new PiperEngine();
    assert.equal(await missing.available(), false);
    if (before === undefined) delete process.env.YAPPA_TTS_PYTHON;
    else process.env.YAPPA_TTS_PYTHON = before;
  }

  let checkedLoudness = false;
  const mp3 = await encodeMp3(wav(1));
  if (mp3) assert.ok(mp3.length > 100 && mp3.length < wav(1).length);
  if (mp3) {
    // Quiet and loud clips come out at the same loudness.
    const loudness = async (amplitude) => {
      const tone = wav(2, 24000);
      for (let i = 0; i < 48000; i += 1) tone.writeInt16LE(Math.round(Math.sin(i / 8) * 32767 * amplitude), 44 + i * 2);
      const encoded = await encodeMp3(tone);
      const result = require('child_process').spawnSync(process.env.YAPPA_TTS_FFMPEG || 'ffmpeg',
        ['-hide_banner', '-nostdin', '-f', 'mp3', '-i', 'pipe:0', '-af', 'ebur128', '-f', 'null', '-'], { input: encoded });
      const found = String(result.stderr).match(/I:\s+(-?[\d.]+) LUFS\s*\n\s*Threshold/);
      return found ? Number(found[1]) : null;
    };
    const quiet = await loudness(0.02);
    const loud = await loudness(0.9);
    if (quiet != null && loud != null) {
      assert.ok(Math.abs(quiet + 16) < 2, `quiet clip at ${quiet} LUFS`);
      checkedLoudness = true;
      assert.ok(Math.abs(loud + 16) < 2, `loud clip at ${loud} LUFS`);
    }
  }
  const beforeFfmpeg = process.env.YAPPA_TTS_FFMPEG;
  process.env.YAPPA_TTS_FFMPEG = '/nonexistent/ffmpeg';
  assert.equal(await encodeMp3(wav(1)), null);
  if (beforeFfmpeg === undefined) delete process.env.YAPPA_TTS_FFMPEG;
  else process.env.YAPPA_TTS_FFMPEG = beforeFfmpeg;
}

function fakeIo() {
  const sent = [];
  return {
    sent,
    emit: (event, payload) => sent.push({ to: null, event, payload }),
    to: (room) => ({ emit: (event, payload) => sent.push({ to: room, event, payload }) }),
    take(event) {
      const found = sent.filter((entry) => entry.event === event);
      for (const entry of found) sent.splice(sent.indexOf(entry), 1);
      return found;
    },
  };
}

function writeVoice(dir, key, speakers = 1) {
  fs.mkdirSync(dir, { recursive: true });
  fs.writeFileSync(path.join(dir, `${key}.onnx`), `model:${key}`);
  fs.writeFileSync(path.join(dir, `${key}.onnx.json`), JSON.stringify({
    audio: { sample_rate: 22050 }, phoneme_id_map: {}, num_speakers: speakers,
    language: { name_english: 'English', country_english: 'United States' },
  }));
}

async function checkFlow() {
  const db = createDb(path.join(testDir, 'flow.db'), { serverName: 'TTS', serverDescription: 'flow' });
  const insert = db.prepare("INSERT INTO users (username, username_normalized, password_hash, role, display_name, created_at) VALUES (?, ?, 'x', ?, ?, '2026-12-09T00:00:00.000Z')");
  const ownerId = Number(insert.run('owner', 'owner', 'owner', 'Tristan').lastInsertRowid);
  const ajaxId = Number(insert.run('ajax', 'ajax', 'member', 'Ajax').lastInsertRowid);
  const otherId = Number(insert.run('other', 'other', 'member', null).lastInsertRowid);
  const users = {
    owner: { id: ownerId, role: 'owner', username: 'owner' },
    ajax: { id: ajaxId, role: 'member', username: 'ajax' },
    other: { id: otherId, role: 'member', username: 'other' },
  };

  const builtinDir = path.join(testDir, 'builtin');
  writeVoice(builtinDir, 'en_US-lessac-medium');
  process.env.YAPPA_TTS_BUILTIN_DIR = builtinDir;
  process.env.YAPPA_TTS_CATALOG_URL = 'https://voices.test/main';

  // Who is in which voice channel, and on which sockets.
  const presence = new Map([[ownerId, { channel: 7, sockets: ['s-owner'] }], [ajaxId, { channel: 7, sockets: ['s-ajax', 's-ajax-2'] }]]);
  let enhancedChannel = null;
  const voice = {
    enhancedEncryption: (channelId) => channelId === enhancedChannel,
    channelForUser: (id) => presence.get(Number(id))?.channel ?? null,
    socketIdsIn: (channelId) => [...presence.values()].filter((p) => p.channel === channelId).flatMap((p) => p.sockets),
    socketIdsForUser: (id) => presence.get(Number(id))?.sockets || [],
    displayName: (user) => db.prepare('SELECT display_name, username FROM users WHERE id = ?').get(user.id).display_name || user.username,
  };

  const spoken = [];
  let failNext = false;
  const engine = {
    available: async () => true,
    stop: () => {},
    synthesize: async (request) => {
      if (failNext) { failNext = false; throw new Error('boom'); }
      spoken.push(request);
      return wav(1);
    },
  };

  // The catalogue and its files, served by a fake fetch.
  const modelBytes = Buffer.from('a real voice model would be here');
  const catalog = {
    'en_GB-alan-medium': {
      key: 'en_GB-alan-medium', name: 'alan', quality: 'medium', num_speakers: 1,
      language: { code: 'en_GB', name_english: 'English', country_english: 'Great Britain' },
      files: {
        'en/en_GB/alan/medium/en_GB-alan-medium.onnx': { size_bytes: modelBytes.length, md5_digest: crypto.createHash('md5').update(modelBytes).digest('hex') },
        'en/en_GB/alan/medium/en_GB-alan-medium.onnx.json': { size_bytes: 10, md5_digest: 'x' },
        'en/en_GB/alan/medium/MODEL_CARD': { size_bytes: 10, md5_digest: 'x' },
      },
    },
    'en_US-broken-low': {
      key: 'en_US-broken-low', name: 'broken', quality: 'low', num_speakers: 1, language: { code: 'en_US' },
      files: {
        'en/en_US/broken/low/en_US-broken-low.onnx': { size_bytes: 5, md5_digest: '0'.repeat(32) },
        'en/en_US/broken/low/en_US-broken-low.onnx.json': { size_bytes: 10, md5_digest: 'x' },
      },
    },
    '../evil': { files: {} },
  };
  const fetched = [];
  const fetchImpl = async (url) => {
    fetched.push(url);
    const config = JSON.stringify({ audio: { sample_rate: 22050 }, phoneme_id_map: {}, num_speakers: 1 });
    if (url === 'https://voices.test/main/voices.json') return new Response(JSON.stringify(catalog));
    if (url.endsWith('en_GB-alan-medium.onnx')) return new Response(modelBytes);
    if (url.endsWith('en_US-broken-low.onnx')) return new Response('wrong');
    if (url.endsWith('.onnx.json')) return new Response(config);
    return new Response('missing', { status: 404 });
  };

  const io = fakeIo();
  const app = express();
  app.use(express.json());
  const authRequired = (req, res, next) => {
    const who = users[req.headers['x-user']];
    if (!who) return res.status(401).json({ ok: false });
    req.auth = { user: who };
    next();
  };
  const ownerOnly = (req, res, next) => (req.auth.user.role === 'owner' ? next() : res.status(403).json({ ok: false, error: { code: 'owner_required' } }));
  const pass = (req, res, next) => next();
  const apiError = (res, status, code, message) => res.status(status).json({ ok: false, error: { code, message } });
  const runtime = tts.registerTtsRoutes({
    app, db, io, dataRoot: path.relative(process.cwd(), path.join(testDir, 'data')), authRequired, managerOnly: ownerOnly,
    settingsRateLimit: pass, contentRateLimit: pass, lookupRateLimit: pass, downloadRateLimit: pass,
    apiError, voice, engine, encode: async () => null, fetchImpl, log: () => {},
  });
  const server = app.listen(0);
  await new Promise((resolve) => server.once('listening', resolve));
  const base = `http://127.0.0.1:${server.address().port}`;
  const call = async (who, method, url, body) => {
    const res = await fetch(`${base}${url}`, {
      method,
      headers: { 'x-user': who, 'content-type': 'application/json' },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
    const type = res.headers.get('content-type') || '';
    return { status: res.status, body: type.includes('json') ? await res.json() : Buffer.from(await res.arrayBuffer()) };
  };
  const settle = async (check = () => true) => {
    for (let i = 0; i < 100; i += 1) {
      await new Promise((resolve) => setTimeout(resolve, 10));
      if (!runtime.working && runtime.jobs.length === 0 && check()) return;
    }
  };

  try {
    await settle();
    // On out of the box, with the built-in voice.
    let r = await call('ajax', 'GET', '/api/tts');
    assert.equal(r.status, 200);
    assert.equal(r.body.tts.ready, true);
    assert.equal(r.body.tts.defaultVoice, 'en_US-lessac-medium');
    assert.deepEqual(r.body.tts.voices.map((v) => [v.key, v.name, v.source, v.languageName]), [['en_US-lessac-medium', 'Lessac', 'builtin', 'English (United States)']]);
    assert.deepEqual(r.body.tts.me, { voiceKey: null, speaker: null, speak: true, customVoiceId: null });
    assert.equal(r.body.tts.ignoredUserIds, undefined);
    assert.equal((await call('nobody', 'GET', '/api/tts')).status, 401);

    // A message is read to every device in the sender's voice channel.
    io.take('tts:changed');
    r = await call('ajax', 'POST', '/api/tts/speak', { text: 'hello there, brb' });
    assert.deepEqual(r.body, { ok: true, spoken: true, chunks: 1 });
    await settle();
    let events = io.take('tts:speak');
    assert.deepEqual(events.map((e) => e.to).sort(), ['s-ajax', 's-ajax-2', 's-owner']);
    assert.equal(spoken.at(-1).text, 'Ajax says: hello there, be right back');
    assert.ok(path.isAbsolute(spoken.at(-1).model) && spoken.at(-1).model.endsWith('en_US-lessac-medium.onnx'));
    const payload = events[0].payload;
    assert.equal(payload.channelId, '7');
    assert.equal(payload.userId, String(ajaxId));
    assert.equal(payload.mime, 'audio/wav');
    assert.equal(payload.durationMs, 1000);
    assert.equal(payload.last, true);

    // The clip needs a signed-in member and the unguessable key.
    r = await call('owner', 'GET', `/api/tts/audio/${payload.audioKey}`);
    assert.equal(r.status, 200);
    assert.ok(r.body.equals(wav(1)));
    assert.equal((await call('nobody', 'GET', `/api/tts/audio/${payload.audioKey}`)).status, 401);
    assert.equal((await call('owner', 'GET', '/api/tts/audio/nope')).status, 404);

    // The name is only announced when the speaker changes.
    await call('ajax', 'POST', '/api/tts/speak', { text: 'second' });
    await settle();
    assert.equal(spoken.at(-1).text, 'second');
    await call('owner', 'POST', '/api/tts/speak', { text: 'my turn' });
    await settle();
    assert.equal(spoken.at(-1).text, 'Tristan says: my turn');
    io.take('tts:speak');

    // Skipped on purpose, without an error.
    for (const [who, body, reason] of [
      ['other', { text: 'hi' }, 'not_in_voice'],
      ['ajax', { text: '/clear 5' }, 'nothing_to_say'],
      ['ajax', { text: 'hi', channelId: '9' }, 'not_in_voice'],
    ]) {
      r = await call(who, 'POST', '/api/tts/speak', body);
      assert.deepEqual(r.body, { ok: true, spoken: false, reason });
    }
    assert.equal((await call('ajax', 'POST', '/api/tts/speak', {})).status, 400);
    assert.equal(io.take('tts:speak').length, 0);

    // Nothing is read from a channel with enhanced encryption.
    enhancedChannel = 7;
    assert.deepEqual((await call('ajax', 'POST', '/api/tts/speak', { text: 'secret' })).body, { ok: true, spoken: false, reason: 'enhanced_encryption' });
    enhancedChannel = null;

    // Long messages become ordered chunks; a full queue is refused.
    const long = Array.from({ length: 90 }, (_, i) => `word${i}`).join(' ');
    r = await call('ajax', 'POST', '/api/tts/speak', { text: long });
    assert.equal(r.body.spoken, true);
    assert.ok(r.body.chunks >= 3);
    await settle();
    events = io.take('tts:speak').filter((e) => e.to === 's-owner');
    assert.equal(events.length, r.body.chunks);
    assert.deepEqual(events.map((e) => e.payload.last), [...Array(events.length - 1).fill(false), true]);
    assert.ok(events.every((e, i) => i === 0 || e.payload.sequence > events[i - 1].payload.sequence));
    runtime.channelState(7).queued = 29;
    assert.equal((await call('ajax', 'POST', '/api/tts/speak', { text: long })).status, 429);
    runtime.channelState(7).queued = 0;

    // A failed clip tells only the sender.
    failNext = true;
    await call('ajax', 'POST', '/api/tts/speak', { text: 'this one breaks' });
    await settle();
    assert.equal(io.take('tts:speak').length, 0);
    assert.deepEqual(io.take('tts:notice').map((e) => e.to).sort(), ['s-ajax', 's-ajax-2']);

    // Per-person switch.
    r = await call('ajax', 'PATCH', '/api/tts/me', { speak: false });
    assert.equal(r.body.tts.me.speak, false);
    assert.deepEqual((await call('ajax', 'POST', '/api/tts/speak', { text: 'quiet' })).body, { ok: true, spoken: false, reason: 'speak_off' });
    await call('ajax', 'PATCH', '/api/tts/me', { speak: true });
    assert.equal((await call('ajax', 'PATCH', '/api/tts/me', { speak: 'yes' })).status, 400);

    // Owner settings.
    assert.equal((await call('ajax', 'PATCH', '/api/tts/settings', { enabled: false })).status, 403);
    assert.equal((await call('owner', 'PATCH', '/api/tts/settings', { maxChars: 5 })).status, 400);
    assert.equal((await call('owner', 'PATCH', '/api/tts/settings', { defaultVoice: 'en_GB-alan-medium' })).status, 400);
    r = await call('owner', 'PATCH', '/api/tts/settings', { announceNames: false, maxChars: 60, ignoredUserIds: [String(otherId)] });
    assert.equal(r.status, 200);
    assert.deepEqual(r.body.tts.ignoredUserIds, [String(otherId)]);
    presence.set(otherId, { channel: 7, sockets: ['s-other'] });
    assert.deepEqual((await call('other', 'POST', '/api/tts/speak', { text: 'hi' })).body, { ok: true, spoken: false, reason: 'muted' });
    assert.equal((await call('other', 'GET', '/api/tts')).body.tts.muted, true);
    await call('ajax', 'POST', '/api/tts/speak', { text: 'x'.repeat(300) });
    await settle();
    assert.equal(spoken.at(-1).text, 'x'.repeat(60));
    io.take('tts:speak');
    await call('owner', 'PATCH', '/api/tts/settings', { announceNames: true, maxChars: 1000, ignoredUserIds: [] });

    // Catalogue: listed for the owner only, bad entries dropped.
    assert.equal((await call('ajax', 'GET', '/api/tts/catalog')).status, 403);
    r = await call('owner', 'GET', '/api/tts/catalog');
    assert.deepEqual(r.body.voices.map((v) => v.key), ['en_GB-alan-medium', 'en_US-broken-low']);
    assert.deepEqual(r.body.voices[0], {
      key: 'en_GB-alan-medium', name: 'Alan', language: 'en_GB', languageName: 'English (Great Britain)',
      quality: 'medium', speakers: 1, sizeBytes: modelBytes.length, installed: false,
    });

    // Adding a voice downloads and checks it.
    assert.equal((await call('ajax', 'POST', '/api/tts/voices', { key: 'en_GB-alan-medium' })).status, 403);
    assert.equal((await call('owner', 'POST', '/api/tts/voices', { key: '../../etc/passwd' })).status, 400);
    assert.equal((await call('owner', 'POST', '/api/tts/voices', { key: 'en_US-nothere-low' })).status, 404);
    r = await call('owner', 'POST', '/api/tts/voices', { key: 'en_GB-alan-medium' });
    assert.equal(r.status, 200, JSON.stringify(r.body));
    await settle(() => runtime.installs.size === 0);
    r = await call('owner', 'GET', '/api/tts');
    assert.deepEqual(r.body.tts.voices.map((v) => v.key), ['en_GB-alan-medium', 'en_US-lessac-medium']);
    assert.ok(fs.readFileSync(path.join(runtime.voicesRoot, 'en_GB-alan-medium.onnx')).equals(modelBytes));
    assert.equal((await call('owner', 'POST', '/api/tts/voices', { key: 'en_GB-alan-medium' })).status, 409);
    assert.ok(fetched.every((url) => url.startsWith('https://voices.test/main/')));

    // A download that fails its checksum leaves nothing behind.
    await call('owner', 'POST', '/api/tts/voices', { key: 'en_US-broken-low' });
    await settle(() => runtime.installs.get('en_US-broken-low')?.state === 'failed');
    r = await call('owner', 'GET', '/api/tts');
    assert.equal(r.body.tts.installs[0].state, 'failed');
    assert.deepEqual(fs.readdirSync(runtime.voicesRoot).sort(), ['en_GB-alan-medium.onnx', 'en_GB-alan-medium.onnx.json']);
    assert.equal((await call('owner', 'DELETE', '/api/tts/voices/en_US-broken-low')).status, 200);
    assert.equal((await call('owner', 'GET', '/api/tts')).body.tts.installs.length, 0);

    // Members pick their own voice; it is used for their messages only.
    assert.equal((await call('ajax', 'PATCH', '/api/tts/me', { voiceKey: 'en_US-nothere-low' })).status, 400);
    r = await call('ajax', 'PATCH', '/api/tts/me', { voiceKey: 'en_GB-alan-medium' });
    assert.equal(r.body.tts.me.voiceKey, 'en_GB-alan-medium');
    assert.equal((await call('ajax', 'PATCH', '/api/tts/me', { speaker: 3 })).status, 400);
    await call('ajax', 'POST', '/api/tts/speak', { text: 'in my voice' });
    await call('owner', 'POST', '/api/tts/speak', { text: 'in the default' });
    await settle();
    assert.ok(spoken.at(-2).model.endsWith(path.join('tts', 'voices', 'en_GB-alan-medium.onnx')));
    assert.ok(spoken.at(-1).model.endsWith('en_US-lessac-medium.onnx'));

    // Previews.
    r = await call('ajax', 'POST', '/api/tts/preview', { voiceKey: 'en_GB-alan-medium' });
    assert.equal(r.status, 200);
    assert.equal((await call('ajax', 'GET', `/api/tts/audio/${r.body.audioKey}`)).status, 200);
    assert.ok(spoken.at(-1).text.startsWith('Hello!'));
    assert.equal((await call('ajax', 'POST', '/api/tts/preview', { voiceKey: 'nope' })).status, 404);

    // One voice for everyone.
    await call('owner', 'PATCH', '/api/tts/settings', { voiceChoice: false });
    assert.equal((await call('ajax', 'PATCH', '/api/tts/me', { voiceKey: 'en_US-lessac-medium' })).status, 403);
    await call('ajax', 'POST', '/api/tts/speak', { text: 'default now' });
    await settle();
    assert.ok(spoken.at(-1).model.endsWith('en_US-lessac-medium.onnx'));
    await call('owner', 'PATCH', '/api/tts/settings', { voiceChoice: true });

    // Switching a voice off hides it from members and falls back to the default.
    r = await call('owner', 'PATCH', '/api/tts/voices/en_GB-alan-medium', { enabled: false });
    assert.equal(r.status, 200);
    assert.deepEqual((await call('ajax', 'GET', '/api/tts')).body.tts.voices.map((v) => v.key), ['en_US-lessac-medium']);
    assert.equal((await call('ajax', 'POST', '/api/tts/preview', { voiceKey: 'en_GB-alan-medium' })).status, 404);
    assert.equal((await call('owner', 'POST', '/api/tts/preview', { voiceKey: 'en_GB-alan-medium' })).status, 200);
    await call('ajax', 'POST', '/api/tts/speak', { text: 'fallback' });
    await settle();
    assert.ok(spoken.at(-1).model.endsWith('en_US-lessac-medium.onnx'));
    assert.equal((await call('owner', 'PATCH', '/api/tts/voices/en_US-lessac-medium', { enabled: false })).status, 409);
    await call('owner', 'PATCH', '/api/tts/voices/en_GB-alan-medium', { enabled: true });

    // Changing the default, then removing voices.
    r = await call('owner', 'PATCH', '/api/tts/settings', { defaultVoice: 'en_GB-alan-medium' });
    assert.equal(r.body.tts.defaultVoice, 'en_GB-alan-medium');
    assert.equal((await call('owner', 'DELETE', '/api/tts/voices/en_US-lessac-medium')).status, 409);
    assert.equal((await call('ajax', 'DELETE', '/api/tts/voices/en_GB-alan-medium')).status, 403);
    r = await call('owner', 'DELETE', '/api/tts/voices/en_GB-alan-medium');
    assert.equal(r.status, 200);
    assert.equal(r.body.tts.defaultVoice, 'en_US-lessac-medium');
    assert.equal((await call('ajax', 'GET', '/api/tts')).body.tts.me.voiceKey, null);
    assert.deepEqual(fs.readdirSync(runtime.voicesRoot), []);

    // Stop clears the queue for that call; switching TTS off silences it.
    io.take('tts:speak');
    r = await call('ajax', 'POST', '/api/tts/stop');
    assert.equal(r.status, 200);
    assert.deepEqual(io.take('tts:stop').map((e) => e.to).sort(), ['s-ajax', 's-ajax-2', 's-other', 's-owner']);
    assert.equal((await call('other', 'POST', '/api/tts/stop')).status, 200);
    presence.delete(otherId);
    assert.equal((await call('other', 'POST', '/api/tts/stop')).status, 409);
    await call('owner', 'PATCH', '/api/tts/settings', { enabled: false });
    assert.deepEqual((await call('ajax', 'POST', '/api/tts/speak', { text: 'hi' })).body, { ok: true, spoken: false, reason: 'tts_off' });
    assert.equal((await call('ajax', 'GET', '/api/tts')).body.tts.ready, false);
    assert.equal((await call('ajax', 'POST', '/api/tts/preview', { voiceKey: 'en_US-lessac-medium' })).status, 403);

    // Nobody in the call any more: nothing is synthesized.
    await call('owner', 'PATCH', '/api/tts/settings', { enabled: true });
    const count = spoken.length;
    runtime.jobs.push({ channelId: 99, userId: ajaxId, words: 'nobody hears this', chosen: {}, messageId: 'm', index: 0, last: true });
    await runtime.work();
    assert.equal(spoken.length, count);
  } finally {
    server.close();
    db.close();
    delete process.env.YAPPA_TTS_BUILTIN_DIR;
    delete process.env.YAPPA_TTS_CATALOG_URL;
  }
}

(async () => {
  try {
    checkMigration();
    checkText();
    await checkWorkerProtocol();
    await checkFlow();
    console.log('TTS integration checks passed.');
  } finally {
    fs.rmSync(testDir, { recursive: true, force: true });
  }
})().catch((error) => {
  console.error(error);
  process.exit(1);
});
