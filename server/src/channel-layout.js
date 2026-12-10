'use strict';

// Channel categories and the placement of server apps (such as the calendar)
// in the channel sidebar. Added in schema 9.
//
// Channels, and the apps placed among them, share one ordering: every channel
// row and every app placement has a `position`, and the sidebar shows each
// category's channels and apps sorted by it. Categories have their own order.
// Items without a category sit above the first category.

const KNOWN_APPS = Object.freeze(['calendar', 'files', 'dj', 'voices', 'agents', 'watch']);
const MAX_CATEGORIES = 50;
const MAX_CATEGORY_NAME_LENGTH = 40;

function createChannelLayoutTables(db) {
  db.exec(`
  CREATE TABLE IF NOT EXISTS channel_categories (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    name TEXT NOT NULL,
    position INTEGER NOT NULL,
    created_at TEXT NOT NULL
  );

  CREATE TABLE IF NOT EXISTS server_app_placements (
    app_id TEXT PRIMARY KEY,
    category_id INTEGER,
    position INTEGER NOT NULL
  );
  `);
}

function nowIso() {
  return new Date().toISOString();
}

function maxItemPosition(db) {
  const channelMax = db
    .prepare('SELECT COALESCE(MAX(position), 0) AS value FROM channels')
    .get().value;
  const appMax = db
    .prepare(
      'SELECT COALESCE(MAX(position), 0) AS value FROM server_app_placements',
    )
    .get().value;
  return Math.max(Number(channelMax), Number(appMax));
}

// Every known app has a placement row, whether or not it is switched on, so
// turning an app on later shows it where the owner last put it.
function ensureAppPlacements(db) {
  const insert = db.prepare(`
    INSERT OR IGNORE INTO server_app_placements (app_id, category_id, position)
    VALUES (?, NULL, ?)
  `);
  for (const appId of KNOWN_APPS) {
    const minimum = db
      .prepare('SELECT COALESCE(MIN(position), 1) AS value FROM channels')
      .get().value;
    insert.run(appId, Number(minimum) - 1);
  }
}

// Run once when a database reaches schema 9. Older servers showed two fixed
// groups, "Text Feeds" and "Voice Decks"; they become real categories so the
// sidebar looks the same after the upgrade, and the owner can then rename,
// reorder or delete them.
function seedChannelLayout(db) {
  const categoryCount = db
    .prepare('SELECT COUNT(*) AS value FROM channel_categories')
    .get().value;
  const uncategorized = db
    .prepare('SELECT COUNT(*) AS value FROM channels WHERE category_id IS NULL')
    .get().value;
  if (Number(categoryCount) === 0 && Number(uncategorized) > 0) {
    const createdAt = nowIso();
    const insert = db.prepare(`
      INSERT INTO channel_categories (name, position, created_at)
      VALUES (?, ?, ?)
    `);
    const textId = insert.run('Text Feeds', 1, createdAt).lastInsertRowid;
    const voiceId = insert.run('Voice Decks', 2, createdAt).lastInsertRowid;
    db.prepare(`
      UPDATE channels SET category_id = ?
      WHERE category_id IS NULL AND type = 'voice'
    `).run(voiceId);
    db.prepare(`
      UPDATE channels SET category_id = ?
      WHERE category_id IS NULL AND type != 'voice'
    `).run(textId);
  }
  ensureAppPlacements(db);
}

function toId(value) {
  return value === null || value === undefined ? null : String(value);
}

function describeLayout(db) {
  const categories = db
    .prepare(`
      SELECT id, name, position FROM channel_categories
      ORDER BY position ASC, id ASC
    `)
    .all()
    .map((row) => ({
      id: toId(row.id),
      name: row.name,
      position: Number(row.position),
    }));
  const apps = db
    .prepare(`
      SELECT app_id, category_id, position FROM server_app_placements
      ORDER BY position ASC, app_id ASC
    `)
    .all()
    .filter((row) => KNOWN_APPS.includes(row.app_id))
    .map((row) => ({
      id: row.app_id,
      categoryId: toId(row.category_id),
      position: Number(row.position),
    }));
  return { categories, apps };
}

