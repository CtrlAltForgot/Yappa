const assert = require('assert');
const crypto = require('crypto');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawn } = require('child_process');

const nacl = require('tweetnacl');
const WebSocket = require('ws');

const port = 4211;
const baseUrl = `http://127.0.0.1:${port}`;
const testDir = fs.mkdtempSync(path.join(os.tmpdir(), 'yappa-display-name-test-'));
const dbPath = path.join(testDir, 'test.db');
const password = 'strong-passphrase';

function checkMigration() {
  const { createDb, CURRENT_SCHEMA_VERSION } = require('../src/db');
  const migrationPath = path.join(testDir, 'migration.db');
  const defaults = { serverName: 'Migration test', serverDescription: '13 to 14' };
  let db = createDb(migrationPath, defaults);
  db.exec(`
    UPDATE server_settings SET attachment_retention_days = 0;
    ALTER TABLE server_settings DROP COLUMN display_name_min_length;
    DELETE FROM schema_migrations WHERE version >= 14;
    INSERT OR IGNORE INTO schema_migrations (version, applied_at)
    VALUES (13, '2026-12-09T00:00:00.000Z');
  `);
  db.close();

  db = createDb(migrationPath, defaults);
  try {
    assert.ok(CURRENT_SCHEMA_VERSION >= 14);
    assert.equal(
      db.prepare('SELECT MAX(version) AS value FROM schema_migrations').get().value,
      CURRENT_SCHEMA_VERSION,
    );
    const row = db.prepare('SELECT display_name_min_length FROM server_settings WHERE id = 1').get();
    assert.equal(row.display_name_min_length, 2);
  } finally {
    db.close();
  }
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
      deviceName: 'Display name rule integration test',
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
  checkMigration();
  await waitForServer();

  const owner = identity('nameowner');
  const member = identity('namemember');
  await signIn(owner);
  await signIn(member);

  // Default rule: 2 to 32, visible to everyone (public server info).
  const publicServer = await call(null, 'GET', '/api/server');
  assert.equal(publicServer.json.server.displayNameMinLength, 2);
  assert.equal(publicServer.json.server.displayNameMaxLength, 32);
  const tooShort = await call(member, 'PATCH', '/api/users/me', { displayName: 'b' });
  assert.equal(tooShort.status, 400);
  assert.equal(tooShort.json.error.code, 'invalid_display_name');
  assert.equal(tooShort.json.error.message, 'Display name must be 2-32 characters.');
  assert.equal(tooShort.json.error.minLength, 2);

  // Only the owner can change it, and only to 1-32 whole numbers.
  const denied = await call(member, 'PATCH', '/api/server/settings', { displayNameMinLength: 1 });
  assert.equal(denied.status, 403);
  for (const bad of [0, 33, 1.5, '1', null, -1]) {
    const response = await call(owner, 'PATCH', '/api/server/settings', {
      displayNameMinLength: bad,
    });
    assert.equal(response.status, 400, `rejects ${JSON.stringify(bad)}`);
    assert.equal(response.json.error.code, 'invalid_display_name_min_length');
  }

  const watcher = await listen(member.token);
  try {
    const set = await call(owner, 'PATCH', '/api/server/settings', { displayNameMinLength: 1 });
    assert.equal(set.status, 200, JSON.stringify(set.json));
    assert.equal(set.json.settings.displayNameMinLength, 1);
    await settle();
    const update = watcher.serverUpdates.at(-1);
    assert.ok(update, 'members hear about the new rule');
    assert.equal(update.server.displayNameMinLength, 1);
  } finally {
    watcher.close();
  }

  // Other settings changes keep the rule.
  const other = await call(owner, 'PATCH', '/api/server/settings', {
    inlineMediaPreviewsEnabled: false,
  });
  assert.equal(other.json.settings.displayNameMinLength, 1);

  const single = await call(member, 'PATCH', '/api/users/me', { displayName: ' b ' });
  assert.equal(single.status, 200, JSON.stringify(single.json));
  assert.equal(single.json.user.name, 'b');
  // One emoji is one character.
  const emoji = await call(member, 'PATCH', '/api/users/me', { displayName: '\u{1F600}' });
  assert.equal(emoji.status, 200, JSON.stringify(emoji.json));
  const blank = await call(member, 'PATCH', '/api/users/me', { displayName: '   ' });
  assert.equal(blank.status, 400);
  const long = await call(member, 'PATCH', '/api/users/me', { displayName: 'x'.repeat(33) });
  assert.equal(long.status, 400);
  assert.equal(long.json.error.message, 'Display name must be 1-32 characters.');

  // Raising the minimum leaves existing names alone but applies to new ones.
  await call(owner, 'PATCH', '/api/server/settings', { displayNameMinLength: 4 });
  const members = await call(owner, 'GET', '/api/members');
  assert.equal(members.json.members.find((item) => item.id === member.userId).name, '\u{1F600}');
  const threeChars = await call(member, 'PATCH', '/api/users/me', { displayName: 'abc' });
  assert.equal(threeChars.status, 400);
  assert.equal(threeChars.json.error.message, 'Display name must be 4-32 characters.');
  assert.equal((await call(null, 'GET', '/api/server')).json.server.displayNameMinLength, 4);
}

run()
  .then(() => {
    console.log('Display name rule integration test passed.');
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
