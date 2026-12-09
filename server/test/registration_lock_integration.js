const assert = require('assert');
const crypto = require('crypto');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawn } = require('child_process');

const Database = require('better-sqlite3');
const nacl = require('tweetnacl');

const port = 4187;
const baseUrl = `http://127.0.0.1:${port}`;
const testDir = fs.mkdtempSync(
  path.join(os.tmpdir(), 'yappa-registration-test-'),
);
const dbPath = path.join(testDir, 'test.db');
const password = 'strong-passphrase';

function identity(username) {
  const mediaKeyPair = crypto.generateKeyPairSync('x25519');
  return {
    username,
    keyPair: nacl.sign.keyPair(),
    mediaPublicKey: mediaKeyPair.publicKey.export({ format: 'jwk' }).x,
    mediaDeviceId: `device_${crypto.randomBytes(18).toString('base64url')}`,
  };
}

function startServer(registration) {
  const env = {
    ...process.env,
    PORT: String(port),
    DB_PATH: dbPath,
    AUTH_RATE_LIMIT_MAX: '100',
    CHALLENGE_RATE_LIMIT_MAX: '100',
    CORS_ORIGIN: '',
  };
  if (registration === undefined) {
    delete env.ACCOUNT_REGISTRATION;
  } else {
    env.ACCOUNT_REGISTRATION = registration;
  }
  const child = spawn(process.execPath, ['src/server.js'], {
    cwd: path.resolve(__dirname, '..'),
    env,
    stdio: ['ignore', 'ignore', 'pipe'],
  });
  child.errors = '';
  child.stderr.on('data', (chunk) => {
    child.errors += chunk.toString();
  });
  return child;
}

async function waitForServer(child) {
  for (let attempt = 0; attempt < 50; attempt += 1) {
    try {
      const response = await fetch(`${baseUrl}/health`);
      if (response.ok) return;
    } catch (_) {
      // The disposable server is still starting.
    }
    await new Promise((resolve) => setTimeout(resolve, 100));
  }
  throw new Error(`Disposable server did not start.\n${child.errors}`);
}

async function stopServer(child) {
  if (child.exitCode !== null) return;
  await new Promise((resolve) => {
    child.once('exit', resolve);
    child.kill();
  });
}

async function authenticate(who, candidatePassword = password) {
  const challengeResponse = await fetch(`${baseUrl}/api/auth/yuid/challenge`);
  assert.equal(challengeResponse.status, 200);
  const challenge = (await challengeResponse.json()).challenge;
  const sign = (text) =>
    Buffer.from(
      nacl.sign.detached(
        new Uint8Array(Buffer.from(text, 'utf8')),
        who.keyPair.secretKey,
      ),
    ).toString('base64url');
  const normalized = who.username.toLowerCase();

  return fetch(`${baseUrl}/api/auth/session`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({
      username: who.username,
      password: candidatePassword,
      yuidPublicKey: Buffer.from(who.keyPair.publicKey).toString('base64url'),
      yuidSignature: sign(
        `yappa-auth-v1|${challenge.serverId}|${normalized}|${challenge.nonce}`,
      ),
      yuidNonce: challenge.nonce,
      mediaDeviceId: who.mediaDeviceId,
      mediaPublicKey: who.mediaPublicKey,
      mediaDeviceSignature: sign(
        `yappa-media-device-v1|${challenge.serverId}|${normalized}|` +
          `${challenge.nonce}|${who.mediaPublicKey}|${who.mediaDeviceId}`,
      ),
      deviceName: 'Registration lock integration test',
    }),
  });
}

function userCount() {
  const db = new Database(dbPath, { readonly: true });
  try {
    return db.prepare('SELECT COUNT(*) AS value FROM users').get().value;
  } finally {
    db.close();
  }
}

async function run() {
  const owner = identity('lockowner');
  const friend = identity('lockfriend');
  const stranger = identity('lockstranger');
  const lateStranger = identity('lockstranger2');

  // Closed registration still lets a brand-new server create its owner.
  let server = startServer('closed');
  try {
    await waitForServer(server);
    const ownerResponse = await authenticate(owner);
    assert.equal(ownerResponse.status, 201);
    assert.equal((await ownerResponse.json()).user.role, 'owner');

    const blocked = await authenticate(stranger);
    assert.equal(blocked.status, 403);
    assert.equal((await blocked.json()).error?.code, 'registration_closed');
    assert.equal(userCount(), 1);
  } finally {
    await stopServer(server);
  }

  // The default stays open so existing deployments behave as before.
  server = startServer(undefined);
  try {
    await waitForServer(server);
    const friendResponse = await authenticate(friend);
    assert.equal(friendResponse.status, 201);
    assert.equal((await friendResponse.json()).user.role, 'member');
    assert.equal(userCount(), 2);
  } finally {
    await stopServer(server);
  }

  // Closing again keeps existing accounts working and refuses new ones.
  server = startServer(' Closed ');
  try {
    await waitForServer(server);
    assert.equal((await authenticate(owner)).status, 201);
    assert.equal((await authenticate(friend)).status, 201);
    assert.equal((await authenticate(friend, 'wrong-passphrase')).status, 401);

    const blocked = await authenticate(lateStranger);
    assert.equal(blocked.status, 403);
    assert.equal((await blocked.json()).error?.code, 'registration_closed');
    assert.equal(userCount(), 2);
  } finally {
    await stopServer(server);
  }
}

run()
  .then(() => {
    fs.rmSync(testDir, { recursive: true, force: true });
    console.log('Registration lock integration test passed.');
  })
  .catch((error) => {
    fs.rmSync(testDir, { recursive: true, force: true });
    console.error(error);
    process.exitCode = 1;
  });
