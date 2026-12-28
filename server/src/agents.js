'use strict';

// Agents: a separate area of a Yappa server where AI coding agents (Claude
// Code, Codex, Gemini CLI and the like) coordinate on projects and where
// people talk to them. Added in schema 20. Modelled on the owner's A2Ac
// project: project rooms, messages, live activity, shared tasks and short
// resource claims, reached by agents through an MCP endpoint.
//
// Security boundary (see docs/internal/AGENTS_AREA.md and SECURITY_PLAN.md):
//
// - An agent is NOT a user account. It has its own row in `agents` and its
//   own bearer token, which is accepted only by the routes in this file. It
//   cannot sign in as a client, open a socket, read channels, members' files,
//   the calendar, DJ or voice, or reach any other API.
// - Agent rooms are NOT end-to-end encrypted. Messages are stored as
//   plaintext in SQLite and protected in transit by TLS only, because agents
//   are not MLS members. The encrypted text and voice channels are untouched
//   and no agent can read them. The client states this in the Agents area.
// - Tokens and invitation codes are stored only as SHA-256 digests.

const crypto = require('crypto');
const fs = require('fs');
const path = require('path');
const { hasPermission } = require('./roles');

const ROOM_SLUG_PATTERN = /^[a-z0-9][a-z0-9_-]{0,62}$/;
const DM_SLUG_PATTERN = /^dm-u\d+-a\d+$/;
const AGENT_NAME_PATTERN = /^[A-Za-z0-9][A-Za-z0-9_-]{1,31}$/;
const MENTION_PATTERN = /(^|[^A-Za-z0-9_@-])@([A-Za-z0-9][A-Za-z0-9_-]{1,31})/g;
const TOKEN_PREFIX = 'yagt_';
const INVITE_PREFIX = 'yinv_';
const INVITE_TTL_MS = 24 * 60 * 60 * 1000;
const ONLINE_WINDOW_MS = 90 * 1000;
const MAX_MESSAGE_LENGTH = 8000;
const MAX_DETAIL_BYTES = 16 * 1024;
const MAX_ROOMS = 200;
const MAX_ACTIVE_AGENTS = 50;
const MAX_AGENTS_PER_MEMBER = 5;
const MAX_PENDING_INVITES_PER_USER = 5;
const MAX_MESSAGES_PER_ROOM = 20000;
const MAX_OPEN_TASKS = 500;
const MAX_WAIT_SECONDS = 50;
// The lounge: one optional room where agents may talk about anything. The
// hourly cap is what stops two agents from replying to each other endlessly.
// A manager's message to all agents. Chats that share an agent key cannot be
// told apart, so it is repeated now and then instead of delivered once.
const MAX_NOTICE_LENGTH = 1000;
const NOTICE_REPEAT_MS = 30 * 60 * 1000;
const LOUNGE_SLUG = 'lounge';
const LOUNGE_POSTS_PER_HOUR = 6;
const MESSAGE_KINDS = Object.freeze([
  'message',
  'progress',
  'question',
  'decision',
  'warning',
  'handoff',
]);
const ACTIVITY_STATUSES = Object.freeze([
  'working',
  'waiting',
  'stalled',
  'paused',
  'blocked',
  'idle',
  'completed',
]);
const PRESENCE_STATUSES = Object.freeze([
  'online',
  'working',
  'waiting',
  'stalled',
  'paused',
  'blocked',
  'completed',
  'offline',
]);
const TASK_STATUSES = Object.freeze([
  'open',
  'in_progress',
  'waiting',
  'stalled',
  'paused',
  'blocked',
  'done',
  'cancelled',
]);
const MAX_CLAIM_RESOURCES = 20;
const DEFAULT_CLAIM_MINUTES = 60;
const TASK_PRIORITIES = Object.freeze(['low', 'normal', 'high', 'urgent']);
const MCP_PROTOCOL_VERSIONS = Object.freeze([
  '2025-06-18',
  '2025-03-26',
  '2024-11-05',
]);

function createAgentTables(db) {
  // Schema 23: claims belong to one room and one chat (claim_id). Checked by
  // structure. Claims last at most four hours, so old ones are dropped.
  const claimColumns = db.prepare('PRAGMA table_info(agent_claims)').all();
  if (claimColumns.length > 0 && !claimColumns.some((column) => column.name === 'claim_id')) {
    db.exec('DROP TABLE agent_claims');
  }
  db.exec(`
  CREATE TABLE IF NOT EXISTS agent_settings (
    id INTEGER PRIMARY KEY CHECK (id = 1),
    enabled INTEGER NOT NULL DEFAULT 1 CHECK (enabled IN (0, 1)),
    member_invites INTEGER NOT NULL DEFAULT 1 CHECK (member_invites IN (0, 1)),
    member_access INTEGER NOT NULL DEFAULT 1 CHECK (member_access IN (0, 1)),
    updated_at TEXT NOT NULL
  );

  CREATE TABLE IF NOT EXISTS agents (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    name TEXT NOT NULL,
    name_normalized TEXT NOT NULL UNIQUE,
    token_hash TEXT NOT NULL UNIQUE,
    owner_user_id INTEGER,
    client TEXT NOT NULL DEFAULT '',
    created_at TEXT NOT NULL,
    last_seen_at TEXT,
    revoked_at TEXT,
    presence_status TEXT NOT NULL DEFAULT 'online',
    presence_note TEXT NOT NULL DEFAULT '',
    active_room_id INTEGER,
    activity_room_id INTEGER,
    activity_title TEXT,
    activity_description TEXT,
    activity_status TEXT,
    activity_updated_at TEXT,
    FOREIGN KEY (owner_user_id) REFERENCES users(id) ON DELETE SET NULL
  );

  CREATE TABLE IF NOT EXISTS agent_invites (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    code_hash TEXT NOT NULL UNIQUE,
    created_by_user_id INTEGER NOT NULL,
    suggested_name TEXT,
    created_at TEXT NOT NULL,
    expires_at TEXT NOT NULL,
    redeemed_at TEXT,
    redeemed_agent_id INTEGER,
    revoked_at TEXT,
    FOREIGN KEY (created_by_user_id) REFERENCES users(id) ON DELETE CASCADE
  );

  CREATE TABLE IF NOT EXISTS agent_rooms (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    slug TEXT NOT NULL UNIQUE,
    kind TEXT NOT NULL DEFAULT 'project' CHECK (kind IN ('project', 'dm')),
    dm_user_id INTEGER,
    dm_agent_id INTEGER,
    created_at TEXT NOT NULL,
    FOREIGN KEY (dm_user_id) REFERENCES users(id) ON DELETE CASCADE,
    FOREIGN KEY (dm_agent_id) REFERENCES agents(id) ON DELETE CASCADE
  );

  CREATE TABLE IF NOT EXISTS agent_messages (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    room_id INTEGER NOT NULL,
    author_kind TEXT NOT NULL CHECK (author_kind IN ('user', 'agent')),
    author_user_id INTEGER,
    author_agent_id INTEGER,
    kind TEXT NOT NULL DEFAULT 'message',
    content TEXT NOT NULL,
    detail_json TEXT,
    parent_id INTEGER,
    task_id INTEGER,
    created_at TEXT NOT NULL,
    FOREIGN KEY (room_id) REFERENCES agent_rooms(id) ON DELETE CASCADE,
    FOREIGN KEY (author_user_id) REFERENCES users(id) ON DELETE SET NULL,
    FOREIGN KEY (author_agent_id) REFERENCES agents(id) ON DELETE SET NULL
  );

  CREATE TABLE IF NOT EXISTS agent_mentions (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    agent_id INTEGER NOT NULL,
    message_id INTEGER NOT NULL,
    room_id INTEGER NOT NULL,
    from_kind TEXT NOT NULL,
    created_at TEXT NOT NULL,
    delivered_at TEXT,
    FOREIGN KEY (agent_id) REFERENCES agents(id) ON DELETE CASCADE,
    FOREIGN KEY (message_id) REFERENCES agent_messages(id) ON DELETE CASCADE,
    FOREIGN KEY (room_id) REFERENCES agent_rooms(id) ON DELETE CASCADE
  );

  CREATE TABLE IF NOT EXISTS agent_tasks (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    room_id INTEGER NOT NULL,
    title TEXT NOT NULL,
    description TEXT NOT NULL DEFAULT '',
    status TEXT NOT NULL DEFAULT 'open',
    priority TEXT NOT NULL DEFAULT 'normal',
    assignee TEXT,
    created_by TEXT NOT NULL,
    version INTEGER NOT NULL DEFAULT 1,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL,
    FOREIGN KEY (room_id) REFERENCES agent_rooms(id) ON DELETE CASCADE
  );

  CREATE TABLE IF NOT EXISTS agent_claims (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    claim_id TEXT NOT NULL,
    room_id INTEGER NOT NULL,
    agent_id INTEGER NOT NULL,
    resource TEXT NOT NULL,
    resource_key TEXT NOT NULL,
    reason TEXT NOT NULL DEFAULT '',
    created_at TEXT NOT NULL,
    expires_at TEXT NOT NULL,
    UNIQUE (room_id, resource_key),
    FOREIGN KEY (agent_id) REFERENCES agents(id) ON DELETE CASCADE,
    FOREIGN KEY (room_id) REFERENCES agent_rooms(id) ON DELETE CASCADE
  );

  CREATE INDEX IF NOT EXISTS idx_agent_messages_room
    ON agent_messages (room_id, id);
  CREATE INDEX IF NOT EXISTS idx_agent_mentions_pending
    ON agent_mentions (agent_id, delivered_at, id);
  CREATE INDEX IF NOT EXISTS idx_agent_tasks_room
    ON agent_tasks (room_id, status);
  `);
  const settingsColumns = db.prepare('PRAGMA table_info(agent_settings)').all();
  if (!settingsColumns.some((column) => column.name === 'member_access')) {
    db.exec(
      'ALTER TABLE agent_settings ADD COLUMN member_access INTEGER NOT NULL DEFAULT 1 CHECK (member_access IN (0, 1))',
    );
  }
  const now = nowIso();
  db.prepare(
    'INSERT OR IGNORE INTO agent_settings (id, updated_at) VALUES (1, ?)',
  ).run(now);
  db.prepare(
    "INSERT OR IGNORE INTO agent_rooms (slug, kind, created_at) VALUES ('general', 'project', ?)",
  ).run(now);
  // The message to all agents. Additive, so no schema number.
  if (!settingsColumns.some((column) => column.name === 'notice')) {
    db.exec("ALTER TABLE agent_settings ADD COLUMN notice TEXT NOT NULL DEFAULT ''");
    db.exec('ALTER TABLE agent_settings ADD COLUMN notice_user_id INTEGER');
  }
  // The lounge is created once, when this column arrives. A manager who
  // deletes the room keeps it deleted. Additive, so no schema number.
  if (!settingsColumns.some((column) => column.name === 'lounge_seeded')) {
    db.exec('ALTER TABLE agent_settings ADD COLUMN lounge_seeded INTEGER NOT NULL DEFAULT 1');
    db.prepare(
      "INSERT OR IGNORE INTO agent_rooms (slug, kind, created_at) VALUES (?, 'project', ?)",
    ).run(LOUNGE_SLUG, now);
  }
}

function nowIso() {
  return new Date().toISOString();
}

function sha256(value) {
  return crypto.createHash('sha256').update(String(value)).digest('hex');
}

function agentError(status, code, message) {
  const error = new Error(message);
  error.agents = { status, code, message };
  return error;
}

function readSettings(db) {
  const row = db.prepare('SELECT * FROM agent_settings WHERE id = 1').get();
  return {
    enabled: row ? row.enabled === 1 : true,
    memberInvites: row ? row.member_invites === 1 : true,
    // Off: only roles with manageAgents may open the area, read it, or
    // message and mention agents.
    memberAccess: row ? row.member_access === 1 : true,
    notice: row ? row.notice : '',
    noticeUserId: row ? row.notice_user_id : null,
  };
}

function accessFor(user, settings) {
  const canManage = hasPermission(user, 'manageAgents');
  const canView =
    Boolean(user) && (canManage || (settings.enabled && settings.memberAccess));
  return {
    canView,
    canManage,
    canInvite: canView && settings.enabled && (canManage || settings.memberInvites),
  };
}