function normalizeCategoryName(value) {
  const name = String(value ?? '').trim().replace(/\s+/g, ' ');
  if (!name || name.length > MAX_CATEGORY_NAME_LENGTH) return null;
  return name;
}

function parseCategoryId(raw) {
  const id = Number(raw);
  return Number.isSafeInteger(id) && id > 0 ? id : null;
}

// Picks the category for a new channel when the request did not name one: the
// category of the last channel of the same kind, so an older client that
// knows nothing about categories still adds channels where people expect.
function defaultCategoryForNewChannel(db, type) {
  const row = db
    .prepare(`
      SELECT category_id FROM channels
      WHERE type = ?
      ORDER BY position DESC, id DESC
      LIMIT 1
    `)
    .get(type);
  return row ? row.category_id ?? null : null;
}

// Validates the `categoryId` a create-channel request carries. Returns
// { ok: true, value } with null for "no category", or { ok: false }.
function resolveRequestedCategory(db, body, type) {
  if (!Object.prototype.hasOwnProperty.call(body ?? {}, 'categoryId')) {
    return { ok: true, value: defaultCategoryForNewChannel(db, type) };
  }
  const raw = body.categoryId;
  if (raw === null || raw === '') return { ok: true, value: null };
  const id = parseCategoryId(raw);
  if (id === null) return { ok: false };
  const exists = db
    .prepare('SELECT id FROM channel_categories WHERE id = ?')
    .get(id);
  return exists ? { ok: true, value: id } : { ok: false };
}

// Checks a full layout sent by the owner. It must list every category and
// every channel and app exactly once, so a client working from an older copy
// gets a conflict instead of silently dropping something.
function validateLayout(db, body) {
  const fail = (status, code, message) => ({ ok: false, status, code, message });
  if (!body || typeof body !== 'object') {
    return fail(400, 'invalid_layout', 'The layout is missing.');
  }
  const uncategorized = body.uncategorized ?? [];
  const categories = body.categories;
  if (!Array.isArray(uncategorized) || !Array.isArray(categories)) {
    return fail(400, 'invalid_layout', 'The layout is malformed.');
  }

  const existingCategories = new Set(
    db.prepare('SELECT id FROM channel_categories').all().map((r) => r.id),
  );
  const existingChannels = new Set(
    db.prepare('SELECT id FROM channels').all().map((r) => r.id),
  );

  const seenCategories = new Set();
  const seenChannels = new Set();
  const seenApps = new Set();
  const groups = [];

  function readItems(items) {
    if (!Array.isArray(items) || items.length > 1000) return null;
    const result = [];
    for (const item of items) {
      if (!item || typeof item !== 'object') return null;
      if (item.type === 'channel') {
        const id = parseCategoryId(item.id);
        if (id === null || seenChannels.has(id)) return null;
        seenChannels.add(id);
        result.push({ type: 'channel', id });
      } else if (item.type === 'app') {
        const id = String(item.id ?? '');
        if (!KNOWN_APPS.includes(id) || seenApps.has(id)) return null;
        seenApps.add(id);
        result.push({ type: 'app', id });
      } else {
        return null;
      }
    }
    return result;
  }

  const looseItems = readItems(uncategorized);
  if (!looseItems) {
    return fail(400, 'invalid_layout', 'The layout lists an item twice or an unknown item.');
  }
  groups.push({ categoryId: null, items: looseItems });

  if (categories.length > MAX_CATEGORIES) {
    return fail(400, 'invalid_layout', 'The layout has too many categories.');
  }
  for (const category of categories) {
    const id = parseCategoryId(category?.id);
    if (id === null || seenCategories.has(id)) {
      return fail(400, 'invalid_layout', 'The layout lists a category twice.');
    }
    seenCategories.add(id);
    const items = readItems(category.items ?? []);
    if (!items) {
      return fail(400, 'invalid_layout', 'The layout lists an item twice or an unknown item.');
    }
    groups.push({ categoryId: id, items });
  }

  const sameSet = (a, b) => a.size === b.size && [...a].every((v) => b.has(v));
  if (
    !sameSet(seenCategories, existingCategories) ||
    !sameSet(seenChannels, existingChannels) ||
    seenApps.size !== KNOWN_APPS.length
  ) {
    return fail(
      409,
      'layout_out_of_date',
      'The channel list changed while you were editing it. Try again.',
    );
  }
  return { ok: true, groups };
}

