const assert = require('assert');
const crypto = require('crypto');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawn } = require('child_process');

const nacl = require('tweetnacl');
const WebSocket = require('ws');

const {
  createAvatarStore,
  decodeAvatarDataUri,
  sniffAvatarType,
} = require('../src/avatars');

const port = 4193;
const baseUrl = `http://127.0.0.1:${port}`;
const testDir = fs.mkdtempSync(path.join(os.tmpdir(), 'yappa-avatar-test-'));
const dbPath = path.join(testDir, 'test.db');
const dataRoot = path.join(testDir, 'data');
const password = 'strong-passphrase';
const maxBytes = 3 * 1024 * 1024;

const PNG = Buffer.from(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
  'base64',
);
// A GIF header followed by padding: large enough to prove that pictures far
// over the old 256 KB JSON limit are accepted.
function gifOfSize(bytes) {
  const out = Buffer.alloc(bytes, 0x21);
  Buffer.from('GIF89a\x01\x00\x01\x00\x00\x00\x00', 'latin1').copy(out);
  return out;
}

function checkUnits() {
  assert.equal(sniffAvatarType(PNG).extension, 'png');
  assert.equal(sniffAvatarType(gifOfSize(64)).mimeType, 'image/gif');
  assert.equal(
    sniffAvatarType(Buffer.from('RIFF\x00\x00\x00\x00WEBPVP8 ', 'latin1')).extension,
    'webp',
  );
  assert.equal(
    sniffAvatarType(Buffer.from([0xff, 0xd8, 0xff, 0xe0, 0, 0, 0, 0, 0, 0, 0, 0])).extension,
    'jpg',
  );
  assert.equal(sniffAvatarType(Buffer.from('<svg xmlns="http://www.w3.org/2000/svg"/>')), null);
  assert.equal(sniffAvatarType(Buffer.from('MZ')), null);
  assert.ok(decodeAvatarDataUri(`data:image/png;base64,${PNG.toString('base64')}`).equals(PNG));
  assert.equal(decodeAvatarDataUri('data:image/svg+xml,<svg/>'), null);
  assert.equal(decodeAvatarDataUri('https://example.test/a.png'), null);
}