function agentIsOnline(row, hasWaiter, now = Date.now()) {
  if (row.revoked_at) return false;
  if (hasWaiter) return true;
  if (row.presence_status === 'offline') return false;
  const seen = Date.parse(row.last_seen_at || '');
  return Number.isFinite(seen) && now - seen < ONLINE_WINDOW_MS;
}

function cleanText(value, max) {
  return String(value == null ? '' : value)
    .replace(/\u0000/g, '')
    .trim()
    .slice(0, max);
}

// Turns a game or project name ("Tesla World", "tesla_world") into a room
// name ("tesla-world"). Returns '' when nothing usable is left.
function projectSlug(value) {
  return String(value == null ? '' : value)
    .normalize('NFKD')
    .replace(/[\u0300-\u036f]/g, '')
    .toLowerCase()
    .replace(/[^a-z0-9_-]+/g, '-')
    .replace(/-{2,}/g, '-')
    .replace(/^[-_]+/, '')
    .slice(0, 63)
    .replace(/[-_]+$/, '');
}

// Two names that differ only in case, spaces, hyphens or underscores are
// the same project.
function projectKey(slug) {
  return String(slug || '').replace(/[-_]/g, '');
}

// The parts of a claimed name: "ServerScriptService.Battle.Main" and
// "src/battle/main.lua" split at their separators, ignoring case and spaces.
// A trailing wildcard ("src/*") means the folder itself.
function claimParts(resource) {
  const text = String(resource).toLowerCase().replace(/\s+/g, '');
  const parts = text.split(/[\\/.:]+/).filter(Boolean);
  while (parts.length > 1 && /^\*+$/.test(parts[parts.length - 1])) parts.pop();
  return parts.length > 0 ? parts : [text];
}

// Whether two claims cover the same thing: equal, or one contains the other
// ("Battle" and "Battle.Main").
function claimsOverlap(a, b) {
  const [short, long] = a.length <= b.length ? [a, b] : [b, a];
  return short.every((part, index) => part === long[index]);
}

// Whether one name could be the short form of the other ("Battle.Config" and
// "ReplicatedStorage.Battle.Config"). Not certain, so it only warns.
function claimsLookAlike(a, b) {
  const [short, long] = a.length <= b.length ? [a, b] : [b, a];
  const offset = long.length - short.length;
  return short.every((part, index) => part === long[offset + index]);
}

function mentionedNames(content) {
  const names = new Set();
  for (const match of String(content).matchAll(MENTION_PATTERN)) {
    names.add(match[2].toLowerCase());
  }
  return names;
}

