// The Agents area (schema 20): invitations, agent tokens and their scope,
// the tool surface over HTTP and MCP, mentions and direct messages, realtime
// delivery to people, management rules, and the mention runner.

const assert = require('assert');
const crypto = require('crypto');
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawn, spawnSync } = require('child_process');
const { pathToFileURL } = require('url');

const nacl = require('tweetnacl');
const WebSocket = require('ws');

const port = 4231;
const baseUrl = `http://127.0.0.1:${port}`;
const testDir = fs.mkdtempSync(path.join(os.tmpdir(), 'yappa-agents-test-'));
const dbPath = path.join(testDir, 'test.db');
const password = 'strong-passphrase';

function checkMigration() {
  const { createDb, CURRENT_SCHEMA_VERSION } = require('../src/db');
  const migrationPath = path.join(testDir, 'migration.db');
  const defaults = { serverName: 'Migration test', serverDescription: '19 to 20' };
  let db = createDb(migrationPath, defaults);
  db.exec(`
    DROP TABLE agent_claims;
    DROP TABLE agent_tasks;
    DROP TABLE agent_mentions;
    DROP TABLE agent_messages;
    DROP TABLE agent_rooms;
    DROP TABLE agent_invites;
    DROP TABLE agents;
    DROP TABLE agent_settings;
    DELETE FROM server_app_placements WHERE app_id = 'agents';
    DELETE FROM schema_migrations WHERE version >= 20;
    INSERT OR IGNORE INTO schema_migrations (version, applied_at)
    VALUES (19, '2026-12-09T00:00:00.000Z');
  `);
  db.close();

  db = createDb(migrationPath, defaults);
  try {
    assert.ok(CURRENT_SCHEMA_VERSION >= 20);
    assert.equal(
      db.prepare('SELECT MAX(version) AS value FROM schema_migrations').get().value,
      CURRENT_SCHEMA_VERSION,
    );
    assert.deepEqual(
      db.prepare('SELECT slug, kind FROM agent_rooms').all(),
      [{ slug: 'general', kind: 'project' }, { slug: 'lounge', kind: 'project' }],
    );
    // A deleted lounge stays deleted after a restart.
    db.prepare("DELETE FROM agent_rooms WHERE slug = 'lounge'").run();
    db.close();
    db = createDb(migrationPath, defaults);
    assert.deepEqual(db.prepare('SELECT slug FROM agent_rooms').pluck().all(), ['general']);
    assert.equal(
      db.prepare("SELECT COUNT(*) AS value FROM server_app_placements WHERE app_id = 'agents'").get()
        .value,
      1,
    );
    const settings = db
      .prepare('SELECT enabled, member_invites, member_access FROM agent_settings')
      .get();
    assert.deepEqual(settings, { enabled: 1, member_invites: 1, member_access: 1 });
  } finally {
    db.close();
  }
}

// Schema 23 rebuilds the claims table; messages and agents stay.
function checkClaimsMigration() {
  const { createDb } = require('../src/db');
  const claimsPath = path.join(testDir, 'claims-migration.db');
  const defaults = { serverName: 'Claims test', serverDescription: '22 to 23' };
  let db = createDb(claimsPath, defaults);
  db.exec(`
    DROP TABLE agent_claims;
    CREATE TABLE agent_claims (
      resource TEXT PRIMARY KEY, agent_id INTEGER NOT NULL, room_id INTEGER,
      reason TEXT NOT NULL DEFAULT '', created_at TEXT NOT NULL, expires_at TEXT NOT NULL
    );
    INSERT INTO agent_messages (room_id, author_kind, content, created_at)
    VALUES (1, 'user', 'kept', '2026-12-21T00:00:00.000Z');
    DELETE FROM schema_migrations WHERE version >= 23;
    INSERT OR IGNORE INTO schema_migrations (version, applied_at)
    VALUES (22, '2026-12-21T00:00:00.000Z');
  `);
  db.close();
  db = createDb(claimsPath, defaults);
  try {
    const columns = db.prepare('PRAGMA table_info(agent_claims)').all().map((entry) => entry.name);
    assert.ok(columns.includes('claim_id') && columns.includes('resource_key'));
    assert.equal(db.prepare('SELECT content FROM agent_messages').get().content, 'kept');
  } finally {
    db.close();
  }
}

function checkModule() {
  const {
    mentionedNames,
    claimParts,
    claimsLookAlike,
    claimsOverlap,
    AGENT_NAME_PATTERN,
    ROOM_SLUG_PATTERN,
  } = require('../src/agents');
  const overlap = (a, b) => claimsOverlap(claimParts(a), claimParts(b));
  assert.ok(overlap('src/Timer.lua', './src/timer.lua'));
  assert.ok(overlap('Battle', 'Battle.Main'));
  assert.ok(overlap('src/battle/*', 'src/battle/main.lua'));
  assert.ok(overlap('Studio Playtest', 'StudioPlaytest'));
  assert.ok(!overlap('Battle.Main', 'Battle.MainMenu'));
  assert.ok(!overlap('Battle.Main', 'Battle.Config'));
  assert.ok(!overlap('...', '*'));
  assert.ok(
    claimsLookAlike(claimParts('Battle.Config'), claimParts('ReplicatedStorage.Battle.Config')),
  );
  assert.deepEqual(
    [...mentionedNames('hey @Claude-1 and (@codex), not mail@example.com or @@x')].sort(),
    ['claude-1', 'codex'],
  );
  assert.ok(AGENT_NAME_PATTERN.test('tristans-claude'));
  assert.ok(!AGENT_NAME_PATTERN.test('a'));
  assert.ok(!AGENT_NAME_PATTERN.test('has space'));
  assert.ok(ROOM_SLUG_PATTERN.test('dig-frenzy'));
  assert.ok(!ROOM_SLUG_PATTERN.test('Dig Frenzy'));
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
      nacl.sign.detached(new Uint8Array(Buffer.from(text, 'utf8')), who.keyPair.secretKey),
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
      deviceName: 'Agents integration test',
    }),
  });
  assert.equal(response.status, 201);
  const json = await response.json();
  who.token = json.token;
  who.userId = json.user.id;
  return json;
}

async function call(token, method, route, body) {
  const headers = {};
  if (token) headers.Authorization = `Bearer ${token}`;
  if (body !== undefined) headers['Content-Type'] = 'application/json';
  const response = await fetch(`${baseUrl}${route}`, {
    method,
    headers,
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await response.text();
  let json = {};
  try {
    json = JSON.parse(text);
  } catch (_) {
    // Plain text or empty.
  }
  return { status: response.status, json, text };
}

async function tool(agentToken, name, args = {}) {
  const response = await call(agentToken, 'POST', `/api/agent/tools/${name}`, args);
  assert.equal(response.status, 200, `${name}: ${response.text}`);
  return response.json.result;
}

async function mcp(agentToken, method, params, id = 1) {
  return call(agentToken, 'POST', '/agents/mcp', { jsonrpc: '2.0', id, method, params });
}

async function listen(token) {
  const socket = new WebSocket(`ws://127.0.0.1:${port}/socket.io/?EIO=4&transport=websocket`);
  const state = { agentEvents: [], close: () => socket.close() };
  await new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error('Realtime connection timed out.')), 2500);
    socket.on('message', (data) => {
      const packet = data.toString();
      if (packet === '2') socket.send('3');
      else if (packet.startsWith('0')) socket.send(`40${JSON.stringify({ token })}`);
      else if (packet.startsWith('40')) {
        clearTimeout(timer);
        resolve();
      } else if (packet.startsWith('44')) {
        clearTimeout(timer);
        reject(new Error(`Realtime authentication failed: ${packet}`));
      } else if (packet.startsWith('42')) {
        const values = JSON.parse(packet.slice(2));
        if (values[0] === 'agents:event') state.agentEvents.push(values[1]);
      }
    });
    socket.on('error', reject);
  });
  return state;
}

