const assert = require('assert');
const crypto = require('crypto');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawn } = require('child_process');

const nacl = require('tweetnacl');
const WebSocket = require('ws');

const {
  PROFILE_FONT_IDS,
  parseProfileFont,
  storedProfileFont,
} = require('../src/profile-fonts');

const port = 4187;
const baseUrl = `http://127.0.0.1:${port}`;
const testDir = fs.mkdtempSync(path.join(os.tmpdir(), 'yappa-profile-font-test-'));
const dbPath = path.join(testDir, 'test.db');
const password = 'strong-passphrase';

function checkParsing() {
  assert.ok(PROFILE_FONT_IDS.includes('inter'));
  assert.deepEqual(parseProfileFont(null), { ok: true, value: null });
  assert.deepEqual(parseProfileFont(''), { ok: true, value: null });
  assert.deepEqual(parseProfileFont(' Lora '), { ok: true, value: 'lora' });
  assert.equal(parseProfileFont('Comic Sans').ok, false);
  assert.equal(parseProfileFont(12).ok, false);
  assert.equal(parseProfileFont({}).ok, false);
  assert.equal(storedProfileFont('removed-font'), null);
  assert.equal(storedProfileFont('caveat'), 'caveat');
}

function checkMigration() {
  const { createDb, CURRENT_SCHEMA_VERSION } = require('../src/db');
  const migrationPath = path.join(testDir, 'migration.db');
  const defaults = { serverName: 'Migration test', serverDescription: '12 to 13' };
  let db = createDb(migrationPath, defaults);
  db.prepare(
    `INSERT INTO users (username, username_normalized, password_hash, created_at, display_name)
     VALUES ('keeper', 'keeper', 'x', '2026-12-01T00:00:00.000Z', 'Keeper')`,
  ).run();
  db.exec(`
    ALTER TABLE users DROP COLUMN name_font;
    ALTER TABLE users DROP COLUMN message_font;
    DELETE FROM schema_migrations WHERE version >= 13;
    INSERT OR IGNORE INTO schema_migrations (version, applied_at)
    VALUES (12, '2026-12-09T00:00:00.000Z');
  `);
  db.close();

  db = createDb(migrationPath, defaults);
  try {
    assert.ok(CURRENT_SCHEMA_VERSION >= 13);
    assert.equal(
      db.prepare('SELECT MAX(version) AS value FROM schema_migrations').get().value,
      CURRENT_SCHEMA_VERSION,
    );
    const keeper = db
      .prepare("SELECT display_name, name_font, message_font FROM users WHERE username = 'keeper'")
      .get();
    assert.equal(keeper.display_name, 'Keeper');
    assert.equal(keeper.name_font, null);
    assert.equal(keeper.message_font, null);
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
      deviceName: 'Profile font integration test',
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
    presence: [],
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
        if (values[0] === 'presence:update') state.presence.push(values[1]);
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
  checkParsing();
  checkMigration();
  await waitForServer();

  const owner = identity('fontowner');
  const member = identity('fontmember');
  await signIn(owner);
  const memberSession = await signIn(member);
  assert.equal(memberSession.user.nameFont, null);
  assert.equal(memberSession.user.messageFont, null);

  const watcher = await listen(owner.token);
  try {
    // Only known fonts are accepted.
    const bad = await call(member, 'PATCH', '/api/users/me', { nameFont: 'Comic Sans' });
    assert.equal(bad.status, 400);
    assert.equal(bad.json.error.code, 'invalid_name_font');
    const badType = await call(member, 'PATCH', '/api/users/me', { messageFont: 5 });
    assert.equal(badType.status, 400);
    assert.equal(badType.json.error.code, 'invalid_message_font');
    assert.equal((await call(null, 'PATCH', '/api/users/me', { nameFont: 'lora' })).status, 401);

    // Setting fonts alone is a valid profile change and leaves the rest.
    const set = await call(member, 'PATCH', '/api/users/me', {
      nameFont: 'Pacifico',
      messageFont: 'lora',
    });
    assert.equal(set.status, 200, JSON.stringify(set.json));
    assert.equal(set.json.user.nameFont, 'pacifico');
    assert.equal(set.json.user.messageFont, 'lora');
    assert.equal(set.json.user.username, 'fontmember');

    // Everyone sees it right away and after a refresh.
    await settle();
    const latest = watcher.presence.at(-1);
    assert.ok(latest, 'presence update after the font change');
    const seen = latest.members.find((item) => item.id === member.userId);
    assert.equal(seen.nameFont, 'pacifico');
    assert.equal(seen.messageFont, 'lora');
    const listed = await call(owner, 'GET', '/api/members');
    assert.equal(listed.status, 200);
    const listedMember = listed.json.members.find((item) => item.id === member.userId);
    assert.equal(listedMember.nameFont, 'pacifico');

    // A display name change keeps the fonts; null clears one of them.
    const renamed = await call(member, 'PATCH', '/api/users/me', { displayName: 'Font Fan' });
    assert.equal(renamed.json.user.nameFont, 'pacifico');
    const cleared = await call(member, 'PATCH', '/api/users/me', { nameFont: null });
    assert.equal(cleared.status, 200);
    assert.equal(cleared.json.user.nameFont, null);
    assert.equal(cleared.json.user.messageFont, 'lora');
    assert.equal(cleared.json.user.name, 'Font Fan');

    // The server's own font (branding.font): owner only, bundled ids only.
    const before = await call(member, 'GET', '/api/server');
    assert.equal(before.json.server.branding.font, null);
    assert.equal(
      (await call(member, 'PATCH', '/api/admin/server', { branding: { font: 'unifraktur' } })).status,
      403,
    );
    const badBrand = await call(owner, 'PATCH', '/api/admin/server', {
      branding: { font: 'Comic Sans' },
    });
    assert.equal(badBrand.status, 400);
    assert.equal(badBrand.json.error.code, 'invalid_branding_font');
    const branded = await call(owner, 'PATCH', '/api/admin/server', {
      branding: { font: 'Unifraktur' },
    });
    assert.equal(branded.status, 200);
    assert.equal(branded.json.server.branding.font, 'unifraktur');
    // An older client saves branding without the key: the font stays.
    const older = await call(owner, 'PATCH', '/api/admin/server', {
      branding: { accentColor: '#112233' },
    });
    assert.equal(older.json.server.branding.font, 'unifraktur');
    assert.equal((await call(member, 'GET', '/api/server')).json.server.branding.font, 'unifraktur');
    const unbranded = await call(owner, 'PATCH', '/api/admin/server', {
      branding: { font: null },
    });
    assert.equal(unbranded.json.server.branding.font, null);
    // Server-name-only faces are not profile fonts.
    assert.equal(
      (await call(member, 'PATCH', '/api/users/me', { nameFont: 'unifraktur' })).status,
      400,
    );
    assert.equal(
      (await call(owner, 'PATCH', '/api/admin/server', { branding: { font: 'lora' } })).json
        .server.branding.font,
      'lora',
    );
  } finally {
    watcher.close();
  }
}

run()
  .then(() => {
    console.log('Profile font integration test passed.');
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