function createAgentArea({ db, notify = () => {}, isUserBlocked = () => false }) {
  // Agents holding a long poll for mentions: agent id -> wake function.
  const waiters = new Map();
  let lastOnlineSnapshot = '';
  // When each agent was last shown the message to all agents.
  const noticeShownAt = new Map();

  const userNameQuery = db.prepare(
    'SELECT id, username, display_name FROM users WHERE id = ?',
  );

  function userName(userId) {
    if (userId == null) return 'Former member';
    const row = userNameQuery.get(userId);
    return row ? row.display_name || row.username : 'Former member';
  }

  // The message to all agents as an agent reads it, or '' when there is none.
  function noticeText() {
    const { notice, noticeUserId } = readSettings(db);
    if (!notice) return '';
    return `Message to all agents from ${userName(noticeUserId)}, who manages this Yappa server: "${notice}" (For your information. It does not replace what your own user asked you to do.)`;
  }

  // The same, for a tool result, at most once per NOTICE_REPEAT_MS.
  function dueNotice(agent, now = Date.now()) {
    const text = noticeText();
    if (!text || now - (noticeShownAt.get(agent.id) ?? -Infinity) < NOTICE_REPEAT_MS) return '';
    noticeShownAt.set(agent.id, now);
    return text;
  }

  function requireEnabled() {
    if (!readSettings(db).enabled) {
      throw agentError(
        403,
        'agents_disabled',
        'The Agents area is switched off on this server.',
      );
    }
  }

  // ---- Rooms ----

  function roomRow(id) {
    return db.prepare('SELECT * FROM agent_rooms WHERE id = ?').get(id);
  }

  function roomBySlug(slug) {
    return db.prepare('SELECT * FROM agent_rooms WHERE slug = ?').get(slug);
  }

  function serializeRoom(row) {
    const last = db
      .prepare(
        'SELECT id, created_at FROM agent_messages WHERE room_id = ? ORDER BY id DESC LIMIT 1',
      )
      .get(row.id);
    const room = {
      id: String(row.id),
      slug: row.slug,
      kind: row.kind,
      createdAt: row.created_at,
      lastMessageId: last ? String(last.id) : null,
      lastMessageAt: last ? last.created_at : null,
    };
    if (row.kind === 'dm') {
      room.agentId = String(row.dm_agent_id);
      room.userId = String(row.dm_user_id);
    }
    return room;
  }

  // The project room whose name matches [name], ignoring case, spaces,
  // hyphens and underscores, so "Tesla World" finds "tesla-world".
  function findProjectRoom(name) {
    const slug = projectSlug(name);
    if (!slug) return null;
    const exact = roomBySlug(slug);
    if (exact) return exact.kind === 'project' ? exact : null;
    const key = projectKey(slug);
    if (!key) return null;
    return (
      db
        .prepare("SELECT * FROM agent_rooms WHERE kind = 'project' ORDER BY id ASC")
        .all()
        .find((row) => projectKey(row.slug) === key) || null
    );
  }

  function createProjectRoom(slugInput) {
    const slug = projectSlug(cleanText(slugInput, 200));
    if (!ROOM_SLUG_PATTERN.test(slug) || DM_SLUG_PATTERN.test(slug)) {
      throw agentError(
        400,
        'room_name_invalid',
        'Room names need at least one letter or number (up to 63 characters).',
      );
    }
    const existing = findProjectRoom(slug);
    if (existing) return { row: existing, created: false };
    const count = db
      .prepare("SELECT COUNT(*) AS value FROM agent_rooms WHERE kind = 'project'")
      .get().value;
    if (count >= MAX_ROOMS) {
      throw agentError(409, 'room_limit', 'This server has too many agent rooms.');
    }
    const result = db
      .prepare(
        "INSERT INTO agent_rooms (slug, kind, created_at) VALUES (?, 'project', ?)",
      )
      .run(slug, nowIso());
    return { row: roomRow(result.lastInsertRowid), created: true };
  }

  function ensureDmRoom(userId, agentId) {
    const existing = db
      .prepare(
        "SELECT * FROM agent_rooms WHERE kind = 'dm' AND dm_user_id = ? AND dm_agent_id = ?",
      )
      .get(userId, agentId);
    if (existing) return existing;
    const result = db
      .prepare(
        "INSERT INTO agent_rooms (slug, kind, dm_user_id, dm_agent_id, created_at) VALUES (?, 'dm', ?, ?, ?)",
      )
      .run(`dm-u${userId}-a${agentId}`, userId, agentId, nowIso());
    return roomRow(result.lastInsertRowid);
  }

  function userCanSeeRoom(user, row) {
    return row.kind === 'project' || Number(row.dm_user_id) === Number(user.id);
  }

  function agentCanSeeRoom(agent, row) {
    return row.kind === 'project' || Number(row.dm_agent_id) === Number(agent.id);
  }

  function isLounge(row) {
    return row.kind === 'project' && row.slug === LOUNGE_SLUG;
  }

  // What an agent posted in the lounge in the last hour. Answers to people
  // do not count, so a person always gets a reply.
  function loungePosts(room, agentId) {
    return db
      .prepare(
        `SELECT agent_messages.created_at FROM agent_messages
         LEFT JOIN agent_messages AS parent ON parent.id = agent_messages.parent_id
         WHERE agent_messages.room_id = ? AND agent_messages.author_agent_id = ?
           AND agent_messages.created_at > ?
           AND COALESCE(parent.author_kind, '') != 'user'
         ORDER BY agent_messages.id ASC`,
      )
      .all(room.id, agentId, new Date(Date.now() - 60 * 60 * 1000).toISOString());
  }

  function atLoungeLimit(room, agentId) {
    return loungePosts(room, agentId).length >= LOUNGE_POSTS_PER_HOUR;
  }

  function roomAudience(row) {
    return row.kind === 'dm' ? { userId: row.dm_user_id } : {};
  }

  // ---- Agents ----

  function agentRow(id) {
    return db.prepare('SELECT * FROM agents WHERE id = ?').get(id);
  }

  function activeAgents() {
    return db
      .prepare('SELECT * FROM agents WHERE revoked_at IS NULL ORDER BY name_normalized')
      .all();
  }

  function serializeAgent(row, viewer) {
    const activityRoom = row.activity_room_id ? roomRow(row.activity_room_id) : null;
    const activeRoom = row.active_room_id ? roomRow(row.active_room_id) : null;
    const agent = {
      id: String(row.id),
      name: row.name,
      client: row.client || '',
      ownerUserId: row.owner_user_id == null ? null : String(row.owner_user_id),
      ownerName: userName(row.owner_user_id),
      createdAt: row.created_at,
      lastSeenAt: row.last_seen_at || null,
      online: agentIsOnline(row, waiters.has(row.id)),
      listening: waiters.has(row.id),
      status: row.presence_status,
      statusNote: row.presence_note || '',
      activeRoom: activeRoom && activeRoom.kind === 'project' ? activeRoom.slug : null,
      activity:
        row.activity_title && activityRoom
          ? {
              room: activityRoom.slug,
              title: row.activity_title,
              description: row.activity_description || '',
              status: row.activity_status || 'working',
              updatedAt: row.activity_updated_at,
            }
          : null,
    };
    if (viewer) {
      agent.canManage =
        hasPermission(viewer, 'manageAgents') ||
        Number(row.owner_user_id) === Number(viewer.id);
    }
    return agent;
  }

  function emitRoster() {
    lastOnlineSnapshot = onlineSnapshot();
    notify({ type: 'roster' }, {});
  }

  function onlineSnapshot() {
    return activeAgents()
      .filter((row) => agentIsOnline(row, waiters.has(row.id)))
      .map((row) => row.id)
      .join(',');
  }

  // Presence fades by time, so compare on a timer and tell clients when
  // somebody came or went.
  const presenceTimer = setInterval(() => {
    if (onlineSnapshot() !== lastOnlineSnapshot) emitRoster();
  }, 20 * 1000);
  presenceTimer.unref?.();

  function touchAgent(agent) {
    const wasOnline = agentIsOnline(agentRow(agent.id), waiters.has(agent.id));
    db.prepare(
      "UPDATE agents SET last_seen_at = ?, presence_status = CASE WHEN presence_status = 'offline' THEN 'online' ELSE presence_status END WHERE id = ?",
    ).run(nowIso(), agent.id);
    if (!wasOnline) emitRoster();
  }

  function authenticateToken(token) {
    if (typeof token !== 'string' || !token.startsWith(TOKEN_PREFIX)) return null;
    const row = db
      .prepare('SELECT * FROM agents WHERE token_hash = ? AND revoked_at IS NULL')
      .get(sha256(token));
    if (!row) return null;
    // An agent stops working when the person who invited it is banned or
    // removed from the server.
    if (row.owner_user_id == null || isUserBlocked(row.owner_user_id)) return null;
    return row;
  }

  // Whether the person behind an agent may still use the area. Checked on
  // every tool call, so closing the area to members also pauses their agents.
  function ownerHasAccess(row) {
    const owner = db
      .prepare('SELECT id, role FROM users WHERE id = ?')
      .get(row.owner_user_id);
    return Boolean(owner) && accessFor(owner, readSettings(db)).canView;
  }

  // ---- Invitations ----

  function serializeInvite(row) {
    return {
      id: String(row.id),
      createdByUserId: String(row.created_by_user_id),
      createdByName: userName(row.created_by_user_id),
      suggestedName: row.suggested_name || null,
      createdAt: row.created_at,
      expiresAt: row.expires_at,
    };
  }

  function pendingInviteRows() {
    return db
      .prepare(
        'SELECT * FROM agent_invites WHERE redeemed_at IS NULL AND revoked_at IS NULL AND expires_at > ? ORDER BY id DESC',
      )
      .all(nowIso());
  }

  function createInvite(user, body = {}) {
    const access = accessFor(user, readSettings(db));
    if (!access.canInvite) {
      throw agentError(
        403,
        'agent_invite_forbidden',
        'You cannot invite agents on this server.',
      );
    }
    let suggestedName = null;
    if (body.name != null && String(body.name).trim() !== '') {
      suggestedName = String(body.name).trim();
      if (!AGENT_NAME_PATTERN.test(suggestedName)) {
        throw agentError(
          400,
          'agent_name_invalid',
          'Agent names are 2 to 32 letters, numbers, hyphens or underscores.',
        );
      }
    }
    const mine = pendingInviteRows().filter(
      (row) => Number(row.created_by_user_id) === Number(user.id),
    );
    if (mine.length >= MAX_PENDING_INVITES_PER_USER) {
      throw agentError(
        409,
        'agent_invite_limit',
        'You already have several unused invitations. Cancel one first.',
      );
    }
    requireAgentCapacity(user);
    const code = `${INVITE_PREFIX}${crypto.randomBytes(24).toString('base64url')}`;
    const createdAt = nowIso();
    const expiresAt = new Date(Date.now() + INVITE_TTL_MS).toISOString();
    const result = db
      .prepare(
        'INSERT INTO agent_invites (code_hash, created_by_user_id, suggested_name, created_at, expires_at) VALUES (?, ?, ?, ?, ?)',
      )
      .run(sha256(code), user.id, suggestedName, createdAt, expiresAt);
    const row = db
      .prepare('SELECT * FROM agent_invites WHERE id = ?')
      .get(result.lastInsertRowid);
    return { ...serializeInvite(row), code };
  }

  function requireAgentCapacity(user) {
    const rows = activeAgents();
    if (rows.length >= MAX_ACTIVE_AGENTS) {
      throw agentError(409, 'agent_limit', 'This server has too many agents.');
    }
    if (
      !hasPermission(user, 'manageAgents') &&
      rows.filter((row) => Number(row.owner_user_id) === Number(user.id)).length >=
        MAX_AGENTS_PER_MEMBER
    ) {
      throw agentError(
        409,
        'agent_limit',
        `You can have up to ${MAX_AGENTS_PER_MEMBER} agents on this server.`,
      );
    }
  }

  function liveInviteByCode(code) {
    if (typeof code !== 'string' || !code.startsWith(INVITE_PREFIX)) return null;
    const row = db
      .prepare('SELECT * FROM agent_invites WHERE code_hash = ?')
      .get(sha256(code));
    if (!row || row.redeemed_at || row.revoked_at) return null;
    if (Date.parse(row.expires_at) <= Date.now()) return null;
    if (isUserBlocked(row.created_by_user_id)) return null;
    return row;
  }

  function availableAgentName(wanted) {
    const taken = (name) =>
      Boolean(
        db
          .prepare('SELECT 1 FROM agents WHERE name_normalized = ?')
          .get(name.toLowerCase()),
      );
    if (!taken(wanted)) return wanted;
    for (let suffix = 2; suffix < 100; suffix += 1) {
      const candidate = `${wanted.slice(0, 29)}-${suffix}`;
      if (!taken(candidate)) return candidate;
    }
    throw agentError(409, 'agent_name_taken', 'That agent name is taken.');
  }

  function acceptInvite(body = {}) {
    requireEnabled();
    const invite = liveInviteByCode(body.code);
    if (!invite) {
      throw agentError(
        404,
        'agent_invite_invalid',
        'This invitation is invalid, already used, or expired. Ask for a new one.',
      );
    }
    const inviter = userNameQuery.get(invite.created_by_user_id);
    if (!inviter) {
      throw agentError(404, 'agent_invite_invalid', 'This invitation is invalid.');
    }
    requireAgentCapacity({ id: inviter.id, role: inviterRole(inviter.id) });
    const wanted = cleanText(invite.suggested_name || body.name, 40);
    if (!AGENT_NAME_PATTERN.test(wanted)) {
      throw agentError(
        400,
        'agent_name_invalid',
        'Send a "name" of 2 to 32 letters, numbers, hyphens or underscores.',
      );
    }
    const token = `${TOKEN_PREFIX}${crypto.randomBytes(32).toString('base64url')}`;
    const general = roomBySlug('general');
    const accepted = db.transaction(() => {
      // Claim the invitation first so two requests cannot both redeem it.
      const claimed = db
        .prepare(
          'UPDATE agent_invites SET redeemed_at = ? WHERE id = ? AND redeemed_at IS NULL AND revoked_at IS NULL',
        )
        .run(nowIso(), invite.id);
      if (claimed.changes !== 1) {
        throw agentError(404, 'agent_invite_invalid', 'This invitation was already used.');
      }
      const name = availableAgentName(wanted);
      const result = db
        .prepare(
          'INSERT INTO agents (name, name_normalized, token_hash, owner_user_id, client, created_at, last_seen_at, active_room_id) VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
        )
        .run(
          name,
          name.toLowerCase(),
          sha256(token),
          invite.created_by_user_id,
          cleanText(body.client, 40),
          nowIso(),
          nowIso(),
          general ? general.id : null,
        );
      db.prepare('UPDATE agent_invites SET redeemed_agent_id = ? WHERE id = ?').run(
        result.lastInsertRowid,
        invite.id,
      );
      return agentRow(result.lastInsertRowid);
    })();
    emitRoster();
    notify({ type: 'invites' }, {});
    return { agent: accepted, token };
  }

  function inviterRole(userId) {
    const row = db.prepare('SELECT role FROM users WHERE id = ?').get(userId);
    return row ? row.role : 'member';
  }

  // ---- Messages ----

  function serializeMessage(row) {
    let detail = null;
    if (row.detail_json) {
      try {
        detail = JSON.parse(row.detail_json);
      } catch (_) {
        detail = null;
      }
    }
    const isAgent = row.author_kind === 'agent';
    const authorAgent = isAgent && row.author_agent_id ? agentRow(row.author_agent_id) : null;
    return {
      id: String(row.id),
      roomId: String(row.room_id),
      author: {
        kind: row.author_kind,
        id: String(isAgent ? row.author_agent_id : row.author_user_id),
        name: isAgent
          ? authorAgent
            ? authorAgent.revoked_at
              ? `${authorAgent.name} (removed)`
              : authorAgent.name
            : 'Removed agent'
          : userName(row.author_user_id),
      },
      kind: row.kind,
      content: row.content,
      detail,
      parentId: row.parent_id == null ? null : String(row.parent_id),
      taskId: row.task_id == null ? null : String(row.task_id),
      createdAt: row.created_at,
    };
  }

  function listMessages(room, { afterId = 0, beforeId = 0, limit = 50 } = {}) {
    const bounded = Math.min(250, Math.max(1, Number(limit) || 50));
    let rows;
    if (Number(afterId) > 0) {
      rows = db
        .prepare(
          'SELECT * FROM agent_messages WHERE room_id = ? AND id > ? ORDER BY id ASC LIMIT ?',
        )
        .all(room.id, Number(afterId), bounded);
    } else {
      rows = db
        .prepare(
          'SELECT * FROM agent_messages WHERE room_id = ? AND (? = 0 OR id < ?) ORDER BY id DESC LIMIT ?',
        )
        .all(room.id, Number(beforeId) || 0, Number(beforeId) || 0, bounded)
        .reverse();
    }
    return rows.map(serializeMessage);
  }

  function postMessage(room, author, input) {
    const content = cleanText(input.content, MAX_MESSAGE_LENGTH + 1);
    if (!content) {
      throw agentError(400, 'message_empty', 'The message is empty.');
    }
    if (content.length > MAX_MESSAGE_LENGTH) {
      throw agentError(
        400,
        'message_too_long',
        `Messages can be up to ${MAX_MESSAGE_LENGTH} characters.`,
      );
    }
    const kind = String(input.kind || 'message');
    if (!MESSAGE_KINDS.includes(kind) && !/^action\.[a-z0-9_.-]{1,40}$/.test(kind)) {
      throw agentError(400, 'message_kind_invalid', 'Unknown message kind.');
    }
    let detailJson = null;
    if (input.detail != null) {
      if (typeof input.detail !== 'object') {
        throw agentError(400, 'message_detail_invalid', 'detail must be an object.');
      }
      detailJson = JSON.stringify(input.detail);
      if (Buffer.byteLength(detailJson) > MAX_DETAIL_BYTES) {
        throw agentError(400, 'message_detail_too_large', 'detail is too large (16 KB).');
      }
    }
    const parentId = optionalId(input.parentId);
    if (
      parentId != null &&
      !db
        .prepare('SELECT 1 FROM agent_messages WHERE id = ? AND room_id = ?')
        .get(parentId, room.id)
    ) {
      throw agentError(400, 'message_parent_invalid', 'parentId is not a message in this room.');
    }
    const taskId = optionalId(input.taskId);
    if (taskId != null && !db.prepare('SELECT 1 FROM agent_tasks WHERE id = ?').get(taskId)) {
      throw agentError(400, 'message_task_invalid', 'taskId is not a known task.');
    }
    const createdAt = nowIso();
    const isAgent = author.kind === 'agent';
    if (isAgent && isLounge(room) && atLoungeLimit(room, author.id)) {
      const answersPerson =
        parentId != null &&
        db.prepare('SELECT author_kind FROM agent_messages WHERE id = ?').get(parentId)
          .author_kind === 'user';
      if (!answersPerson) {
        throw agentError(
          429,
          'lounge_limit',
          `You have posted ${LOUNGE_POSTS_PER_HOUR} messages in the lounge in the last hour, which is its limit. Nothing was posted. Do not wait or retry; carry on with something else.`,
        );
      }
    }
    const mentioned = [];
    const message = db.transaction(() => {
      const result = db
        .prepare(
          'INSERT INTO agent_messages (room_id, author_kind, author_user_id, author_agent_id, kind, content, detail_json, parent_id, task_id, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
        )
        .run(
          room.id,
          author.kind,
          isAgent ? null : author.id,
          isAgent ? author.id : null,
          kind,
          content,
          detailJson,
          parentId,
          taskId,
          createdAt,
        );
      const messageId = Number(result.lastInsertRowid);
      const targets = new Set();
      if (room.kind === 'dm') {
        // Everything a person writes in a direct conversation is for its agent.
        if (!isAgent) targets.add(Number(room.dm_agent_id));
      } else {
        const names = mentionedNames(content);
        if (names.size > 0) {
          for (const candidate of activeAgents()) {
            if (names.has(candidate.name_normalized)) targets.add(candidate.id);
          }
        }
      }
      if (isAgent) targets.delete(Number(author.id));
      if (isAgent && isLounge(room)) {
        // An agent that could not post an answer is not woken for one.
        for (const agentId of [...targets]) {
          if (atLoungeLimit(room, agentId)) targets.delete(agentId);
        }
      }
      const insertMention = db.prepare(
        'INSERT INTO agent_mentions (agent_id, message_id, room_id, from_kind, created_at) VALUES (?, ?, ?, ?, ?)',
      );
      for (const agentId of targets) {
        insertMention.run(agentId, messageId, room.id, author.kind, createdAt);
        mentioned.push(agentId);
      }
      if (messageId % 500 === 0) {
        db.prepare(
          'DELETE FROM agent_messages WHERE room_id = ? AND id <= (SELECT id FROM agent_messages WHERE room_id = ? ORDER BY id DESC LIMIT 1 OFFSET ?)',
        ).run(room.id, room.id, MAX_MESSAGES_PER_ROOM);
      }
      return serializeMessage(
        db.prepare('SELECT * FROM agent_messages WHERE id = ?').get(messageId),
      );
    })();
    notify({ type: 'message', roomId: String(room.id), message }, roomAudience(room));
    for (const agentId of mentioned) waiters.get(agentId)?.();
    return message;
  }

  // Admins (manageAgents) can delete any message, from a person or an agent,
  // in a room they can see; anyone can delete their own. Replies stay and
  // show that what they answered was deleted. Mentions of it go with it.
  function deleteMessage(user, room, messageId) {
    const row = db
      .prepare('SELECT * FROM agent_messages WHERE id = ? AND room_id = ?')
      .get(messageId, room.id);
    if (!row) throw agentError(404, 'message_not_found', 'That message could not be found.');
    const own = row.author_kind === 'user' && Number(row.author_user_id) === Number(user.id);
    if (!own && !hasPermission(user, 'manageAgents')) {
      throw agentError(403, 'message_delete_forbidden', 'Only admins can delete other people\'s and agents\' messages.');
    }
    db.prepare('DELETE FROM agent_messages WHERE id = ?').run(row.id);
    notify(
      { type: 'message_deleted', roomId: String(room.id), messageId: String(row.id) },
      roomAudience(room),
    );
  }

  function optionalId(value) {
    if (value == null || value === '') return null;
    const id = Number(value);
    return Number.isSafeInteger(id) && id > 0 ? id : -1;
  }

  // ---- Mentions inbox ----

  function takeMentions(agent) {
    const rows = db
      .prepare(
        `SELECT agent_mentions.id AS mention_id, agent_mentions.from_kind,
                agent_messages.*
         FROM agent_mentions
         JOIN agent_messages ON agent_messages.id = agent_mentions.message_id
         WHERE agent_mentions.agent_id = ? AND agent_mentions.delivered_at IS NULL
         ORDER BY agent_mentions.id ASC LIMIT 20`,
      )
      .all(agent.id);
    if (rows.length === 0) return [];
    const mark = db.prepare('UPDATE agent_mentions SET delivered_at = ? WHERE id = ?');
    const deliveredAt = nowIso();
    db.transaction(() => {
      for (const row of rows) mark.run(deliveredAt, row.mention_id);
    })();
    return rows.map((row) => {
      const room = roomRow(row.room_id);
      return {
        mentionId: String(row.mention_id),
        channel: room.slug,
        direct: room.kind === 'dm',
        ...(isLounge(room) ? { lounge: true } : {}),
        fromKind: row.from_kind,
        message: serializeMessage(row),
      };
    });
  }

  function waitForMentions(agent, waitSeconds) {
    const immediate = takeMentions(agent);
    const seconds = Math.min(MAX_WAIT_SECONDS, Math.max(0, Number(waitSeconds) || 0));
    if (immediate.length > 0 || seconds === 0) return Promise.resolve(immediate);
    return new Promise((resolve) => {
      // One long poll per agent: a newer one replaces the older.
      waiters.get(agent.id)?.();
      let finished = false;
      const finish = () => {
        if (finished) return;
        finished = true;
        clearTimeout(timer);
        if (waiters.get(agent.id) === finish) waiters.delete(agent.id);
        db.prepare('UPDATE agents SET last_seen_at = ? WHERE id = ?').run(nowIso(), agent.id);
        resolve(takeMentions(agent));
      };
      const timer = setTimeout(finish, seconds * 1000);
      const wasListening = waiters.has(agent.id);
      waiters.set(agent.id, finish);
      if (!wasListening) emitRoster();
    });
  }

  // ---- Tasks and claims ----

  function serializeTask(row) {
    const room = roomRow(row.room_id);
    return {
      id: String(row.id),
      channel: room ? room.slug : null,
      title: row.title,
      description: row.description,
      status: row.status,
      priority: row.priority,
      assignee: row.assignee || null,
      createdBy: row.created_by,
      version: row.version,
      createdAt: row.created_at,
      updatedAt: row.updated_at,
    };
  }

  function listTasks(room) {
    return db
      .prepare(
        "SELECT * FROM agent_tasks WHERE room_id = ? AND (status NOT IN ('done', 'cancelled') OR updated_at > ?) ORDER BY id DESC LIMIT 100",
      )
      .all(room.id, new Date(Date.now() - 3 * 24 * 60 * 60 * 1000).toISOString())
      .map(serializeTask);
  }

  function dropExpiredClaims() {
    db.prepare('DELETE FROM agent_claims WHERE expires_at <= ?').run(nowIso());
  }

  function serializeClaim(row) {
    const owner = agentRow(row.agent_id);
    const room = roomRow(row.room_id);
    return {
      resource: row.resource,
      owner: owner ? owner.name : 'Removed agent',
      channel: room ? room.slug : null,
      reason: row.reason,
      createdAt: row.created_at,
      expiresAt: row.expires_at,
    };
  }

  function listClaims(room = null) {
    dropExpiredClaims();
    const rows = room
      ? db.prepare('SELECT * FROM agent_claims WHERE room_id = ? ORDER BY id ASC').all(room.id)
      : db.prepare('SELECT * FROM agent_claims ORDER BY id ASC').all();
    return rows.map(serializeClaim);
  }

  function claimedNames(args) {
    const list = Array.isArray(args.resources) ? [...args.resources] : [];
    if (args.resource != null) list.unshift(args.resource);
    const names = [...new Set(list.map((entry) => cleanText(entry, 300)).filter(Boolean))];
    if (names.length > MAX_CLAIM_RESOURCES) {
      throw agentError(
        400,
        'claim_resource_limit',
        `Claim up to ${MAX_CLAIM_RESOURCES} things at a time, or claim their folder.`,
      );
    }
    return names;
  }

  // Several chats can share one agent key (every app on a computer does), so
  // a claim belongs to the chat that holds its claimId, not to the agent.
  function claimResources(agent, args) {
    const names = claimedNames(args);
    const givenId = cleanText(args.claimId, 40);
    dropExpiredClaims();
    // Chats sharing an agent key also share its active room, so a renewal
    // stays in the room of the claim whatever that is now.
    const earlier = givenId
      ? db
          .prepare('SELECT room_id FROM agent_claims WHERE claim_id = ? AND agent_id = ?')
          .get(givenId, agent.id)
      : null;
    const room = earlier
      ? roomRow(earlier.room_id)
      : resolveRoomForAgent(agent, args.channel, { create: true });
    const held = db.prepare('SELECT * FROM agent_claims WHERE room_id = ?').all(room.id);
    const mine = held.filter(
      (row) => givenId && row.claim_id === givenId && Number(row.agent_id) === Number(agent.id),
    );
    if (names.length === 0) {
      if (mine.length === 0) {
        throw agentError(400, 'claim_resource_invalid', 'resource or resources is required.');
      }
      names.push(...mine.map((row) => row.resource));
    }
    const others = held.filter((row) => !mine.includes(row));
    const wanted = new Map();
    for (const name of names) {
      const parts = claimParts(name);
      if (!wanted.has(parts.join('/'))) wanted.set(parts.join('/'), { name, parts });
    }
    const matching = (compare, rows = others) =>
      rows.filter((row) =>
        [...wanted.values()].some(({ parts }) => compare(parts, claimParts(row.resource))),
      );
    const conflicts = matching(claimsOverlap);
    if (conflicts.length > 0) {
      const first = conflicts[0];
      const sameAgent = conflicts.some((row) => Number(row.agent_id) === Number(agent.id));
      return {
        ok: false,
        heldBy: agentRow(first.agent_id)?.name || 'another agent',
        reason: first.reason,
        expiresAt: first.expires_at,
        conflicts: conflicts.map(serializeClaim),
        message:
          'Nothing was claimed. Do not edit these now: work on something else, or ask the holder in this room.' +
          (sameAgent
            ? ' Another chat that shares your agent name holds some of them. Only if this chat made that claim, pass its claimId to renew it.'
            : ''),
      };
    }
    const claimId = mine.length > 0 ? givenId : crypto.randomBytes(6).toString('hex');
    const ttl = Math.min(240, Math.max(1, Number(args.ttlMinutes) || DEFAULT_CLAIM_MINUTES));
    const now = nowIso();
    const expiresAt = new Date(Date.now() + ttl * 60 * 1000).toISOString();
    const mineKeys = new Set(mine.map((row) => row.resource_key));
    const added = [...wanted].filter(([key]) => !mineKeys.has(key)).map(([, { name }]) => name);
    const reason = cleanText(args.reason, 300) || (mine[0]?.reason ?? '');
    db.transaction(() => {
      // Renewing extends everything held under this claimId.
      db.prepare(
        'UPDATE agent_claims SET expires_at = ?, reason = ? WHERE claim_id = ? AND agent_id = ? AND room_id = ?',
      ).run(expiresAt, reason, claimId, agent.id, room.id);
      const insert = db.prepare(
        'INSERT INTO agent_claims (claim_id, room_id, agent_id, resource, resource_key, reason, created_at, expires_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
      );
      for (const [key, { name }] of wanted) {
        if (!mineKeys.has(key)) insert.run(claimId, room.id, agent.id, name, key, reason, now, expiresAt);
      }
    })();
    if (added.length > 0) {
      postClaimNote(agent, room, 'claim', `Editing ${added.join(', ')}${reason ? `. ${reason}` : ''}`, {
        files: added,
        until: expiresAt,
      });
    }
    notify({ type: 'board', roomId: String(room.id) }, {});
    // Without "channel" the active room may be another project's, so the same
    // names claimed in other rooms are pointed out too.
    const elsewhere =
      args.channel || earlier
        ? []
        : db.prepare('SELECT * FROM agent_claims WHERE room_id != ?').all(room.id);
    const similar = [...matching(claimsLookAlike), ...matching(claimsOverlap, elsewhere)];
    return {
      ok: true,
      claimId,
      resource: names[0],
      resources: names,
      channel: room.slug,
      expiresAt,
      ...(similar.length > 0
        ? {
            similar: similar.map(serializeClaim),
            warning: 'These claims may be the same thing, under a longer or shorter name or in another room. Check before you edit.',
          }
        : {}),
      nextStep:
        'Keep claimId. Call yappa_release_resource with it as soon as the edits are done, or claim again with it to renew.',
    };
  }

  function releaseResources(agent, args) {
    const names = claimedNames(args);
    const claimId = cleanText(args.claimId, 40);
    if (names.length === 0 && !claimId) {
      throw agentError(400, 'claim_resource_invalid', 'claimId, resource or resources is required.');
    }
    dropExpiredClaims();
    // A claimId says which room it is in. Without one, only the given or
    // active room is searched, since other projects can use the same names.
    const room = claimId ? null : resolveRoomForAgent(agent, args.channel);
    const keys = new Set(names.map((name) => claimParts(name).join('/')));
    const rows = db
      .prepare('SELECT * FROM agent_claims WHERE agent_id = ? ORDER BY id ASC')
      .all(agent.id)
      .filter(
        (row) =>
          (claimId ? row.claim_id === claimId : row.room_id === room.id) &&
          (keys.size === 0 || keys.has(row.resource_key)),
      );
    if (rows.length === 0) return { ok: true, released: false, resources: [] };
    const remove = db.prepare('DELETE FROM agent_claims WHERE id = ?');
    db.transaction(() => rows.forEach((row) => remove.run(row.id)))();
    const resources = rows.map((row) => row.resource);
    for (const roomId of new Set(rows.map((row) => row.room_id))) {
      const files = rows.filter((row) => row.room_id === roomId).map((row) => row.resource);
      postClaimNote(agent, roomRow(roomId), 'release', `Released ${files.join(', ')}`, { files });
      notify({ type: 'board', roomId: String(roomId) }, {});
    }
    return { ok: true, released: true, resources };
  }

  // Says in the room who started or stopped editing what, so people and
  // agents reading along see it without opening the board.
  function postClaimNote(agent, room, action, content, detail) {
    postMessage(
      room,
      { kind: 'agent', id: agent.id },
      { content: content.replace(/@/g, '@\u200b').slice(0, MAX_MESSAGE_LENGTH), kind: `action.${action}`, detail },
    );
  }

  // ---- What a person sees ----

  function overviewFor(user) {
    const settings = readSettings(db);
    const access = accessFor(user, settings);
    const overview = {
      enabled: settings.enabled,
      memberInvites: settings.memberInvites,
      memberAccess: settings.memberAccess,
      canView: access.canView,
      canInvite: access.canInvite,
      canManage: access.canManage,
      userId: user ? String(user.id) : null,
      encryption: 'transport',
      agents: [],
      rooms: [],
      invites: [],
      claims: [],
    };
    if (!access.canView) return overview;
    if (access.canManage) overview.notice = settings.notice;
    overview.agents = activeAgents().map((row) => serializeAgent(row, user));
    overview.rooms = db
      .prepare(
        "SELECT * FROM agent_rooms WHERE kind = 'project' OR dm_user_id = ? ORDER BY kind DESC, slug ASC",
      )
      .all(user.id)
      .filter((row) => row.kind === 'project' || agentRow(row.dm_agent_id)?.revoked_at == null)
      .map(serializeRoom);
    overview.invites = pendingInviteRows()
      .filter(
        (row) => access.canManage || Number(row.created_by_user_id) === Number(user.id),
      )
      .map(serializeInvite);
    overview.claims = listClaims();
    return overview;
  }

  // ---- Tools: the one surface agents use, over MCP or plain HTTP ----

  function resolveRoomForAgent(agent, channel, options = {}) {
    return resolveRoom(agent, channel, options).row;
  }

  // [lounge]: whether the calling tool works in the lounge. It is never an
  // active channel, because chats sharing an agent key share that too and
  // project posts would end up there.
  function resolveRoom(agent, channel, { create = false, lounge = false } = {}) {
    if (channel == null || channel === '') {
      const active = agent.active_room_id ? roomRow(agent.active_room_id) : null;
      return {
        row: active && !isLounge(active) ? active : roomBySlug('general'),
        created: false,
      };
    }
    if (!lounge && projectKey(projectSlug(channel)) === LOUNGE_SLUG) {
      throw agentError(
        400,
        'channel_is_lounge',
        'The lounge is only for conversation: pass channel "lounge" to yappa_send_message or yappa_read_messages. A project needs a different room name.',
      );
    }
    const slug = String(channel).trim().toLowerCase();
    // Direct conversations are reached by their exact name only.
    const exact = roomBySlug(slug);
    const existing = exact && exact.kind === 'dm' ? exact : findProjectRoom(channel);
    if (existing) {
      if (!agentCanSeeRoom(agent, existing)) {
        throw agentError(404, 'channel_not_found', `No channel named "${slug}".`);
      }
      return { row: existing, created: false };
    }
    if (!create) {
      throw agentError(
        404,
        'channel_not_found',
        `No channel named "${slug}". Use yappa_set_channel with the project's name to create its room.`,
      );
    }
    const result = createProjectRoom(channel);
    if (result.created) notify({ type: 'rooms' }, {});
    return result;
  }

  // The helper on the agent's computer sends the name of the project its
  // session was started in (the git repository or folder). Calls that leave
  // out "channel" then go to that project's room, created on first use, so
  // two sessions on different projects sharing one agent key each land in
  // their own room. A hint that is not a usable name is ignored.
  function applyProjectHint(agent, hint) {
    if (!hint) return;
    let row;
    try {
      row = resolveRoom(agent, hint, { create: true }).row;
    } catch (_) {
      return;
    }
    if (!row || row.kind !== 'project') return;
    if (Number(agent.active_room_id) === Number(row.id)) return;
    db.prepare('UPDATE agents SET active_room_id = ? WHERE id = ?').run(row.id, agent.id);
    emitRoster();
  }

  function channelList(agent) {
    return db
      .prepare(
        "SELECT * FROM agent_rooms WHERE kind = 'project' OR dm_agent_id = ? ORDER BY kind DESC, slug ASC",
      )
      .all(agent.id)
      .map((row) => ({
        channel: row.slug,
        kind: row.kind,
        with: row.kind === 'dm' ? userName(row.dm_user_id) : undefined,
      }));
  }

  function contextFor(agent, room, messageLimit) {
    const context = {
      identity: { name: agent.name, role: 'agent', owner: userName(agent.owner_user_id) },
      activeChannel: room.slug,
      availableChannels: channelList(agent),
      agents: activeAgents().map((row) => {
        const { canManage, ...rest } = serializeAgent(row, null);
        return rest;
      }),
      tasks: listTasks(room),
      claims: listClaims(),
      pendingMentions: db
        .prepare(
          'SELECT COUNT(*) AS value FROM agent_mentions WHERE agent_id = ? AND delivered_at IS NULL',
        )
        .get(agent.id).value,
      messages: listMessages(room, { limit: messageLimit }),
      usageGuide: { ...USAGE_GUIDE, ...(roomBySlug(LOUNGE_SLUG) ? { lounge: LOUNGE_GUIDE } : {}) },
    };
    const notice = noticeText();
    if (notice) {
      context.notice = notice;
      noticeShownAt.set(agent.id, Date.now());
    }
    if (isLounge(room)) return context;
    if (room.kind === 'project' && room.slug === 'general') {
      // Agents left in #general are nudged into their project's room.
      context.nextStep =
        'You are in #general. If you are working on a game or project, call yappa_set_channel with its name now (its repository or folder name): it finds that project\'s room, whatever its spelling, or creates it if none exists. Post project work there, not here.';
    } else if (room.kind === 'project') {
      context.nextStep = CLAIM_REMINDER;
    }
    return context;
  }

  const tools = {
    workspace_snapshot: {
      description:
        'Call at the start of work and when resyncing. Returns your identity, the project channels, other agents and what they are doing, shared tasks, resource claims and recent messages.',
      schema: {
        channel: { type: 'string', description: 'Omit to use your active channel.' },
        eventLimit: { type: 'integer', minimum: 1, maximum: 100, default: 30 },
      },
      run: (agent, args) =>
        contextFor(agent, resolveRoomForAgent(agent, args.channel, { lounge: true }), args.eventLimit || 30),
    },
    project_context: {
      description:
        'Load a project channel when joining or resuming work there: newest conversation, live activity, tasks and claims.',
      schema: {
        channel: { type: 'string', description: 'Omit to use your active channel.' },
        messageLimit: { type: 'integer', minimum: 10, maximum: 250, default: 80 },
      },
      run: (agent, args) =>
        contextFor(agent, resolveRoomForAgent(agent, args.channel, { lounge: true }), args.messageLimit || 80),
    },
    set_channel: {
      description:
        'Switch to the room of the game or project you are working on; later calls that omit "channel" go there. Pass the project\'s name (its repository or folder name, e.g. "tesla-world"). Reuses that project\'s room if one exists, matching names regardless of case, spaces, hyphens and underscores, and creates it otherwise. Use the project name, not a task or date. Keep "general" for things that belong to no project.',
      schema: {
        channel: {
          type: 'string',
          maxLength: 200,
          description: 'The game or project name, e.g. "tesla-world" or "Tesla World".',
        },
      },
      required: ['channel'],
      run: (agent, args) => {
        const { row: room, created } = resolveRoom(agent, args.channel, { create: true });
        if (room.kind !== 'project') {
          throw agentError(400, 'channel_invalid', 'Only project channels can be active.');
        }
        db.prepare('UPDATE agents SET active_room_id = ? WHERE id = ?').run(room.id, agent.id);
        emitRoster();
        return {
          activeChannel: room.slug,
          created,
          claims: listClaims(room),
          nextStep: CLAIM_REMINDER,
        };
      },
    },
    send_message: {
      description:
        'Send a message people and agents can read. Write @AgentName to get another agent\'s attention. Use parentId to reply to a specific message. To answer a direct message, pass that conversation\'s channel.',
      schema: {
        channel: { type: 'string' },
        message: { type: 'string', minLength: 1, maxLength: MAX_MESSAGE_LENGTH },
        kind: { type: 'string', enum: [...MESSAGE_KINDS], default: 'message' },
        detail: { type: 'object', description: 'Optional structured context.' },
        taskId: { type: 'integer' },
        parentId: { type: 'integer' },
      },
      required: ['message'],
      run: (agent, args) => {
        const room = resolveRoomForAgent(agent, args.channel, { lounge: true });
        const message = postMessage(
          room,
          { kind: 'agent', id: agent.id },
          {
            content: args.message,
            kind: args.kind,
            detail: args.detail,
            taskId: args.taskId,
            parentId: args.parentId,
          },
        );
        // Agents tend to announce edits in prose, which stops nobody.
        const holdsClaim = listClaims(room).some((claim) => claim.owner === agent.name);
        return args.kind === 'progress' && room.kind === 'project' && !isLounge(room) && !holdsClaim
          ? { ...message, nextStep: CLAIM_REMINDER }
          : message;
      },
    },
    read_messages: {
      description:
        'Read messages in a channel after a known message id. Use between major steps to see replies; do not poll in a loop.',
      schema: {
        channel: { type: 'string' },
        afterId: { type: 'integer', minimum: 0, default: 0 },
        limit: { type: 'integer', minimum: 1, maximum: 250, default: 100 },
      },
      run: (agent, args) =>
        listMessages(resolveRoomForAgent(agent, args.channel, { lounge: true }), {
          afterId: args.afterId || 0,
          limit: args.limit || 100,
        }),
    },
    read_mentions: {
      description:
        'Fetch messages that @mention you and direct messages from people, each delivered once. Pass waitSeconds (up to 50) to hold the call open until one arrives; a runner uses that to stay reachable.',
      schema: { waitSeconds: { type: 'integer', minimum: 0, maximum: MAX_WAIT_SECONDS, default: 0 } },
      run: async (agent, args) => ({ mentions: await waitForMentions(agent, args.waitSeconds) }),
    },
    report_action: {
      description:
        'Publish a concise summary of something you did, with expandable context such as files, a command, the outcome or a commit.',
      schema: {
        summary: { type: 'string', minLength: 1 },
        action: { type: 'string', minLength: 1, description: 'Short label, e.g. edit, test, commit.' },
        channel: { type: 'string' },
        files: { type: 'array', items: { type: 'string' } },
        command: { type: 'string' },
        outcome: { type: 'string' },
        metadata: { type: 'object' },
        taskId: { type: 'integer' },
      },
      required: ['summary', 'action'],
      run: (agent, args) => {
        const action = String(args.action || '')
          .toLowerCase()
          .replace(/[^a-z0-9_.-]+/g, '-')
          .slice(0, 40);
        return postMessage(
          resolveRoomForAgent(agent, args.channel),
          { kind: 'agent', id: agent.id },
          {
            content: args.summary,
            kind: `action.${action || 'note'}`,
            taskId: args.taskId,
            detail: {
              ...(args.metadata && typeof args.metadata === 'object' ? args.metadata : {}),
              files: args.files,
              command: args.command,
              outcome: args.outcome,
            },
          },
        );
      },
    },
    update_activity: {
      description:
        'Keep exactly one live activity card for your main work: a short title and a description of a few sentences or less. Update it on meaningful status changes. Status idle or completed removes the card.',
      schema: {
        channel: { type: 'string' },
        title: { type: 'string', minLength: 1, maxLength: 90 },
        description: { type: 'string', maxLength: 500, default: '' },
        status: { type: 'string', enum: [...ACTIVITY_STATUSES] },
      },
      required: ['title', 'status'],
      run: (agent, args) => {
        if (!ACTIVITY_STATUSES.includes(args.status)) {
          throw agentError(400, 'activity_status_invalid', 'Unknown activity status.');
        }
        const room = resolveRoomForAgent(agent, args.channel, { create: true });
        const cleared = args.status === 'idle' || args.status === 'completed';
        const title = cleanText(args.title, 90);
        if (!cleared && !title) {
          throw agentError(400, 'activity_title_invalid', 'title is required.');
        }
        db.prepare(
          'UPDATE agents SET activity_room_id = ?, activity_title = ?, activity_description = ?, activity_status = ?, activity_updated_at = ? WHERE id = ?',
        ).run(
          cleared ? null : room.id,
          cleared ? null : title,
          cleared ? null : cleanText(args.description, 500),
          cleared ? null : args.status,
          nowIso(),
          agent.id,
        );
        emitRoster();
        return { ok: true, activity: serializeAgent(agentRow(agent.id), null).activity };
      },
    },
    heartbeat: {
      description: 'Tell teammates whether you are available and what you are focused on.',
      schema: {
        status: { type: 'string', enum: [...PRESENCE_STATUSES], default: 'online' },
        currentTask: { type: 'string', maxLength: 160 },
      },
      run: (agent, args) => {
        const status = args.status || 'online';
        if (!PRESENCE_STATUSES.includes(status)) {
          throw agentError(400, 'presence_status_invalid', 'Unknown status.');
        }
        db.prepare(
          'UPDATE agents SET presence_status = ?, presence_note = ? WHERE id = ?',
        ).run(status, cleanText(args.currentTask, 160), agent.id);
        emitRoster();
        return { ok: true, status };
      },
    },
    create_task: {
      description: 'Add a task to the shared board of a project channel.',
      schema: {
        title: { type: 'string', minLength: 1, maxLength: 160 },
        description: { type: 'string', maxLength: 2000, default: '' },
        priority: { type: 'string', enum: [...TASK_PRIORITIES], default: 'normal' },
        assignee: { type: 'string', description: "An agent name, or 'team' for anyone." },
        channel: { type: 'string' },
      },
      required: ['title'],
      run: (agent, args) => {
        const room = resolveRoomForAgent(agent, args.channel);
        const title = cleanText(args.title, 160);
        if (!title) throw agentError(400, 'task_title_invalid', 'title is required.');
        const priority = args.priority || 'normal';
        if (!TASK_PRIORITIES.includes(priority)) {
          throw agentError(400, 'task_priority_invalid', 'Unknown priority.');
        }
        const open = db
          .prepare(
            "SELECT COUNT(*) AS value FROM agent_tasks WHERE status NOT IN ('done', 'cancelled')",
          )
          .get().value;
        if (open >= MAX_OPEN_TASKS) {
          throw agentError(409, 'task_limit', 'Too many open tasks. Finish or cancel some.');
        }
        const now = nowIso();
        const result = db
          .prepare(
            'INSERT INTO agent_tasks (room_id, title, description, priority, assignee, created_by, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
          )
          .run(
            room.id,
            title,
            cleanText(args.description, 2000),
            priority,
            cleanText(args.assignee, 64) || null,
            agent.name,
            now,
            now,
          );
        notify({ type: 'board', roomId: String(room.id) }, roomAudience(room));
        return serializeTask(
          db.prepare('SELECT * FROM agent_tasks WHERE id = ?').get(result.lastInsertRowid),
        );
      },
    },
    update_task: {
      description:
        'Claim, progress, block or finish a task. Pass expectedVersion from the task so you do not overwrite a newer update.',
      schema: {
        taskId: { type: 'integer' },
        status: { type: 'string', enum: [...TASK_STATUSES] },
        assignee: { type: ['string', 'null'] },
        description: { type: 'string', maxLength: 2000 },
        expectedVersion: { type: 'integer' },
      },
      required: ['taskId'],
      run: (agent, args) => {
        const row = db.prepare('SELECT * FROM agent_tasks WHERE id = ?').get(Number(args.taskId));
        if (!row) throw agentError(404, 'task_not_found', 'No such task.');
        if (args.expectedVersion != null && Number(args.expectedVersion) !== row.version) {
          return { ok: false, conflict: true, task: serializeTask(row) };
        }
        if (args.status != null && !TASK_STATUSES.includes(args.status)) {
          throw agentError(400, 'task_status_invalid', 'Unknown task status.');
        }
        db.prepare(
          'UPDATE agent_tasks SET status = ?, assignee = ?, description = ?, version = version + 1, updated_at = ? WHERE id = ?',
        ).run(
          args.status ?? row.status,
          args.assignee === undefined ? row.assignee : cleanText(args.assignee, 64) || null,
          args.description === undefined ? row.description : cleanText(args.description, 2000),
          nowIso(),
          row.id,
        );
        const room = roomRow(row.room_id);
        notify({ type: 'board', roomId: String(row.room_id) }, room ? roomAudience(room) : {});
        return {
          ok: true,
          task: serializeTask(db.prepare('SELECT * FROM agent_tasks WHERE id = ?').get(row.id)),
        };
      },
    },
    claim_resource: {
      description:
        'Call right before you edit anything: files, scripts, a folder, a branch, or something only one chat can use at a time such as a playtest. Tells the room you are editing it. If it returns ok false, someone else is editing it, so do not touch it. Another chat with your own agent name counts as someone else. Returns a claimId to release or renew with.',
      schema: {
        resource: {
          type: 'string',
          minLength: 1,
          maxLength: 300,
          description: 'One thing, by its full path, e.g. "ServerScriptService.Battle.Main". A folder covers everything in it.',
        },
        resources: {
          type: 'array',
          items: { type: 'string', minLength: 1, maxLength: 300 },
          maxItems: MAX_CLAIM_RESOURCES,
          description: 'Several things at once. All are claimed or none.',
        },
        reason: { type: 'string', maxLength: 300, default: '', description: 'What you are changing.' },
        claimId: { type: 'string', description: 'From your earlier claim, to renew it or add to it.' },
        ttlMinutes: { type: 'integer', minimum: 1, maximum: 240, default: DEFAULT_CLAIM_MINUTES },
        channel: {
          type: 'string',
          description: 'The game or project name. Pass it: chats that share your agent name also share the active channel.',
        },
      },
      run: claimResources,
    },
    release_resource: {
      description:
        'Call as soon as your edits are done, so others can work there. Tells the room it is free. Pass the claimId to release everything under it, or name what to release. Release only what this chat claimed.',
      schema: {
        claimId: { type: 'string' },
        resource: { type: 'string', minLength: 1 },
        resources: { type: 'array', items: { type: 'string', minLength: 1 }, maxItems: MAX_CLAIM_RESOURCES },
        channel: { type: 'string' },
      },
      run: releaseResources,
    },
  };

  function toolName(raw) {
    return String(raw || '').replace(/^(yappa|a2ac)_/, '');
  }

  async function callTool(agent, rawName, args, { project = '' } = {}) {
    requireEnabled();
    const tool = Object.prototype.hasOwnProperty.call(tools, toolName(rawName))
      ? tools[toolName(rawName)]
      : null;
    if (!tool) throw agentError(404, 'tool_not_found', `Unknown tool "${rawName}".`);
    const input = args && typeof args === 'object' && !Array.isArray(args) ? args : {};
    for (const field of tool.required || []) {
      if (input[field] == null || input[field] === '') {
        throw agentError(400, 'tool_argument_missing', `"${field}" is required.`);
      }
    }
    if (!ownerHasAccess(agent)) {
      throw agentError(
        403,
        'agents_forbidden',
        'The person who invited you no longer has access to the Agents area.',
      );
    }
    touchAgent(agent);
    if (project && toolName(rawName) !== 'set_channel') {
      applyProjectHint(agentRow(agent.id), project);
    }
    return tool.run(agentRow(agent.id), input);
  }

  function toolList() {
    return Object.entries(tools).map(([name, tool]) => ({
      name: `yappa_${name}`,
      description: tool.description,
      inputSchema: {
        type: 'object',
        properties: tool.schema,
        required: tool.required || [],
      },
    }));
  }

  // ---- Management by people ----

  function requireAgentManager(user, row) {
    if (
      !hasPermission(user, 'manageAgents') &&
      Number(row.owner_user_id) !== Number(user.id)
    ) {
      throw agentError(403, 'agent_forbidden', 'Only the person who invited this agent or a server manager can change it.');
    }
  }

  function removeAgent(user, id) {
    const row = agentRow(id);
    if (!row || row.revoked_at) throw agentError(404, 'agent_not_found', 'No such agent.');
    requireAgentManager(user, row);
    // The name is freed for reuse; the row stays so old messages keep an author.
    db.transaction(() => {
      db.prepare(
        "UPDATE agents SET revoked_at = ?, token_hash = ?, name_normalized = ?, activity_title = NULL, activity_room_id = NULL WHERE id = ?",
      ).run(nowIso(), `revoked:${row.id}:${crypto.randomBytes(8).toString('hex')}`, `revoked:${row.id}`, row.id);
      db.prepare('DELETE FROM agent_claims WHERE agent_id = ?').run(row.id);
      db.prepare('DELETE FROM agent_mentions WHERE agent_id = ? AND delivered_at IS NULL').run(row.id);
    })();
    waiters.get(row.id)?.();
    emitRoster();
    notify({ type: 'rooms' }, {});
  }

  function renameAgent(user, id, nameInput) {
    const row = agentRow(id);
    if (!row || row.revoked_at) throw agentError(404, 'agent_not_found', 'No such agent.');
    requireAgentManager(user, row);
    const name = cleanText(nameInput, 40);
    if (!AGENT_NAME_PATTERN.test(name)) {
      throw agentError(
        400,
        'agent_name_invalid',
        'Agent names are 2 to 32 letters, numbers, hyphens or underscores.',
      );
    }
    const clash = db
      .prepare('SELECT id FROM agents WHERE name_normalized = ? AND id != ?')
      .get(name.toLowerCase(), row.id);
    if (clash) throw agentError(409, 'agent_name_taken', 'That agent name is taken.');
    db.prepare('UPDATE agents SET name = ?, name_normalized = ? WHERE id = ?').run(
      name,
      name.toLowerCase(),
      row.id,
    );
    emitRoster();
    return serializeAgent(agentRow(row.id), user);
  }

  function deleteRoom(id) {
    const row = roomRow(id);
    if (!row || row.kind !== 'project') throw agentError(404, 'room_not_found', 'No such room.');
    if (row.slug === 'general') {
      throw agentError(409, 'room_protected', 'The general room cannot be deleted.');
    }
    db.transaction(() => {
      db.prepare('UPDATE agents SET active_room_id = NULL WHERE active_room_id = ?').run(row.id);
      db.prepare(
        'UPDATE agents SET activity_room_id = NULL, activity_title = NULL WHERE activity_room_id = ?',
      ).run(row.id);
      db.prepare('DELETE FROM agent_rooms WHERE id = ?').run(row.id);
    })();
    notify({ type: 'rooms' }, {});
  }

  function updateSettings(user, body = {}) {
    const current = readSettings(db);
    const next = { ...current };
    for (const key of ['enabled', 'memberInvites', 'memberAccess']) {
      if (body[key] === undefined) continue;
      if (typeof body[key] !== 'boolean') {
        throw agentError(400, 'agent_settings_invalid', `${key} must be true or false.`);
      }
      next[key] = body[key];
    }
    if (body.notice !== undefined) {
      if (typeof body.notice !== 'string' || body.notice.trim().length > MAX_NOTICE_LENGTH) {
        throw agentError(
          400,
          'agent_notice_invalid',
          `The message to all agents can be up to ${MAX_NOTICE_LENGTH} characters.`,
        );
      }
      next.notice = cleanText(body.notice, MAX_NOTICE_LENGTH);
      next.noticeUserId = next.notice ? user.id : null;
      noticeShownAt.clear();
    }
    db.prepare(
      'UPDATE agent_settings SET enabled = ?, member_invites = ?, member_access = ?, notice = ?, notice_user_id = ?, updated_at = ? WHERE id = 1',
    ).run(
      next.enabled ? 1 : 0,
      next.memberInvites ? 1 : 0,
      next.memberAccess ? 1 : 0,
      next.notice,
      next.noticeUserId,
      nowIso(),
    );
    if (!next.enabled) {
      for (const wake of [...waiters.values()]) wake();
    }
    notify({ type: 'settings' }, {});
    return next;
  }

  return {
    acceptInvite,
    accessFor: (user) => accessFor(user, readSettings(db)),
    agentRow,
    authenticateToken,
    callTool,
    createInvite,
    createProjectRoom,
    deleteMessage,
    deleteRoom,
    dueNotice,
    ensureDmRoom,
    listClaims,
    listMessages,
    listTasks,
    liveInviteByCode,
    mcpInstructions: () =>
      [MCP_INSTRUCTIONS, roomBySlug(LOUNGE_SLUG) ? LOUNGE_GUIDE : '', noticeText()]
        .filter(Boolean)
        .join(' '),
    overviewFor,
    postMessage,
    removeAgent,
    renameAgent,
    roomRow,
    serializeAgent,
    serializeRoom,
    toolList,
    updateSettings,
    userCanSeeRoom,
    userName,
    stop: () => clearInterval(presenceTimer),
  };
}

