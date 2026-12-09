const assert = require('assert');
const crypto = require('crypto');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawn } = require('child_process');

const Database = require('better-sqlite3');
const nacl = require('tweetnacl');
const WebSocket = require('ws');

const roles = require('../src/roles');

const port = 4191;
const baseUrl = `http://127.0.0.1:${port}`;
const testDir = fs.mkdtempSync(
  path.join(os.tmpdir(), 'yappa-roles-test-'),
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
      deviceName: 'Roles integration test',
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
    permissions: [],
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
        if (values[0] === 'permissions:update') {
          state.permissions.push(values[1]);
        }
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

function checkRoleModel() {
  const owner = { role: 'owner' };
  const admin = { role: 'admin' };
  const member = { role: 'member' };
  for (const permission of roles.PERMISSIONS) {
    assert.equal(roles.hasPermission(owner, permission), true, permission);
    assert.equal(roles.hasPermission(admin, permission), true, permission);
    assert.equal(roles.hasPermission(member, permission), false, permission);
  }
  for (const permission of roles.OWNER_ONLY_PERMISSIONS) {
    assert.equal(roles.hasPermission(owner, permission), true, permission);
    assert.equal(roles.hasPermission(admin, permission), false, permission);
    assert.equal(roles.hasPermission(member, permission), false, permission);
  }
  // Unknown roles and missing accounts get nothing.
  assert.equal(roles.hasPermission({ role: 'wizard' }, 'manageServer'), false);
  assert.equal(roles.hasPermission(null, 'manageServer'), false);
  assert.equal(roles.hasPermission({ role: 'constructor' }, 'manageServer'), false);
  assert.equal(roles.outranks(owner, admin), true);
  assert.equal(roles.outranks(admin, member), true);
  assert.equal(roles.outranks(admin, admin), false);
  assert.equal(roles.outranks(admin, owner), false);
  assert.equal(roles.outranks(member, member), false);
  assert.equal(roles.isAssignableRole('admin'), true);
  assert.equal(roles.isAssignableRole('member'), true);
  assert.equal(roles.isAssignableRole('owner'), false);
  assert.equal(roles.isAssignableRole('toString'), false);
  assert.equal(roles.accessRole(admin), 'member');
  assert.equal(roles.accessRole(owner), 'owner');
  assert.equal(roles.permissionsFor(admin).canManageRoles, false);
  assert.equal(roles.permissionsFor(admin).canManageChannels, true);
  assert.equal(roles.permissionsFor(admin).isOwner, false);
  assert.equal(roles.permissionsFor(member).canManageServer, false);
}

async function run() {
  checkRoleModel();
  await waitForServer();

  const owner = identity('roleowner');
  const friend = identity('rolefriend');
  const other = identity('roleother');
  const second = identity('rolesecond');
  const ownerSession = await signIn(owner);
  const friendSession = await signIn(friend);
  await signIn(other);
  await signIn(second);
  assert.equal(ownerSession.permissions.isOwner, true);
  assert.equal(ownerSession.permissions.canManageRoles, true);
  assert.equal(ownerSession.permissions.role, 'owner');
  assert.equal(friendSession.permissions.role, 'member');
  assert.equal(friendSession.permissions.canManageChannels, false);
  const general = ownerSession.channels.find((item) => item.name === 'general');

  const roleRoute = (who) => `/api/admin/members/${who.userId}/role`;

  // Everyone signed in can read the role list.
  assert.equal((await call(null, 'GET', '/api/roles')).status, 401);
  const listed = await call(friend, 'GET', '/api/roles');
  assert.equal(listed.status, 200);
  assert.deepEqual(
    listed.json.roles.map((role) => role.key),
    ['owner', 'admin', 'member'],
  );
  assert.ok(
    listed.json.roles
      .find((role) => role.key === 'admin')
      .permissions.includes('manageChannels'),
  );

  // Before promotion the friend can do none of it.
  const before = {
    channel: await call(friend, 'POST', '/api/admin/channels', {
      name: 'nope',
      type: 'text',
    }),
    server: await call(friend, 'PATCH', '/api/admin/server', { name: 'Nope' }),
    settings: await call(friend, 'GET', '/api/server/settings'),
    bans: await call(friend, 'GET', '/api/admin/bans'),
    kick: await call(friend, 'POST', `/api/admin/members/${other.userId}/kick`),
    clear: await call(
      friend,
      'POST',
      `/api/channels/${general.id}/messages/clear`,
      { all: true },
    ),
    dj: await call(friend, 'PATCH', '/api/dj/settings', { enabled: true }),
    calendar: await call(friend, 'PATCH', '/api/calendar/settings', {
      enabled: true,
    }),
  };
  for (const [name, response] of Object.entries(before)) {
    assert.equal(response.status, 403, name);
    assert.equal(response.json.error.code, 'permission_required', name);
  }

  // Only the owner changes roles.
  assert.equal(
    (await call(null, 'PATCH', roleRoute(friend), { role: 'admin' })).status,
    401,
  );
  const memberTries = await call(friend, 'PATCH', roleRoute(friend), {
    role: 'admin',
  });
  assert.equal(memberTries.status, 403);
  assert.equal(memberTries.json.error.code, 'owner_required');
  for (const bad of ['owner', 'wizard', '', 'toString']) {
    const response = await call(owner, 'PATCH', roleRoute(friend), {
      role: bad,
    });
    assert.equal(response.status, 400, bad);
    assert.equal(response.json.error.code, 'invalid_role', bad);
  }
  assert.equal(
    (await call(owner, 'PATCH', '/api/admin/members/999999/role', {
      role: 'admin',
    })).status,
    404,
  );
  const demoteOwner = await call(owner, 'PATCH', roleRoute(owner), {
    role: 'member',
  });
  assert.equal(demoteOwner.status, 403);
  assert.equal(demoteOwner.json.error.code, 'cannot_change_owner_role');

  // Promote the friend. Their connected app hears about it at once and the
  // member list everyone sees carries the new role.
  const friendSocket = await listen(friend.token);
  const otherSocket = await listen(other.token);
  try {
    const promoted = await call(owner, 'PATCH', roleRoute(friend), {
      role: 'admin',
    });
    assert.equal(promoted.status, 200, JSON.stringify(promoted.json));
    assert.equal(promoted.json.role, 'admin');
    assert.equal(
      promoted.json.members.find((item) => item.id === friend.userId).role,
      'admin',
    );
    await settle();
    assert.equal(friendSocket.permissions.length, 1);
    assert.equal(friendSocket.permissions[0].role, 'admin');
    assert.equal(friendSocket.permissions[0].permissions.canManageChannels, true);
    assert.equal(friendSocket.permissions[0].permissions.canManageRoles, false);
    assert.deepEqual(friendSocket.permissions[0].bans, []);
    assert.equal(otherSocket.permissions.length, 0);
    assert.equal(
      otherSocket.presence
        .at(-1)
        .members.find((item) => item.id === friend.userId).role,
      'admin',
    );

    const me = await call(friend, 'GET', '/api/auth/me');
    assert.equal(me.json.permissions.role, 'admin');
    assert.equal(me.json.permissions.isOwner, false);
    assert.equal(me.json.permissions.canManageServer, true);
    assert.equal(me.json.permissions.canManageMembers, true);
    assert.equal(me.json.permissions.canManageUpdates, false);

    // Admin powers.
    const created = await call(friend, 'POST', '/api/admin/channels', {
      name: 'admin made',
      type: 'voice',
    });
    assert.equal(created.status, 201, JSON.stringify(created.json));
    assert.equal(
      (await call(friend, 'DELETE', `/api/admin/channels/${created.json.channel.id}`))
        .status,
      200,
    );
    assert.equal((await call(friend, 'GET', '/api/server/settings')).status, 200);
    assert.equal((await call(friend, 'GET', '/api/admin/bans')).status, 200);
    const posted = await call(
      other,
      'POST',
      `/api/channels/${general.id}/messages`,
      { content: 'clear me' },
    );
    assert.equal(posted.status, 201);
    const cleared = await call(
      friend,
      'POST',
      `/api/channels/${general.id}/messages/clear`,
      { all: true },
    );
    assert.equal(cleared.status, 200);
    assert.equal(cleared.json.deletedCount, 1);
    const calendarOn = await call(friend, 'PATCH', '/api/calendar/settings', {
      enabled: true,
      viewRoles: ['owner'],
      editRoles: ['owner'],
    });
    assert.equal(calendarOn.status, 200, JSON.stringify(calendarOn.json));
    // The calendar is now hidden from members, but an admin manages it.
    const adminCalendar = await call(friend, 'GET', '/api/calendar');
    assert.equal(adminCalendar.json.calendar.canManage, true);
    assert.equal(adminCalendar.json.calendar.canEdit, true);
    const memberCalendar = await call(other, 'GET', '/api/calendar');
    assert.equal(memberCalendar.json.calendar.canView, false);
    const adminFiles = await call(friend, 'GET', '/api/files');
    assert.equal(adminFiles.status, 200);
    const adminDj = await call(friend, 'GET', '/api/dj');
    assert.equal(adminDj.status, 200);

    // Still owner-only.
    for (const [method, route, body] of [
      ['GET', '/api/server/backend-update', undefined],
      ['POST', '/api/server/backend-update', {}],
      ['PATCH', '/api/server/backend-update/settings', { autoUpdate: true }],
      ['PATCH', roleRoute(other), { role: 'admin' }],
      ['PATCH', roleRoute(friend), { role: 'member' }],
    ]) {
      const response = await call(friend, method, route, body);
      assert.equal(response.status, 403, route);
      assert.equal(response.json.error.code, 'owner_required', route);
    }

    // Admins act only on members: not on the owner, not on each other.
    assert.equal(
      (await call(owner, 'PATCH', roleRoute(second), { role: 'admin' })).status,
      200,
    );
    const kickOwner = await call(
      friend,
      'POST',
      `/api/admin/members/${owner.userId}/kick`,
    );
    assert.equal(kickOwner.status, 403);
    assert.equal(kickOwner.json.error.code, 'cannot_kick_owner');
    const kickAdmin = await call(
      friend,
      'POST',
      `/api/admin/members/${second.userId}/kick`,
    );
    assert.equal(kickAdmin.status, 403);
    assert.equal(kickAdmin.json.error.code, 'cannot_kick_equal_role');
    const banAdmin = await call(friend, 'POST', '/api/admin/bans', {
      userId: second.userId,
    });
    assert.equal(banAdmin.status, 403);
    assert.equal(banAdmin.json.error.code, 'cannot_ban_equal_role');
    const banOwner = await call(friend, 'POST', '/api/admin/bans', {
      userId: owner.userId,
    });
    assert.equal(banOwner.status, 403);
    const kickMember = await call(
      friend,
      'POST',
      `/api/admin/members/${other.userId}/kick`,
    );
    assert.equal(kickMember.status, 200, JSON.stringify(kickMember.json));
    // The owner can remove an admin.
    assert.equal(
      (await call(owner, 'POST', `/api/admin/members/${second.userId}/kick`))
        .status,
      200,
    );

    // Demotion takes the powers away again, live.
    const demoted = await call(owner, 'PATCH', roleRoute(friend), {
      role: 'member',
    });
    assert.equal(demoted.status, 200);
    await settle();
    assert.equal(friendSocket.permissions.at(-1).role, 'member');
    assert.equal(
      friendSocket.permissions.at(-1).permissions.canManageChannels,
      false,
    );
    const after = await call(friend, 'POST', '/api/admin/channels', {
      name: 'nope again',
      type: 'text',
    });
    assert.equal(after.status, 403);
    assert.equal((await call(friend, 'GET', '/api/admin/bans')).status, 403);
    const hiddenCalendar = await call(friend, 'GET', '/api/calendar');
    assert.equal(hiddenCalendar.json.calendar.canView, false);

    // Setting the same role again is harmless and sends nothing new.
    const count = friendSocket.permissions.length;
    assert.equal(
      (await call(owner, 'PATCH', roleRoute(friend), { role: 'member' })).status,
      200,
    );
    await settle();
    assert.equal(friendSocket.permissions.length, count);
  } finally {
    friendSocket.close();
    otherSocket.close();
  }

  // The role survives in storage with no schema change.
  await call(owner, 'PATCH', roleRoute(friend), { role: 'admin' });
  const db = new Database(dbPath, { readonly: true });
  try {
    assert.equal(
      db.prepare('SELECT role FROM users WHERE id = ?').pluck().get(
        Number(friend.userId),
      ),
      'admin',
    );
  } finally {
    db.close();
  }
}

run()
  .then(() => {
    console.log('Roles integration test passed.');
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