// An older server kept pictures inside the database. They move to files on
// start, and files nothing points at are cleared out.
function checkMigration() {
  const { createDb } = require('../src/db');
  const root = path.join(testDir, 'migration-avatars');
  const db = createDb(path.join(testDir, 'migration.db'), {
    serverName: 'Avatar migration',
    serverDescription: 'inline to files',
  });
  try {
    const insert = db.prepare(
      `INSERT INTO users (username, username_normalized, password_hash, created_at, avatar_url)
       VALUES (?, ?, 'x', '2026-12-01T00:00:00.000Z', ?)`,
    );
    insert.run('inline', 'inline', `data:image/png;base64,${PNG.toString('base64')}`);
    insert.run('odd', 'odd', 'data:image/svg+xml;base64,PHN2Zy8+');
    insert.run('remote', 'remote', 'https://example.test/a.png');
    let counter = 0;
    const store = createAvatarStore({
      avatarsRoot: root,
      urlPrefix: '/uploads/srv/avatars',
      randomId: (prefix) => `${prefix}_${(counter += 1)}`,
    });
    assert.equal(store.migrateInlineAvatars(db), 1);
    assert.equal(store.migrateInlineAvatars(db), 0);
    const get = (name) =>
      db.prepare('SELECT avatar_url FROM users WHERE username = ?').get(name).avatar_url;
    const moved = get('inline');
    assert.match(moved, /^\/uploads\/srv\/avatars\/u\d+_\d+_av_1\.png$/);
    assert.ok(fs.readFileSync(store.pathForUrl(moved)).equals(PNG));
    assert.ok(get('odd').startsWith('data:image/svg+xml'));
    assert.equal(get('remote'), 'https://example.test/a.png');

    const stale = path.join(root, 'incoming_1_av_x.upload');
    const fresh = path.join(root, 'incoming_2_av_y.upload');
    fs.writeFileSync(stale, 'x');
    fs.writeFileSync(fresh, 'x');
    const old = new Date(Date.now() - 2 * 60 * 60 * 1000);
    fs.utimesSync(stale, old, old);
    fs.utimesSync(store.pathForUrl(moved), old, old);
    assert.equal(store.removeOrphans(db), 1);
    assert.equal(fs.existsSync(stale), false);
    assert.equal(fs.existsSync(fresh), true);
    assert.equal(fs.existsSync(store.pathForUrl(moved)), true);

    assert.equal(store.pathForUrl('/uploads/srv/avatars/../../secret'), null);
    assert.equal(store.pathForUrl('/uploads/srv/branding/icon/a.png'), null);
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
    DATA_ROOT: dataRoot,
    AVATAR_MAX_BYTES: String(maxBytes),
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
      deviceName: 'Avatar integration test',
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


async function upload(who, bytes, { filename = 'me.gif', type = 'image/gif' } = {}) {
  const form = new FormData();
  form.append('file', new Blob([bytes], { type }), filename);
  const headers = {};
  if (who?.token) headers.Authorization = `Bearer ${who.token}`;
  const response = await fetch(`${baseUrl}/api/users/me/avatar`, {
    method: 'POST',
    headers,
    body: form,
  });
  let json = {};
  try {
    json = await response.json();
  } catch (_) {
    // Some error responses have no JSON body.
  }
  return { status: response.status, json };
}

function storedFiles() {
  const found = [];
  for (const server of fs.readdirSync(dataRoot)) {
    const folder = path.join(dataRoot, server, 'avatars');
    if (fs.existsSync(folder)) found.push(...fs.readdirSync(folder));
  }
  return found;
}

async function run() {
  checkUnits();
  checkMigration();
  await waitForServer();

  const owner = identity('avatarowner');
  const member = identity('avatarmember');
  await signIn(owner);
  await signIn(member);
  const watcher = await listen(owner.token);
  try {
    assert.equal((await upload(null, PNG)).status, 401);

    // A 2 MB animated picture: far over the old JSON limit.
    const big = gifOfSize(2 * 1024 * 1024);
    const first = await upload(member, big);
    assert.equal(first.status, 201, JSON.stringify(first.json));
    const firstUrl = first.json.user.avatarUrl;
    assert.match(firstUrl, /^\/uploads\/[^/]+\/avatars\/u\d+_\d+_av_[^/]+\.gif$/);

    // Anyone can then download exactly what was uploaded.
    const download = await fetch(`${baseUrl}${firstUrl}`);
    assert.equal(download.status, 200);
    assert.equal(download.headers.get('content-type'), 'image/gif');
    assert.equal(download.headers.get('x-content-type-options'), 'nosniff');
    assert.match(download.headers.get('cache-control'), /immutable/);
    assert.ok(Buffer.from(await download.arrayBuffer()).equals(big));

    // Everyone sees the new picture as a short link, not the picture itself.
    await settle();
    const seen = watcher.presence.at(-1).members.find((item) => item.id === member.userId);
    assert.equal(seen.avatarUrl, firstUrl);
    const listed = await call(owner, 'GET', '/api/members');
    assert.equal(
      listed.json.members.find((item) => item.id === member.userId).avatarUrl,
      firstUrl,
    );

    // The type comes from the file itself, whatever it claims to be.
    const disguised = await upload(member, PNG, { filename: 'me.gif', type: 'image/gif' });
    assert.equal(disguised.status, 201);
    const secondUrl = disguised.json.user.avatarUrl;
    assert.ok(secondUrl.endsWith('.png'));
    // Replacing a picture deletes the one before it.
    assert.equal((await fetch(`${baseUrl}${firstUrl}`)).status, 404);
    assert.deepEqual(storedFiles(), [path.basename(secondUrl)]);

    // Things that are not pictures are refused and leave nothing behind.
    const script = await upload(member, Buffer.from('<svg onload="alert(1)"></svg>'), {
      filename: 'me.png',
      type: 'image/png',
    });
    assert.equal(script.status, 400);
    assert.equal(script.json.error.code, 'invalid_avatar_image');
    const tooBig = await upload(member, gifOfSize(maxBytes + 200 * 1024));
    assert.equal(tooBig.status, 413);
    assert.equal(tooBig.json.error.code, 'avatar_too_large');
    assert.equal(tooBig.json.error.maxBytes, maxBytes);
    assert.deepEqual(storedFiles(), [path.basename(secondUrl)]);

    // Nobody can point their profile at someone else's stored picture, which
    // would let them delete it by changing their own.
    const steal = await call(owner, 'PATCH', '/api/users/me', { avatarUrl: secondUrl });
    assert.equal(steal.status, 400);
    assert.equal(steal.json.error.code, 'invalid_avatar_url');
    const keep = await call(member, 'PATCH', '/api/users/me', { avatarUrl: secondUrl });
    assert.equal(keep.status, 200);
    assert.equal((await fetch(`${baseUrl}${secondUrl}`)).status, 200);

    // Other profile changes leave the picture alone.
    const renamed = await call(member, 'PATCH', '/api/users/me', { displayName: 'Still Me' });
    assert.equal(renamed.json.user.avatarUrl, secondUrl);
    assert.equal((await fetch(`${baseUrl}${secondUrl}`)).status, 200);

    // An older client still sends the picture inline; it is stored as a file.
    const inline = await call(owner, 'PATCH', '/api/users/me', {
      avatarUrl: `data:image/png;base64,${PNG.toString('base64')}`,
    });
    assert.equal(inline.status, 200, JSON.stringify(inline.json));
    const inlineUrl = inline.json.user.avatarUrl;
    assert.match(inlineUrl, /\/avatars\/u\d+_\d+_av_[^/]+\.png$/);
    assert.ok(Buffer.from(await (await fetch(`${baseUrl}${inlineUrl}`)).arrayBuffer()).equals(PNG));
    const inlineBad = await call(owner, 'PATCH', '/api/users/me', {
      avatarUrl: 'data:image/svg+xml;base64,PHN2Zy8+',
    });
    assert.equal(inlineBad.status, 400);
    assert.equal(inlineBad.json.error.code, 'invalid_avatar_image');

    // Removing a picture deletes its file.
    const removed = await call(member, 'PATCH', '/api/users/me', { avatarUrl: null });
    assert.equal(removed.status, 200);
    assert.equal(removed.json.user.avatarUrl, null);
    assert.equal((await fetch(`${baseUrl}${secondUrl}`)).status, 404);
    assert.deepEqual(storedFiles(), [path.basename(inlineUrl)]);

    // Paths outside the folder are never served.
    const escape = await fetch(
      `${baseUrl}${path.posix.dirname(inlineUrl)}/..%2f..%2ftest.db`,
    );
    assert.notEqual(escape.status, 200);
  } finally {
    watcher.close();
  }
}

run()
  .then(() => {
    console.log('Avatar integration checks passed.');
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
