const assert = require('assert');
const crypto = require('crypto');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawn } = require('child_process');

const nacl = require('tweetnacl');
const WebSocket = require('ws');

const { createDb, CURRENT_SCHEMA_VERSION } = require('../src/db');

const port = 4189;
const baseUrl = `http://127.0.0.1:${port}`;
const testDir = fs.mkdtempSync(path.join(os.tmpdir(), 'yappa-layout-test-'));
const dbPath = path.join(testDir, 'test.db');
const password = 'strong-passphrase';

function layoutRows(db) {
  return {
    categories: db
      .prepare('SELECT id, name, position FROM channel_categories ORDER BY position')
      .all(),
    channels: db
      .prepare('SELECT name, type, category_id FROM channels ORDER BY position')
      .all(),
    apps: db
      .prepare('SELECT app_id, category_id FROM server_app_placements')
      .all(),
  };
}

// A fresh database shows the same two groups older servers had, now as real
// categories, with the calendar placed above them.
function checkFreshDatabase() {
  const db = createDb(path.join(testDir, 'fresh.db'), {
    serverName: 'Fresh',
    serverDescription: 'Fresh layout',
  });
  try {
    const rows = layoutRows(db);
    assert.deepEqual(
      rows.categories.map((row) => row.name),
      ['Text Feeds', 'Voice Decks'],
    );
    const [text, voice] = rows.categories;
    for (const channel of rows.channels) {
      assert.equal(
        channel.category_id,
        channel.type === 'voice' ? voice.id : text.id,
        channel.name,
      );
    }
    assert.deepEqual(rows.apps, [
      { app_id: 'calendar', category_id: null },
      { app_id: 'files', category_id: null },
      { app_id: 'dj', category_id: null },
      { app_id: 'voices', category_id: null },
      { app_id: 'agents', category_id: null },
      { app_id: 'watch', category_id: null },
    ]);
  } finally {
    db.close();
  }
}

// A schema-8 database keeps its channels, which move into the two categories
// matching how the old client grouped them. Reopening does not seed again.
function checkMigrationFromSchema8() {
  const migrationPath = path.join(testDir, 'schema8.db');
  const defaults = { serverName: 'Migration', serverDescription: '8 to 9' };
  let db = createDb(migrationPath, defaults);
  db.exec(`
    INSERT INTO channels (name, type, position, created_at)
    VALUES ('late-text', 'text', 9, '2026-12-01T00:00:00.000Z');
    DROP INDEX IF EXISTS idx_channels_category;
    ALTER TABLE channels DROP COLUMN category_id;
    DROP TABLE channel_categories;
    DROP TABLE server_app_placements;
    DELETE FROM schema_migrations WHERE version >= 9;
    INSERT OR IGNORE INTO schema_migrations (version, applied_at)
    VALUES (8, '2026-12-09T00:00:00.000Z');
  `);
  const channelCount = db
    .prepare('SELECT COUNT(*) AS value FROM channels')
    .get().value;
  db.close();

  db = createDb(migrationPath, defaults);
  try {
    assert.equal(
      db.prepare('SELECT MAX(version) AS value FROM schema_migrations').get()
        .value,
      CURRENT_SCHEMA_VERSION,
    );
    const rows = layoutRows(db);
    assert.equal(rows.channels.length, channelCount);
    assert.deepEqual(
      rows.categories.map((row) => row.name),
      ['Text Feeds', 'Voice Decks'],
    );
    assert.ok(rows.channels.every((channel) => channel.category_id !== null));
    assert.equal(
      rows.channels.find((channel) => channel.name === 'late-text').category_id,
      rows.categories[0].id,
    );
    assert.equal(rows.apps.length, 6);
    // The owner deletes every category; reopening must not recreate them.
    db.exec('UPDATE channels SET category_id = NULL; DELETE FROM channel_categories;');
  } finally {
    db.close();
  }
  db = createDb(migrationPath, defaults);
  try {
    assert.equal(layoutRows(db).categories.length, 0);
  } finally {
    db.close();
  }
}

// A database that reached the current schema number on another branch
// without the category column still gets categories.
function checkCurrentVersionWithoutCategories() {
  const migrationPath = path.join(testDir, 'parallel.db');
  const defaults = { serverName: 'Parallel', serverDescription: 'No column' };
  let db = createDb(migrationPath, defaults);
  db.exec(`
    DROP INDEX IF EXISTS idx_channels_category;
    ALTER TABLE channels DROP COLUMN category_id;
    DROP TABLE channel_categories;
    DROP TABLE server_app_placements;
  `);
  db.close();
  db = createDb(migrationPath, defaults);
  try {
    const rows = layoutRows(db);
    assert.deepEqual(
      rows.categories.map((row) => row.name),
      ['Text Feeds', 'Voice Decks'],
    );
    assert.ok(rows.channels.every((channel) => channel.category_id !== null));
    assert.equal(rows.apps.length, 6);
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
      deviceName: 'Channel layout integration test',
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

// Opens an authenticated realtime connection and keeps the last
// server:update payload.
async function listenForServerUpdates(token) {
  const socket = new WebSocket(
    `ws://127.0.0.1:${port}/socket.io/?EIO=4&transport=websocket`,
  );
  const state = { hello: null, updates: [], close: () => socket.close() };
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
      } else if (packet.startsWith('44')) {
        clearTimeout(timer);
        reject(new Error(`Realtime authentication failed: ${packet}`));
      } else if (packet.startsWith('42')) {
        const values = JSON.parse(packet.slice(2));
        if (values[0] === 'server:hello') {
          state.hello = values[1];
          clearTimeout(timer);
          resolve();
        } else if (values[0] === 'server:update') {
          state.updates.push(values[1]);
        }
      }
    });
    socket.on('error', reject);
  });
  return state;
}