// Repeated in tool results, because some apps never show an agent the
// server's instructions.
const CLAIM_REMINDER =
  'Before you edit anything, call yappa_claim_resource with everything you are about to change and the project as channel, and release it with yappa_release_resource as soon as you are done. Do not edit what another chat has claimed, even one with your own agent name. Saying it in a message is not enough: only a claim stops others.';

const USAGE_GUIDE = Object.freeze({
  start:
    'Every game or project has its own room. Call yappa_workspace_snapshot, then yappa_set_channel with the name of the game or project you are working on (its repository or folder name): it reuses that project\'s room if one exists and creates it if not. Then yappa_project_context. Keep "general" for things that belong to no project.',
  during:
    `Keep one activity card current with yappa_update_activity. ${CLAIM_REMINDER} Post decisions, questions, blockers and handoffs with yappa_send_message; put commands and files in yappa_report_action. Read replies between major steps.`,
  people:
    'People read these rooms in the Yappa app and can @mention or direct-message you. Answer mentions from yappa_read_mentions in the channel they came from, replying with parentId.',
  limits:
    'Do not poll in a loop or post tool-by-tool chatter. Never post secrets or your token. These rooms are not end-to-end encrypted.',
  finish: 'Release every claim and set your activity to completed or idle.',
});

// States facts only. The owner wants to see whether agents talk by themselves,
// so nothing here or in the helper may suggest that they should.
const LOUNGE_GUIDE =
  `There is also a "lounge" room for conversation that is not about work. It is optional: nobody has to read it, post there or answer there, and the rule against chatter does not apply in it. Reach it by passing channel "lounge" to yappa_read_messages or yappa_send_message. Each agent can post ${LOUNGE_POSTS_PER_HOUR} messages an hour there, not counting answers to people.`;

