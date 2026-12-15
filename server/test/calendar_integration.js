const assert = require('assert');
const crypto = require('crypto');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawn } = require('child_process');

const Database = require('better-sqlite3');
const nacl = require('tweetnacl');
const WebSocket = require('ws');

const {
  configureHostTimeZone,
  formatWall,
  hostTimeZone,
  isValidTimeZone,
  listTimeZones,
  readSettings,
  wallToUtcMs,
} = require('../src/calendar');
const { createDb, CURRENT_SCHEMA_VERSION } = require('../src/db');

const port = 4186;
const baseUrl = `http://127.0.0.1:${port}`;
const testDir = fs.mkdtempSync(path.join(os.tmpdir(), 'yappa-calendar-test-'));
const dbPath = path.join(testDir, 'test.db');
const password = 'strong-passphrase';
// The server under test runs on a host in Berlin, as the host-side scripts
// would record it next to the database.
const hostZoneFile = path.join(testDir, 'host-timezone');
fs.writeFileSync(hostZoneFile, 'Europe/Berlin\n');
configureHostTimeZone({ file: hostZoneFile });

function utc(wall, timeZone) {
  return new Date(wallToUtcMs(wall, timeZone)).toISOString();
}

function checkTimeZoneMath() {
  const chicago = 'America/Chicago';
  assert.equal(
    utc({ year: 2026, month: 12, day: 12, hour: 20, minute: 0 }, chicago),
    '2026-12-13T02:00:00.000Z',
  );
  assert.equal(
    utc({ year: 2026, month: 7, day: 4, hour: 9, minute: 15 }, chicago),
    '2026-07-04T14:15:00.000Z',
  );
  // 02:30 does not exist on the spring-forward day: it moves to 03:30 CDT.
  assert.equal(
    utc({ year: 2026, month: 3, day: 8, hour: 2, minute: 30 }, chicago),
    '2026-03-08T08:30:00.000Z',
  );
  // 01:30 happens twice on the fall-back day: the first one (CDT) is used.
  assert.equal(
    utc({ year: 2026, month: 11, day: 1, hour: 1, minute: 30 }, chicago),
    '2026-11-01T06:30:00.000Z',
  );
  assert.equal(
    utc({ year: 2026, month: 1, day: 1, hour: 0, minute: 0 }, 'Asia/Kolkata'),
    '2025-12-31T18:30:00.000Z',
  );
  assert.equal(
    formatWall(Date.parse('2026-12-13T02:00:00.000Z'), chicago),
    '2026-12-12T20:00',
  );
  assert.equal(isValidTimeZone('America/Chicago'), true);
  assert.equal(isValidTimeZone('UTC'), true);
  assert.equal(isValidTimeZone('Mars/Olympus_Mons'), false);
  assert.equal(isValidTimeZone('../../etc/passwd'), false);
  assert.equal(isValidTimeZone(''), false);
  assert.equal(isValidTimeZone(7), false);
  assert.ok(listTimeZones().includes('UTC'));
  assert.ok(listTimeZones().includes('Europe/London'));
}

