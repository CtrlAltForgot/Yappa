const assert = require('assert');
const crypto = require('crypto');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawn } = require('child_process');

const Database = require('better-sqlite3');
const nacl = require('tweetnacl');
const WebSocket = require('ws');

const port = 4226;
const baseUrl = `http://127.0.0.1:${port}`;
const testDir = fs.mkdtempSync(path.join(os.tmpdir(), 'yappa-enhanced-test-'));
const dbPath = path.join(testDir, 'test.db');

const server = spawn(process.execPath, ['src/server.js'], {
  cwd: path.resolve(__dirname, '..'),
  env: {
    ...process.env,
    PORT: String(port),
    DB_PATH: dbPath,
    BCRYPT_COST: '10',
    NEW_ACCOUNT_PASSWORD_MIN_LENGTH: '10',
    AUTH_RATE_LIMIT_MAX: '100',
    CHALLENGE_RATE_LIMIT_MAX: '100',
    CONTENT_MUTATION_RATE_LIMIT_MAX: '1000',
    ACCOUNT_MUTATION_RATE_LIMIT_MAX: '500',
    CORS_ORIGIN: '',
    LIVEKIT_URL: 'ws://127.0.0.1:7880',
    LIVEKIT_API_KEY: 'authorization-test-key',
    LIVEKIT_API_SECRET: 'authorization-test-secret-that-is-long-enough',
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

async function request(
  route,
  { token, method = 'GET', body } = {},
) {
  const headers = { Accept: 'application/json' };
  if (token) headers.Authorization = `Bearer ${token}`;
  if (body !== undefined) headers['Content-Type'] = 'application/json';
  return fetch(`${baseUrl}${route}`, {
    method,
    headers,
    body: body === undefined ? undefined : JSON.stringify(body),
  });
}

async function createAccount(username) {
  const keyPair = nacl.sign.keyPair();
  const mediaKeyPair = crypto.generateKeyPairSync('x25519');
  const mediaPublicKey = mediaKeyPair.publicKey.export({ format: 'jwk' }).x;
  const mediaDeviceId = `device_${crypto
    .randomBytes(18)
    .toString('base64url')}`;
  const challengeResponse = await request('/api/auth/yuid/challenge');
  assert.equal(challengeResponse.status, 200);
  const challenge = (await challengeResponse.json()).challenge;
  const message = Buffer.from(
    `yappa-auth-v1|${challenge.serverId}|${username}|${challenge.nonce}`,
    'utf8',
  );
  const signature = nacl.sign.detached(
    new Uint8Array(message),
    keyPair.secretKey,
  );
  const mediaSignature = nacl.sign.detached(
    new Uint8Array(
      Buffer.from(
        `yappa-media-device-v1|${challenge.serverId}|${username}|` +
          `${challenge.nonce}|${mediaPublicKey}|${mediaDeviceId}`,
        'utf8',
      ),
    ),
    keyPair.secretKey,
  );
  const response = await request('/api/auth/session', {
    method: 'POST',
    body: {
      username,
      password: 'authorization-test-password',
      yuidPublicKey: Buffer.from(keyPair.publicKey).toString('base64url'),
      yuidSignature: Buffer.from(signature).toString('base64url'),
      yuidNonce: challenge.nonce,
      mediaDeviceId,
      mediaPublicKey,
      mediaDeviceSignature: Buffer.from(mediaSignature).toString('base64url'),
      deviceName: 'Enhanced encryption integration test',
    },
  });
  assert.equal(response.status, 201);
  const body = await response.json();
  return {
    ...body,
    mediaDeviceId,
    mediaPublicKey,
    yuidKeyPair: keyPair,
  };
}


async function connectRealtime(token) {
  const socket = new WebSocket(
    `ws://127.0.0.1:${port}/socket.io/?EIO=4&transport=websocket`,
  );
  const queuedEvents = new Map();
  const eventWaiters = new Map();
  const ackWaiters = new Map();
  let nextAckId = 1;
  let resolveConnected;
  let rejectConnected;
  const connected = new Promise((resolve, reject) => {
    resolveConnected = resolve;
    rejectConnected = reject;
  });

  function receiveEvent(name, payload) {
    const waiters = eventWaiters.get(name);
    if (waiters?.length) {
      waiters.shift()(payload);
      return;
    }
    const queued = queuedEvents.get(name) || [];
    queued.push(payload);
    queuedEvents.set(name, queued);
  }

  socket.on('message', (data) => {
    const packet = data.toString();
    if (packet === '2') {
      socket.send('3');
      return;
    }
    if (packet.startsWith('0')) {
      socket.send(`40${JSON.stringify({ token })}`);
      return;
    }
    if (packet.startsWith('40')) {
      resolveConnected();
      return;
    }
    if (packet.startsWith('44')) {
      rejectConnected(new Error(`Realtime authentication failed: ${packet}`));
      return;
    }
    const ackMatch = /^43(\d+)(.*)$/.exec(packet);
    if (ackMatch) {
      const waiter = ackWaiters.get(Number(ackMatch[1]));
      if (waiter) {
        ackWaiters.delete(Number(ackMatch[1]));
        const values = JSON.parse(ackMatch[2]);
        waiter(values[0]);
      }
      return;
    }
    if (packet.startsWith('42')) {
      const values = JSON.parse(packet.slice(2));
      receiveEvent(values[0], values[1]);
    }
  });
  socket.on('error', rejectConnected);
  await Promise.race([
    connected,
    new Promise((_, reject) =>
      setTimeout(() => reject(new Error('Realtime connection timed out.')), 2500),
    ),
  ]);

  return {
    socket,
    emitWithAck(event, payload) {
      const ackId = nextAckId;
      nextAckId += 1;
      return new Promise((resolve, reject) => {
        const timer = setTimeout(() => {
          ackWaiters.delete(ackId);
          reject(new Error(`Realtime ${event} acknowledgement timed out.`));
        }, 2500);
        ackWaiters.set(ackId, (value) => {
          clearTimeout(timer);
          resolve(value);
        });
        socket.send(`42${ackId}${JSON.stringify([event, payload])}`);
      });
    },
    nextEvent(event) {
      const queued = queuedEvents.get(event);
      if (queued?.length) {
        return Promise.resolve(queued.shift());
      }
      return new Promise((resolve, reject) => {
        const timer = setTimeout(
          () => reject(new Error(`Realtime ${event} event timed out.`)),
          2500,
        );
        const waiters = eventWaiters.get(event) || [];
        waiters.push((payload) => {
          clearTimeout(timer);
          resolve(payload);
        });
        eventWaiters.set(event, waiters);
      });
    },
    close() {
      socket.close();
    },
  };
}


function checkMigration() {
  const { createDb, CURRENT_SCHEMA_VERSION } = require('../src/db');
  const migrationPath = path.join(testDir, 'migration.db');
  const defaults = { serverName: 'Migration test', serverDescription: '15 to 16' };
  let db = createDb(migrationPath, defaults);
  db.exec(`
    ALTER TABLE channels DROP COLUMN enhanced_encryption;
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
    const rows = db.prepare('SELECT enhanced_encryption FROM channels').all();
    assert.ok(rows.length > 0);
    assert.ok(rows.every((row) => row.enhanced_encryption === 0));
    assert.throws(() =>
      db.prepare('UPDATE channels SET enhanced_encryption = 2').run(),
    );
  } finally {
    db.close();
  }
}

async function patchChannel(token, channelId, body) {
  return request(`/api/admin/channels/${channelId}`, {
    method: 'PATCH',
    token,
    body,
  });
}

// Moving between rooms also emits state for the room that was left, so wait
// for the state that describes this room with this many devices.
async function roomState(realtime, channelId, deviceCount) {
  for (;;) {
    const state = await realtime.nextEvent('media:e2ee:state');
    if (state.channelId === channelId && state.devices.length === deviceCount) {
      return state;
    }
  }
}

async function joinPair(ownerRealtime, memberRealtime, channelId) {
  const ownerJoin = await ownerRealtime.emitWithAck('voice:join', { channelId });
  assert.equal(ownerJoin.ok, true);
  const alone = await roomState(ownerRealtime, channelId, 1);
  assert.equal(alone.epoch, 1);
  const memberJoin = await memberRealtime.emitWithAck('voice:join', { channelId });
  assert.equal(memberJoin.ok, true);
  const ownerState = await roomState(ownerRealtime, channelId, 2);
  const memberState = await roomState(memberRealtime, channelId, 2);
  assert.deepEqual(memberState, ownerState);
  return { alone, shared: ownerState };
}

async function run() {
  checkMigration();
  await waitForServer();

  const owner = await createAccount('ownerenhanced');
  const member = await createAccount('memberenhanced');
  const textChannel = owner.channels.find((channel) => channel.type === 'text');
  const voiceChannels = owner.channels.filter(
    (channel) => channel.type === 'voice',
  );
  assert.ok(textChannel);
  assert.ok(voiceChannels.length >= 2);
  const [plainVoice, enhancedVoice] = voiceChannels;
  assert.ok(owner.channels.every((channel) => channel.enhancedEncryption === false));

  // Only the owner may change the setting, and only with a real on/off value.
  assert.equal(
    (await patchChannel(member.token, enhancedVoice.id, { enhancedEncryption: true }))
      .status,
    403,
  );
  const invalid = await patchChannel(owner.token, enhancedVoice.id, {
    enhancedEncryption: 'yes',
  });
  assert.equal(invalid.status, 400);
  assert.equal((await invalid.json()).error.code, 'invalid_enhanced_encryption');

  const enabled = await patchChannel(owner.token, enhancedVoice.id, {
    enhancedEncryption: true,
  });
  assert.equal(enabled.status, 200);
  const enabledBody = await enabled.json();
  assert.equal(enabledBody.channel.enhancedEncryption, true);
  assert.equal(enabledBody.channel.name, enhancedVoice.name);
  assert.equal(
    enabledBody.channels.find((channel) => channel.id === plainVoice.id)
      .enhancedEncryption,
    false,
  );

  // A rename leaves the setting alone.
  const renamed = await patchChannel(owner.token, enhancedVoice.id, {
    name: 'Private Room',
  });
  assert.equal((await renamed.json()).channel.enhancedEncryption, true);

  // New channels can be created with the setting already on.
  const created = await request('/api/admin/channels', {
    method: 'POST',
    token: owner.token,
    body: { name: 'sealed-notes', type: 'text', enhancedEncryption: true },
  });
  assert.equal(created.status, 201);
  const sealedText = (await created.json()).channel;
  assert.equal(sealedText.enhancedEncryption, true);
  assert.equal(sealedText.encryptionMode, 'e2ee');

  // A legacy plaintext channel cannot claim the stricter rules.
  const direct = new Database(dbPath);
  let legacyId;
  try {
    legacyId = direct
      .prepare(`
        INSERT INTO channels (name, type, position, created_at)
        VALUES ('legacy-room', 'text', 999, '2026-01-01T00:00:00.000Z')
      `)
      .run().lastInsertRowid;
  } finally {
    direct.close();
  }
  const legacyAttempt = await patchChannel(owner.token, legacyId, {
    enhancedEncryption: true,
  });
  assert.equal(legacyAttempt.status, 409);
  assert.equal(
    (await legacyAttempt.json()).error.code,
    'enhanced_encryption_requires_e2ee',
  );

  // History transfer: refused outright on the enhanced channel, while the
  // same empty request on an ordinary channel gets as far as validation.
  const blocked = await request(
    `/api/channels/${sealedText.id}/mls/history-recovery/transfers`,
    { method: 'POST', token: owner.token, body: {} },
  );
  assert.equal(blocked.status, 409);
  assert.equal(
    (await blocked.json()).error.code,
    'history_recovery_blocked_by_enhanced_encryption',
  );
  const ordinary = await request(
    `/api/channels/${textChannel.id}/mls/history-recovery/transfers`,
    { method: 'POST', token: owner.token, body: {} },
  );
  assert.notEqual(
    (await ordinary.json()).error.code,
    'history_recovery_blocked_by_enhanced_encryption',
  );

  // Switching the setting on withdraws a transfer that was already waiting.
  const openCreated = await request('/api/admin/channels', {
    method: 'POST',
    token: owner.token,
    body: { name: 'open-notes', type: 'text' },
  });
  assert.equal(openCreated.status, 201);
  const openText = (await openCreated.json()).channel;
  assert.equal(openText.enhancedEncryption, false);
  const seeded = new Database(dbPath);
  try {
    seeded
      .prepare(`
        INSERT INTO history_recovery_transfers (
          id, channel_id, user_id, source_device_id, destination_device_id,
          first_server_sequence, last_server_sequence, event_count,
          chunk_count, total_bytes, manifest, manifest_sha256, yuid_signature,
          state, created_at, expires_at
        )
        VALUES (
          'recovery_pending', ?, ?, ?, ?, 1, 1, 1, 1, 4, x'00', 'aa', 'bb',
          'ready', '2026-01-01T00:00:00.000Z', '2999-01-01T00:00:00.000Z'
        )
      `)
      .run(
        Number(openText.id),
        Number(owner.user.id),
        owner.mediaDeviceId,
        owner.mediaDeviceId,
      );
  } finally {
    seeded.close();
  }
  assert.equal(
    (await patchChannel(owner.token, openText.id, { enhancedEncryption: true }))
      .status,
    200,
  );
  const checked = new Database(dbPath, { readonly: true });
  try {
    assert.equal(
      checked
        .prepare("SELECT state FROM history_recovery_transfers WHERE id = 'recovery_pending'")
        .get().state,
      'canceled',
    );
  } finally {
    checked.close();
  }

  // Voice. In an ordinary channel a join only rotates the key when it changes
  // the elected leader; in an enhanced channel every join gets a fresh epoch.
  const leaderIsOwner = owner.mediaDeviceId < member.mediaDeviceId;
  const ownerRealtime = await connectRealtime(owner.token);
  const memberRealtime = await connectRealtime(member.token);

  const plain = await joinPair(ownerRealtime, memberRealtime, plainVoice.id);
  assert.equal(plain.shared.epoch, leaderIsOwner ? 1 : 2);

  const strict = await joinPair(ownerRealtime, memberRealtime, enhancedVoice.id);
  assert.equal(strict.shared.epoch, 2);
  assert.equal(strict.shared.devices.length, 2);

  // Changing the rule during a call moves everyone to a fresh key at once.
  const disabled = await patchChannel(owner.token, enhancedVoice.id, {
    enhancedEncryption: false,
  });
  assert.equal((await disabled.json()).channel.enhancedEncryption, false);
  const ownerRotated = await roomState(ownerRealtime, enhancedVoice.id, 2);
  const memberRotated = await roomState(memberRealtime, enhancedVoice.id, 2);
  assert.equal(ownerRotated.epoch, 3);
  assert.deepEqual(memberRotated, ownerRotated);

  ownerRealtime.close();
  memberRealtime.close();
}

run()
  .then(() => {
    console.log('Enhanced encryption integration checks passed.');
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