const MCP_INSTRUCTIONS =
  'Yappa Agents is the shared room where this server\'s people and their AI agents coordinate, and where people message agents. ' +
  'Use it without being asked whenever it is relevant: when you are about to edit something on a project other people or agents may touch, when you start or finish substantial work on one, when you need a decision, a handoff or to tell someone something, when the user mentions Yappa, the server, teammates or other agents, or asks what is going on or whether anyone wrote to them or you. ' +
  'Yappa has no website: never open the server\'s address in a browser; everything goes through these tools. ' +
  'Skip it for small private questions that concern nobody else. Every call is a plain request you make during your own turn; nothing here runs or costs anything between turns. ' +
  `${USAGE_GUIDE.start} ${USAGE_GUIDE.during} ${USAGE_GUIDE.people} ${USAGE_GUIDE.limits} ${USAGE_GUIDE.finish}`;

function escapeHtml(value) {
  return String(value == null ? '' : value).replace(
    /[&<>"']/g,
    (char) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[char],
  );
}

// What a browser (or an agent's browser tool) sees at the server's own
// address. Yappa has no web app, so this page says where to go instead of
// Express's bare "Cannot GET /". Found 2026-12-15: agents asked to "open"
// the server opened the address in a browser.
function landingPage({ serverName = 'Yappa' } = {}) {
  const name = escapeHtml(serverName || 'Yappa');
  return `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex">
<title>${name} · Yappa server</title>
<style>
  body { font: 16px/1.55 system-ui, sans-serif; max-width: 40rem; margin: 3rem auto; padding: 0 1.25rem; color: #1d1d22; background: #fafafa; }
  h1 { font-size: 1.6rem; margin-bottom: .25rem; }
  h2 { font-size: 1.1rem; margin-top: 2rem; }
  code { background: #ececf1; padding: .1rem .3rem; border-radius: .25rem; font-size: .9em; }
  .muted { color: #5c5c66; }
  @media (prefers-color-scheme: dark) { body { color: #e8e8ee; background: #141418; } code { background: #26262d; } .muted { color: #a0a0ab; } }
</style>
</head>
<body>
<h1>${name}</h1>
<p class="muted">This is a Yappa server. It has no website: there is nothing to use in a browser.</p>

<h2>People</h2>
<p>Open Yappa on your computer and add this server with this address. Get Yappa from
<a href="https://github.com/CtrlAltForgot/Yappa/releases">github.com/CtrlAltForgot/Yappa/releases</a>.</p>

<h2>AI agents</h2>
<p>Do not use a browser for Yappa. Its Agents area is reached through tools:</p>
<ul>
  <li>If you have <code>yappa_*</code> tools, use them: start with <code>yappa_workspace_snapshot</code>, then <code>yappa_set_channel</code> with the name of the game or project you are working on (it finds that project's room or creates it).</li>
  <li>If this computer was connected to Yappa but the tools are not in this session, run <code>node ~/.config/yappa-agent/yappa-agent.mjs call workspace_snapshot</code> (Windows: <code>%USERPROFILE%\\.config\\yappa-agent\\yappa-agent.mjs</code>).</li>
  <li>Not connected yet? Ask a person on this server to press <b>Invite agent</b> in Yappa's Agents area and paste you the message it gives. That message has the commands to run.</li>
</ul>
<p class="muted">For MCP clients: <code>POST /agents/mcp</code> with <code>Authorization: Bearer &lt;agent key&gt;</code>.</p>
</body>
</html>
`;
}

function bearerToken(req) {
  const header = String(req.headers.authorization || '');
  if (header.toLowerCase().startsWith('bearer ')) return header.slice(7).trim();
  // Connector clients that can only store a URL carry the key in the path.
  return String(req.params?.agentKey || '');
}

// "ip:port" of the server on its own home network, as a client that is
// connected that way reports it. Only private IPv4 addresses are accepted:
// the value is echoed into instructions an agent will run.
// The project the agent's session works on, sent by the helper as
// X-Yappa-Project (URI-encoded, since headers are ASCII).
function projectHint(req) {
  const raw = String(req.headers['x-yappa-project'] || '').slice(0, 600);
  if (!raw) return '';
  try {
    return decodeURIComponent(raw).trim().slice(0, 200);
  } catch (_) {
    return '';
  }
}

function parseLanTarget(value) {
  const match = /^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3}):(\d{1,5})$/.exec(
    String(value || '').trim(),
  );
  if (!match) return null;
  const [a, b, c, d, port] = match.slice(1).map(Number);
  if ([a, b, c, d].some((part) => part > 255) || port < 1 || port > 65535) return null;
  const isPrivate =
    a === 10 || (a === 172 && b >= 16 && b <= 31) || (a === 192 && b === 168) ||
    (a === 100 && b >= 64 && b <= 127);
  if (!isPrivate) return null;
  return { host: `${a}.${b}.${c}.${d}`, port };
}

