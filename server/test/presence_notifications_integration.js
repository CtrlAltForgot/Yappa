const assert = require('assert');
const crypto = require('crypto');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawn } = require('child_process');

const nacl = require('tweetnacl');
const WebSocket = require('ws');

const {
  effectivePresence,
  parseNotificationPreference,
  parsePresenceStatus,
} = require('../src/presence-notifications');

const port = 4241;
const baseUrl = `http://127.0.0.1:${port}`;
const testDir = fs.mkdtempSync(path.join(os.tmpdir(), 'yappa-presence-test-'));
const dbPath = path.join(testDir, 'test.db');
const password = 'strong-passphrase';

function checkParsing() {
  assert.deepEqual(parsePresenceStatus(' DND '), { ok: true, value: 'dnd' });
  assert.equal(parsePresenceStatus('busy').ok, false);
  assert.equal(parsePresenceStatus(3).ok, false);
  assert.equal(effectivePresence({ chosen: null, connected: true, allIdle: false }), 'online');
  assert.equal(effectivePresence({ chosen: 'online', connected: true, allIdle: true }), 'away');
  assert.equal(effectivePresence({ chosen: 'dnd', connected: true, allIdle: true }), 'dnd');
  assert.equal(effectivePresence({ chosen: 'invisible', connected: true, allIdle: false }), 'offline');
  assert.equal(effectivePresence({ chosen: 'away', connected: false, allIdle: false }), 'offline');
  assert.deepEqual(parseNotificationPreference({ mode: 'mute', durationMinutes: 60 }), {
    ok: true,
    value: { channelId: null, mode: 'mute', durationMinutes: 60 },
  });
  assert.deepEqual(parseNotificationPreference({ channelId: '4', mode: 'persistent' }).value, {
    channelId: 4,
    mode: 'persistent',
    durationMinutes: null,
  });
  assert.equal(parseNotificationPreference({ mode: 'loud' }).ok, false);
  assert.equal(parseNotificationPreference({ mode: 'mute', durationMinutes: 5 }).ok, false);
  assert.equal(parseNotificationPreference({ channelId: 'x', mode: null }).ok, false);
}

function checkMigration() {
  const { createDb, CURRENT_SCHEMA_VERSION } = require('../src/db');
  const migrationPath = path.join(testDir, 'migration.db');
  const defaults = { serverName: 'Migration test', serverDescription: '21 to 22' };
  let db = createDb(migrationPath, defaults);
  db.prepare(
    `INSERT INTO users (username, username_normalized, password_hash, created_at, display_name)
     VALUES ('keeper', 'keeper', 'x', '2026-12-01T00:00:00.000Z', 'Keeper')`,
  ).run();
  db.exec(`
    ALTER TABLE users DROP COLUMN presence_status;
    DROP TABLE notification_preferences;
    DELETE FROM schema_migrations WHERE version >= 22;
    INSERT OR IGNORE INTO schema_migrations (version, applied_at)
    VALUES (21, '2026-12-14T00:00:00.000Z');
  `);
  db.close();

  db = createDb(migrationPath, defaults);
  try {
    assert.ok(CURRENT_SCHEMA_VERSION >= 22);
    assert.equal(
      db.prepare('SELECT MAX(version) AS value FROM schema_migrations').get().value,
      CURRENT_SCHEMA_VERSION,
    );
    const keeper = db
      .prepare("SELECT display_name, presence_status FROM users WHERE username = 'keeper'")
      .get();
    assert.equal(keeper.display_name, 'Keeper');
    assert.equal(keeper.presence_status, null);
    assert.equal(
      db.prepare('SELECT COUNT(*) AS value FROM notification_preferences').get().value,
      0,
    );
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
      deviceName: 'Presence integration test',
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
    preferences: [],
    hello: null,
    closed: false,
    close: () => socket.close(),
    emit: (...values) => socket.send(`42${JSON.stringify(values)}`),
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
        if (values[0] === 'server:hello') state.hello = values[1];
        if (values[0] === 'me:preferences') state.preferences.push(values[1]);
      }
    });
    socket.on('error', reject);
  });
  return state;
}

function settle(ms = 200) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

function presenceOf(watcher, userId) {
  const latest = watcher.presence.at(-1);
  assert.ok(latest, 'a presence update');
  return latest.members.find((item) => item.id === userId);
}

