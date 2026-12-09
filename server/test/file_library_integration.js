const assert = require('assert');
const crypto = require('crypto');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawn } = require('child_process');

const nacl = require('tweetnacl');
const WebSocket = require('ws');

const { cleanName, readSettings } = require('../src/file-library');
const { createDb, CURRENT_SCHEMA_VERSION } = require('../src/db');

const port = 4187;
const baseUrl = `http://127.0.0.1:${port}`;
const testDir = fs.mkdtempSync(path.join(os.tmpdir(), 'yappa-files-test-'));
const dbPath = path.join(testDir, 'test.db');
const dataRoot = path.join(testDir, 'data');
const password = 'strong-passphrase';

// A database from before shared files gains the tables, keeps its rows, and
// starts with shared files switched off.
function checkMigrationFromSchema10() {
  const migrationPath = path.join(testDir, 'schema10.db');
  const defaults = { serverName: 'Migration test', serverDescription: 'Schema 10' };
  let db = createDb(migrationPath, defaults);
  db.exec(`
    DROP TABLE file_library_files;
    DROP TABLE file_library_folders;
    DROP TABLE file_library_settings;
    DELETE FROM server_app_placements WHERE app_id = 'files';
    DELETE FROM schema_migrations WHERE version >= 11;
    INSERT OR IGNORE INTO schema_migrations (version, applied_at)
    VALUES (10, '2026-12-09T00:00:00.000Z');
  `);
  db.close();
  db = createDb(migrationPath, defaults);
  try {
    assert.ok(CURRENT_SCHEMA_VERSION >= 11);
    assert.equal(
      db.prepare('SELECT MAX(version) AS value FROM schema_migrations').get().value,
      CURRENT_SCHEMA_VERSION,
    );
    assert.equal(
      db.prepare('SELECT COUNT(*) AS value FROM file_library_files').get().value,
      0,
    );
    assert.ok(
      db.prepare("SELECT app_id FROM server_app_placements WHERE app_id = 'files'").get(),
    );
    const settings = readSettings(db);
    assert.equal(settings.enabled, false);
    assert.deepEqual(settings.viewRoles, ['owner', 'member']);
    assert.deepEqual(settings.uploadRoles, ['owner', 'member']);
  } finally {
    db.close();
  }
}

function checkNames() {
  assert.equal(cleanName('  report.pdf ', 'file'), 'report.pdf');
  for (const bad of ['', '   ', '..', '.', 'a/b', 'a\\b', 'x\u0000y', 'x'.repeat(121), 5]) {
    assert.throws(() => cleanName(bad, 'file'), (error) => error.fileLibrary?.code === 'invalid_name');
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
  };
}

async function signIn(who) {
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
      deviceName: 'File sharing integration test',
    }),
  });
  assert.equal(response.status, 201);
  who.token = (await response.json()).token;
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

// Opens an authenticated realtime connection and counts shared-file signals.
async function listenForFileSignals(token) {
  const socket = new WebSocket(
    `ws://127.0.0.1:${port}/socket.io/?EIO=4&transport=websocket`,
  );
  const state = { count: 0, payloads: [], close: () => socket.close() };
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
        if (values[0] === 'files:changed') {
          state.count += 1;
          state.payloads.push(values[1]);
        }
      }
    });
    socket.on('error', reject);
  });
  return state;
}