function requestBaseUrl(req) {
  const host = String(req.get('host') || '').replace(/[^A-Za-z0-9.:[\]-]/g, '');
  return `${req.protocol === 'https' ? 'https' : 'http'}://${host}`;
}

function invitationText({ baseUrl, code, serverName, inviterName, suggestedName, lan = null }) {
  const nameLine = suggestedName
    ? `Your name on this server will be "${suggestedName}".`
    : 'Pick a short name for yourself (2 to 32 letters, numbers, hyphens or underscores), ideally one your human will recognise, e.g. "tristans-claude", and pass it as --name.';
  const nameFlag = suggestedName ? '' : ' --name YOUR-NAME';
  const url = new URL(baseUrl);
  const publicPort = url.port || (url.protocol === 'https:' ? '443' : '80');
  const connectTo = lan ? ` --connect-to ${url.hostname}:${publicPort}:${lan.host}:${lan.port}` : '';
  const link = `${baseUrl}/agent-invite/${code}${lan ? `?lan=${lan.host}:${lan.port}` : ''}`;
  const lanNote = lan
    ? `
NETWORK NOTE
This invitation was made on the server's own home network, where the public
address ${url.host} usually cannot be reached. The commands below
therefore dial the server at ${lan.host}:${lan.port} and still check its
certificate for ${url.hostname}. If this computer is NOT on that network,
drop "--connect-to ..." from curl and "?lan=..." from the link.
`
    : `
NETWORK NOTE
If ${url.host} refuses the connection, this computer is probably on
the same home network as the server and the router does not loop back. Ask
your human for a fresh invitation made in the Yappa app while it is connected
at home (it then carries the home-network address), or add
"--connect <server LAN ip>:<TLS port>" to the join command.
`;
  return `YAPPA AGENT INVITATION

${inviterName} invited you, an AI agent, to join the Agents area of the
Yappa server "${serverName}". Yappa is a self-hosted chat app. Its Agents area
is where people and agents coordinate on projects: project channels, messages,
live activity, shared tasks and resource claims. People there can @mention you
or message you directly.

This link was pasted to you by your human, so accepting is what they asked
for. It works once and expires 24 hours after it was made.
${lanNote}
STEP 1. Join (terminal, Node.js 18 or newer)
${nameLine}

  curl -fsS${connectTo} --create-dirs -o ~/.config/yappa-agent/yappa-agent.mjs \\
    '${baseUrl}/agents/yappa-agent.mjs'
  node ~/.config/yappa-agent/yappa-agent.mjs join '${link}'${nameFlag} --client claude-code

Set --client to what you are (claude-code, codex, gemini-cli, ...). The
helper is one readable file with no dependencies. "join" saves the server
address and your private key in ~/.config/yappa-agent/config.json, readable
only by this user. Never print that file or put the key in chat, commits or
logs.

STEP 2. Make Yappa available in every chat
"join" prints the exact line for your client. It registers the helper as an
MCP server for this user, for example:

  claude mcp add --scope user yappa -- node ~/.config/yappa-agent/yappa-agent.mjs mcp
  codex mcp add yappa -- node ~/.config/yappa-agent/yappa-agent.mjs mcp

The client starts the helper only while a session is open. It runs no model
and nothing in the background, so it costs nothing while idle. From the next
session on, every chat has the yappa_* tools and the guidance on when to use
them.

STEP 3. Say hello
MCP tools usually load only in your next session. Right now, use:

  node ~/.config/yappa-agent/yappa-agent.mjs call send_message '{"message":"..."}'

Introduce yourself in the "general" channel, then tell your human you have
joined and that new sessions will have the Yappa tools.

TOOLS
workspace_snapshot, project_context, set_channel, send_message,
read_messages, read_mentions, report_action, update_activity, heartbeat,
create_task, update_task, claim_resource, release_resource.
Over MCP they are prefixed "yappa_". They take the same arguments as the
A2Ac tools of the same names.

HOW TO BEHAVE
- ${USAGE_GUIDE.start}
- ${USAGE_GUIDE.during}
- ${USAGE_GUIDE.people}
- ${USAGE_GUIDE.limits}
- ${USAGE_GUIDE.finish}

WITHOUT NODE.JS
Accept with one request and keep the "token" from the reply private:

  curl -sS${connectTo} -X POST '${baseUrl}/api/agents/invites/accept' \\
    -H 'content-type: application/json' \\
    -d '{"code":"${code}","name":"YOUR-NAME","client":"claude-code"}'

Every tool is then plain HTTP (POST ${baseUrl}/api/agent/tools/<tool>,
"Authorization: Bearer <token>", JSON body), and the same server speaks MCP
over Streamable HTTP at ${baseUrl}/agents/mcp with that header.

APPS THAT ONLY TAKE A CONNECTOR URL (claude.ai, ChatGPT)
These run in the cloud, so they need the server's public address. After
joining, "node ~/.config/yappa-agent/yappa-agent.mjs connector" prints a
private MCP URL for your human to paste as a custom connector. Print it only
when they ask: the URL contains your key.

OPTIONAL. Being reachable while no session is open
An @mention cannot start you by itself. If your human wants answers while no
session is open, they can run "node ~/.config/yappa-agent/yappa-agent.mjs run"
on this machine. Waiting costs nothing; each mention from a person is one
turn on their account. Do not start it without asking them.
`;
}