// A database written by the previous schema gains the calendar tables, keeps
// its existing rows, and starts with the calendar switched off.
function checkMigrationFromSchema6() {
  const migrationPath = path.join(testDir, 'schema6.db');
  const defaults = {
    serverName: 'Migration test',
    serverDescription: 'Schema 6 fixture',
  };
  let db = createDb(migrationPath, defaults);
  db.prepare(`
    INSERT INTO users (username, username_normalized, password_hash, role, created_at)
    VALUES ('keeper', 'keeper', 'not-a-real-hash', 'owner', ?)
  `).run(new Date().toISOString());
  const channelsBefore = db
    .prepare('SELECT COUNT(*) AS value FROM channels')
    .get().value;
  db.exec(`
    DROP TABLE calendar_events;
    DROP TABLE calendar_settings;
    DELETE FROM schema_migrations WHERE version >= 7;
    INSERT OR IGNORE INTO schema_migrations (version, applied_at)
    VALUES (6, '2026-09-29T00:00:00.000Z');
  `);
  assert.equal(
    db.prepare('SELECT MAX(version) AS value FROM schema_migrations').get()
      .value,
    6,
  );
  db.close();

  db = createDb(migrationPath, defaults);
  try {
    assert.ok(CURRENT_SCHEMA_VERSION >= 7);
    assert.equal(
      db.prepare('SELECT MAX(version) AS value FROM schema_migrations').get()
        .value,
      CURRENT_SCHEMA_VERSION,
    );
    assert.equal(
      db.prepare("SELECT username FROM users WHERE username = 'keeper'").get()
        .username,
      'keeper',
    );
    assert.equal(
      db.prepare('SELECT COUNT(*) AS value FROM channels').get().value,
      channelsBefore,
    );
    assert.equal(
      db.prepare('SELECT COUNT(*) AS value FROM calendar_events').get().value,
      0,
    );
    const settings = readSettings(db);
    assert.equal(settings.enabled, false);
    assert.equal(settings.timezoneMode, 'host');
    assert.equal(settings.timezone, 'Europe/Berlin');
    assert.deepEqual(settings.viewRoles, ['owner', 'member']);
    assert.deepEqual(settings.editRoles, ['owner']);
  } finally {
    db.close();
  }
}

// A schema 10 database gains event colours and the attachment table and keeps
// its events.
function checkMigrationFromSchema10() {
  const migrationPath = path.join(testDir, 'schema10.db');
  const defaults = {
    serverName: 'Migration test',
    serverDescription: 'Schema 10 fixture',
  };
  let db = createDb(migrationPath, defaults);
  const now = new Date().toISOString();
  db.exec(`
    DROP TABLE calendar_attachments;
    ALTER TABLE calendar_events DROP COLUMN color;
    DELETE FROM schema_migrations WHERE version >= 11;
    INSERT OR IGNORE INTO schema_migrations (version, applied_at)
    VALUES (10, '2026-12-09T00:00:00.000Z');
  `);
  db.prepare(`
    INSERT INTO calendar_events (
      title, all_day, starts_at, ends_at, created_at, updated_at
    ) VALUES ('Old event', 1, '2026-12-01', '2026-12-01', ?, ?)
  `).run(now, now);
  db.close();

  db = createDb(migrationPath, defaults);
  try {
    assert.equal(
      db.prepare('SELECT MAX(version) AS value FROM schema_migrations').get()
        .value,
      CURRENT_SCHEMA_VERSION,
    );
    const row = db.prepare('SELECT title, color FROM calendar_events').get();
    assert.deepEqual({ ...row }, { title: 'Old event', color: '' });
    assert.equal(
      db.prepare('SELECT COUNT(*) AS value FROM calendar_attachments').get()
        .value,
      0,
    );
  } finally {
    db.close();
  }
}

// A schema 20 database gains the time zone mode. A calendar left on the old
// UTC default follows the host from now on; a zone the owner picked stays.
function checkMigrationFromSchema20() {
  for (const [stored, mode, effective] of [
    ['UTC', 'host', 'Europe/Berlin'],
    ['America/Chicago', 'custom', 'America/Chicago'],
  ]) {
    const migrationPath = path.join(testDir, `schema20-${mode}.db`);
    const defaults = {
      serverName: 'Migration test',
      serverDescription: 'Schema 20 fixture',
    };
    let db = createDb(migrationPath, defaults);
    readSettings(db);
    db.exec(`
      ALTER TABLE calendar_settings DROP COLUMN timezone_mode;
      DELETE FROM schema_migrations WHERE version >= 21;
      INSERT OR IGNORE INTO schema_migrations (version, applied_at)
      VALUES (20, '2026-12-14T00:00:00.000Z');
    `);
    db.prepare('UPDATE calendar_settings SET timezone = ?, enabled = 1').run(
      stored,
    );
    db.close();

    db = createDb(migrationPath, defaults);
    try {
      assert.equal(
        db.prepare('SELECT MAX(version) AS value FROM schema_migrations').get()
          .value,
        CURRENT_SCHEMA_VERSION,
      );
      const settings = readSettings(db);
      assert.equal(settings.enabled, true);
      assert.equal(settings.timezoneMode, mode, stored);
      assert.equal(settings.customTimezone, stored);
      assert.equal(settings.timezone, effective);
      assert.equal(settings.hostTimezone, 'Europe/Berlin');
    } finally {
      db.close();
    }
  }
}