function applyLayout(db, groups) {
  const setCategory = db.prepare(
    'UPDATE channel_categories SET position = ? WHERE id = ?',
  );
  const setChannel = db.prepare(
    'UPDATE channels SET category_id = ?, position = ? WHERE id = ?',
  );
  const setApp = db.prepare(`
    UPDATE server_app_placements SET category_id = ?, position = ?
    WHERE app_id = ?
  `);
  db.transaction(() => {
    let categoryPosition = 0;
    let itemPosition = 0;
    for (const group of groups) {
      if (group.categoryId !== null) {
        categoryPosition += 1;
        setCategory.run(categoryPosition, group.categoryId);
      }
      for (const item of group.items) {
        itemPosition += 1;
        if (item.type === 'channel') {
          setChannel.run(group.categoryId, itemPosition, item.id);
        } else {
          setApp.run(group.categoryId, itemPosition, item.id);
        }
      }
    }
  })();
}

function registerChannelLayoutRoutes({
  app,
  db,
  authRequired,
  managerOnly,
  rateLimit,
  apiError,
  onLayoutChanged,
  layoutResponse,
}) {
  function readCategory(req, res) {
    const id = parseCategoryId(req.params.categoryId);
    const row =
      id === null
        ? null
        : db
            .prepare('SELECT id, name, position FROM channel_categories WHERE id = ?')
            .get(id);
    if (!row) {
      apiError(res, 404, 'category_not_found', 'That category no longer exists.');
      return null;
    }
    return row;
  }

  function categoryJson(row) {
    return { id: toId(row.id), name: row.name, position: Number(row.position) };
  }

  app.post(
    '/api/admin/categories',
    authRequired,
    managerOnly,
    rateLimit,
    (req, res) => {
      const name = normalizeCategoryName(req.body?.name);
      if (!name) {
        return apiError(
          res,
          400,
          'invalid_category_name',
          `Category name must be 1-${MAX_CATEGORY_NAME_LENGTH} characters.`,
        );
      }
      const count = db
        .prepare('SELECT COUNT(*) AS value FROM channel_categories')
        .get().value;
      if (Number(count) >= MAX_CATEGORIES) {
        return apiError(
          res,
          409,
          'too_many_categories',
          `A server can have at most ${MAX_CATEGORIES} categories.`,
        );
      }
      const position =
        Number(
          db
            .prepare(
              'SELECT COALESCE(MAX(position), 0) AS value FROM channel_categories',
            )
            .get().value,
        ) + 1;
      const id = db
        .prepare(`
          INSERT INTO channel_categories (name, position, created_at)
          VALUES (?, ?, ?)
        `)
        .run(name, position, nowIso()).lastInsertRowid;
      const row = db
        .prepare('SELECT id, name, position FROM channel_categories WHERE id = ?')
        .get(id);
      onLayoutChanged();
      return res
        .status(201)
        .json({ ok: true, category: categoryJson(row), ...layoutResponse() });
    },
  );

  app.patch(
    '/api/admin/categories/:categoryId',
    authRequired,
    managerOnly,
    rateLimit,
    (req, res) => {
      const existing = readCategory(req, res);
      if (!existing) return undefined;
      const name = normalizeCategoryName(req.body?.name);
      if (!name) {
        return apiError(
          res,
          400,
          'invalid_category_name',
          `Category name must be 1-${MAX_CATEGORY_NAME_LENGTH} characters.`,
        );
      }
      db.prepare('UPDATE channel_categories SET name = ? WHERE id = ?').run(
        name,
        existing.id,
      );
      onLayoutChanged();
      return res.json({
        ok: true,
        category: categoryJson({ ...existing, name }),
        ...layoutResponse(),
      });
    },
  );

  // Deleting a category keeps its channels and apps. They move, in their
  // current order, to the end of the items that have no category.
  app.delete(
    '/api/admin/categories/:categoryId',
    authRequired,
    managerOnly,
    rateLimit,
    (req, res) => {
      const existing = readCategory(req, res);
      if (!existing) return undefined;
      db.transaction(() => {
        const items = [
          ...db
            .prepare(
              'SELECT id, position FROM channels WHERE category_id = ?',
            )
            .all(existing.id)
            .map((row) => ({ type: 'channel', id: row.id, position: row.position })),
          ...db
            .prepare(
              'SELECT app_id, position FROM server_app_placements WHERE category_id = ?',
            )
            .all(existing.id)
            .map((row) => ({ type: 'app', id: row.app_id, position: row.position })),
        ].sort((a, b) => a.position - b.position);
        let position = maxItemPosition(db);
        for (const item of items) {
          position += 1;
          if (item.type === 'channel') {
            db.prepare(
              'UPDATE channels SET category_id = NULL, position = ? WHERE id = ?',
            ).run(position, item.id);
          } else {
            db.prepare(`
              UPDATE server_app_placements SET category_id = NULL, position = ?
              WHERE app_id = ?
            `).run(position, item.id);
          }
        }
        db.prepare('DELETE FROM channel_categories WHERE id = ?').run(existing.id);
      })();
      // Uncategorized items are listed first, so renumber to keep the moved
      // items after the ones that were already there.
      const layout = describeLayout(db);
      const groups = groupsFromDatabase(db, layout);
      applyLayout(db, groups);
      onLayoutChanged();
      return res.json({
        ok: true,
        deletedCategoryId: toId(existing.id),
        ...layoutResponse(),
      });
    },
  );

  app.put(
    '/api/admin/channel-layout',
    authRequired,
    managerOnly,
    rateLimit,
    (req, res) => {
      const result = validateLayout(db, req.body);
      if (!result.ok) {
        return apiError(res, result.status, result.code, result.message);
      }
      applyLayout(db, result.groups);
      onLayoutChanged();
      return res.json({ ok: true, ...layoutResponse() });
    },
  );
}