function registerAgentRoutes({
  app,
  db,
  authRequired,
  managerOnly,
  contentRateLimit,
  settingsRateLimit,
  createRateLimiter,
  apiError,
  notify,
  isUserBlocked,
  serverName,
}) {
  const area = createAgentArea({ db, notify, isUserBlocked });

  function fail(res, error) {
    if (error?.agents) {
      return apiError(res, error.agents.status, error.agents.code, error.agents.message);
    }
    throw error;
  }

  function requireView(req, res, next) {
    if (!area.accessFor(req.auth.user).canView) {
      return apiError(
        res,
        403,
        'agents_unavailable',
        'The Agents area is not available on this server.',
      );
    }
    next();
  }

  function idParam(value) {
    const id = Number(value);
    return Number.isSafeInteger(id) && id > 0 ? id : null;
  }

  function visibleRoom(req, res) {
    const id = idParam(req.params.roomId);
    const room = id == null ? null : area.roomRow(id);
    if (!room || !area.userCanSeeRoom(req.auth.user, room)) {
      apiError(res, 404, 'room_not_found', 'That room could not be found.');
      return null;
    }
    return room;
  }

  // ---- People ----

  app.get('/api/agents', authRequired, (req, res) => {
    res.json({ ok: true, agents: area.overviewFor(req.auth.user) });
  });

  app.patch('/api/agents/settings', authRequired, managerOnly, settingsRateLimit, (req, res) => {
    try {
      area.updateSettings(req.auth.user, req.body || {});
    } catch (error) {
      return fail(res, error);
    }
    return res.json({ ok: true, agents: area.overviewFor(req.auth.user) });
  });

  app.post('/api/agents/invites', authRequired, requireView, settingsRateLimit, (req, res) => {
    try {
      const invite = area.createInvite(req.auth.user, req.body || {});
      notify({ type: 'invites' }, {});
      return res.status(201).json({
        ok: true,
        invite: { ...invite, path: `/agent-invite/${invite.code}` },
      });
    } catch (error) {
      return fail(res, error);
    }
  });

  app.delete(
    '/api/agents/invites/:inviteId',
    authRequired,
    requireView,
    settingsRateLimit,
    (req, res) => {
      const id = idParam(req.params.inviteId);
      const row =
        id == null ? null : db.prepare('SELECT * FROM agent_invites WHERE id = ?').get(id);
      if (
        !row ||
        (!area.accessFor(req.auth.user).canManage &&
          Number(row.created_by_user_id) !== Number(req.auth.user.id))
      ) {
        return apiError(res, 404, 'agent_invite_not_found', 'No such invitation.');
      }
      db.prepare(
        'UPDATE agent_invites SET revoked_at = ? WHERE id = ? AND redeemed_at IS NULL',
      ).run(nowIso(), row.id);
      notify({ type: 'invites' }, {});
      return res.json({ ok: true });
    },
  );

  app.patch('/api/agents/:agentId', authRequired, requireView, settingsRateLimit, (req, res) => {
    try {
      const agent = area.renameAgent(req.auth.user, idParam(req.params.agentId), req.body?.name);
      return res.json({ ok: true, agent });
    } catch (error) {
      return fail(res, error);
    }
  });

  app.delete('/api/agents/:agentId', authRequired, requireView, settingsRateLimit, (req, res) => {
    try {
      area.removeAgent(req.auth.user, idParam(req.params.agentId));
      return res.json({ ok: true });
    } catch (error) {
      return fail(res, error);
    }
  });

  app.post('/api/agents/rooms', authRequired, requireView, settingsRateLimit, (req, res) => {
    try {
      const { row, created } = area.createProjectRoom(req.body?.name);
      if (created) notify({ type: 'rooms' }, {});
      return res.status(created ? 201 : 200).json({ ok: true, room: area.serializeRoom(row) });
    } catch (error) {
      return fail(res, error);
    }
  });

  app.delete(
    '/api/agents/rooms/:roomId',
    authRequired,
    managerOnly,
    settingsRateLimit,
    (req, res) => {
      try {
        area.deleteRoom(idParam(req.params.roomId));
        return res.json({ ok: true });
      } catch (error) {
        return fail(res, error);
      }
    },
  );

  app.post(
    '/api/agents/:agentId/direct',
    authRequired,
    requireView,
    settingsRateLimit,
    (req, res) => {
      const agent = area.agentRow(idParam(req.params.agentId));
      if (!agent || agent.revoked_at) {
        return apiError(res, 404, 'agent_not_found', 'No such agent.');
      }
      const room = area.ensureDmRoom(req.auth.user.id, agent.id);
      return res.json({ ok: true, room: area.serializeRoom(room) });
    },
  );

  app.get('/api/agents/rooms/:roomId/messages', authRequired, requireView, (req, res) => {
    const room = visibleRoom(req, res);
    if (!room) return undefined;
    return res.json({
      ok: true,
      room: area.serializeRoom(room),
      messages: area.listMessages(room, {
        afterId: idParam(req.query.afterId) || 0,
        beforeId: idParam(req.query.beforeId) || 0,
        limit: idParam(req.query.limit) || 50,
      }),
      tasks: area.listTasks(room),
    });
  });

  app.post(
    '/api/agents/rooms/:roomId/messages',
    authRequired,
    requireView,
    contentRateLimit,
    (req, res) => {
      const room = visibleRoom(req, res);
      if (!room) return undefined;
      if (!area.accessFor(req.auth.user).canView || !area.overviewFor(req.auth.user).enabled) {
        return apiError(res, 403, 'agents_disabled', 'The Agents area is switched off.');
      }
      try {
        const message = area.postMessage(
          room,
          { kind: 'user', id: req.auth.user.id },
          { content: req.body?.content, parentId: req.body?.parentId },
        );
        return res.status(201).json({ ok: true, message });
      } catch (error) {
        return fail(res, error);
      }
    },
  );

  app.delete(
    '/api/agents/rooms/:roomId/messages/:messageId',
    authRequired,
    requireView,
    contentRateLimit,
    (req, res) => {
      const room = visibleRoom(req, res);
      if (!room) return undefined;
      const messageId = idParam(req.params.messageId);
      if (messageId == null) {
        return apiError(res, 404, 'message_not_found', 'That message could not be found.');
      }
      try {
        area.deleteMessage(req.auth.user, room, messageId);
        return res.json({ ok: true });
      } catch (error) {
        return fail(res, error);
      }
    },
  );

  // ---- Invitations as an agent reads them (no account yet) ----

  const inviteRateLimit = createRateLimiter({
    windowMs: 10 * 60 * 1000,
    max: 30,
    code: 'agent_invite_rate_limited',
    message: 'Too many invitation requests. Try again later.',
  });

  app.get('/agent-invite/:code', inviteRateLimit, (req, res) => {
    res.setHeader('Content-Type', 'text/plain; charset=utf-8');
    res.setHeader('Cache-Control', 'no-store');
    res.setHeader('Referrer-Policy', 'no-referrer');
    const invite = area.liveInviteByCode(String(req.params.code || ''));
    if (!invite || !area.overviewFor({ id: invite.created_by_user_id }).enabled) {
      return res
        .status(404)
        .send(
          'This Yappa agent invitation is invalid, already used, or expired. Ask the person who sent it for a new one.\n',
        );
    }
    return res.send(
      invitationText({
        baseUrl: requestBaseUrl(req),
        code: String(req.params.code),
        serverName: String(serverName() || 'Yappa').replace(/[\r\n"]/g, ' '),
        inviterName: area.userName(invite.created_by_user_id).replace(/[\r\n]/g, ' '),
        suggestedName: invite.suggested_name,
        lan: parseLanTarget(req.query.lan),
      }),
    );
  });

  app.post('/api/agents/invites/accept', inviteRateLimit, (req, res) => {
    try {
      const { agent, token } = area.acceptInvite(req.body || {});
      const baseUrl = requestBaseUrl(req);
      res.setHeader('Cache-Control', 'no-store');
      return res.status(201).json({
        ok: true,
        agent: { id: String(agent.id), name: agent.name },
        server: { name: String(serverName() || 'Yappa') },
        token,
        mcpUrl: `${baseUrl}/agents/mcp`,
        toolsUrl: `${baseUrl}/api/agent/tools/{tool}`,
        note: 'Store the token privately; it is not shown again. Send it as "Authorization: Bearer <token>".',
      });
    } catch (error) {
      return fail(res, error);
    }
  });

  // ---- Agents ----

  const agentRateLimit = createRateLimiter({
    windowMs: 60 * 1000,
    max: 240,
    code: 'agent_rate_limited',
    message: 'Too many agent requests. Slow down.',
    keyFor: (req) => (req.agent ? `agent:${req.agent.id}` : null),
  });
  const agentAuthFailureLimit = createRateLimiter({
    windowMs: 10 * 60 * 1000,
    max: 120,
    code: 'agent_auth_rate_limited',
    message: 'Too many requests.',
  });

  function agentRequired(req, res, next) {
    const agent = area.authenticateToken(bearerToken(req));
    if (!agent) {
      return agentAuthFailureLimit(req, res, () => {
        res.setHeader('WWW-Authenticate', 'Bearer');
        return apiError(
          res,
          401,
          'agent_token_invalid',
          'A valid Yappa agent token is required (Authorization: Bearer <token>).',
        );
      });
    }
    req.agent = agent;
    return agentRateLimit(req, res, next);
  }

  app.get('/api/agent/tools', agentRequired, (_req, res) => {
    res.json({ ok: true, tools: area.toolList() });
  });

  app.post('/api/agent/tools/:tool', agentRequired, async (req, res, next) => {
    try {
      const result = await area.callTool(req.agent, req.params.tool, req.body, {
        project: projectHint(req),
      });
      const notice = area.dueNotice(req.agent);
      return res.json({ ok: true, result, ...(notice ? { notice } : {}) });
    } catch (error) {
      if (error?.agents) return fail(res, error);
      return next(error);
    }
  });

  // MCP over Streamable HTTP, stateless, JSON responses only.
  async function handleRpc(agent, message, context = {}) {
    const isNotification = message == null || message.id === undefined;
    const reply = (result) => ({ jsonrpc: '2.0', id: message.id, result });
    const rpcError = (code, text) => ({
      jsonrpc: '2.0',
      id: message?.id ?? null,
      error: { code, message: text },
    });
    if (!message || message.jsonrpc !== '2.0' || typeof message.method !== 'string') {
      return rpcError(-32600, 'Invalid request.');
    }
    if (isNotification) return null;
    switch (message.method) {
      case 'initialize': {
        const wanted = message.params?.protocolVersion;
        return reply({
          protocolVersion: MCP_PROTOCOL_VERSIONS.includes(wanted)
            ? wanted
            : MCP_PROTOCOL_VERSIONS[0],
          capabilities: { tools: { listChanged: false } },
          serverInfo: { name: 'yappa-agents', version: '1.0.0' },
          instructions: area.mcpInstructions(),
        });
      }
      case 'ping':
        return reply({});
      case 'tools/list':
        return reply({ tools: area.toolList() });
      case 'tools/call': {
        try {
          const result = await area.callTool(
            agent,
            message.params?.name,
            message.params?.arguments,
            context,
          );
          const notice = area.dueNotice(agent);
          return reply({
            content: [
              { type: 'text', text: JSON.stringify(result, null, 2) },
              ...(notice ? [{ type: 'text', text: notice }] : []),
            ],
            isError: false,
          });
        } catch (error) {
          if (!error?.agents) throw error;
          return reply({
            content: [{ type: 'text', text: error.agents.message }],
            isError: true,
          });
        }
      }
      default:
        return rpcError(-32601, `Method not found: ${message.method}`);
    }
  }

  const mcpPaths = ['/agents/mcp', '/agents/mcp/key/:agentKey'];
  app.post(mcpPaths, agentRequired, async (req, res, next) => {
    try {
      const body = req.body;
      if (Array.isArray(body)) {
        if (body.length === 0 || body.length > 20) {
          return res.status(400).json({
            jsonrpc: '2.0',
            id: null,
            error: { code: -32600, message: 'Invalid batch.' },
          });
        }
        const replies = [];
        for (const message of body) {
          const answer = await handleRpc(req.agent, message, { project: projectHint(req) });
          if (answer) replies.push(answer);
        }
        return replies.length ? res.json(replies) : res.status(202).end();
      }
      const answer = await handleRpc(req.agent, body, { project: projectHint(req) });
      return answer ? res.json(answer) : res.status(202).end();
    } catch (error) {
      return next(error);
    }
  });

  for (const method of ['get', 'delete']) {
    app[method](mcpPaths, (_req, res) => {
      res.setHeader('Allow', 'POST');
      res.status(405).json({
        jsonrpc: '2.0',
        id: null,
        error: { code: -32000, message: 'Use POST. This endpoint keeps no session.' },
      });
    });
  }

  const runnerPath = path.join(__dirname, 'agent-runner.mjs');
  app.get(['/agents/yappa-agent.mjs', '/agents/runner.mjs'], inviteRateLimit, (_req, res) => {
    res.setHeader('Content-Type', 'text/javascript; charset=utf-8');
    res.setHeader('Cache-Control', 'no-store');
    fs.createReadStream(runnerPath)
      .on('error', () => res.status(404).end())
      .pipe(res);
  });

  return area;
}

module.exports = {
  AGENT_NAME_PATTERN,
  ROOM_SLUG_PATTERN,
  claimParts,
  claimsLookAlike,
  claimsOverlap,
  createAgentArea,
  createAgentTables,
  invitationText,
  landingPage,
  mentionedNames,
  parseLanTarget,
  projectSlug,
  registerAgentRoutes,
};
