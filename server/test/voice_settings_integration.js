const assert = require('assert');
const crypto = require('crypto');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawn } = require('child_process');

const nacl = require('tweetnacl');
const WebSocket = require('ws');

const port = 4217;
const baseUrl = `http://127.0.0.1:${port}`;
const testDir = fs.mkdtempSync(path.join(os.tmpdir(), 'yappa-voice-settings-test-'));
const dbPath = path.join(testDir, 'test.db');
const password = 'strong-passphrase';

function checkMigration() {
  const { createDb, CURRENT_SCHEMA_VERSION } = require('../src/db');
  const migrationPath = path.join(testDir, 'migration.db');
  const defaults = { serverName: 'Migration test', serverDescription: '15 to 16' };
  let db = createDb(migrationPath, defaults);
  db.exec(`
    ALTER TABLE channels DROP COLUMN voice_settings;
    DELETE FROM schema_migrations WHERE version >= 16;
    INSERT OR IGNORE INTO schema_migrations (version, applied_at)
    VALUES (15, '2026-12-09T00:00:00.000Z');
  `);
  db.close();

  db = createDb(migrationPath, defaults);
  try {
    assert.ok(CURRENT_SCHEMA_VERSION >= 16);
    assert.equal(
      db.prepare('SELECT MAX(version) AS value FROM schema_migrations').get().value,
      CURRENT_SCHEMA_VERSION,
    );
    const rows = db.prepare('SELECT voice_settings FROM channels').all();
    assert.ok(rows.length > 0);
    assert.ok(rows.every((row) => row.voice_settings === null));
  } finally {
    db.close();
  }
}

function checkModule() {
  const {
    DEFAULT_VOICE_SETTINGS,
    parseVoiceSettingsPatch,
    serializeVoiceSettingsForStorage,
    storedVoiceSettings,
  } = require('../src/voice-settings');
  assert.deepEqual(storedVoiceSettings(null), { ...DEFAULT_VOICE_SETTINGS });
  assert.deepEqual(storedVoiceSettings('not json'), { ...DEFAULT_VOICE_SETTINGS });
  // Bad or unknown stored values fall back one by one.
  assert.deepEqual(
    storedVoiceSettings('{"audioBitrateKbps":9000,"userLimit":4,"future":1}'),
    { ...DEFAULT_VOICE_SETTINGS, userLimit: 4 },
  );
  assert.equal(serializeVoiceSettingsForStorage({ ...DEFAULT_VOICE_SETTINGS }), null);
  const patched = parseVoiceSettingsPatch({ audioDtx: true }, { ...DEFAULT_VOICE_SETTINGS });
  assert.equal(patched.ok, true);
  assert.equal(JSON.parse(serializeVoiceSettingsForStorage(patched.value)).audioDtx, true);
}

function identity(username) {
  const mediaKeyPair = crypto.generateKeyPairSync('x25519');
  return {
    username,
    keyPair: nacl.sign.keyPair(),
    mediaPublicKey: mediaKeyPair.publicKey.export({ format: 'jwk' }).x,
    mediaDeviceId: `device_${crypto.randomBytes(18).toString('base64url')}`,
    token: null,
    userId: null,
  };
}

const server = spawn(process.execPath, ['src/server.js'], {
  cwd: path.resolve(__dirname, '..'),
  env: {
    ...process.env,
    PORT: String(port),
    DB_PATH: dbPath,
    AUTH_RATE_LIMIT_MAX: '100',
    CHALLENGE_RATE_LIMIT_MAX: '100',
    CONTENT_MUTATION_RATE_LIMIT_MAX: '1000',
    ACCOUNT_MUTATION_RATE_LIMIT_MAX: '500',
    CORS_ORIGIN: '',
  },
  stdio: ['ignore', 'ignore', 'pipe'],
});
let serverErrors = '';
server.stderr.on('data', (chunk) => {
  serverErrors += chunk.toString();
});

async function waitForServer() {
  for (let attempt = 0; attempt < 50; attempt += 1) {
    try {
      const response = await fetch(`${baseUrl}/health`);
      if (response.ok) return;
    } catch (_) {
      // The disposable server is still starting.
    }
    await new Promise((resolve) => setTimeout(resolve, 100));
  }
  throw new Error(`Disposable server did not start.\n${serverErrors}`);
}