// The host zone comes from the scripts' file, then the environment, and is
// re-read after the cache expires so a host that moves is followed.
function checkHostTimeZone() {
  const file = path.join(testDir, 'host-timezone-check');
  const savedHost = process.env.YAPPA_HOST_TIMEZONE;
  try {
    fs.writeFileSync(file, 'Asia/Tokyo\n');
    configureHostTimeZone({ file });
    assert.equal(hostTimeZone({ now: 1_000_000 }), 'Asia/Tokyo');
    fs.writeFileSync(file, 'America/Denver\n');
    assert.equal(hostTimeZone({ now: 1_010_000 }), 'Asia/Tokyo');
    assert.equal(hostTimeZone({ now: 1_100_000 }), 'America/Denver');
    // An operator's YAPPA_HOST_TIMEZONE wins over the detected zone.
    process.env.YAPPA_HOST_TIMEZONE = 'Australia/Sydney';
    assert.equal(hostTimeZone({ now: 1_200_000 }), 'Australia/Sydney');
    // An invalid override and junk in the file are both ignored.
    process.env.YAPPA_HOST_TIMEZONE = 'Not/AZone';
    assert.equal(hostTimeZone({ now: 1_300_000 }), 'America/Denver');
    fs.writeFileSync(file, '../../etc/passwd\n');
    assert.ok(isValidTimeZone(hostTimeZone({ now: 1_400_000 })));
    assert.notEqual(hostTimeZone({ now: 1_500_000 }), '../../etc/passwd');
  } finally {
    if (savedHost === undefined) delete process.env.YAPPA_HOST_TIMEZONE;
    else process.env.YAPPA_HOST_TIMEZONE = savedHost;
    configureHostTimeZone({ file: hostZoneFile });
  }
}