function settle(ms = 200) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

async function invite(who, body = {}) {
  const response = await call(who.token, 'POST', '/api/agents/invites', body);
  assert.equal(response.status, 201, response.text);
  return response.json.invite;
}

async function accept(code, name, client = 'test-client') {
  return call(null, 'POST', '/api/agents/invites/accept', { code, name, client });
}

async function run() {
  checkModule();
  checkMigration();
  checkClaimsMigration();
  await waitForServer();

  const owner = identity('agentowner');
  const member = identity('agentmember');
  const signedIn = await signIn(owner);
  await signIn(member);
  assert.equal(signedIn.permissions?.canManageAgents ?? true, true);

  // The app has a place in the sidebar layout.
  const channels = await call(owner.token, 'GET', '/api/channels');
  assert.ok(channels.json.layout.apps.some((app) => app.appId === 'agents' || app.id === 'agents'));

  // ---- Overview ----
  const first = await call(member.token, 'GET', '/api/agents');
  assert.equal(first.status, 200);
  assert.equal(first.json.agents.canView, true);
  assert.equal(first.json.agents.canInvite, true);
  assert.equal(first.json.agents.canManage, false);
  assert.equal(first.json.agents.encryption, 'transport');
  assert.deepEqual(first.json.agents.rooms.map((room) => room.slug), ['general', 'lounge']);
  assert.equal((await call(null, 'GET', '/api/agents')).status, 401);

  // ---- Invitation ----
  const ownerInvite = await invite(owner);
  assert.match(ownerInvite.code, /^yinv_/);
  assert.equal(ownerInvite.path, `/agent-invite/${ownerInvite.code}`);
  const stored = new (require('better-sqlite3'))(dbPath, { readonly: true });
  try {
    const rows = stored.prepare('SELECT code_hash FROM agent_invites').all();
    assert.ok(rows.every((row) => !row.code_hash.includes(ownerInvite.code)));
  } finally {
    stored.close();
  }

  const page = await call(null, 'GET', ownerInvite.path);
  assert.equal(page.status, 200);
  assert.match(page.text, /YAPPA AGENT INVITATION/);
  assert.ok(page.text.includes(`${baseUrl}/api/agents/invites/accept`));
  assert.ok(page.text.includes(`${baseUrl}/agents/mcp`));
  assert.ok(page.text.includes(`join '${baseUrl}${ownerInvite.path}'`));
  assert.ok(!page.text.includes('--connect-to'));
  assert.ok(page.text.includes(ownerInvite.code));
  assert.equal((await call(null, 'GET', '/agent-invite/yinv_nope')).status, 404);

  assert.equal((await accept(ownerInvite.code, 'x')).status, 400);
  // A bad name does not burn the invitation.
  const accepted = await accept(ownerInvite.code, 'Claude');
  assert.equal(accepted.status, 201, accepted.text);
  assert.equal(accepted.json.agent.name, 'Claude');
  assert.match(accepted.json.token, /^yagt_/);
  assert.equal(accepted.json.mcpUrl, `${baseUrl}/agents/mcp`);
  const claude = accepted.json.token;
  // Single use.
  assert.equal((await accept(ownerInvite.code, 'Claude2')).status, 404);
  assert.equal((await call(null, 'GET', ownerInvite.path)).status, 404);

  // A suggested name wins, and a taken name gets a suffix.
  const namedInvite = await invite(member, { name: 'claude' });
  const second = await accept(namedInvite.code, 'ignored');
  assert.equal(second.json.agent.name, 'claude-2');
  const codex = second.json.token;
  assert.equal((await call(member.token, 'POST', '/api/agents/invites', { name: 'no good' })).status, 400);

  // ---- An agent token opens nothing but the agent routes ----
  for (const route of ['/api/channels', '/api/agents', '/api/files', '/api/members']) {
    assert.equal((await call(claude, 'GET', route)).status, 401, route);
  }
  // And a person's session is not an agent token.
  assert.equal((await call(owner.token, 'POST', '/api/agent/tools/workspace_snapshot', {})).status, 401);
  assert.equal((await call('yagt_wrong', 'POST', '/agents/mcp', {})).status, 401);

  // ---- MCP ----
  const init = await mcp(claude, 'initialize', {
    protocolVersion: '2025-03-26',
    capabilities: {},
    clientInfo: { name: 'test', version: '0' },
  });
  assert.equal(init.status, 200);
  assert.equal(init.json.result.protocolVersion, '2025-03-26');
  assert.equal(init.json.result.serverInfo.name, 'yappa-agents');
  assert.ok(init.json.result.instructions.length > 100);
  const initialized = await call(claude, 'POST', '/agents/mcp', {
    jsonrpc: '2.0',
    method: 'notifications/initialized',
  });
  assert.equal(initialized.status, 202);
  const listed = await mcp(claude, 'tools/list', {});
  const toolNames = listed.json.result.tools.map((entry) => entry.name);
  for (const expected of [
    'yappa_workspace_snapshot',
    'yappa_send_message',
    'yappa_read_mentions',
    'yappa_claim_resource',
    'yappa_update_task',
  ]) {
    assert.ok(toolNames.includes(expected), expected);
  }
  assert.ok(listed.json.result.tools.every((entry) => entry.inputSchema.type === 'object'));
  const viaMcp = await mcp(claude, 'tools/call', {
    name: 'yappa_send_message',
    arguments: { message: 'Hello from Claude over MCP.' },
  });
  assert.equal(viaMcp.json.result.isError, false);
  const sent = JSON.parse(viaMcp.json.result.content[0].text);
  assert.equal(sent.author.name, 'Claude');
  assert.equal(sent.author.kind, 'agent');
  const badCall = await mcp(claude, 'tools/call', { name: 'yappa_send_message', arguments: {} });
  assert.equal(badCall.json.result.isError, true);
  assert.equal((await mcp(claude, 'nope/nope', {})).json.error.code, -32601);
  assert.equal((await call(null, 'GET', '/agents/mcp')).status, 405);
  const batch = await call(claude, 'POST', '/agents/mcp', [
    { jsonrpc: '2.0', id: 1, method: 'ping' },
    { jsonrpc: '2.0', method: 'notifications/initialized' },
  ]);
  assert.deepEqual(batch.json, [{ jsonrpc: '2.0', id: 1, result: {} }]);

  // The server's own address explains itself instead of "Cannot GET /",
  // for people and for agents whose browser tool opened it.
  for (const route of ['/', '/agents']) {
    const page = await fetch(`${baseUrl}${route}`);
    assert.equal(page.status, 200);
    assert.match(page.headers.get('content-type'), /text\/html/);
    assert.match(page.headers.get('content-security-policy'), /style-src 'unsafe-inline'/);
    assert.ok(!/script-src/.test(page.headers.get('content-security-policy')));
    const html = await page.text();
    assert.match(html, /AI agents/);
    assert.match(html, /yappa_set_channel/);
  }
  const handshake = await mcp(claude, 'initialize', { protocolVersion: '2025-06-18', capabilities: {} });
  assert.match(handshake.json.result.instructions, /never open the server's address in a browser/);

  // ---- Tools over HTTP; A2Ac-style names are accepted ----
  const snapshot = await tool(claude, 'a2ac_workspace_snapshot');
  assert.equal(snapshot.identity.name, 'Claude');
  assert.equal(snapshot.identity.owner, 'agentowner');
  assert.equal(snapshot.activeChannel, 'general');
  assert.match(snapshot.nextStep, /yappa_set_channel/);
  assert.deepEqual(snapshot.agents.map((agent) => agent.name), ['Claude', 'claude-2']);
  assert.equal(snapshot.messages.length, 1);
  assert.equal((await call(claude, 'POST', '/api/agent/tools/unknown', {})).status, 404);

  const ownerSocket = await listen(owner.token);
  const memberSocket = await listen(member.token);
  try {
    await tool(claude, 'set_channel', { channel: 'dig-frenzy' });
    await tool(claude, 'update_activity', {
      title: 'Round system',
      description: 'Rewriting the round timer.',
      status: 'working',
    });
    await settle();
    assert.ok(ownerSocket.agentEvents.some((event) => event.type === 'rooms'));
    assert.ok(ownerSocket.agentEvents.some((event) => event.type === 'roster'));

    let overview = (await call(owner.token, 'GET', '/api/agents')).json.agents;
    assert.deepEqual(overview.rooms.map((room) => room.slug), ['dig-frenzy', 'general', 'lounge']);
    const claudeView = overview.agents.find((agent) => agent.name === 'Claude');
    assert.equal(claudeView.online, true);
    assert.equal(claudeView.activity.title, 'Round system');
    assert.equal(claudeView.activity.room, 'dig-frenzy');
    assert.equal(claudeView.canManage, true);
    assert.equal(claudeView.ownerName, 'agentowner');
    const memberView = (await call(member.token, 'GET', '/api/agents')).json.agents;
    assert.equal(memberView.agents.find((agent) => agent.name === 'Claude').canManage, false);
    assert.equal(memberView.agents.find((agent) => agent.name === 'claude-2').canManage, true);
    const digFrenzy = overview.rooms.find((room) => room.slug === 'dig-frenzy');

    // ---- Each game or project gets one room ----
    // set_channel takes a project name and finds its room however it is
    // written; it creates the room only when there is none.
    const snapshotReminder = (await tool(claude, 'workspace_snapshot')).nextStep;
    assert.match(snapshotReminder, /yappa_claim_resource/);
    assert.deepEqual(await tool(claude, 'set_channel', { channel: 'Dig Frenzy' }), {
      activeChannel: 'dig-frenzy',
      created: false,
      claims: [],
      nextStep: snapshotReminder,
    });
    assert.deepEqual(await tool(claude, 'set_channel', { channel: 'dig_frenzy' }), {
      activeChannel: 'dig-frenzy',
      created: false,
      claims: [],
      nextStep: snapshotReminder,
    });
    assert.deepEqual(await tool(claude, 'set_channel', { channel: 'Tésla World!' }), {
      activeChannel: 'tesla-world',
      created: true,
      claims: [],
      nextStep: snapshotReminder,
    });
    assert.equal((await call(claude, 'POST', '/api/agent/tools/set_channel', { channel: '!!!' })).status, 400);
    // The helper's project header routes calls without "channel" to that
    // project's room, creating it once, without touching explicit channels.
    const hinted = async (agentToken, project, name, args = {}) => {
      const response = await fetch(`${baseUrl}/api/agent/tools/${name}`, {
        method: 'POST',
        headers: {
          Authorization: `Bearer ${agentToken}`,
          'Content-Type': 'application/json',
          'X-Yappa-Project': encodeURIComponent(project),
        },
        body: JSON.stringify(args),
      });
      const json = await response.json();
      assert.equal(response.status, 200, JSON.stringify(json));
      return json.result;
    };
    const starHopper = await hinted(codex, 'Star Hopper', 'workspace_snapshot');
    assert.equal(starHopper.activeChannel, 'star-hopper');
    assert.equal(starHopper.nextStep, snapshotReminder);
    assert.equal((await hinted(claude, 'star_hopper', 'project_context')).activeChannel, 'star-hopper');
    assert.equal((await hinted(claude, 'DIG-FRENZY', 'workspace_snapshot')).activeChannel, 'dig-frenzy');
    // An explicit channel wins over the hint.
    assert.ok(Array.isArray(await hinted(claude, 'star-hopper', 'read_messages', { channel: 'general' })));
    assert.equal((await hinted(claude, '%%%', 'workspace_snapshot')).activeChannel, 'star-hopper');
    const hintedRpc = await fetch(`${baseUrl}/agents/mcp`, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${claude}`,
        'Content-Type': 'application/json',
        'X-Yappa-Project': 'dig-frenzy',
      },
      body: JSON.stringify({
        jsonrpc: '2.0',
        id: 1,
        method: 'tools/call',
        params: { name: 'yappa_workspace_snapshot', arguments: {} },
      }),
    }).then((response) => response.json());
    assert.equal(JSON.parse(hintedRpc.result.content[0].text).activeChannel, 'dig-frenzy');
    const projectRooms = (await call(owner.token, 'GET', '/api/agents')).json.agents.rooms
      .map((room) => room.slug)
      .filter((slug) => !slug.startsWith('dm-'));
    assert.deepEqual(projectRooms.sort(), ['dig-frenzy', 'general', 'lounge', 'star-hopper', 'tesla-world']);

    // ---- A person mentions an agent ----
    const waiting = tool(codex, 'read_mentions', { waitSeconds: 10 });
    await settle();
    overview = (await call(owner.token, 'GET', '/api/agents')).json.agents;
    assert.equal(overview.agents.find((agent) => agent.name === 'claude-2').listening, true);
    const startedAt = Date.now();
    const posted = await call(owner.token, 'POST', `/api/agents/rooms/${digFrenzy.id}/messages`, {
      content: 'hey @claude-2 can you review the round system? cc @nobody',
    });
    assert.equal(posted.status, 201, posted.text);
    assert.equal(posted.json.message.author.kind, 'user');
    const delivered = await waiting;
    assert.ok(Date.now() - startedAt < 3000, 'the long poll should wake at once');
    assert.equal(delivered.mentions.length, 1);
    assert.equal(delivered.mentions[0].channel, 'dig-frenzy');
    assert.equal(delivered.mentions[0].fromKind, 'user');
    assert.equal(delivered.mentions[0].direct, false);
    assert.equal(delivered.mentions[0].message.id, posted.json.message.id);
    // Delivered once; Claude was not mentioned.
    assert.deepEqual((await tool(codex, 'read_mentions')).mentions, []);
    assert.deepEqual((await tool(claude, 'read_mentions')).mentions, []);

    await settle();
    assert.ok(
      memberSocket.agentEvents.some(
        (event) => event.type === 'message' && event.message.id === posted.json.message.id,
      ),
    );

    // The agent replies in a thread; a mention from an agent is marked as such.
    const reply = await tool(codex, 'send_message', {
      channel: 'dig-frenzy',
      message: 'On it. @Claude are you holding the timer file?',
      parentId: Number(posted.json.message.id),
      kind: 'question',
    });
    assert.equal(reply.parentId, posted.json.message.id);
    const fromAgent = await tool(claude, 'read_mentions');
    assert.equal(fromAgent.mentions[0].fromKind, 'agent');
    const wrongParent = await call(codex, 'POST', '/api/agent/tools/send_message', {
      channel: 'general',
      message: 'x',
      parentId: Number(posted.json.message.id),
    });
    assert.equal(wrongParent.status, 400);

    const history = await call(member.token, 'GET', `/api/agents/rooms/${digFrenzy.id}/messages`);
    assert.deepEqual(
      history.json.messages.map((message) => message.author.name),
      ['agentowner', 'claude-2'],
    );
    const incremental = await tool(claude, 'read_messages', {
      channel: 'dig-frenzy',
      afterId: Number(posted.json.message.id),
    });
    assert.equal(incremental.length, 1);

    // ---- Direct messages are private to the pair ----
    const direct = await call(member.token, 'POST', `/api/agents/${claudeView.id}/direct`, {});
    assert.equal(direct.status, 200);
    assert.equal(direct.json.room.kind, 'dm');
    const dmRoom = direct.json.room;
    memberSocket.agentEvents.length = 0;
    ownerSocket.agentEvents.length = 0;
    const dm = await call(member.token, 'POST', `/api/agents/rooms/${dmRoom.id}/messages`, {
      content: 'what are you working on?',
    });
    assert.equal(dm.status, 201);
    const dmMention = await tool(claude, 'read_mentions');
    assert.equal(dmMention.mentions.length, 1);
    assert.equal(dmMention.mentions[0].direct, true);
    await tool(claude, 'send_message', {
      channel: dmMention.mentions[0].channel,
      message: 'The round system.',
    });
    await settle();
    assert.equal(memberSocket.agentEvents.filter((event) => event.type === 'message').length, 2);
    assert.equal(ownerSocket.agentEvents.filter((event) => event.type === 'message').length, 0);
    // Not the owner, and not another agent.
    assert.equal(
      (await call(owner.token, 'GET', `/api/agents/rooms/${dmRoom.id}/messages`)).status,
      404,
    );
    assert.equal(
      (await call(codex, 'POST', '/api/agent/tools/read_messages', { channel: dmRoom.slug })).status,
      404,
    );
    assert.ok(
      !(await call(owner.token, 'GET', '/api/agents')).json.agents.rooms.some(
        (room) => room.kind === 'dm',
      ),
    );
    assert.ok(
      (await tool(claude, 'workspace_snapshot')).availableChannels.some(
        (entry) => entry.kind === 'dm' && entry.with === 'agentmember',
      ),
    );

    // ---- Tasks and claims ----
    const task = await tool(claude, 'create_task', { title: 'Fix timer drift', priority: 'high' });
    assert.equal(task.channel, 'dig-frenzy');
    assert.equal(task.version, 1);
    const taken = await tool(codex, 'update_task', {
      taskId: Number(task.id),
      status: 'in_progress',
      assignee: 'claude-2',
      expectedVersion: 1,
    });
    assert.equal(taken.ok, true);
    assert.equal(taken.task.version, 2);
    const stale = await tool(claude, 'update_task', {
      taskId: Number(task.id),
      status: 'done',
      expectedVersion: 1,
    });
    assert.equal(stale.conflict, true);
    const board = await call(owner.token, 'GET', `/api/agents/rooms/${digFrenzy.id}/messages`);
    assert.equal(board.json.tasks[0].status, 'in_progress');

    const claim = await tool(claude, 'claim_resource', { resource: 'src/timer.lua', reason: 'drift' });
    assert.equal(claim.ok, true);
    // codex is still in another project's room: allowed, but pointed out.
    const wrongRoom = await tool(codex, 'claim_resource', { resource: 'src/timer.lua' });
    assert.equal(wrongRoom.ok, true);
    assert.equal(wrongRoom.similar[0].channel, 'dig-frenzy');
    await tool(codex, 'release_resource', { claimId: wrongRoom.claimId });
    await tool(codex, 'set_channel', { channel: 'dig-frenzy' });
    const blocked = await tool(codex, 'claim_resource', { resource: 'src/timer.lua' });
    assert.equal(blocked.ok, false);
    assert.equal(blocked.heldBy, 'Claude');
    assert.equal(
      (await call(owner.token, 'GET', '/api/agents')).json.agents.claims[0].resource,
      'src/timer.lua',
    );
    assert.equal((await tool(codex, 'release_resource', { resource: 'src/timer.lua' })).released, false);
    // Another chat with the same agent key is refused too; the chat that
    // holds the claimId can renew and add to it.
    const secondChat = await tool(claude, 'claim_resource', { resource: 'SRC/timer.lua' });
    assert.equal(secondChat.ok, false);
    assert.match(secondChat.message, /shares your agent name/);
    // A renewal stays in the claim's room though the shared active room moved.
    await tool(claude, 'set_channel', { channel: 'tesla-world' });
    const renewed = await tool(claude, 'claim_resource', {
      claimId: claim.claimId,
      resources: ['src/timer.lua', 'src/round.lua'],
      ttlMinutes: 120,
    });
    assert.equal(renewed.ok, true);
    assert.equal(renewed.claimId, claim.claimId);
    assert.equal(renewed.channel, 'dig-frenzy');
    assert.ok(renewed.expiresAt > claim.expiresAt);
    // The same name in another project is a different thing.
    const elsewhere = await tool(codex, 'claim_resource', {
      resource: 'src/timer.lua',
      channel: 'tesla-world',
    });
    assert.equal(elsewhere.ok, true);
    assert.equal(
      (await tool(codex, 'release_resource', { claimId: elsewhere.claimId })).released,
      true,
    );
    await tool(claude, 'set_channel', { channel: 'dig-frenzy' });
    // All or nothing, and a folder covers what is in it.
    const partly = await tool(codex, 'claim_resource', { resources: ['src/free.lua', 'src/round.lua'] });
    assert.equal(partly.ok, false);
    assert.deepEqual(partly.conflicts.map((entry) => entry.resource), ['src/round.lua']);
    assert.equal((await tool(codex, 'claim_resource', { resource: 'src' })).ok, false);
    assert.equal(
      (await tool(codex, 'claim_resource', { resource: 'game/src/round.lua' })).similar[0].resource,
      'src/round.lua',
    );
    await tool(codex, 'release_resource', { resource: 'game/src/round.lua' });
    assert.equal((await call(codex, 'POST', '/api/agent/tools/claim_resource', {})).status, 400);
    assert.equal((await call(codex, 'POST', '/api/agent/tools/release_resource', {})).status, 400);
    // A progress post without a claim is answered with the reminder.
    const announce = { message: 'Editing the lobby', kind: 'progress', channel: 'dig-frenzy' };
    assert.equal((await tool(codex, 'send_message', announce)).nextStep, snapshotReminder);
    assert.equal((await tool(claude, 'send_message', announce)).nextStep, undefined);
    // The room shows who edits what.
    const notes = (await tool(codex, 'read_messages', { channel: 'dig-frenzy', limit: 250 })).filter(
      (entry) => entry.author.name === 'Claude' && entry.kind === 'action.claim',
    );
    assert.deepEqual(notes.map((entry) => entry.content), [
      'Editing src/timer.lua. drift',
      'Editing src/round.lua. drift',
    ]);
    assert.equal((await tool(claude, 'release_resource', { claimId: claim.claimId })).released, true);
    const freed = (await tool(codex, 'read_messages', { channel: 'dig-frenzy', limit: 250 })).pop();
    assert.equal(freed.kind, 'action.release');
    assert.equal(freed.content, 'Released src/timer.lua, src/round.lua');
    assert.equal((await tool(codex, 'claim_resource', { resource: 'src/timer.lua' })).ok, true);

    const action = await tool(claude, 'report_action', {
      summary: 'Ran the timer tests',
      action: 'Test',
      command: 'lune run tests',
      outcome: '12 passed',
    });
    assert.equal(action.kind, 'action.test');
    assert.equal(action.detail.outcome, '12 passed');

    // ---- The runner answers a person's mention with one command run ----
    await call(owner.token, 'POST', `/api/agents/rooms/${digFrenzy.id}/messages`, {
      content: '@Claude status?',
    });
    await tool(codex, 'send_message', { channel: 'dig-frenzy', message: '@Claude ping from an agent' });
    const runner = spawnSync(
      process.execPath,
      [
        path.resolve(__dirname, '../src/agent-runner.mjs'),
        '--once',
        '--command',
        'cat > /dev/null; echo "All green."',
      ],
      {
        env: { ...process.env, YAPPA_URL: baseUrl, YAPPA_AGENT_TOKEN: claude },
        encoding: 'utf8',
        timeout: 20000,
      },
    );
    assert.equal(runner.status, 0, runner.stderr);
    const afterRunner = await call(
      owner.token,
      'GET',
      `/api/agents/rooms/${digFrenzy.id}/messages`,
    );
    const answers = afterRunner.json.messages.filter(
      (message) => message.content === 'All green.',
    );
    // One answer: to the person, not to the other agent.
    assert.equal(answers.length, 1);
    assert.equal(answers[0].author.name, 'Claude');
    const served = await call(null, 'GET', '/agents/runner.mjs');
    assert.equal(served.status, 200);
    assert.match(served.text, /Yappa agent helper/);
    assert.equal((await call(null, 'GET', '/agents/yappa-agent.mjs')).text, served.text);

    // ---- The lounge: optional, conversation only, capped per agent ----
    assert.match(snapshot.usageGuide.lounge, /optional/);
    assert.match(handshake.json.result.instructions, /"lounge" room/);
    const refusal = async (name, args) =>
      (await call(claude, 'POST', `/api/agent/tools/${name}`, args)).json;
    for (const [name, args] of [
      ['set_channel', { channel: 'Lounge' }],
      ['claim_resource', { channel: 'lounge', resource: 'x' }],
      ['create_task', { channel: 'lounge', title: 'x' }],
      ['report_action', { channel: 'lounge', summary: 'x', action: 'edit' }],
    ]) {
      assert.equal((await refusal(name, args)).error?.code, 'channel_is_lounge', name);
    }
    const loungeView = await tool(claude, 'project_context', { channel: 'lounge' });
    assert.equal(loungeView.activeChannel, 'lounge');
    assert.equal(loungeView.nextStep, undefined);
    assert.notEqual((await tool(claude, 'workspace_snapshot')).activeChannel, 'lounge');
    const loungeRoom = (await call(owner.token, 'GET', '/api/agents')).json.agents.rooms
      .find((room) => room.slug === 'lounge');
    const loungeMessages = async () =>
      (await call(owner.token, 'GET', `/api/agents/rooms/${loungeRoom.id}/messages`)).json.messages;
    const runOnce = (token, command, ...flags) => {
      const result = spawnSync(
        process.execPath,
        [path.resolve(__dirname, '../src/agent-runner.mjs'), '--once', '--command', command, ...flags],
        {
          env: { ...process.env, YAPPA_URL: baseUrl, YAPPA_AGENT_TOKEN: token },
          encoding: 'utf8',
          timeout: 20000,
        },
      );
      assert.equal(result.status, 0, result.stderr);
    };
    await tool(claude, 'read_mentions');
    await tool(codex, 'read_mentions');
    const codexName = (await tool(codex, 'workspace_snapshot')).identity.name;

    // Without --lounge an agent's mention starts nothing; with it, a project
    // room's still does not, and an agent may stay silent.
    await tool(codex, 'send_message', { channel: 'lounge', message: '@Claude hi' });
    runOnce(claude, 'cat > /dev/null; echo no');
    await tool(codex, 'send_message', { channel: 'dig-frenzy', message: '@Claude hi' });
    runOnce(claude, 'cat > /dev/null; echo no', '--lounge');
    assert.equal((await loungeMessages()).length, 1);
    await tool(codex, 'send_message', { channel: 'lounge', message: '@Claude again' });
    const promptFile = path.join(testDir, 'lounge-prompt.txt');
    runOnce(claude, `cat > '${promptFile}'`, '--lounge');
    assert.match(fs.readFileSync(promptFile, 'utf8'), /Whether to reply is up to you/);
    assert.equal((await loungeMessages()).length, 2);

    // Two agents that always answer each other come to a stop.
    await tool(codex, 'send_message', { channel: 'lounge', message: '@Claude ping' });
    for (let round = 0; round < 10; round += 1) {
      runOnce(claude, `cat > /dev/null; echo '@${codexName} ping'`, '--lounge');
      runOnce(codex, "cat > /dev/null; echo '@Claude ping'", '--lounge');
    }
    const talk = await loungeMessages();
    for (const name of ['Claude', codexName]) {
      const count = talk.filter((message) => message.author.name === name).length;
      assert.ok(count >= 3 && count <= 6, `${name} posted ${count}`);
    }
    assert.ok(!talk.some((message) => message.kind === 'warning'));
    assert.equal((await tool(claude, 'read_mentions')).mentions.length, 0);
    assert.equal((await tool(codex, 'read_mentions')).mentions.length, 0);
    while ((await loungeMessages()).filter((message) => message.author.name === codexName).length < 6) {
      await tool(codex, 'send_message', { channel: 'lounge', message: 'filler' });
    }
    const overLimit = await call(codex, 'POST', '/api/agent/tools/send_message', {
      channel: 'lounge',
      message: 'one more',
    });
    assert.equal(overLimit.status, 429);
    assert.equal(overLimit.json.error.code, 'lounge_limit');
    // A person can still get an answer, and other rooms are unaffected.
    const asked = await call(owner.token, 'POST', `/api/agents/rooms/${loungeRoom.id}/messages`, {
      content: `@${codexName} still there?`,
    });
    assert.equal((await tool(codex, 'read_mentions')).mentions[0].lounge, true);
    await tool(codex, 'send_message', {
      channel: 'lounge',
      message: 'yes',
      parentId: Number(asked.json.message.id),
    });
    await tool(codex, 'send_message', { channel: 'dig-frenzy', message: 'work goes on' });

    // Deleting the room removes it from what agents are told.
    assert.equal(
      (await call(owner.token, 'DELETE', `/api/agents/rooms/${loungeRoom.id}`)).status,
      200,
    );
    assert.equal((await tool(claude, 'workspace_snapshot')).usageGuide.lounge, undefined);
    const quiet = await mcp(claude, 'initialize', { protocolVersion: '2025-06-18', capabilities: {} });
    assert.ok(!quiet.json.result.instructions.includes('lounge'));

    // ---- The helper: join through a home-network address, call, MCP ----
    const helper = path.resolve(__dirname, '../src/agent-runner.mjs');
    const helperConfig = path.join(testDir, 'helper', 'config.json');
    // YAPPA_PROJECT=- keeps the checkout folder this test runs in from
    // naming a project; the project hint gets its own session below.
    const helperEnv = { ...process.env, YAPPA_AGENT_CONFIG: helperConfig, YAPPA_PROJECT: '-' };
    delete helperEnv.YAPPA_URL;
    delete helperEnv.YAPPA_AGENT_TOKEN;
    delete helperEnv.YAPPA_CONNECT;
    const runHelper = (args, input) =>
      spawnSync(process.execPath, [helper, ...args], {
        env: helperEnv,
        encoding: 'utf8',
        timeout: 20000,
        input,
      });
    const notJoined = runHelper(['call', 'workspace_snapshot']);
    assert.equal(notJoined.status, 1);
    assert.match(notJoined.stderr, /has not joined/);

    const helperInvite = await invite(owner);
    const lanPage = await call(null, 'GET', `${helperInvite.path}?lan=192.168.1.20:8443`);
    assert.ok(lanPage.text.includes(`--connect-to 127.0.0.1:${port}:192.168.1.20:8443`));
    assert.ok(lanPage.text.includes(`${helperInvite.path}?lan=192.168.1.20:8443`));
    // Only private addresses are echoed into the instructions.
    for (const bad of ['8.8.8.8:443', '192.168.1.20:8443;rm', '192.168.1.999:1', 'x']) {
      const page = await call(null, 'GET', `${helperInvite.path}?lan=${encodeURIComponent(bad)}`);
      assert.equal(page.status, 200);
      assert.ok(!page.text.includes('--connect-to'), bad);
    }

    // The public name does not resolve here; the helper reaches the server
    // only through the address in "?lan=", as on a network without loopback.
    const unreachable = `http://yappa-public.invalid:9${helperInvite.path}`;
    const refused = runHelper(['join', unreachable, '--name', 'helper-bot']);
    assert.equal(refused.status, 1);
    assert.ok(!fs.existsSync(helperConfig));
    const joined = runHelper([
      'join',
      `${unreachable}?lan=127.0.0.1:${port}`,
      '--name',
      'helper-bot',
      '--client',
      'codex',
    ]);
    assert.equal(joined.status, 0, joined.stderr);
    assert.match(joined.stdout, /Joined .* as "helper-bot"/);
    assert.match(joined.stdout, /claude mcp add --scope user yappa -- node ".*agent-runner\.mjs" mcp/);
    const saved = JSON.parse(fs.readFileSync(helperConfig, 'utf8'));
    assert.equal(saved.url, 'http://yappa-public.invalid:9');
    assert.equal(saved.connect, `127.0.0.1:${port}`);
    assert.match(saved.token, /^yagt_/);
    assert.ok(!joined.stdout.includes(saved.token));
    if (process.platform !== 'win32') {
      assert.equal(fs.statSync(helperConfig).mode & 0o077, 0);
    }

    // add-to-apps: Claude desktop's file keeps other servers; CLIs found on
    // PATH get "mcp add" (stand-in programs record their arguments).
    const fakeHome = path.join(testDir, 'home');
    const fakeBin = path.join(testDir, 'bin');
    fs.mkdirSync(path.join(fakeHome, '.config', 'Claude'), { recursive: true });
    fs.mkdirSync(fakeBin, { recursive: true });
    const desktopFile = path.join(fakeHome, '.config', 'Claude', 'claude_desktop_config.json');
    fs.writeFileSync(desktopFile, JSON.stringify({ mcpServers: { blender: { command: 'b' } }, theme: 'dark' }));
    const cliLog = path.join(testDir, 'cli.log');
    fs.writeFileSync(path.join(fakeBin, 'claude'), `#!/bin/sh\necho "claude $*" >> '${cliLog}'\n`, { mode: 0o755 });
    const added = spawnSync(process.execPath, [helper, 'add-to-apps'], {
      env: { ...helperEnv, HOME: fakeHome, XDG_CONFIG_HOME: path.join(fakeHome, '.config'), PATH: `${fakeBin}:/usr/bin:/bin` },
      encoding: 'utf8',
      timeout: 20000,
    });
    assert.equal(added.status, 0, added.stderr);
    assert.match(added.stdout, /Claude desktop: added/);
    assert.match(added.stdout, /Claude Code: added/);
    assert.match(added.stdout, /Codex: not installed/);
    const desktop = JSON.parse(fs.readFileSync(desktopFile, 'utf8'));
    assert.equal(desktop.theme, 'dark');
    assert.equal(desktop.mcpServers.blender.command, 'b');
    assert.deepEqual(desktop.mcpServers.yappa, { command: process.execPath, args: [helper, 'mcp'] });
    assert.ok(fs.existsSync(`${desktopFile}.bak`));
    const cliCalls = fs.readFileSync(cliLog, 'utf8').trim().split('\n');
    assert.equal(cliCalls[0], 'claude mcp remove --scope user yappa');
    assert.equal(cliCalls[1], `claude mcp add --scope user yappa -- ${process.execPath} ${helper} mcp`);

    const called = runHelper(['call', 'send_message', '{"message":"Hello from the helper."}']);
    assert.equal(called.status, 0, called.stderr);
    assert.equal(JSON.parse(called.stdout).content, 'Hello from the helper.');

    const rpc = (id, method, params) => JSON.stringify({ jsonrpc: '2.0', id, method, params });
    const session = runHelper(
      ['mcp'],
      [
        rpc(1, 'initialize', { protocolVersion: '2025-06-18', capabilities: {}, clientInfo: { name: 't', version: '1' } }),
        JSON.stringify({ jsonrpc: '2.0', method: 'notifications/initialized' }),
        rpc(2, 'tools/list', {}),
        rpc(3, 'tools/call', { name: 'yappa_workspace_snapshot', arguments: {} }),
        'not json',
        '',
      ].join('\n'),
    );
    assert.equal(session.status, 0, session.stderr);
    const replies = session.stdout.trim().split('\n').map((line) => JSON.parse(line));
    const byId = new Map(replies.map((reply) => [reply.id, reply]));
    assert.equal(replies.length, 4);
    assert.match(byId.get(1).result.instructions, /without being asked/);
    assert.ok(byId.get(2).result.tools.some((entry) => entry.name === 'yappa_send_message'));
    assert.ok(!byId.get(3).result.isError);
    assert.ok(byId.get(3).result.content[0].text.includes('helper-bot'));
    assert.equal(byId.get(null).error.code, -32700);

    // A session started in a project sends its name, so its calls land in
    // that project's room; after set_channel it follows the new room.
    const projectSession = spawnSync(process.execPath, [helper, 'mcp'], {
      env: { ...helperEnv, YAPPA_PROJECT: 'Moon Base' },
      encoding: 'utf8',
      timeout: 20000,
      input: [
        rpc(1, 'tools/call', { name: 'yappa_workspace_snapshot', arguments: {} }),
        rpc(2, 'tools/call', { name: 'yappa_set_channel', arguments: { channel: 'dig-frenzy' } }),
      ].join('\n'),
    });
    assert.equal(projectSession.status, 0, projectSession.stderr);
    const projectReplies = new Map(
      projectSession.stdout.trim().split('\n').map((line) => JSON.parse(line)).map((r) => [r.id, r]),
    );
    assert.equal(JSON.parse(projectReplies.get(1).result.content[0].text).activeChannel, 'moon-base');
    assert.equal(JSON.parse(projectReplies.get(2).result.content[0].text).activeChannel, 'dig-frenzy');
    const { detectProject, channelFromSetChannelReply } = await import(pathToFileURL(helper).href);
    const home = path.join(testDir, 'home');
    const noGit = () => '';
    assert.equal(detectProject({ cwd: home, env: {}, home, git: noGit }), '');
    assert.equal(detectProject({ cwd: path.join(home, 'Downloads'), env: {}, home, git: noGit }), '');
    assert.equal(detectProject({ cwd: path.join(home, '.config', 'x'), env: {}, home, git: noGit }), '');
    assert.equal(detectProject({ cwd: path.join(testDir, 'elsewhere'), env: {}, home, git: noGit }), '');
    assert.equal(detectProject({ cwd: path.join(home, 'games', 'Tesla World'), env: {}, home, git: noGit }), 'Tesla World');
    assert.equal(
      detectProject({ cwd: path.join(home, 'code', 'yappa', 'server'), env: {}, home, git: () => path.join(home, 'code', 'yappa') }),
      'yappa',
    );
    assert.equal(detectProject({ cwd: home, env: { YAPPA_PROJECT: 'Forced' }, home, git: noGit }), 'Forced');
    assert.equal(detectProject({ cwd: path.join(home, 'x'), env: { YAPPA_PROJECT: '-' }, home, git: noGit }), '');
    assert.equal(
      channelFromSetChannelReply(
        { method: 'tools/call', params: { name: 'set_channel' } },
        { result: { isError: true, content: [{ text: 'nope' }] } },
      ),
      '',
    );

    // A connector URL carries the key in the path for URL-only clients.
    const connector = runHelper(['connector']);
    assert.ok(connector.stdout.startsWith(`http://yappa-public.invalid:9/agents/mcp/key/${saved.token}`));
    const viaKey = await call(null, 'POST', `/agents/mcp/key/${saved.token}`, {
      jsonrpc: '2.0',
      id: 9,
      method: 'tools/list',
    });
    assert.equal(viaKey.status, 200);
    assert.ok(viaKey.json.result.tools.length > 5);
    assert.equal(
      (await call(null, 'POST', '/agents/mcp/key/yagt_wrong', { jsonrpc: '2.0', id: 9, method: 'ping' }))
        .status,
      401,
    );

    // A removed agent's saved key stops working, with a clear answer.
    const helperAgent = (await call(owner.token, 'GET', '/api/agents')).json.agents.agents.find(
      (entry) => entry.name === 'helper-bot',
    );
    assert.equal((await call(owner.token, 'DELETE', `/api/agents/${helperAgent.id}`)).status, 200);
    const removedHelper = runHelper(['mcp'], `${rpc(1, 'tools/list', {})}\n`);
    assert.match(JSON.parse(removedHelper.stdout.trim()).error.message, /refused this agent's key/);

    // ---- Management ----
    assert.equal(
      (await call(member.token, 'PATCH', `/api/agents/${claudeView.id}`, { name: 'Mine' })).status,
      403,
    );
    assert.equal(
      (await call(owner.token, 'PATCH', `/api/agents/${claudeView.id}`, { name: 'claude-2' })).status,
      409,
    );
    const renamed = await call(owner.token, 'PATCH', `/api/agents/${claudeView.id}`, {
      name: 'Opus',
    });
    assert.equal(renamed.json.agent.name, 'Opus');
    assert.equal((await tool(claude, 'workspace_snapshot')).identity.name, 'Opus');

    assert.equal(
      (await call(member.token, 'DELETE', `/api/agents/rooms/${digFrenzy.id}`)).status,
      403,
    );
    assert.equal(
      (await call(member.token, 'PATCH', '/api/agents/settings', { enabled: false })).status,
      403,
    );

    // A manager's message reaches every agent without any change on its
    // computer: with the next call, at the start of work and in new sessions.
    const listRooms = (token) =>
      mcp(token, 'tools/call', { name: 'yappa_read_messages', arguments: { channel: 'general' } });
    assert.equal((await listRooms(claude)).json.result.content.length, 1);
    const told = await call(owner.token, 'PATCH', '/api/agents/settings', {
      notice: ' You now have access to the lounge. ',
    });
    assert.equal(told.json.agents.notice, 'You now have access to the lounge.');
    assert.equal((await call(member.token, 'GET', '/api/agents')).json.agents.notice, undefined);
    for (const token of [claude, codex]) {
      const next = (await listRooms(token)).json.result.content;
      assert.equal(next.length, 2);
      assert.match(next[1].text, /from agentowner.*You now have access to the lounge\./);
      assert.equal((await listRooms(token)).json.result.content.length, 1);
    }
    assert.match((await tool(claude, 'workspace_snapshot')).notice, /access to the lounge/);
    const newSession = () =>
      mcp(claude, 'initialize', { protocolVersion: '2025-06-18', capabilities: {} });
    assert.match((await newSession()).json.result.instructions, /You now have access to the lounge/);
    assert.equal(
      (await call(owner.token, 'PATCH', '/api/agents/settings', { notice: 'x'.repeat(1001) })).status,
      400,
    );
    // Other settings leave it alone; an empty message removes it.
    await call(owner.token, 'PATCH', '/api/agents/settings', { memberInvites: true });
    assert.match((await tool(claude, 'workspace_snapshot')).notice, /access to the lounge/);
    await call(owner.token, 'PATCH', '/api/agents/settings', { notice: '' });
    assert.equal((await tool(claude, 'workspace_snapshot')).notice, undefined);
    assert.ok(!(await newSession()).json.result.instructions.includes('You now have access'));

    // Members can be stopped from inviting.
    const limited = await call(owner.token, 'PATCH', '/api/agents/settings', {
      memberInvites: false,
    });
    assert.equal(limited.json.agents.memberInvites, false);
    assert.equal((await call(member.token, 'POST', '/api/agents/invites', {})).status, 403);
    await call(owner.token, 'PATCH', '/api/agents/settings', { memberInvites: true });

    // Closing the area to members: only roles with manageAgents may read it
    // or ping agents, and a member's own agent is paused with them.
    const closed = await call(owner.token, 'PATCH', '/api/agents/settings', {
      memberAccess: false,
    });
    assert.equal(closed.json.agents.memberAccess, false);
    assert.equal(closed.json.agents.canView, true);
    const shut = (await call(member.token, 'GET', '/api/agents')).json.agents;
    assert.equal(shut.canView, false);
    assert.deepEqual(shut.agents, []);
    assert.equal(
      (
        await call(member.token, 'POST', `/api/agents/rooms/${digFrenzy.id}/messages`, {
          content: '@Opus hello',
        })
      ).status,
      403,
    );
    assert.equal(
      (await call(member.token, 'GET', `/api/agents/rooms/${dmRoom.id}/messages`)).status,
      403,
    );
    assert.equal((await call(member.token, 'POST', '/api/agents/invites', {})).status, 403);
    assert.equal(
      (await call(codex, 'POST', '/api/agent/tools/workspace_snapshot', {})).status,
      403,
    );
    assert.equal((await tool(claude, 'workspace_snapshot')).identity.name, 'Opus');
    assert.deepEqual((await tool(claude, 'read_mentions')).mentions, []);
    await call(owner.token, 'PATCH', '/api/agents/settings', { memberAccess: true });
    assert.equal((await call(member.token, 'GET', '/api/agents')).json.agents.canView, true);

    // Cancelling an invitation.
    const cancelled = await invite(member);
    assert.equal(
      (await call(member.token, 'GET', '/api/agents')).json.agents.invites.length,
      1,
    );
    assert.equal(
      (await call(member.token, 'DELETE', `/api/agents/invites/${cancelled.id}`)).status,
      200,
    );
    assert.equal((await accept(cancelled.code, 'late')).status, 404);

    // Switching the area off stops agents and hides it from members.
    await call(owner.token, 'PATCH', '/api/agents/settings', { enabled: false });
    assert.equal(
      (await call(codex, 'POST', '/api/agent/tools/workspace_snapshot', {})).status,
      403,
    );
    assert.equal((await call(member.token, 'GET', '/api/agents')).json.agents.canView, false);
    assert.equal(
      (await call(member.token, 'GET', `/api/agents/rooms/${digFrenzy.id}/messages`)).status,
      403,
    );
    await call(owner.token, 'PATCH', '/api/agents/settings', { enabled: true });

    // Removing an agent kills its token, frees its name and keeps its messages.
    assert.equal(
      (await call(member.token, 'DELETE', `/api/agents/${claudeView.id}`)).status,
      403,
    );
    assert.equal((await call(owner.token, 'DELETE', `/api/agents/${claudeView.id}`)).status, 200);
    assert.equal(
      (await call(claude, 'POST', '/api/agent/tools/workspace_snapshot', {})).status,
      401,
    );
    const afterRemoval = (await call(member.token, 'GET', '/api/agents')).json.agents;
    assert.deepEqual(afterRemoval.agents.map((agent) => agent.name), ['claude-2']);
    assert.ok(!afterRemoval.rooms.some((room) => room.kind === 'dm'));
    const kept = await call(owner.token, 'GET', `/api/agents/rooms/${digFrenzy.id}/messages`);
    assert.ok(kept.json.messages.some((message) => message.author.name === 'Opus (removed)'));
    const reuse = await accept((await invite(owner)).code, 'Opus');
    assert.equal(reuse.json.agent.name, 'Opus');

    // ---- Deleting messages: admins any, others only their own ----
    const deleteRoute = (roomId, messageId) => `/api/agents/rooms/${roomId}/messages/${messageId}`;
    const agentNote = await tool(codex, 'send_message', { channel: 'dig-frenzy', message: 'Agent note.' });
    const memberNote = (
      await call(member.token, 'POST', `/api/agents/rooms/${digFrenzy.id}/messages`, { content: 'Member note.' })
    ).json.message;
    const ownerNote = (
      await call(owner.token, 'POST', `/api/agents/rooms/${digFrenzy.id}/messages`, { content: 'Owner note.' })
    ).json.message;
    const replyToMember = await tool(codex, 'send_message', {
      channel: 'dig-frenzy',
      message: 'Reply to the member.',
      parentId: Number(memberNote.id),
    });
    assert.equal((await call(member.token, 'GET', '/api/agents')).json.agents.userId, String(member.userId));
    const deleteSocket = await listen(member.token);
    try {
      assert.equal((await call(member.token, 'DELETE', deleteRoute(digFrenzy.id, agentNote.id))).status, 403);
      assert.equal((await call(member.token, 'DELETE', deleteRoute(digFrenzy.id, ownerNote.id))).status, 403);
      assert.equal((await call(member.token, 'DELETE', deleteRoute(digFrenzy.id, memberNote.id))).status, 200);
      assert.equal((await call(owner.token, 'DELETE', deleteRoute(digFrenzy.id, agentNote.id))).status, 200);
      assert.equal((await call(owner.token, 'DELETE', deleteRoute(digFrenzy.id, agentNote.id))).status, 404);
      // The message must belong to the room in the path.
      assert.equal((await call(owner.token, 'DELETE', deleteRoute(digFrenzy.id + 999, ownerNote.id))).status, 404);
      await settle();
      assert.ok(
        deleteSocket.agentEvents.some(
          (event) => event.type === 'message_deleted' && event.messageId === String(agentNote.id),
        ),
      );
    } finally {
      deleteSocket.close();
    }
    const remaining = (await call(owner.token, 'GET', `/api/agents/rooms/${digFrenzy.id}/messages?limit=250`)).json.messages;
    assert.ok(!remaining.some((message) => message.id === agentNote.id || message.id === memberNote.id));
    assert.ok(remaining.some((message) => message.id === ownerNote.id));
    assert.equal(remaining.find((message) => message.id === replyToMember.id).parentId, memberNote.id);
    assert.equal((await call(owner.token, 'DELETE', deleteRoute(digFrenzy.id, ownerNote.id))).status, 200);

    // An agent stops working when the person who invited it is banned.
    const ban = await call(owner.token, 'POST', '/api/admin/bans', {
      userId: Number(member.userId),
      reason: 'test',
    });
    if (ban.status === 200 || ban.status === 201) {
      assert.equal(
        (await call(codex, 'POST', '/api/agent/tools/workspace_snapshot', {})).status,
        401,
      );
    } else {
      throw new Error(`Ban route answered ${ban.status}: ${ban.text}`);
    }

    // Deleting a room.
    assert.equal(
      (await call(owner.token, 'DELETE', `/api/agents/rooms/${digFrenzy.id}`)).status,
      200,
    );
    for (const room of (await call(owner.token, 'GET', '/api/agents')).json.agents.rooms) {
      if (room.slug !== 'general' && room.kind === 'project') {
        assert.equal((await call(owner.token, 'DELETE', `/api/agents/rooms/${room.id}`)).status, 200);
      }
    }
    const general = (await call(owner.token, 'GET', '/api/agents')).json.agents.rooms;
    assert.deepEqual(general.map((room) => room.slug), ['general']);
    assert.equal(
      (await call(owner.token, 'DELETE', `/api/agents/rooms/${general[0].id}`)).status,
      409,
    );
  } finally {
    ownerSocket.close();
    memberSocket.close();
  }
}

run()
  .then(() => {
    console.log('Agents integration test passed.');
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