async function signIn(who) {
  const challengeResponse = await fetch(`${baseUrl}/api/auth/yuid/challenge`);
  const challenge = (await challengeResponse.json()).challenge;
  const sign = (text) =>
    Buffer.from(
      nacl.sign.detached(
        new Uint8Array(Buffer.from(text, 'utf8')),
        who.keyPair.secretKey,
      ),
    ).toString('base64url');
  const response = await fetch(`${baseUrl}/api/auth/session`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({
      username: who.username,
      password,
      yuidPublicKey: Buffer.from(who.keyPair.publicKey).toString('base64url'),
      yuidSignature: sign(
        `yappa-auth-v1|${challenge.serverId}|${who.username}|${challenge.nonce}`,
      ),
      yuidNonce: challenge.nonce,
      mediaDeviceId: who.mediaDeviceId,
      mediaPublicKey: who.mediaPublicKey,
      mediaDeviceSignature: sign(
        `yappa-media-device-v1|${challenge.serverId}|${who.username}|` +
          `${challenge.nonce}|${who.mediaPublicKey}|${who.mediaDeviceId}`,
      ),
      deviceName: 'Voice settings integration test',
    }),
  });
  assert.equal(response.status, 201);
  const json = await response.json();
  who.token = json.token;
  who.userId = json.user.id;
  return json;
}

