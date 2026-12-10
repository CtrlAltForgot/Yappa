const assert = require('assert');
const crypto = require('crypto');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawn } = require('child_process');

const nacl = require('tweetnacl');
const WebSocket = require('ws');

const port = 4228;
const baseUrl = `http://127.0.0.1:${port}`;
const testDir = fs.mkdtempSync(path.join(os.tmpdir(), 'yappa-voice-moderation-test-'));
const dbPath = path.join(testDir, 'test.db');
const password = 'strong-passphrase';

function checkModule() {
  const { createVoiceModerationState } = require('../src/voice-moderation');
  const state = createVoiceModerationState();
  const open = { micMuted: false, audioMuted: false, speaking: true };
  assert.deepEqual(state.enforce(7, open), open);
  state.setFlag(7, 'serverMuted', true);
  assert.deepEqual(state.enforce('7', open), {
    micMuted: true,
    audioMuted: false,
    speaking: false,
  });
  assert.deepEqual(state.enforce(8, open), open);
  state.setFlag(7, 'serverDeafened', true);
  assert.deepEqual(state.enforce(7, open), {
    micMuted: true,
    audioMuted: true,
    speaking: false,
  });
  // Lifting the mute alone leaves a deafened member muted.
  state.setFlag(7, 'serverMuted', false);
  assert.equal(state.enforce(7, open).micMuted, true);
  state.setFlag(7, 'serverDeafened', false);
  assert.deepEqual(state.flagsFor(7), { serverMuted: false, serverDeafened: false });
  assert.deepEqual(state.enforce(7, open), open);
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
      deviceName: 'Voice moderation integration test',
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
    moderation: [],
    presence: [],
    mediaStates: [],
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
        if (values[0] === 'voice:moderation') state.moderation.push(values[1]);
        if (values[0] === 'presence:update') state.presence.push(values[1]);
        if (values[0] === 'media:e2ee:state') state.mediaStates.push(values[1]);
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
  await waitForServer();

  const owner = identity('modowner');
  const admin = identity('modadmin');
  const otherAdmin = identity('modadmintwo');
  const member = identity('modmember');
  for (const who of [owner, admin, otherAdmin, member]) await signIn(who);
  for (const who of [admin, otherAdmin]) {
    const promoted = await call(owner, 'PATCH', `/api/admin/members/${who.userId}/role`, {
      role: 'admin',
    });
    assert.equal(promoted.status, 200, JSON.stringify(promoted.json));
  }

  const roles = require('../src/roles');
  assert.equal(roles.permissionsFor({ role: 'admin' }).canModerateVoice, true);
  assert.equal(roles.permissionsFor({ role: 'member' }).canModerateVoice, false);

  const listed = await call(member, 'GET', '/api/channels');
  const voice = listed.json.channels.find((item) => item.type === 'voice');
  const route = (who) => `/api/admin/voice/members/${who.userId}`;
  const memberOf = (update, who) =>
    update.members.find((item) => item.id === who.userId);

  // Who may do it, and to whom.
  assert.equal((await call(member, 'POST', route(admin), { action: 'mute', enabled: true })).status, 403);
  assert.equal((await call(null, 'POST', route(member), { action: 'mute', enabled: true })).status, 401);
  const equal = await call(admin, 'POST', route(otherAdmin), { action: 'mute', enabled: true });
  assert.equal(equal.status, 403);
  assert.equal(equal.json.error.code, 'cannot_moderate_equal_role');
  assert.equal((await call(admin, 'POST', route(owner), { action: 'deafen', enabled: true })).status, 403);
  assert.equal((await call(admin, 'POST', route(admin), { action: 'mute', enabled: true })).status, 400);
  for (const bad of [{}, { action: 'ban' }, { action: 'mute' }, { action: 'deafen', enabled: 'yes' }]) {
    const response = await call(admin, 'POST', route(member), bad);
    assert.equal(response.status, 400, JSON.stringify(bad));
    assert.equal(response.json.error.code, 'invalid_voice_moderation_action');
  }
  assert.equal((await call(admin, 'POST', '/api/admin/voice/members/999999', { action: 'mute', enabled: true })).status, 404);
  const idle = await call(admin, 'POST', route(member), { action: 'disconnect' });
  assert.equal(idle.status, 409);
  assert.equal(idle.json.error.code, 'member_not_in_voice');

  const memberSocket = await listen(member.token);
  const adminSocket = await listen(admin.token);
  let laterSocket = null;
  try {
    assert.equal((await memberSocket.emit('voice:join', { channelId: voice.id })).ok, true);
    assert.equal((await adminSocket.emit('voice:join', { channelId: voice.id })).ok, true);
    const open = await memberSocket.emit('voice:state', { micMuted: false, audioMuted: false });
    assert.equal(open.voiceState.micMuted, false);
    assert.equal(open.voiceState.serverMuted, false);

    // Server mute: everyone sees it, the member is told, and cannot unmute.
    const muted = await call(admin, 'POST', route(member), { action: 'mute', enabled: true });
    assert.equal(muted.status, 200, JSON.stringify(muted.json));
    assert.equal(muted.json.serverMuted, true);
    await settle();
    let seen = memberOf(adminSocket.presence.at(-1), member).voiceState;
    assert.equal(seen.serverMuted, true);
    assert.equal(seen.micMuted, true);
    assert.equal(seen.audioMuted, false);
    assert.deepEqual(
      { action: memberSocket.moderation.at(-1).action, enabled: memberSocket.moderation.at(-1).enabled },
      { action: 'mute', enabled: true },
    );
    assert.equal(adminSocket.moderation.length, 0, 'only the member is told');
    const tried = await memberSocket.emit('voice:state', { micMuted: false, speaking: true });
    assert.equal(tried.voiceState.micMuted, true);
    assert.equal(tried.voiceState.speaking, false);
    assert.equal(tried.voiceState.serverMuted, true);

    // It follows the account onto a new connection and out of the call.
    laterSocket = await listen(member.token);
    const fresh = await laterSocket.emit('voice:state', { micMuted: false });
    assert.equal(fresh.voiceState.micMuted, true);

    // Server deafen adds to it; lifting the mute keeps the deafen.
    const deafened = await call(owner, 'POST', route(member), { action: 'deafen', enabled: true });
    assert.equal(deafened.status, 200);
    assert.deepEqual(
      { muted: deafened.json.serverMuted, deafened: deafened.json.serverDeafened },
      { muted: true, deafened: true },
    );
    await call(admin, 'POST', route(member), { action: 'mute', enabled: false });
    await settle();
    seen = memberOf(adminSocket.presence.at(-1), member).voiceState;
    assert.equal(seen.serverMuted, false);
    assert.equal(seen.serverDeafened, true);
    assert.equal(seen.audioMuted, true);
    assert.equal(seen.micMuted, true);
    const stillDeaf = await memberSocket.emit('voice:state', { micMuted: false, audioMuted: false });
    assert.equal(stillDeaf.voiceState.audioMuted, true);

    // Lifted: the member decides again.
    await call(admin, 'POST', route(member), { action: 'deafen', enabled: false });
    const free = await memberSocket.emit('voice:state', { micMuted: false, audioMuted: false });
    assert.equal(free.voiceState.micMuted, false);
    assert.equal(free.voiceState.audioMuted, false);
    assert.equal(free.voiceState.serverDeafened, false);

    // Disconnect: out of the deck, told about it, and the call re-keys.
    const mediaBefore = adminSocket.mediaStates.length;
    const removed = await call(admin, 'POST', route(member), { action: 'disconnect' });
    assert.equal(removed.status, 200, JSON.stringify(removed.json));
    assert.equal(removed.json.channelId, voice.id);
    await settle();
    const after = memberOf(adminSocket.presence.at(-1), member);
    assert.equal(after.voiceChannelId, null);
    assert.equal(memberSocket.moderation.at(-1).action, 'disconnect');
    assert.equal(memberSocket.moderation.at(-1).channelId, voice.id);
    assert.ok(adminSocket.mediaStates.length > mediaBefore, 'the call re-keys');
    // They are not banned from the deck.
    assert.equal((await memberSocket.emit('voice:join', { channelId: voice.id })).ok, true);
  } finally {
    memberSocket.close();
    adminSocket.close();
    laterSocket?.close();
  }
}

run()
  .then(() => {
    console.log('Voice moderation integration test passed.');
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