async function run() {
  checkParsing();
  checkMigration();
  await waitForServer();

  const owner = identity('presenceowner');
  const member = identity('presencemember');
  await signIn(owner);
  await signIn(member);

  const watcher = await listen(owner.token);
  const memberDevice = await listen(member.token);
  const memberLaptop = await listen(member.token);
  try {
    await settle();
    assert.equal(memberDevice.hello.me.presenceStatus, 'online');
    assert.deepEqual(memberDevice.hello.me.notificationPreferences, []);
    assert.equal(presenceOf(watcher, member.userId).presence, 'online');

    // Away only once every device of theirs is idle.
    memberDevice.emit('presence:idle', { idle: true });
    await settle();
    assert.equal(presenceOf(watcher, member.userId).presence, 'online');
    memberLaptop.emit('presence:idle', { idle: true });
    await settle();
    assert.equal(presenceOf(watcher, member.userId).presence, 'away');
    assert.equal(presenceOf(watcher, member.userId).isOnline, true);
    memberLaptop.emit('presence:idle', { idle: false });
    await settle();
    assert.equal(presenceOf(watcher, member.userId).presence, 'online');

    // A chosen status reaches everyone, and the member's other devices.
    assert.equal((await call(member, 'PUT', '/api/users/me/status', { status: 'busy' })).status, 400);
    assert.equal((await call(null, 'PUT', '/api/users/me/status', { status: 'dnd' })).status, 401);
    const dnd = await call(member, 'PUT', '/api/users/me/status', { status: 'dnd' });
    assert.equal(dnd.status, 200, JSON.stringify(dnd.json));
    assert.equal(dnd.json.presenceStatus, 'dnd');
    await settle();
    assert.equal(presenceOf(watcher, member.userId).presence, 'dnd');
    assert.equal(memberLaptop.preferences.at(-1).presenceStatus, 'dnd');

    // Invisible: connected, but others see them offline.
    await call(member, 'PUT', '/api/users/me/status', { status: 'invisible' });
    await settle();
    const hidden = presenceOf(watcher, member.userId);
    assert.equal(hidden.presence, 'offline');
    assert.equal(hidden.isOnline, false);
    assert.equal(hidden.status, 'offline');

    // The status is kept for the next sign-in.
    memberLaptop.close();
    await settle();
    const again = await listen(member.token);
    await settle();
    assert.equal(again.hello.me.presenceStatus, 'invisible');
    again.close();
    await call(member, 'PUT', '/api/users/me/status', { status: 'online' });

    // Notification settings for the server and one channel.
    const channelId = memberDevice.hello.channels.find((item) => item.type === 'text').id;
    const bad = await call(member, 'PUT', '/api/users/me/notifications', {
      mode: 'mute',
      durationMinutes: 30,
    });
    assert.equal(bad.status, 400);
    assert.equal(
      (await call(member, 'PUT', '/api/users/me/notifications', {
        channelId: 999999,
        mode: 'mute',
      })).status,
      404,
    );
    const muted = await call(member, 'PUT', '/api/users/me/notifications', {
      mode: 'mute',
      durationMinutes: 60,
    });
    assert.equal(muted.status, 200, JSON.stringify(muted.json));
    const serverMute = muted.json.notificationPreferences.find((item) => item.scope === 'server');
    assert.equal(serverMute.mode, 'mute');
    const until = Date.parse(serverMute.until);
    assert.ok(until > Date.now() + 59 * 60000 && until < Date.now() + 61 * 60000);

    const persistent = await call(member, 'PUT', '/api/users/me/notifications', {
      channelId,
      mode: 'persistent',
      durationMinutes: null,
    });
    assert.equal(persistent.status, 200);
    const channelSetting = persistent.json.notificationPreferences.find(
      (item) => item.scope === 'channel',
    );
    assert.deepEqual(channelSetting, {
      scope: 'channel',
      channelId: String(channelId),
      mode: 'persistent',
      until: null,
    });
    await settle();
    assert.equal(memberDevice.preferences.at(-1).notificationPreferences.length, 2);

    // Settings are private to each member.
    const ownerView = await call(owner, 'GET', '/api/users/me/notifications');
    assert.deepEqual(ownerView.json.notificationPreferences, []);

    // Changing a channel from persistent to muted replaces it; null clears.
    const switched = await call(member, 'PUT', '/api/users/me/notifications', {
      channelId,
      mode: 'mute',
      durationMinutes: 1440,
    });
    assert.equal(
      switched.json.notificationPreferences.find((item) => item.scope === 'channel').mode,
      'mute',
    );
    const cleared = await call(member, 'PUT', '/api/users/me/notifications', {
      mode: null,
    });
    assert.deepEqual(
      cleared.json.notificationPreferences.map((item) => item.scope),
      ['channel'],
    );

    // Deleting the channel removes its settings.
    const created = await call(owner, 'POST', '/api/admin/channels', { name: 'doomed', type: 'text' });
    assert.ok(created.status === 200 || created.status === 201, JSON.stringify(created.json));
    const doomedId = created.json.channel.id;
    await call(member, 'PUT', '/api/users/me/notifications', {
      channelId: doomedId,
      mode: 'mute',
    });
    const removed = await call(owner, 'DELETE', `/api/admin/channels/${doomedId}`);
    assert.ok(removed.status === 200 || removed.status === 204, JSON.stringify(removed.json));
    const after = await call(member, 'GET', '/api/users/me/notifications');
    assert.ok(
      !after.json.notificationPreferences.some((item) => item.channelId === String(doomedId)),
    );
  } finally {
    watcher.close();
    memberDevice.close();
    memberLaptop.close();
  }
}

run()
  .then(() => {
    console.log('Presence and notification settings integration test passed.');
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