async function call(who, method, route, body) {
  const headers = {};
  if (who?.token) headers.Authorization = `Bearer ${who.token}`;
  if (body !== undefined) headers['Content-Type'] = 'application/json';
  const response = await fetch(`${baseUrl}${route}`, {
    method,
    headers,
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  let json = {};
  try {
    json = await response.json();
  } catch (_) {
    // Some error responses have no JSON body.
  }
  return { status: response.status, json };
}

async function listen(token) {
  const socket = new WebSocket(
    `ws://127.0.0.1:${port}/socket.io/?EIO=4&transport=websocket`,
  );
  const state = {
    events: [],
    ended: [],
    serverUpdates: [],
    closed: false,
    close: () => socket.close(),
    acks: new Map(),
    nextAck: 1,
    emit(event, payload) {
      const id = state.nextAck++;
      return new Promise((resolve, reject) => {
        const timer = setTimeout(() => reject(new Error(`No ack for ${event}.`)), 2500);
        state.acks.set(id, (value) => {
          clearTimeout(timer);
          resolve(value);
        });
        socket.send(`42${id}${JSON.stringify([event, payload])}`);
      });
    },
  };
  socket.on('close', () => {
    state.closed = true;
  });
  await new Promise((resolve, reject) => {
    const timer = setTimeout(
      () => reject(new Error('Realtime connection timed out.')),
      2500,
    );
    socket.on('message', (data) => {
      const packet = data.toString();
      if (packet === '2') {
        socket.send('3');
      } else if (packet.startsWith('0')) {
        socket.send(`40${JSON.stringify({ token })}`);
      } else if (packet.startsWith('40')) {
        clearTimeout(timer);
        resolve();
      } else if (packet.startsWith('44')) {
        clearTimeout(timer);
        reject(new Error(`Realtime authentication failed: ${packet}`));
      } else if (packet.startsWith('43')) {
        const match = /^43(\d+)(.*)$/s.exec(packet);
        const resolveAck = match && state.acks.get(Number(match[1]));
        if (resolveAck) resolveAck(JSON.parse(match[2])[0]);
      } else if (packet.startsWith('42')) {
        const values = JSON.parse(packet.slice(2));
        if (values[0] === 'server:update') state.serverUpdates.push(values[1]);
      }
    });
    socket.on('error', reject);
  });
  return state;
}

function settle(ms = 200) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

async function run() {
  checkModule();
  checkMigration();
  await waitForServer();

  const owner = identity('voiceowner');
  const first = identity('voicefirst');
  const second = identity('voicesecond');
  await signIn(owner);
  await signIn(first);
  await signIn(second);

  const defaults = {
    audioBitrateKbps: 96,
    audioDtx: false,
    cameraQuality: '720p',
    screenShareMaxQuality: 'high1440p60',
    userLimit: 0,
  };

  // Every voice deck reports complete settings; text channels report none.
  const listed = await call(first, 'GET', '/api/channels');
  const voice = listed.json.channels.find((item) => item.type === 'voice');
  const text = listed.json.channels.find((item) => item.type === 'text');
  assert.ok(voice && text);
  assert.deepEqual(voice.voiceSettings, defaults);
  assert.equal(text.voiceSettings, undefined);

  const route = `/api/admin/channels/${voice.id}`;
  const denied = await call(first, 'PATCH', route, { voiceSettings: { userLimit: 1 } });
  assert.equal(denied.status, 403);

  for (const bad of [
    null,
    [],
    'high',
    { audioBitrateKbps: 15 },
    { audioBitrateKbps: 257 },
    { audioBitrateKbps: 64.5 },
    { audioBitrateKbps: '64' },
    { audioDtx: 1 },
    { cameraQuality: '4k' },
    { screenShareMaxQuality: 'ultra' },
    { userLimit: -1 },
    { userLimit: 100 },
    { stereo: true },
  ]) {
    const response = await call(owner, 'PATCH', route, { voiceSettings: bad });
    assert.equal(response.status, 400, `rejects ${JSON.stringify(bad)}`);
    assert.equal(response.json.error.code, 'invalid_voice_settings');
  }
  const onText = await call(owner, 'PATCH', `/api/admin/channels/${text.id}`, {
    voiceSettings: { userLimit: 1 },
  });
  assert.equal(onText.status, 400);
  assert.equal(onText.json.error.code, 'invalid_voice_settings');

  const firstSocket = await listen(first.token);
  const secondSocket = await listen(second.token);
  const ownerSocket = await listen(owner.token);
  try {
    // A partial update keeps the other settings and reaches everyone.
    const set = await call(owner, 'PATCH', route, {
      voiceSettings: { audioBitrateKbps: 64, userLimit: 1 },
    });
    assert.equal(set.status, 200, JSON.stringify(set.json));
    const expected = { ...defaults, audioBitrateKbps: 64, userLimit: 1 };
    assert.deepEqual(set.json.channel.voiceSettings, expected);
    await settle();
    const update = firstSocket.serverUpdates.at(-1);
    assert.ok(update, 'members hear about the new settings');
    assert.deepEqual(
      update.channels.find((item) => item.id === voice.id).voiceSettings,
      expected,
    );

    // Renaming alone leaves the settings in place.
    const renamed = await call(owner, 'PATCH', route, { name: 'Quality Deck' });
    assert.equal(renamed.status, 200, JSON.stringify(renamed.json));
    assert.deepEqual(renamed.json.channel.voiceSettings, expected);

    // Member limit of 1: the first person fits, the second does not, a
    // rejoin by the first is fine, and the owner always gets in.
    const joined = await firstSocket.emit('voice:join', { channelId: voice.id });
    assert.equal(joined.ok, true, JSON.stringify(joined));
    const full = await secondSocket.emit('voice:join', { channelId: voice.id });
    assert.equal(full.ok, false);
    assert.equal(full.error.code, 'voice_channel_full');
    const rejoin = await firstSocket.emit('voice:join', { channelId: voice.id });
    assert.equal(rejoin.ok, true, JSON.stringify(rejoin));
    const ownerJoin = await ownerSocket.emit('voice:join', { channelId: voice.id });
    assert.equal(ownerJoin.ok, true, JSON.stringify(ownerJoin));

    // Back to defaults stores nothing and lifts the limit.
    const reset = await call(owner, 'PATCH', route, { voiceSettings: defaults });
    assert.deepEqual(reset.json.channel.voiceSettings, defaults);
    const open = await secondSocket.emit('voice:join', { channelId: voice.id });
    assert.equal(open.ok, true, JSON.stringify(open));
  } finally {
    firstSocket.close();
    secondSocket.close();
    ownerSocket.close();
  }
}

run()
  .then(() => {
    console.log('Voice settings integration test passed.');
  })
  .catch((error) => {
    console.error(error);
    console.error(serverErrors);
    process.exitCode = 1;
  })
  .finally(() => {
    server.kill();
    fs.rmSync(testDir, { recursive: true, force: true });
  });
