const assert = require('assert');
const crypto = require('crypto');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawn } = require('child_process');

const Database = require('better-sqlite3');
const nacl = require('tweetnacl');
const WebSocket = require('ws');

const { parseClearRequest } = require('../src/moderation');

const port = 4184;
const baseUrl = `http://127.0.0.1:${port}`;
const testDir = fs.mkdtempSync(
  path.join(os.tmpdir(), 'yappa-moderation-test-'),
);
const dbPath = path.join(testDir, 'test.db');
const password = 'strong-passphrase';

function checkClearParsing() {
  assert.deepEqual(parseClearRequest({ count: 50 }).selection, {
    count: 50,
    since: null,
    userId: null,
  });
  assert.deepEqual(parseClearRequest({ all: true, userId: '7' }).selection, {
    count: null,
    since: null,
    userId: 7,
  });
  assert.equal(
    parseClearRequest({ since: '2026-12-09T06:00:00Z' }).selection.since,
    '2026-12-09T06:00:00.000Z',
  );
  for (const bad of [
    {},
    { count: 0 },
    { count: 1001 },
    { count: 2.5 },
    { count: '50' },
    { count: 5, all: true },
    { count: 5, since: '2026-12-09T06:00:00Z' },
    { since: 'yesterday' },
    { since: 12 },
    { all: false },
    { all: 'yes' },
  ]) {
    assert.ok(parseClearRequest(bad).error, JSON.stringify(bad));
  }
  assert.equal(parseClearRequest({ all: true, userId: 'x' }).status, 404);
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
      deviceName: 'Moderation integration test',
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
        if (values[0] === 'message:bulk-delete') state.events.push(values[1]);
        if (values[0] === 'session:ended') state.ended.push(values[1]);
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
  checkClearParsing();
  checkKickMigration();
  await waitForServer();

  const owner = identity('modowner');
  const member = identity('modmember');
  const ownerSession = await signIn(owner);
  await signIn(member);
  const general = ownerSession.channels.find((item) => item.name === 'general');
  const ideas = ownerSession.channels.find((item) => item.name === 'ideas');
  const voice = ownerSession.channels.find((item) => item.type === 'voice');
  assert.equal(general.encryptionMode, 'legacy');

  const clearRoute = `/api/channels/${general.id}/messages/clear`;
  const messagesRoute = `/api/channels/${general.id}/messages`;
  async function post(who, content, channel = general) {
    const response = await call(
      who,
      'POST',
      `/api/channels/${channel.id}/messages`,
      { content },
    );
    assert.equal(response.status, 201, JSON.stringify(response.json));
    return response.json.message;
  }
  async function contents() {
    const response = await call(owner, 'GET', messagesRoute);
    assert.equal(response.status, 200);
    return response.json.messages.map((item) => item.content);
  }

  // Only a signed-in owner may clear.
  assert.equal((await call(null, 'POST', clearRoute, { all: true })).status, 401);
  const forbidden = await call(member, 'POST', clearRoute, { all: true });
  assert.equal(forbidden.status, 403);
  assert.equal(forbidden.json.error.code, 'permission_required');

  for (let index = 1; index <= 6; index += 1) {
    await post(index % 2 === 0 ? member : owner, `message ${index}`);
  }
  await post(owner, 'kept elsewhere', ideas);

  // Bad requests change nothing.
  for (const bad of [{}, { count: 0 }, { count: 5, all: true }, { since: 'x' }]) {
    const response = await call(owner, 'POST', clearRoute, bad);
    assert.equal(response.status, 400, JSON.stringify(bad));
    assert.equal(response.json.error.code, 'invalid_clear_request');
  }
  assert.equal(
    (await call(owner, 'POST', clearRoute, { all: true, userId: '999999' }))
      .status,
    404,
  );
  assert.equal(
    (await call(owner, 'POST', `/api/channels/999999/messages/clear`, { all: true }))
      .status,
    404,
  );
  assert.equal(
    (await call(owner, 'POST', `/api/channels/${voice.id}/messages/clear`, { all: true }))
      .status,
    404,
  );
  assert.equal((await contents()).length, 6);

  const signals = await listen(owner.token);
  try {
    // /clear 2: the newest two messages.
    const two = await call(owner, 'POST', clearRoute, { count: 2 });
    assert.equal(two.status, 200);
    assert.equal(two.json.deletedCount, 2);
    assert.equal(two.json.more, false);
    assert.deepEqual(await contents(), [
      'message 1',
      'message 2',
      'message 3',
      'message 4',
    ]);
    await settle();
    assert.equal(signals.events.length, 1);
    assert.equal(signals.events[0].channelId, general.id);
    assert.equal(signals.events[0].messageIds.length, 2);

    // /clear 1 @member: the newest message from that member only.
    const byMember = await call(owner, 'POST', clearRoute, {
      count: 1,
      userId: member.userId,
    });
    assert.equal(byMember.json.deletedCount, 1);
    assert.deepEqual(await contents(), ['message 1', 'message 2', 'message 3']);

    // /clear today-style: everything since a moment, here only newer posts.
    await settle(30);
    const since = new Date().toISOString();
    await settle(30);
    await post(owner, 'after the mark');
    await post(member, 'member after the mark');
    const sinceMember = await call(owner, 'POST', clearRoute, {
      since,
      userId: member.userId,
    });
    assert.equal(sinceMember.json.deletedCount, 1);
    const sinceAll = await call(owner, 'POST', clearRoute, { since });
    assert.equal(sinceAll.json.deletedCount, 1);
    assert.deepEqual(await contents(), ['message 1', 'message 2', 'message 3']);

    // /clear all @member, then /clear all. Other channels are untouched.
    const allMember = await call(owner, 'POST', clearRoute, {
      all: true,
      userId: member.userId,
    });
    assert.equal(allMember.json.deletedCount, 1);
    assert.deepEqual(await contents(), ['message 1', 'message 3']);
    const all = await call(owner, 'POST', clearRoute, { all: true });
    assert.equal(all.json.deletedCount, 2);
    assert.deepEqual(await contents(), []);
    const nothing = await call(owner, 'POST', clearRoute, { all: true });
    assert.equal(nothing.json.deletedCount, 0);
    const ideasMessages = await call(
      owner,
      'GET',
      `/api/channels/${ideas.id}/messages`,
    );
    assert.deepEqual(
      ideasMessages.json.messages.map((item) => item.content),
      ['kept elsewhere'],
    );
  } finally {
    signals.close();
  }

  // Encrypted channels cannot be cleared by the server.
  const encrypted = await call(owner, 'POST', '/api/admin/channels', {
    name: 'secret plans',
    type: 'text',
  });
  assert.equal(encrypted.status, 201);
  assert.equal(encrypted.json.channel.encryptionMode, 'e2ee');
  const encryptedClear = await call(
    owner,
    'POST',
    `/api/channels/${encrypted.json.channel.id}/messages/clear`,
    { all: true },
  );
  assert.equal(encryptedClear.status, 409);
  assert.equal(
    encryptedClear.json.error.code,
    'clear_unsupported_encrypted_channel',
  );

  // A channel with initialized encrypted state can still be deleted.
  const db = new Database(dbPath);
  try {
    const now = new Date().toISOString();
    db.prepare(`
      INSERT INTO mls_channel_state (
        channel_id, group_id, current_epoch, next_sequence,
        initialized_by_device_id, initialized_at, updated_at
      )
      VALUES (?, 'test-group', 0, 1, ?, ?, ?)
    `).run(Number(encrypted.json.channel.id), owner.mediaDeviceId, now, now);
    db.prepare(`
      INSERT INTO mls_device_cursors (
        channel_id, device_id, delivered_sequence,
        acknowledged_sequence, acknowledged_epoch, updated_at
      )
      VALUES (?, ?, 0, 0, 0, ?)
    `).run(Number(encrypted.json.channel.id), owner.mediaDeviceId, now);
  } finally {
    db.close();
  }
  const deleted = await call(
    owner,
    'DELETE',
    `/api/admin/channels/${encrypted.json.channel.id}`,
  );
  assert.equal(deleted.status, 200, JSON.stringify(deleted.json));
  assert.equal(
    deleted.json.channels.some((item) => item.name === 'secret plans'),
    false,
  );
  const check = new Database(dbPath, { readonly: true });
  try {
    for (const table of ['mls_channel_state', 'mls_device_cursors']) {
      assert.equal(
        check
          .prepare(`SELECT COUNT(*) FROM ${table} WHERE channel_id = ?`)
          .pluck()
          .get(Number(encrypted.json.channel.id)),
        0,
        table,
      );
    }
  } finally {
    check.close();
  }

  // Kicking signs every device of that member out and takes them off the
  // member list; signing in again brings them back.
  const memberNames = async (who) =>
    (await call(who, 'GET', '/api/members')).json.members.map(
      (item) => item.username,
    );
  assert.deepEqual(await memberNames(owner), ['modmember', 'modowner']);
  const kickRoute = `/api/admin/members/${member.userId}/kick`;
  assert.equal((await call(null, 'POST', kickRoute)).status, 401);
  assert.equal((await call(member, 'POST', kickRoute)).status, 403);
  assert.equal(
    (await call(member, 'POST', `/api/admin/members/${owner.userId}/kick`))
      .status,
    403,
  );
  const selfKick = await call(
    owner,
    'POST',
    `/api/admin/members/${owner.userId}/kick`,
  );
  assert.equal(selfKick.status, 400);
  assert.equal(selfKick.json.error.code, 'cannot_kick_self');
  for (const missing of ['999999', 'abc']) {
    assert.equal(
      (await call(owner, 'POST', `/api/admin/members/${missing}/kick`)).status,
      404,
    );
  }

  const memberSocket = await listen(member.token);
  const ownerSocket = await listen(owner.token);
  try {
    await settle();
    ownerSocket.presence.length = 0;
    const kicked = await call(owner, 'POST', kickRoute);
    assert.equal(kicked.status, 200);
    assert.equal(kicked.json.userId, member.userId);
    assert.equal(kicked.json.signedOutSessions, 1);
    await settle(300);

    // Their own app is told why before the connection is dropped.
    assert.equal(memberSocket.closed, true);
    assert.equal(memberSocket.ended.length, 1);
    assert.equal(memberSocket.ended[0].reason, 'kicked');
    assert.match(memberSocket.ended[0].message, /^You were kicked from .+\.$/);
    assert.equal(ownerSocket.ended.length, 0);
    assert.equal((await call(member, 'GET', '/api/channels')).status, 401);

    // Everyone else sees them leave the member list straight away.
    assert.deepEqual(await memberNames(owner), ['modowner']);
    const afterKick = ownerSocket.presence.at(-1);
    assert.ok(afterKick, 'the owner should be sent the new member list');
    assert.deepEqual(
      afterKick.members.map((item) => item.username),
      ['modowner'],
    );

    // Kicking someone who is already off the list is harmless.
    const again = await call(owner, 'POST', kickRoute);
    assert.equal(again.status, 200);
    assert.equal(again.json.signedOutSessions, 0);

    // Signing back in is allowed and puts them back on the list.
    await signIn(member);
    assert.equal((await call(member, 'GET', '/api/channels')).status, 200);
    assert.deepEqual(await memberNames(owner), ['modmember', 'modowner']);
  } finally {
    ownerSocket.close();
  }

  // A banned member's app is told too, and they cannot return.
  const bannedSocket = await listen(member.token);
  const banned = await call(owner, 'POST', '/api/admin/bans', {
    userId: member.userId,
    reason: 'test',
  });
  assert.equal(banned.status, 201);
  await settle(300);
  assert.equal(bannedSocket.closed, true);
  assert.equal(bannedSocket.ended.length, 1);
  assert.equal(bannedSocket.ended[0].reason, 'banned');
  assert.deepEqual(await memberNames(owner), ['modowner']);
}