// The layout as stored, as groups ready for applyLayout: items without a
// category first, then each category in order.
function groupsFromDatabase(db, layout = describeLayout(db)) {
  const channels = db
    .prepare('SELECT id, category_id, position FROM channels')
    .all();
  const itemsFor = (categoryId) =>
    [
      ...channels
        .filter((row) => (row.category_id ?? null) === categoryId)
        .map((row) => ({ type: 'channel', id: row.id, position: row.position })),
      ...layout.apps
        .filter((placement) =>
          (placement.categoryId === null ? null : Number(placement.categoryId)) ===
          categoryId,
        )
        .map((placement) => ({
          type: 'app',
          id: placement.id,
          position: placement.position,
        })),
    ]
      .sort((a, b) => a.position - b.position || (a.type === 'channel' ? -1 : 1))
      .map(({ type, id }) => ({ type, id }));
  return [
    { categoryId: null, items: itemsFor(null) },
    ...layout.categories.map((category) => ({
      categoryId: Number(category.id),
      items: itemsFor(Number(category.id)),
    })),
  ];
}

module.exports = {
  KNOWN_APPS,
  MAX_CATEGORIES,
  createChannelLayoutTables,
  describeLayout,
  ensureAppPlacements,
  groupsFromDatabase,
  maxItemPosition,
  registerChannelLayoutRoutes,
  resolveRequestedCategory,
  seedChannelLayout,
};