const server = spawn(process.execPath, ['src/server.js'], {
  cwd: path.resolve(__dirname, '..'),
  env: {
    ...process.env,
    PORT: String(port),
    DB_PATH: dbPath,
    DATA_ROOT: dataRoot,
    UPLOAD_RATE_LIMIT_MAX: '200',
    AUTH_RATE_LIMIT_MAX: '100',
    CHALLENGE_RATE_LIMIT_MAX: '100',
    CONTENT_MUTATION_RATE_LIMIT_MAX: '500',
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

function settle() {
  return new Promise((resolve) => setTimeout(resolve, 200));
}

async function upload(who, name, bytes, folderId) {
  const form = new FormData();
  form.append('file', new Blob([bytes]), name);
  const query = folderId ? `?folderId=${folderId}` : '';
  const response = await fetch(`${baseUrl}/api/files/upload${query}`, {
    method: 'POST',
    headers: { Authorization: `Bearer ${who.token}` },
    body: form,
  });
  let json = {};
  try {
    json = await response.json();
  } catch (_) {
    // No body.
  }
  return { status: response.status, json };
}

async function download(who, id) {
  const response = await fetch(`${baseUrl}/api/files/items/${id}/content`, {
    headers: who?.token ? { Authorization: `Bearer ${who.token}` } : {},
  });
  return {
    status: response.status,
    headers: response.headers,
    bytes: Buffer.from(await response.arrayBuffer()),
  };
}

async function run() {
  checkNames();
  checkMigrationFromSchema10();
  await waitForServer();

  const owner = identity('fileowner');
  const member = identity('filemember');
  await signIn(owner);
  await signIn(member);

  for (const [method, route] of [
    ['GET', '/api/files'],
    ['PATCH', '/api/files/settings'],
    ['GET', '/api/files/list'],
    ['POST', '/api/files/folders'],
    ['PATCH', '/api/files/folders/1'],
    ['DELETE', '/api/files/folders/1'],
    ['POST', '/api/files/upload'],
    ['GET', '/api/files/items/1/content'],
    ['PATCH', '/api/files/items/1'],
    ['DELETE', '/api/files/items/1'],
  ]) {
    const response = await call(null, method, route, method === 'GET' ? undefined : {});
    assert.equal(response.status, 401, `${method} ${route}`);
  }

  // Off by default.
  let ownerView = await call(owner, 'GET', '/api/files');
  assert.equal(ownerView.status, 200);
  assert.equal(ownerView.json.library.enabled, false);
  assert.equal(ownerView.json.library.canManage, true);
  assert.equal(ownerView.json.library.canView, false);
  let memberView = await call(member, 'GET', '/api/files');
  assert.deepEqual(memberView.json.library, {
    enabled: false,
    canManage: false,
    canView: false,
    canUpload: false,
  });
  assert.equal((await call(member, 'GET', '/api/files/list')).status, 403);
  assert.equal((await upload(member, 'a.txt', 'hi')).status, 403);

  // Only the owner changes settings, and bad settings are refused.
  const memberPatch = await call(member, 'PATCH', '/api/files/settings', { enabled: true });
  assert.equal(memberPatch.status, 403);
  for (const bad of [
    { enabled: 'yes' },
    { viewRoles: ['admin'] },
    { maxTotalBytes: 10 },
    { maxFileBytes: 'big' },
    { maxTotalBytes: 2 * 1024 * 1024, maxFileBytes: 4 * 1024 * 1024 },
  ]) {
    const refused = await call(owner, 'PATCH', '/api/files/settings', bad);
    assert.equal(refused.status, 400, JSON.stringify(bad));
  }

  const ownerSignals = await listenForFileSignals(owner.token);
  const memberSignals = await listenForFileSignals(member.token);
  try {
    const enabled = await call(owner, 'PATCH', '/api/files/settings', { enabled: true });
    assert.equal(enabled.status, 200);
    assert.equal(enabled.json.library.canView, true);
    await settle();
    assert.equal(memberSignals.count, 1);
    memberView = await call(member, 'GET', '/api/files');
    assert.equal(memberView.json.library.canView, true);
    assert.equal(memberView.json.library.canUpload, true);
    assert.equal(memberView.json.library.canManage, false);
    assert.equal(memberView.json.library.viewRoles, undefined);

    // A member uploads; everyone sees it and can download the same bytes.
    const content = crypto.randomBytes(200 * 1024);
    const first = await upload(member, 'notes ünïcode.bin', content);
    assert.equal(first.status, 201, JSON.stringify(first.json));
    assert.equal(first.json.file.name, 'notes ünïcode.bin');
    assert.equal(first.json.file.sizeBytes, content.length);
    assert.equal(first.json.file.canChange, true);
    assert.equal(
      first.json.file.sha256,
      crypto.createHash('sha256').update(content).digest('hex'),
    );
    await settle();
    assert.ok(ownerSignals.count >= 2);
    const fetched = await download(owner, first.json.file.id);
    assert.equal(fetched.status, 200);
    assert.ok(fetched.bytes.equals(content));
    assert.equal(fetched.headers.get('content-type'), 'application/octet-stream');
    assert.match(fetched.headers.get('content-disposition'), /^attachment;/);
    assert.equal((await download(null, first.json.file.id)).status, 401);

    // The same name again gets a number, not an overwrite.
    const second = await upload(owner, 'notes ünïcode.bin', 'other');
    assert.equal(second.status, 201);
    assert.equal(second.json.file.name, 'notes ünïcode (2).bin');

    // Names never become paths: a path is cut down to its last part.
    const sneaky = await upload(member, '../../etc/passwd', 'x');
    assert.equal(sneaky.status, 201);
    assert.equal(sneaky.json.file.name, 'passwd');
    assert.equal(
      (await call(member, 'DELETE', `/api/files/items/${sneaky.json.file.id}`)).status,
      200,
    );

    // Folders.
    const docs = await call(member, 'POST', '/api/files/folders', { name: 'Docs' });
    assert.equal(docs.status, 201);
    const docsId = docs.json.folder.id;
    assert.equal((await call(owner, 'POST', '/api/files/folders', { name: 'docs' })).status, 409);
    const inner = await call(owner, 'POST', '/api/files/folders', { name: 'Inner', parentId: docsId });
    assert.equal(inner.status, 201);
    assert.equal(
      (await call(owner, 'POST', '/api/files/folders', { name: 'x', parentId: '999' })).status,
      404,
    );
    const nested = await upload(member, 'deep.txt', 'deep', inner.json.folder.id);
    assert.equal(nested.status, 201);
    assert.equal(nested.json.file.folderId, inner.json.folder.id);
    let listing = await call(member, 'GET', `/api/files/list?folderId=${inner.json.folder.id}`);
    assert.equal(listing.status, 200);
    assert.deepEqual(listing.json.trail.map((entry) => entry.name), ['Docs', 'Inner']);
    assert.deepEqual(listing.json.files.map((file) => file.name), ['deep.txt']);
    listing = await call(member, 'GET', '/api/files/list');
    assert.deepEqual(listing.json.folders.map((folder) => folder.name), ['Docs']);
    assert.equal(listing.json.files.length, 2);
    const ownersFile = listing.json.files.find((file) => file.id === second.json.file.id);
    assert.equal(ownersFile.canChange, false);

    // A folder cannot move inside itself.
    const loop = await call(owner, 'PATCH', `/api/files/folders/${docsId}`, {
      parentId: inner.json.folder.id,
    });
    assert.equal(loop.status, 400);
    assert.equal(loop.json.error.code, 'invalid_move');

    // Members change only their own things.
    assert.equal(
      (await call(member, 'PATCH', `/api/files/items/${second.json.file.id}`, { name: 'mine.bin' })).status,
      403,
    );
    assert.equal((await call(member, 'DELETE', `/api/files/items/${second.json.file.id}`)).status, 403);
    const renamed = await call(member, 'PATCH', `/api/files/items/${first.json.file.id}`, {
      name: 'renamed.bin',
      folderId: docsId,
    });
    assert.equal(renamed.status, 200);
    assert.equal(renamed.json.file.name, 'renamed.bin');
    assert.equal(renamed.json.file.folderId, docsId);
    assert.equal(
      (await call(member, 'PATCH', `/api/files/items/${first.json.file.id}`, { name: 'inner' })).status,
      409,
    );
    // Members cannot delete a folder that still has things in it.
    const notEmpty = await call(member, 'DELETE', `/api/files/folders/${docsId}`);
    assert.equal(notEmpty.status, 409);
    assert.equal(notEmpty.json.error.code, 'folder_not_empty');

    // Limits.
    assert.equal(
      (await call(owner, 'PATCH', '/api/files/settings', {
        maxTotalBytes: 2 * 1024 * 1024,
        maxFileBytes: 1024 * 1024,
      })).status,
      200,
    );
    const tooBig = await upload(member, 'big.bin', crypto.randomBytes(1024 * 1024 + 10));
    assert.equal(tooBig.status, 413);
    assert.equal(tooBig.json.error.code, 'file_too_large');
    assert.equal((await upload(member, 'fill.bin', crypto.randomBytes(1000 * 1024))).status, 201);
    const full = await upload(member, 'more.bin', crypto.randomBytes(1000 * 1024));
    assert.equal(full.status, 413);
    assert.equal(full.json.error.code, 'files_storage_full');

    // The owner's storage view counts shared files.
    const storage = await call(owner, 'GET', '/api/server/storage');
    assert.equal(storage.status, 200);
    assert.ok(storage.json.storage.usage.sharedFileBytes > content.length);

    // Upload and view roles.
    await call(owner, 'PATCH', '/api/files/settings', { uploadRoles: ['owner'] });
    memberView = await call(member, 'GET', '/api/files');
    assert.equal(memberView.json.library.canUpload, false);
    assert.equal((await upload(member, 'no.txt', 'no')).status, 403);
    assert.equal((await call(member, 'POST', '/api/files/folders', { name: 'No' })).status, 403);
    assert.equal((await download(member, second.json.file.id)).status, 200);
    await call(owner, 'PATCH', '/api/files/settings', { viewRoles: ['owner'] });
    assert.equal((await download(member, second.json.file.id)).status, 403);
    assert.equal((await call(member, 'GET', '/api/files/list')).status, 403);
    memberView = await call(member, 'GET', '/api/files');
    assert.equal(memberView.json.library.canView, false);
    assert.equal(memberView.json.library.usedBytes, undefined);

    // The owner deletes a folder with everything in it; its content is gone.
    const storedBefore = fs.readdirSync(
      path.join(dataRoot, fs.readdirSync(dataRoot).find((name) => !name.endsWith('.db')), 'storage', 'root'),
    ).length;
    const removed = await call(owner, 'DELETE', `/api/files/folders/${docsId}`);
    assert.equal(removed.status, 200);
    assert.equal(removed.json.removedFiles, 2);
    await settle();
    const serverDir = fs.readdirSync(dataRoot).find((name) =>
      fs.existsSync(path.join(dataRoot, name, 'storage', 'root')),
    );
    assert.equal(
      fs.readdirSync(path.join(dataRoot, serverDir, 'storage', 'root')).length,
      storedBefore - 2,
    );
    assert.equal(
      fs.readdirSync(path.join(dataRoot, serverDir, 'storage', 'incoming')).length,
      0,
    );
    assert.equal((await download(owner, nested.json.file.id)).status, 404);
  } finally {
    ownerSignals.close();
    memberSignals.close();
  }
}

run()
  .then(() => {
    console.log('File sharing integration test passed.');
  })
  .catch((error) => {
    console.error(error);
    if (serverErrors) console.error(serverErrors);
    process.exitCode = 1;
  })
  .finally(() => {
    server.kill('SIGTERM');
    fs.rmSync(testDir, { recursive: true, force: true });
  });