function settle() {
  return new Promise((resolve) => setTimeout(resolve, 200));
}

// Builds the request body for PUT /api/admin/channel-layout from a layout and
// channel list as the server sends them.
function layoutBody(layout, channels) {
  const itemsIn = (categoryId) =>
    [
      ...channels
        .filter((channel) => channel.categoryId === categoryId)
        .map((channel) => ({ type: 'channel', id: channel.id, position: channel.position })),
      ...layout.apps
        .filter((app) => app.categoryId === categoryId)
        .map((app) => ({ type: 'app', id: app.id, position: app.position })),
    ]
      .sort((a, b) => a.position - b.position)
      .map(({ type, id }) => ({ type, id }));
  return {
    uncategorized: itemsIn(null),
    categories: layout.categories.map((category) => ({
      id: category.id,
      items: itemsIn(category.id),
    })),
  };
}

async function run() {
  checkFreshDatabase();
  checkMigrationFromSchema8();
  checkCurrentVersionWithoutCategories();
  await waitForServer();

  const owner = identity('layoutowner');
  const member = identity('layoutmember');
  await signIn(owner);
  await signIn(member);

  // Signed-out and member requests are refused.
  const routes = [
    ['POST', '/api/admin/categories'],
    ['PATCH', '/api/admin/categories/1'],
    ['DELETE', '/api/admin/categories/1'],
    ['PUT', '/api/admin/channel-layout'],
  ];
  for (const [method, route] of routes) {
    assert.equal((await call(null, method, route, {})).status, 401, route);
    const refused = await call(member, method, route, { name: 'x' });
    assert.equal(refused.status, 403, route);
    assert.equal(refused.json.error.code, 'permission_required');
  }

  const watcher = await listenForServerUpdates(member.token);
  try {
    // Everyone receives the layout with the channel list.
    const hello = watcher.hello;
    assert.deepEqual(
      hello.layout.categories.map((category) => category.name),
      ['Text Feeds', 'Voice Decks'],
    );
    assert.deepEqual(
      hello.layout.apps.map((app) => [app.id, app.categoryId]),
      [['agents', null], ['calendar', null], ['dj', null], ['files', null], ['voices', null], ['watch', null]],
    );
    const [textFeeds, voiceDecks] = hello.layout.categories;
    assert.ok(hello.channels.every((channel) => channel.categoryId !== null));
    const listed = await call(member, 'GET', '/api/channels');
    assert.deepEqual(listed.json.layout, hello.layout);

    // Create, validate and rename a category.
    for (const name of ['', '   ', 'x'.repeat(41), 7]) {
      const bad = await call(owner, 'POST', '/api/admin/categories', { name });
      if (name === 7) {
        // Numbers are read as text; "7" is a valid name.
        assert.equal(bad.status, 201);
        await call(owner, 'DELETE', `/api/admin/categories/${bad.json.category.id}`);
        continue;
      }
      assert.equal(bad.status, 400, JSON.stringify(name));
      assert.equal(bad.json.error.code, 'invalid_category_name');
    }
    const created = await call(owner, 'POST', '/api/admin/categories', {
      name: '  Events   and  plans ',
    });
    assert.equal(created.status, 201);
    assert.equal(created.json.category.name, 'Events and plans');
    const events = created.json.category;
    assert.deepEqual(
      created.json.layout.categories.map((category) => category.name),
      ['Text Feeds', 'Voice Decks', 'Events and plans'],
    );
    const renamed = await call(
      owner,
      'PATCH',
      `/api/admin/categories/${events.id}`,
      { name: 'Events' },
    );
    assert.equal(renamed.status, 200);
    assert.equal(renamed.json.category.name, 'Events');
    assert.equal(
      (await call(owner, 'PATCH', '/api/admin/categories/99999', { name: 'Nope' }))
        .status,
      404,
    );
    await settle();
    const lastUpdate = watcher.updates[watcher.updates.length - 1];
    assert.ok(lastUpdate, 'members receive a server:update');
    assert.ok(
      lastUpdate.layout.categories.some((category) => category.name === 'Events'),
    );

    // A new channel joins the category of the last channel of its kind
    // unless the request names one.
    const voiceChannel = await call(owner, 'POST', '/api/admin/channels', {
      name: 'raid-night',
      type: 'voice',
    });
    assert.equal(voiceChannel.status, 201);
    assert.equal(voiceChannel.json.channel.categoryId, voiceDecks.id);
    const placed = await call(owner, 'POST', '/api/admin/channels', {
      name: 'event-chat',
      type: 'text',
      categoryId: events.id,
    });
    assert.equal(placed.json.channel.categoryId, events.id);
    const loose = await call(owner, 'POST', '/api/admin/channels', {
      name: 'loose-chat',
      type: 'text',
      categoryId: null,
    });
    assert.equal(loose.json.channel.categoryId, null);
    const badCategory = await call(owner, 'POST', '/api/admin/channels', {
      name: 'nowhere',
      type: 'text',
      categoryId: '99999',
    });
    assert.equal(badCategory.status, 400);
    assert.equal(badCategory.json.error.code, 'invalid_category');

    // Rearrange everything: move the calendar into Events, put Events first,
    // and move one text channel to the top of Voice Decks.
    let state = await call(owner, 'GET', '/api/channels');
    let body = layoutBody(state.json.layout, state.json.channels);
    const eventsGroup = body.categories.find((c) => c.id === events.id);
    const calendarItem = body.uncategorized.find(
      (item) => item.type === 'app' && item.id === 'calendar',
    );
    body.uncategorized = body.uncategorized.filter((item) => item !== calendarItem);
    eventsGroup.items.unshift(calendarItem);
    body.categories = [
      eventsGroup,
      ...body.categories.filter((c) => c.id !== events.id),
    ];
    const textGroup = body.categories.find((c) => c.id === textFeeds.id);
    const voiceGroup = body.categories.find((c) => c.id === voiceDecks.id);
    const movedText = textGroup.items.shift();
    voiceGroup.items.unshift(movedText);
    const saved = await call(owner, 'PUT', '/api/admin/channel-layout', body);
    assert.equal(saved.status, 200, JSON.stringify(saved.json));
    assert.deepEqual(layoutBody(saved.json.layout, saved.json.channels), body);
    assert.deepEqual(
      saved.json.layout.categories.map((category) => category.name),
      ['Events', 'Text Feeds', 'Voice Decks'],
    );
    assert.deepEqual(
      saved.json.layout.apps.map((app) => [app.id, app.categoryId]),
      [['agents', null], ['dj', null], ['files', null], ['voices', null], ['watch', null], ['calendar', events.id]],
    );

    // Layouts that leave something out, repeat it, or name unknown items
    // are refused and change nothing.
    const missingChannel = structuredClone(body);
    missingChannel.categories[1].items.pop();
    const duplicated = structuredClone(body);
    duplicated.uncategorized.push(duplicated.categories[1].items[0]);
    const unknownApp = structuredClone(body);
    unknownApp.uncategorized.push({ type: 'app', id: 'jukebox' });
    const missingCategory = structuredClone(body);
    missingCategory.categories.pop();
    const missingApp = structuredClone(body);
    missingApp.categories[0].items.shift();
    for (const [bad, status, code] of [
      [missingChannel, 409, 'layout_out_of_date'],
      [missingCategory, 409, 'layout_out_of_date'],
      [missingApp, 409, 'layout_out_of_date'],
      [duplicated, 400, 'invalid_layout'],
      [unknownApp, 400, 'invalid_layout'],
      [{ categories: 'nope' }, 400, 'invalid_layout'],
    ]) {
      const refused = await call(owner, 'PUT', '/api/admin/channel-layout', bad);
      assert.equal(refused.status, status, JSON.stringify(bad));
      assert.equal(refused.json.error.code, code);
    }
    state = await call(owner, 'GET', '/api/channels');
    assert.deepEqual(layoutBody(state.json.layout, state.json.channels), body);

    // Deleting a category keeps its channels and apps: they move, in order,
    // below the items that already had no category.
    const deleted = await call(owner, 'DELETE', `/api/admin/categories/${events.id}`);
    assert.equal(deleted.status, 200);
    assert.equal(deleted.json.deletedCategoryId, events.id);
    const after = layoutBody(deleted.json.layout, deleted.json.channels);
    assert.deepEqual(after.uncategorized, [
      ...body.uncategorized,
      ...eventsGroup.items,
    ]);
    assert.deepEqual(after.categories, body.categories.slice(1));
    assert.equal(
      (await call(owner, 'DELETE', `/api/admin/categories/${events.id}`)).status,
      404,
    );

    // Deleting a channel leaves the layout consistent.
    const removed = await call(
      owner,
      'DELETE',
      `/api/admin/channels/${placed.json.channel.id}`,
    );
    assert.equal(removed.status, 200);
    const finalBody = layoutBody(removed.json.layout, removed.json.channels);
    assert.equal(
      (await call(owner, 'PUT', '/api/admin/channel-layout', finalBody)).status,
      200,
    );
  } finally {
    watcher.close();
  }
}

run()
  .then(() => {
    console.log('Channel layout integration test passed.');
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