// A schema 7 database gains the kick column without losing its accounts.
function checkKickMigration() {
  const { createDb, CURRENT_SCHEMA_VERSION } = require('../src/db');
  const migrationPath = path.join(testDir, 'migration.db');
  const defaults = {
    serverName: 'Migration test',
    serverDescription: 'Schema 7 to 8',
  };
  let db = createDb(migrationPath, defaults);
  db.prepare(
    `INSERT INTO users (username, username_normalized, password_hash, created_at)
     VALUES ('keeper', 'keeper', 'x', '2026-12-01T00:00:00.000Z')`,
  ).run();
  db.exec(`
    ALTER TABLE users DROP COLUMN kicked_at;
    DELETE FROM schema_migrations WHERE version >= 8;
    INSERT OR IGNORE INTO schema_migrations (version, applied_at)
    VALUES (7, '2026-12-09T00:00:00.000Z');
  `);
  db.close();

  db = createDb(migrationPath, defaults);
  try {
    assert.ok(CURRENT_SCHEMA_VERSION >= 8);
    assert.equal(
      db.prepare('SELECT MAX(version) AS value FROM schema_migrations').get()
        .value,
      CURRENT_SCHEMA_VERSION,
    );
    const keeper = db
      .prepare("SELECT username, kicked_at FROM users WHERE username = 'keeper'")
      .get();
    assert.equal(keeper.username, 'keeper');
    assert.equal(keeper.kicked_at, null);
  } finally {
    db.close();
  }
}

run()
  .then(() => {
    console.log('Moderation integration test passed.');
  })
  .catch((error) => {
    console.error(error);
    if (serverErrors) console.error(serverErrors);
    process.exitCode = 1;
  })
  .finally(() => {
    server.kill();
    fs.rmSync(testDir, { recursive: true, force: true });
  });