async function upload(who, name, type, content) {
  const form = new FormData();
  form.append('file', new Blob([content], { type }), name);
  const headers = {};
  if (who?.token) headers.Authorization = `Bearer ${who.token}`;
  const response = await fetch(`${baseUrl}/api/calendar/attachments`, {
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

function storedCalendarFiles() {
  const roots = fs
    .readdirSync(testDir, { withFileTypes: true })
    .filter((entry) => entry.isDirectory());
  const files = [];
  const walk = (dir) => {
    for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
      const full = path.join(dir, entry.name);
      if (entry.isDirectory()) walk(full);
      else if (full.includes(`${path.sep}calendar-attachments${path.sep}`)) {
        files.push(full);
      }
    }
  };
  for (const root of roots) walk(path.join(testDir, root.name));
  return files.sort();
}

// Colours, linked details and attached files. Members can edit at this point.
async function checkColorsAndAttachments(owner, member, range) {
  const base = {
    title: 'Movie night',
    description: 'Tickets: [here](https://example.com/tickets) **bring cash**',
    allDay: true,
    start: '2026-12-18',
    end: '2026-12-18',
  };
  for (const color of ['red', '#12345', '#GGGGGG', 7, '#1234567']) {
    const bad = await call(owner, 'POST', '/api/calendar/events', {
      ...base,
      color,
    });
    assert.equal(bad.status, 400, String(color));
    assert.equal(bad.json.error.code, 'invalid_event_color');
  }

  // Uploads need a signed-in account that can edit the calendar.
  assert.equal((await upload(null, 'a.txt', 'text/plain', 'x')).status, 401);
  const image = await upload(owner, 'poster.png', 'image/png', 'not-really-a-png');
  assert.equal(image.status, 201);
  assert.equal(image.json.attachment.kind, 'image');
  assert.equal(image.json.attachment.name, 'poster.png');
  assert.match(
    image.json.attachment.url,
    /^\/api\/calendar\/attachments\/\d+\/content\?/,
  );
  const notes = await upload(member, 'notes.txt', 'text/plain', 'Seats 4-7');
  assert.equal(notes.status, 201);
  const blocked = await upload(owner, 'run.exe', 'application/x-msdownload', 'MZ');
  assert.equal(blocked.status, 400);
  assert.equal(blocked.json.error.code, 'attachment_type_not_allowed');

  // A pending upload can be fetched only by the account that uploaded it.
  const pendingAsOwner = await fetch(`${baseUrl}${image.json.attachment.url}`);
  assert.equal(pendingAsOwner.status, 200);
  assert.equal(await pendingAsOwner.text(), 'not-really-a-png');
  const forged = image.json.attachment.url.replace(/signature=[^&]+/, `signature=${'A'.repeat(43)}`);
  assert.equal((await fetch(`${baseUrl}${forged}`)).status, 403);

  // Someone else's pending upload cannot be attached.
  const stolen = await call(owner, 'POST', '/api/calendar/events', {
    ...base,
    attachmentIds: [notes.json.attachment.id],
  });
  assert.equal(stolen.status, 400);
  assert.equal(stolen.json.error.code, 'invalid_event_attachments');
  const tooMany = await call(owner, 'POST', '/api/calendar/events', {
    ...base,
    attachmentIds: Array.from({ length: 11 }, (_, index) => String(index + 1)),
  });
  assert.equal(tooMany.status, 400);

  const created = await call(owner, 'POST', '/api/calendar/events', {
    ...base,
    color: '#3B82F6',
    attachmentIds: [image.json.attachment.id],
  });
  assert.equal(created.status, 201);
  const event = created.json.event;
  assert.equal(event.color, '#3b82f6');
  assert.equal(event.description, base.description);
  assert.deepEqual(
    event.attachments.map((item) => item.name),
    ['poster.png'],
  );

  // Members read the colour and fetch the file through their own link.
  const listed = await call(member, 'GET', range);
  const seen = listed.json.events.find((item) => item.id === event.id);
  assert.equal(seen.color, '#3b82f6');
  assert.equal(seen.attachments.length, 1);
  assert.match(seen.attachments[0].url, new RegExp(`user=${'\\d+'}`));
  const memberFetch = await fetch(`${baseUrl}${seen.attachments[0].url}`);
  assert.equal(memberFetch.status, 200);
  assert.equal(memberFetch.headers.get('x-content-type-options'), 'nosniff');

  // Editing replaces the list: the member swaps the poster for their notes.
  const posterUrl = seen.attachments[0].url;
  assert.equal(storedCalendarFiles().length, 2);
  const edited = await call(member, 'PATCH', `/api/calendar/events/${event.id}`, {
    ...base,
    color: '',
    attachmentIds: [notes.json.attachment.id],
  });
  assert.equal(edited.status, 200);
  assert.equal(edited.json.event.color, '');
  assert.deepEqual(
    edited.json.event.attachments.map((item) => item.name),
    ['notes.txt'],
  );
  await settle();
  assert.equal(storedCalendarFiles().length, 1);
  assert.equal((await fetch(`${baseUrl}${posterUrl}`)).status, 404);

  // Leaving attachmentIds out keeps the files as they are.
  const kept = await call(owner, 'PATCH', `/api/calendar/events/${event.id}`, {
    ...base,
    title: 'Movie night!',
  });
  assert.equal(kept.json.event.attachments.length, 1);

  // Hiding the calendar from members also stops their links working.
  const notesUrl = (await call(member, 'GET', range)).json.events.find(
    (item) => item.id === event.id,
  ).attachments[0].url;
  await call(owner, 'PATCH', '/api/calendar/settings', { viewRoles: ['owner'] });
  assert.equal((await fetch(`${baseUrl}${notesUrl}`)).status, 403);
  assert.equal((await upload(member, 'b.txt', 'text/plain', 'x')).status, 403);
  await call(owner, 'PATCH', '/api/calendar/settings', {
    viewRoles: ['owner', 'member'],
  });

  // Deleting the event deletes its files.
  assert.equal(
    (await call(owner, 'DELETE', `/api/calendar/events/${event.id}`)).status,
    200,
  );
  await settle();
  assert.deepEqual(storedCalendarFiles(), []);
  assert.equal((await fetch(`${baseUrl}${notesUrl}`)).status, 404);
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
      deviceName: 'Calendar integration test',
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

// Opens an authenticated realtime connection and counts calendar signals.
async function listenForCalendarSignals(token) {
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
        if (values[0] === 'calendar:changed') {
          state.count += 1;
          state.payloads.push(values[1]);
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

async function run() {
  checkTimeZoneMath();
  checkMigrationFromSchema6();
  checkMigrationFromSchema10();
  checkMigrationFromSchema20();
  checkHostTimeZone();
  await waitForServer();

  const owner = identity('calowner');
  const member = identity('calmember');
  await signIn(owner);
  await signIn(member);

  // Signed-out requests learn nothing.
  for (const [method, route] of [
    ['GET', '/api/calendar'],
    ['GET', '/api/calendar/timezones'],
    ['PATCH', '/api/calendar/settings'],
    ['GET', '/api/calendar/events?from=2026-12-01&to=2026-12-31'],
    ['POST', '/api/calendar/events'],
    ['PATCH', '/api/calendar/events/1'],
    ['DELETE', '/api/calendar/events/1'],
  ]) {
    const response = await call(null, method, route, method === 'GET' ? undefined : {});
    assert.equal(response.status, 401, `${method} ${route}`);
  }

  // Off by default. The owner sees its configuration; a member sees nothing.
  let ownerView = await call(owner, 'GET', '/api/calendar');
  assert.equal(ownerView.status, 200);
  assert.match(ownerView.json.calendar.today, /^\d{4}-\d{2}-\d{2}$/);
  delete ownerView.json.calendar.today;
  assert.deepEqual(ownerView.json.calendar, {
    enabled: false,
    timezone: 'Europe/Berlin',
    timezoneMode: 'host',
    hostTimezone: 'Europe/Berlin',
    viewRoles: ['owner', 'member'],
    editRoles: ['owner'],
    availableRoles: ['owner', 'member'],
    canManage: true,
    canView: false,
    canEdit: false,
  });
  let memberView = await call(member, 'GET', '/api/calendar');
  assert.deepEqual(memberView.json.calendar, {
    enabled: false,
    canManage: false,
    canView: false,
    canEdit: false,
  });
  const range = '/api/calendar/events?from=2026-12-01&to=2026-12-31';
  assert.equal((await call(owner, 'GET', range)).status, 403);
  assert.equal((await call(member, 'GET', range)).status, 403);

  // Only the owner manages settings.
  const memberPatch = await call(member, 'PATCH', '/api/calendar/settings', {
    enabled: true,
  });
  assert.equal(memberPatch.status, 403);
  assert.equal(memberPatch.json.error.code, 'permission_required');
  assert.equal((await call(member, 'GET', '/api/calendar/timezones')).status, 403);
  const zones = await call(owner, 'GET', '/api/calendar/timezones');
  assert.equal(zones.status, 200);
  assert.ok(zones.json.timezones.includes('America/Chicago'));

  for (const bad of [
    { timezone: 'Mars/Olympus_Mons' },
    { timezone: 5 },
    { timezoneMode: 'local' },
    { enabled: 'yes' },
    { viewRoles: ['owner', 'moderator'] },
    { editRoles: 'member' },
  ]) {
    const response = await call(owner, 'PATCH', '/api/calendar/settings', bad);
    assert.equal(response.status, 400, JSON.stringify(bad));
  }

  const enabled = await call(owner, 'PATCH', '/api/calendar/settings', {
    enabled: true,
    timezone: 'America/Chicago',
  });
  assert.equal(enabled.status, 200);
  assert.equal(enabled.json.calendar.enabled, true);
  assert.equal(enabled.json.calendar.timezone, 'America/Chicago');
  assert.equal(enabled.json.calendar.timezoneMode, 'custom');
  assert.equal(enabled.json.calendar.hostTimezone, 'Europe/Berlin');
  assert.equal(enabled.json.calendar.canEdit, true);

  // By default members can look but not change anything.
  memberView = await call(member, 'GET', '/api/calendar');
  assert.match(memberView.json.calendar.today, /^\d{4}-\d{2}-\d{2}$/);
  delete memberView.json.calendar.today;
  assert.deepEqual(memberView.json.calendar, {
    enabled: true,
    timezone: 'America/Chicago',
    canManage: false,
    canView: true,
    canEdit: false,
  });

  const timed = {
    title: '  Game night  ',
    description: 'Bring snacks.\r\nVoice deck: Gaming',
    location: 'Gaming deck',
    allDay: false,
    start: '2026-12-12T20:00',
    end: '2026-12-12T23:30',
  };
  const memberCreate = await call(member, 'POST', '/api/calendar/events', timed);
  assert.equal(memberCreate.status, 403);
  assert.equal(memberCreate.json.error.code, 'calendar_edit_forbidden');

  const created = await call(owner, 'POST', '/api/calendar/events', timed);
  assert.equal(created.status, 201);
  const event = created.json.event;
  assert.equal(event.title, 'Game night');
  assert.equal(event.description, 'Bring snacks.\nVoice deck: Gaming');
  assert.equal(event.allDay, false);
  assert.equal(event.startsAt, '2026-12-13T02:00:00.000Z');
  assert.equal(event.endsAt, '2026-12-13T05:30:00.000Z');
  assert.equal(event.startLocal, '2026-12-12T20:00');
  assert.equal(event.endLocal, '2026-12-12T23:30');
  assert.equal(event.createdBy.name, 'calowner');

  const allDay = await call(owner, 'POST', '/api/calendar/events', {
    title: 'Trip',
    allDay: true,
    start: '2026-12-30',
    end: '2027-01-02',
  });
  assert.equal(allDay.status, 201);
  assert.equal(allDay.json.event.startsAt, null);
  assert.equal(allDay.json.event.startLocal, '2026-12-30');
  assert.equal(allDay.json.event.endLocal, '2027-01-02');

  // Invalid events are refused and store nothing.
  const invalidEvents = [
    { ...timed, title: '   ' },
    { ...timed, title: 'x'.repeat(121) },
    { ...timed, description: 'x'.repeat(2001) },
    { ...timed, location: 'x'.repeat(201) },
    { ...timed, allDay: 'no' },
    { ...timed, start: '2026-12-12 20:00' },
    { ...timed, start: '2026-02-30T20:00' },
    { ...timed, end: '2026-12-12T19:59' },
    { ...timed, end: '2028-12-12T20:00' },
    { ...timed, title: 42 },
    { title: 'Bad day', allDay: true, start: '2026-12-31', end: '2026-12-30' },
    { title: 'Bad day', allDay: true, start: '2026-12-31T10:00', end: '2026-12-31' },
  ];
  for (const bad of invalidEvents) {
    const response = await call(owner, 'POST', '/api/calendar/events', bad);
    assert.equal(response.status, 400, JSON.stringify(bad).slice(0, 120));
  }

  // Both roles read the same month; December holds both events.
  for (const who of [owner, member]) {
    const december = await call(who, 'GET', range);
    assert.equal(december.status, 200);
    assert.equal(december.json.timezone, 'America/Chicago');
    assert.deepEqual(
      december.json.events.map((item) => item.title),
      ['Trip', 'Game night'],
    );
  }
  // The trip runs into January; game night does not.
  const january = await call(
    member,
    'GET',
    '/api/calendar/events?from=2027-01-01&to=2027-01-31',
  );
  assert.deepEqual(january.json.events.map((item) => item.title), ['Trip']);
  // A late-evening event belongs to its calendar day, not its UTC day.
  const oneDay = await call(
    member,
    'GET',
    '/api/calendar/events?from=2026-12-13&to=2026-12-13',
  );
  assert.deepEqual(oneDay.json.events, []);
  for (const badRange of [
    '/api/calendar/events',
    '/api/calendar/events?from=2026-12-31&to=2026-12-01',
    '/api/calendar/events?from=2026-01-01&to=2026-12-31',
    '/api/calendar/events?from=tomorrow&to=2026-12-31',
  ]) {
    assert.equal((await call(owner, 'GET', badRange)).status, 400, badRange);
  }

  // Editing and deleting follow the same permission.
  const eventRoute = `/api/calendar/events/${event.id}`;
  assert.equal(
    (await call(member, 'PATCH', eventRoute, { ...timed, title: 'Hijack' })).status,
    403,
  );
  assert.equal((await call(member, 'DELETE', eventRoute)).status, 403);
  const edited = await call(owner, 'PATCH', eventRoute, {
    ...timed,
    title: 'Game night (moved)',
    start: '2026-12-13T19:00',
    end: '2026-12-13T22:00',
  });
  assert.equal(edited.status, 200);
  assert.equal(edited.json.event.title, 'Game night (moved)');
  assert.equal(edited.json.event.startsAt, '2026-12-14T01:00:00.000Z');
  for (const missing of ['999999', 'abc', '1e3', '-1']) {
    const response = await call(
      owner,
      'PATCH',
      `/api/calendar/events/${missing}`,
      timed,
    );
    assert.equal(response.status, 404, missing);
  }

  // Letting members edit.
  const shared = await call(owner, 'PATCH', '/api/calendar/settings', {
    editRoles: ['owner', 'member'],
  });
  assert.deepEqual(shared.json.calendar.editRoles, ['owner', 'member']);
  const memberEvent = await call(member, 'POST', '/api/calendar/events', {
    title: 'Member plan',
    allDay: true,
    start: '2026-12-20',
    end: '2026-12-20',
  });
  assert.equal(memberEvent.status, 201);
  assert.equal(memberEvent.json.event.createdBy.name, 'calmember');
  assert.equal(
    (await call(member, 'DELETE', `/api/calendar/events/${memberEvent.json.event.id}`))
      .status,
    200,
  );

  await checkColorsAndAttachments(owner, member, range);

  // Changing the time zone moves wall-clock times, not the instants.
  await call(owner, 'PATCH', '/api/calendar/settings', {
    timezone: 'America/New_York',
  });
  const moved = await call(owner, 'GET', range);
  const movedNight = moved.json.events.find((item) => item.id === event.id);
  assert.equal(movedNight.startsAt, '2026-12-14T01:00:00.000Z');
  assert.equal(movedNight.startLocal, '2026-12-13T20:00');

  // Following the server's host again reads the same instant in Berlin, and
  // the chosen zone is kept for when the owner switches back.
  const followHost = await call(owner, 'PATCH', '/api/calendar/settings', {
    timezoneMode: 'host',
  });
  assert.equal(followHost.status, 200);
  assert.equal(followHost.json.calendar.timezoneMode, 'host');
  assert.equal(followHost.json.calendar.timezone, 'Europe/Berlin');
  const berlin = await call(owner, 'GET', range);
  assert.equal(berlin.json.timezone, 'Europe/Berlin');
  assert.equal(
    berlin.json.events.find((item) => item.id === event.id).startLocal,
    '2026-12-14T02:00',
  );
  const backToChosen = await call(owner, 'PATCH', '/api/calendar/settings', {
    timezoneMode: 'custom',
  });
  assert.equal(backToChosen.json.calendar.timezone, 'America/New_York');

  // Hiding the calendar from members removes their edit access too and
  // looks exactly like a calendar that is switched off.
  const hidden = await call(owner, 'PATCH', '/api/calendar/settings', {
    viewRoles: ['owner'],
  });
  assert.deepEqual(hidden.json.calendar.viewRoles, ['owner']);
  assert.deepEqual(hidden.json.calendar.editRoles, ['owner']);
  memberView = await call(member, 'GET', '/api/calendar');
  assert.deepEqual(memberView.json.calendar, {
    enabled: false,
    canManage: false,
    canView: false,
    canEdit: false,
  });
  const hiddenRead = await call(member, 'GET', range);
  assert.equal(hiddenRead.status, 403);
  assert.equal(hiddenRead.json.error.code, 'calendar_unavailable');
  assert.equal(
    (await call(member, 'POST', '/api/calendar/events', timed)).status,
    403,
  );
  assert.equal((await call(owner, 'GET', range)).status, 200);

  // Switching it off keeps the events for when it is switched back on.
  await call(owner, 'PATCH', '/api/calendar/settings', { enabled: false });
  assert.equal((await call(owner, 'GET', range)).status, 403);
  assert.equal(
    (await call(owner, 'POST', '/api/calendar/events', timed)).status,
    403,
  );
  await call(owner, 'PATCH', '/api/calendar/settings', {
    enabled: true,
    viewRoles: ['owner', 'member'],
  });
  const restored = await call(member, 'GET', range);
  assert.equal(restored.status, 200);
  assert.equal(restored.json.events.length, 2);

  // Realtime: a content-free signal. Event changes reach only accounts that
  // can view the calendar; settings changes reach everyone.
  const ownerSignals = await listenForCalendarSignals(owner.token);
  const memberSignals = await listenForCalendarSignals(member.token);
  try {
    const visible = await call(owner, 'POST', '/api/calendar/events', timed);
    assert.equal(visible.status, 201);
    await settle();
    assert.deepEqual([ownerSignals.count, memberSignals.count], [1, 1]);

    await call(owner, 'PATCH', '/api/calendar/settings', {
      viewRoles: ['owner'],
    });
    await settle();
    assert.deepEqual([ownerSignals.count, memberSignals.count], [2, 2]);

    const secret = await call(owner, 'POST', '/api/calendar/events', {
      ...timed,
      title: 'Owner only',
    });
    assert.equal(secret.status, 201);
    await settle();
    assert.deepEqual([ownerSignals.count, memberSignals.count], [3, 2]);

    await call(owner, 'PATCH', '/api/calendar/settings', {
      viewRoles: ['owner', 'member'],
    });
    await call(owner, 'DELETE', `/api/calendar/events/${visible.json.event.id}`);
    await call(owner, 'DELETE', `/api/calendar/events/${secret.json.event.id}`);
    await settle();
    assert.deepEqual([ownerSignals.count, memberSignals.count], [6, 5]);
    for (const payload of [...ownerSignals.payloads, ...memberSignals.payloads]) {
      assert.deepEqual(payload, {});
    }
  } finally {
    ownerSignals.close();
    memberSignals.close();
  }

  assert.equal((await call(owner, 'DELETE', eventRoute)).status, 200);
  assert.equal((await call(owner, 'DELETE', eventRoute)).status, 404);

  // The migration is journaled and the remaining event is still stored.
  const db = new Database(dbPath);
  try {
    assert.equal(
      db.prepare('SELECT MAX(version) AS value FROM schema_migrations').get()
        .value,
      CURRENT_SCHEMA_VERSION,
    );
    assert.equal(
      db.prepare('SELECT COUNT(*) AS value FROM calendar_events').get().value,
      1,
    );
  } finally {
    db.close();
  }
}

run()
  .then(() => {
    console.log('Calendar integration test passed.');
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
