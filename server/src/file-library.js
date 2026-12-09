'use strict';

// Shared server files: an optional, TeamSpeak-style file area where members
// browse folders, upload files and download them. The owner switches it on in
// the Storage section of the server settings and decides which roles may view
// it and which may upload. Added in schema 12.
//
// Files are stored in plaintext under `<server>/storage/root`, each under a
// random name, so no user-chosen name ever reaches the file system. Names,
// folders, sizes and owners live in the database. Uploads are written to
// `<server>/storage/incoming` first and moved into place only once every
// check has passed; anything left there by an interrupted upload is removed
// when the server starts.

const crypto = require('crypto');
const fs = require('fs');
const path = require('path');
const { accessRole, hasPermission } = require('./roles');

const FILE_LIBRARY_ROLES = Object.freeze(['owner', 'member']);
const DEFAULT_VIEW_ROLES = Object.freeze(['owner', 'member']);
const DEFAULT_UPLOAD_ROLES = Object.freeze(['owner', 'member']);
const DEFAULT_MAX_TOTAL_BYTES = 10 * 1024 * 1024 * 1024;
const DEFAULT_MAX_FILE_BYTES = 512 * 1024 * 1024;
const MIN_LIMIT_BYTES = 1024 * 1024;
const MAX_LIMIT_BYTES = 16 * 1024 * 1024 * 1024 * 1024;
const MAX_NAME_LENGTH = 120;
const MAX_FOLDER_DEPTH = 12;
const MAX_FOLDERS = 2000;
const MAX_FILES = 20000;

function createFileLibraryTables(db) {
  db.exec(`
  CREATE TABLE IF NOT EXISTS file_library_settings (
    id INTEGER PRIMARY KEY CHECK (id = 1),
    enabled INTEGER NOT NULL DEFAULT 0,
    view_roles_json TEXT NOT NULL DEFAULT '["owner","member"]',
    upload_roles_json TEXT NOT NULL DEFAULT '["owner","member"]',
    max_total_bytes INTEGER NOT NULL DEFAULT ${DEFAULT_MAX_TOTAL_BYTES},
    max_file_bytes INTEGER NOT NULL DEFAULT ${DEFAULT_MAX_FILE_BYTES},
    updated_at TEXT NOT NULL
  );

  CREATE TABLE IF NOT EXISTS file_library_folders (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    parent_id INTEGER,
    name TEXT NOT NULL,
    created_by_user_id INTEGER,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL,
    FOREIGN KEY (parent_id) REFERENCES file_library_folders(id) ON DELETE CASCADE,
    FOREIGN KEY (created_by_user_id) REFERENCES users(id) ON DELETE SET NULL
  );

  CREATE TABLE IF NOT EXISTS file_library_files (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    folder_id INTEGER,
    name TEXT NOT NULL,
    stored_name TEXT NOT NULL UNIQUE,
    size_bytes INTEGER NOT NULL,
    mime_type TEXT NOT NULL,
    sha256 TEXT NOT NULL,
    uploaded_by_user_id INTEGER,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL,
    FOREIGN KEY (folder_id) REFERENCES file_library_folders(id) ON DELETE RESTRICT,
    FOREIGN KEY (uploaded_by_user_id) REFERENCES users(id) ON DELETE SET NULL
  );

  CREATE INDEX IF NOT EXISTS idx_file_library_folders_parent
    ON file_library_folders (parent_id, name);
  CREATE INDEX IF NOT EXISTS idx_file_library_files_folder
    ON file_library_files (folder_id, name);
  `);
}

function nowIso() {
  return new Date().toISOString();
}

function libraryError(status, code, message) {
  const error = new Error(message);
  error.fileLibrary = { status, code, message };
  return error;
}

function normalizeRoles(input, fallback) {
  if (!Array.isArray(input)) return null;
  const roles = new Set(['owner']);
  for (const value of input) {
    const role = String(value || '').trim().toLowerCase();
    if (!FILE_LIBRARY_ROLES.includes(role)) return null;
    roles.add(role);
  }
  const ordered = FILE_LIBRARY_ROLES.filter((role) => roles.has(role));
  return ordered.length > 0 ? ordered : [...fallback];
}

function parseRoles(json, fallback) {
  try {
    return normalizeRoles(JSON.parse(json), fallback) || [...fallback];
  } catch {
    return [...fallback];
  }
}

function readSettings(db) {
  let row = db.prepare('SELECT * FROM file_library_settings WHERE id = 1').get();
  if (!row) {
    db.prepare(`
      INSERT OR IGNORE INTO file_library_settings (id, updated_at) VALUES (1, ?)
    `).run(nowIso());
    row = db.prepare('SELECT * FROM file_library_settings WHERE id = 1').get();
  }
  const viewRoles = parseRoles(row.view_roles_json, DEFAULT_VIEW_ROLES);
  const uploadRoles = parseRoles(
    row.upload_roles_json,
    DEFAULT_UPLOAD_ROLES,
  ).filter((role) => viewRoles.includes(role));
  const maxTotalBytes = Number(row.max_total_bytes);
  const maxFileBytes = Number(row.max_file_bytes);
  return {
    enabled: Number(row.enabled) === 1,
    viewRoles,
    uploadRoles,
    maxTotalBytes,
    maxFileBytes: Math.min(maxFileBytes, maxTotalBytes),
    updatedAt: row.updated_at,
  };
}

function accessFor(user, settings) {
  const role = accessRole(user);
  // Managers of this area see and use all of it whatever the lists say.
  const owner = hasPermission(user, 'manageFiles');
  const canView =
    settings.enabled && (owner || settings.viewRoles.includes(role));
  const canUpload = canView && (owner || settings.uploadRoles.includes(role));
  // Owners can rename, move and delete anything. Everyone else may change
  // only what they uploaded or created themselves.
  return { canManage: owner, canView, canUpload };
}

function usedBytes(db) {
  return Number(
    db.prepare('SELECT COALESCE(SUM(size_bytes), 0) AS value FROM file_library_files')
      .get().value,
  );
}

function fileCount(db) {
  return Number(
    db.prepare('SELECT COUNT(*) AS value FROM file_library_files').get().value,
  );
}

// What one account may know about the file area. Accounts that cannot view
// it learn nothing about its configuration or contents.
function describeLibraryFor(db, user, settings) {
  const access = accessFor(user, settings);
  const usage = {
    usedBytes: usedBytes(db),
    maxTotalBytes: settings.maxTotalBytes,
    maxFileBytes: settings.maxFileBytes,
  };
  if (access.canManage) {
    return {
      enabled: settings.enabled,
      viewRoles: settings.viewRoles,
      uploadRoles: settings.uploadRoles,
      availableRoles: [...FILE_LIBRARY_ROLES],
      fileCount: fileCount(db),
      ...usage,
      ...access,
    };
  }
  if (access.canView) {
    return { enabled: true, ...usage, ...access };
  }
  return { enabled: false, canManage: false, canView: false, canUpload: false };
}

function parseLimit(value, field) {
  const numeric = Number(value);
  if (
    !Number.isSafeInteger(numeric) ||
    numeric < MIN_LIMIT_BYTES ||
    numeric > MAX_LIMIT_BYTES
  ) {
    throw libraryError(
      400,
      `invalid_${field}`,
      'Storage limits must be between 1 MB and 16 TB.',
    );
  }
  return numeric;
}

function applySettingsPatch(db, body) {
  const current = readSettings(db);
  const next = { ...current };
  if (body?.enabled !== undefined) {
    if (typeof body.enabled !== 'boolean') {
      throw libraryError(
        400,
        'invalid_file_library_enabled',
        'Shared files can only be turned on or off.',
      );
    }
    next.enabled = body.enabled;
  }
  for (const [key, fallback] of [
    ['viewRoles', DEFAULT_VIEW_ROLES],
    ['uploadRoles', DEFAULT_UPLOAD_ROLES],
  ]) {
    if (body?.[key] === undefined) continue;
    const roles = normalizeRoles(body[key], fallback);
    if (!roles) {
      throw libraryError(
        400,
        'invalid_file_library_roles',
        'One of those roles does not exist on this server.',
      );
    }
    next[key] = roles;
  }
  if (body?.maxTotalBytes !== undefined) {
    next.maxTotalBytes = parseLimit(body.maxTotalBytes, 'max_total_bytes');
  }
  if (body?.maxFileBytes !== undefined) {
    next.maxFileBytes = parseLimit(body.maxFileBytes, 'max_file_bytes');
  }
  if (next.maxFileBytes > next.maxTotalBytes) {
    throw libraryError(
      400,
      'invalid_max_file_bytes',
      'The largest single file cannot be bigger than the total space.',
    );
  }
  // Nobody can upload into a file area they cannot see.
  next.uploadRoles = next.uploadRoles.filter((role) =>
    next.viewRoles.includes(role),
  );
  db.prepare(`
    UPDATE file_library_settings
    SET enabled = ?, view_roles_json = ?, upload_roles_json = ?,
        max_total_bytes = ?, max_file_bytes = ?, updated_at = ?
    WHERE id = 1
  `).run(
    next.enabled ? 1 : 0,
    JSON.stringify(next.viewRoles),
    JSON.stringify(next.uploadRoles),
    next.maxTotalBytes,
    next.maxFileBytes,
    nowIso(),
  );
  return readSettings(db);
}

// A display name for a file or folder. Names are shown, never used as paths,
// but separators and control characters are still refused so a downloaded
// file's suggested name is always a plain file name.
function cleanName(value, kind) {
  if (typeof value !== 'string') {
    throw libraryError(400, 'invalid_name', `Give the ${kind} a name.`);
  }
  const name = value.normalize('NFC').trim();
  if (!name) {
    throw libraryError(400, 'invalid_name', `Give the ${kind} a name.`);
  }
  if ([...name].length > MAX_NAME_LENGTH) {
    throw libraryError(
      400,
      'invalid_name',
      `Names can be at most ${MAX_NAME_LENGTH} characters.`,
    );
  }
  // eslint-disable-next-line no-control-regex
  if (/[\u0000-\u001f\u007f/\\]/.test(name) || name === '.' || name === '..') {
    throw libraryError(
      400,
      'invalid_name',
      'Names cannot contain slashes or control characters.',
    );
  }
  return name;
}

function parseId(raw) {
  if (raw === undefined || raw === null || raw === '' || raw === 'root') {
    return null;
  }
  const text = String(raw);
  if (!/^[0-9]{1,15}$/.test(text)) return undefined;
  return Number(text);
}

const FOLDER_SELECT = `
  SELECT f.*, u.username AS creator_username, u.display_name AS creator_display_name
  FROM file_library_folders f
  LEFT JOIN users u ON u.id = f.created_by_user_id
`;

const FILE_SELECT = `
  SELECT f.*, u.username AS uploader_username, u.display_name AS uploader_display_name
  FROM file_library_files f
  LEFT JOIN users u ON u.id = f.uploaded_by_user_id
`;

function personFor(id, username, displayName) {
  if (id == null) return null;
  return {
    id: String(id),
    username: username || '',
    displayName: displayName || username || '',
  };
}

function serializeFolder(row, user) {
  const mine = row.created_by_user_id != null &&
    Number(row.created_by_user_id) === Number(user.id);
  return {
    id: String(row.id),
    parentId: row.parent_id == null ? null : String(row.parent_id),
    name: row.name,
    createdBy: personFor(
      row.created_by_user_id,
      row.creator_username,
      row.creator_display_name,
    ),
    createdAt: row.created_at,
    updatedAt: row.updated_at,
    canChange: hasPermission(user, 'manageFiles') || mine,
  };
}

function serializeFile(row, user) {
  const mine = row.uploaded_by_user_id != null &&
    Number(row.uploaded_by_user_id) === Number(user.id);
  return {
    id: String(row.id),
    folderId: row.folder_id == null ? null : String(row.folder_id),
    name: row.name,
    sizeBytes: Number(row.size_bytes),
    mimeType: row.mime_type,
    sha256: row.sha256,
    uploadedBy: personFor(
      row.uploaded_by_user_id,
      row.uploader_username,
      row.uploader_display_name,
    ),
    createdAt: row.created_at,
    updatedAt: row.updated_at,
    canChange: hasPermission(user, 'manageFiles') || mine,
  };
}

function getFolderRow(db, id) {
  return db.prepare(`${FOLDER_SELECT} WHERE f.id = ?`).get(id);
}

function getFileRow(db, id) {
  return db.prepare(`${FILE_SELECT} WHERE f.id = ?`).get(id);
}

function requireFolder(db, id) {
  if (id === null) return null;
  const folder = id === undefined ? null : getFolderRow(db, id);
  if (!folder) {
    throw libraryError(404, 'folder_not_found', 'That folder could not be found.');
  }
  return folder;
}

// The folders from the top of the file area down to [folderId].
function folderTrail(db, folderId) {
  const trail = [];
  let current = folderId;
  const seen = new Set();
  while (current != null && !seen.has(current)) {
    seen.add(current);
    const row = db
      .prepare('SELECT id, parent_id, name FROM file_library_folders WHERE id = ?')
      .get(current);
    if (!row) break;
    trail.unshift({ id: String(row.id), name: row.name });
    current = row.parent_id;
  }
  return trail;
}

function nameTaken(db, parentId, name, { exceptFolderId, exceptFileId } = {}) {
  const folderHit = db.prepare(`
    SELECT id FROM file_library_folders
    WHERE parent_id IS ? AND name = ? COLLATE NOCASE AND id IS NOT ?
    LIMIT 1
  `).get(parentId, name, exceptFolderId ?? null);
  if (folderHit) return true;
  const fileHit = db.prepare(`
    SELECT id FROM file_library_files
    WHERE folder_id IS ? AND name = ? COLLATE NOCASE AND id IS NOT ?
    LIMIT 1
  `).get(parentId, name, exceptFileId ?? null);
  return Boolean(fileHit);
}

// "report.pdf" becomes "report (2).pdf" when a file or folder with that name
// is already in the folder.
function availableName(db, folderId, name) {
  if (!nameTaken(db, folderId, name)) return name;
  const ext = path.extname(name);
  const stem = ext && ext.length < name.length ? name.slice(0, -ext.length) : name;
  for (let n = 2; n < 10000; n += 1) {
    const suffix = ` (${n})`;
    const room = MAX_NAME_LENGTH - [...suffix].length - [...ext].length;
    const candidate = `${[...stem].slice(0, Math.max(1, room)).join('')}${suffix}${ext}`;
    if (!nameTaken(db, folderId, candidate)) return candidate;
  }
  throw libraryError(409, 'name_taken', 'That folder already has too many files with this name.');
}

function folderDepth(db, folderId) {
  return folderTrail(db, folderId).length;
}

function listFolder(db, { folderId, user }) {
  requireFolder(db, folderId);
  const folders = db
    .prepare(`${FOLDER_SELECT} WHERE f.parent_id IS ? ORDER BY f.name COLLATE NOCASE`)
    .all(folderId)
    .map((row) => serializeFolder(row, user));
  const files = db
    .prepare(`${FILE_SELECT} WHERE f.folder_id IS ? ORDER BY f.name COLLATE NOCASE`)
    .all(folderId)
    .map((row) => serializeFile(row, user));
  return {
    folderId: folderId == null ? null : String(folderId),
    trail: folderTrail(db, folderId),
    folders,
    files,
  };
}

function canChange(user, ownerUserId) {
  return (
    hasPermission(user, 'manageFiles') ||
    (ownerUserId != null && Number(ownerUserId) === Number(user.id))
  );
}

function requireChangeAllowed(user, ownerUserId, kind) {
  if (!canChange(user, ownerUserId)) {
    throw libraryError(
      403,
      'file_change_forbidden',
      `Only the server owner or whoever added this ${kind} can change it.`,
    );
  }
}

function createFolder(db, { body, user }) {
  const name = cleanName(body?.name, 'folder');
  const parentId = parseId(body?.parentId);
  requireFolder(db, parentId);
  if (folderDepth(db, parentId) >= MAX_FOLDER_DEPTH) {
    throw libraryError(400, 'folder_too_deep', 'Folders cannot be nested that deeply.');
  }
  const count = Number(
    db.prepare('SELECT COUNT(*) AS value FROM file_library_folders').get().value,
  );
  if (count >= MAX_FOLDERS) {
    throw libraryError(400, 'folder_limit_reached', 'This server has reached its folder limit.');
  }
  if (nameTaken(db, parentId, name)) {
    throw libraryError(409, 'name_taken', 'Something in this folder already has that name.');
  }
  const at = nowIso();
  const id = db.prepare(`
    INSERT INTO file_library_folders (parent_id, name, created_by_user_id, created_at, updated_at)
    VALUES (?, ?, ?, ?, ?)
  `).run(parentId, name, user.id, at, at).lastInsertRowid;
  return serializeFolder(getFolderRow(db, id), user);
}

function isInside(db, folderId, ancestorId) {
  return folderTrail(db, folderId).some((entry) => Number(entry.id) === ancestorId);
}

function subtreeHeight(db, folderId) {
  const children = db
    .prepare('SELECT id FROM file_library_folders WHERE parent_id = ?')
    .all(folderId);
  let height = 0;
  for (const child of children) {
    height = Math.max(height, subtreeHeight(db, child.id));
  }
  return height + 1;
}

function updateFolder(db, { id, body, user }) {
  const folder = requireFolder(db, id);
  requireChangeAllowed(user, folder.created_by_user_id, 'folder');
  const name = body?.name === undefined ? folder.name : cleanName(body.name, 'folder');
  let parentId = folder.parent_id;
  if (body?.parentId !== undefined) {
    parentId = parseId(body.parentId);
    requireFolder(db, parentId);
    if (parentId !== null && (parentId === id || isInside(db, parentId, id))) {
      throw libraryError(400, 'invalid_move', 'A folder cannot be moved inside itself.');
    }
    if (folderDepth(db, parentId) + subtreeHeight(db, id) > MAX_FOLDER_DEPTH) {
      throw libraryError(400, 'folder_too_deep', 'Folders cannot be nested that deeply.');
    }
  }
  if (nameTaken(db, parentId, name, { exceptFolderId: id })) {
    throw libraryError(409, 'name_taken', 'Something in that folder already has that name.');
  }
  db.prepare(`
    UPDATE file_library_folders SET name = ?, parent_id = ?, updated_at = ? WHERE id = ?
  `).run(name, parentId, nowIso(), id);
  return serializeFolder(getFolderRow(db, id), user);
}

// Deletes a folder. Members may delete only empty folders they created; the
// owner may delete a folder with everything in it. Returns the stored names of
// the removed files so their content can be deleted after the transaction.
function deleteFolder(db, { id, user }) {
  const folder = requireFolder(db, id);
  requireChangeAllowed(user, folder.created_by_user_id, 'folder');
  const ids = [id];
  for (let index = 0; index < ids.length; index += 1) {
    for (const child of db
      .prepare('SELECT id FROM file_library_folders WHERE parent_id = ?')
      .all(ids[index])) {
      ids.push(child.id);
    }
  }
  const placeholders = ids.map(() => '?').join(',');
  const files = db
    .prepare(`SELECT stored_name FROM file_library_files WHERE folder_id IN (${placeholders})`)
    .all(...ids);
  if ((ids.length > 1 || files.length > 0) && !hasPermission(user, 'manageFiles')) {
    throw libraryError(
      409,
      'folder_not_empty',
      'Only the server owner can delete a folder that still has things in it.',
    );
  }
  db.transaction(() => {
    db.prepare(`DELETE FROM file_library_files WHERE folder_id IN (${placeholders})`).run(...ids);
    // Children first, so the parent reference never dangles.
    for (const folderId of [...ids].reverse()) {
      db.prepare('DELETE FROM file_library_folders WHERE id = ?').run(folderId);
    }
  })();
  return files.map((row) => row.stored_name);
}

function updateFile(db, { id, body, user }) {
  const file = getFileRow(db, id);
  if (!file) {
    throw libraryError(404, 'file_not_found', 'That file could not be found.');
  }
  requireChangeAllowed(user, file.uploaded_by_user_id, 'file');
  const name = body?.name === undefined ? file.name : cleanName(body.name, 'file');
  let folderId = file.folder_id;
  if (body?.folderId !== undefined) {
    folderId = parseId(body.folderId);
    requireFolder(db, folderId);
  }
  if (nameTaken(db, folderId, name, { exceptFileId: id })) {
    throw libraryError(409, 'name_taken', 'Something in that folder already has that name.');
  }
  db.prepare(`
    UPDATE file_library_files SET name = ?, folder_id = ?, updated_at = ? WHERE id = ?
  `).run(name, folderId, nowIso(), id);
  return serializeFile(getFileRow(db, id), user);
}

function deleteFile(db, { id, user }) {
  const file = getFileRow(db, id);
  if (!file) {
    throw libraryError(404, 'file_not_found', 'That file could not be found.');
  }
  requireChangeAllowed(user, file.uploaded_by_user_id, 'file');
  db.prepare('DELETE FROM file_library_files WHERE id = ?').run(id);
  return file.stored_name;
}

async function sha256File(filePath) {
  const digest = crypto.createHash('sha256');
  for await (const chunk of fs.createReadStream(filePath)) {
    digest.update(chunk);
  }
  return digest.digest('hex');
}

function removeQuietly(filePath) {
  if (!filePath) return;
  fs.unlink(filePath, () => {});
}

function clearIncoming(incomingRoot) {
  try {
    for (const entry of fs.readdirSync(incomingRoot)) {
      fs.rmSync(path.join(incomingRoot, entry), { force: true, recursive: true });
    }
  } catch (_) {
    // A missing folder has nothing to clear.
  }
}

function registerFileLibraryRoutes({
  app,
  db,
  multer,
  storageRoot,
  incomingRoot,
  authRequired,
  managerOnly,
  settingsRateLimit,
  contentRateLimit,
  uploadRateLimit,
  downloadRateLimit,
  requireDurableStorage,
  apiError,
  notifyFilesChanged,
}) {
  fs.mkdirSync(storageRoot, { recursive: true });
  fs.mkdirSync(incomingRoot, { recursive: true });
  clearIncoming(incomingRoot);
  const resolvedStorageRoot = path.resolve(storageRoot);

  function storedPath(storedName) {
    const absolute = path.resolve(resolvedStorageRoot, storedName);
    if (!absolute.startsWith(`${resolvedStorageRoot}${path.sep}`)) {
      throw libraryError(500, 'file_path_invalid', 'The stored file path is invalid.');
    }
    return absolute;
  }

  function removeStored(storedNames) {
    for (const storedName of storedNames) {
      try {
        removeQuietly(storedPath(storedName));
      } catch (_) {
        // Never follow a path outside the storage folder.
      }
    }
  }

  function fail(res, error) {
    if (error?.fileLibrary) {
      return apiError(
        res,
        error.fileLibrary.status,
        error.fileLibrary.code,
        error.fileLibrary.message,
      );
    }
    throw error;
  }

  function requireAccess(kind) {
    return (req, res, next) => {
      const settings = readSettings(db);
      const access = accessFor(req.auth.user, settings);
      if (!access.canView) {
        // The same answer whether the area is off or hidden from this role.
        return apiError(
          res,
          403,
          'files_unavailable',
          'Shared files are not available to you on this server.',
        );
      }
      if (kind === 'upload' && !access.canUpload) {
        return apiError(
          res,
          403,
          'files_upload_forbidden',
          'You can download shared files here but not add any.',
        );
      }
      req.fileLibrary = settings;
      next();
    };
  }

  function idParam(req, res, name, notFoundCode) {
    const id = parseId(req.params[name]);
    if (id == null) {
      apiError(res, 404, notFoundCode, 'That item could not be found.');
      return null;
    }
    return id;
  }

  app.get('/api/files', authRequired, (req, res) => {
    res.json({
      ok: true,
      library: describeLibraryFor(db, req.auth.user, readSettings(db)),
    });
  });

  app.patch(
    '/api/files/settings',
    authRequired,
    managerOnly,
    settingsRateLimit,
    (req, res) => {
      let settings;
      try {
        settings = applySettingsPatch(db, req.body);
      } catch (error) {
        return fail(res, error);
      }
      notifyFilesChanged({ everyone: true });
      return res.json({
        ok: true,
        library: describeLibraryFor(db, req.auth.user, settings),
      });
    },
  );

  app.get('/api/files/list', authRequired, requireAccess('view'), (req, res) => {
    const folderId = parseId(req.query.folderId);
    if (folderId === undefined) {
      return apiError(res, 404, 'folder_not_found', 'That folder could not be found.');
    }
    try {
      return res.json({
        ok: true,
        ...listFolder(db, { folderId, user: req.auth.user }),
      });
    } catch (error) {
      return fail(res, error);
    }
  });

  app.post(
    '/api/files/folders',
    authRequired,
    requireAccess('upload'),
    contentRateLimit,
    (req, res) => {
      if (!requireDurableStorage(req, res)) return undefined;
      try {
        const folder = createFolder(db, { body: req.body, user: req.auth.user });
        notifyFilesChanged({ everyone: false });
        return res.status(201).json({ ok: true, folder });
      } catch (error) {
        return fail(res, error);
      }
    },
  );

  app.patch(
    '/api/files/folders/:folderId',
    authRequired,
    requireAccess('view'),
    contentRateLimit,
    (req, res) => {
      const id = idParam(req, res, 'folderId', 'folder_not_found');
      if (id === null) return undefined;
      try {
        const folder = updateFolder(db, { id, body: req.body, user: req.auth.user });
        notifyFilesChanged({ everyone: false });
        return res.json({ ok: true, folder });
      } catch (error) {
        return fail(res, error);
      }
    },
  );

  app.delete(
    '/api/files/folders/:folderId',
    authRequired,
    requireAccess('view'),
    contentRateLimit,
    (req, res) => {
      const id = idParam(req, res, 'folderId', 'folder_not_found');
      if (id === null) return undefined;
      let removed;
      try {
        removed = deleteFolder(db, { id, user: req.auth.user });
      } catch (error) {
        return fail(res, error);
      }
      removeStored(removed);
      notifyFilesChanged({ everyone: false });
      return res.json({ ok: true, removedFiles: removed.length });
    },
  );

  app.post(
    '/api/files/upload',
    authRequired,
    requireAccess('upload'),
    uploadRateLimit,
    (req, res, next) => {
      const settings = req.fileLibrary;
      const folderId = parseId(req.query.folderId);
      try {
        requireFolder(db, folderId);
      } catch (error) {
        return fail(res, error);
      }
      const announced = Number(req.headers['content-length'] || 0);
      const remaining = settings.maxTotalBytes - usedBytes(db);
      // Refuse obviously oversized uploads before reading the body. The
      // multipart framing adds a little, so allow some slack here; the real
      // size is checked again once the file is on disk.
      if (announced > Math.min(settings.maxFileBytes, Math.max(0, remaining)) + 64 * 1024) {
        return apiError(
          res,
          413,
          announced > settings.maxFileBytes + 64 * 1024
            ? 'file_too_large'
            : 'files_storage_full',
          announced > settings.maxFileBytes + 64 * 1024
            ? 'That file is bigger than this server allows for shared files.'
            : 'There is not enough shared file space left for that file.',
        );
      }
      if (!requireDurableStorage(req, res)) return undefined;
      if (fileCount(db) >= MAX_FILES) {
        return apiError(res, 400, 'file_limit_reached', 'This server has reached its shared file limit.');
      }
      const upload = multer({
        storage: multer.diskStorage({
          destination(_req, _file, cb) {
            cb(null, incomingRoot);
          },
          filename(_req, _file, cb) {
            cb(null, `${Date.now()}_${crypto.randomBytes(12).toString('hex')}.part`);
          },
        }),
        limits: { fileSize: settings.maxFileBytes, files: 1, fields: 2, fieldSize: 1024 },
      }).single('file');
      return upload(req, res, async (error) => {
        const uploaded = req.file;
        if (error) {
          removeQuietly(uploaded?.path);
          if (error.code === 'LIMIT_FILE_SIZE') {
            return apiError(
              res,
              413,
              'file_too_large',
              'That file is bigger than this server allows for shared files.',
            );
          }
          return next(error);
        }
        if (!uploaded) {
          return apiError(res, 400, 'file_missing', 'Choose a file to upload.');
        }
        let storedName = null;
        try {
          let originalName = uploaded.originalname || 'file';
          // Multer decodes multipart file names as Latin-1.
          originalName = Buffer.from(originalName, 'latin1').toString('utf8');
          const requestedName = cleanName(originalName, 'file');
          if (!requireDurableStorage(req, res, { uploadedFile: uploaded })) {
            return undefined;
          }
          const sha256 = await sha256File(uploaded.path);
          storedName = `${crypto.randomBytes(16).toString('hex')}.bin`;
          const target = storedPath(storedName);
          const fresh = readSettings(db);
          const file = db.transaction(() => {
            const access = accessFor(req.auth.user, fresh);
            if (!access.canUpload) {
              throw libraryError(403, 'files_upload_forbidden', 'You can no longer add shared files here.');
            }
            requireFolder(db, folderId);
            if (usedBytes(db) + uploaded.size > fresh.maxTotalBytes) {
              throw libraryError(413, 'files_storage_full', 'There is not enough shared file space left for that file.');
            }
            if (uploaded.size > fresh.maxFileBytes) {
              throw libraryError(413, 'file_too_large', 'That file is bigger than this server allows for shared files.');
            }
            const name = availableName(db, folderId, requestedName);
            fs.renameSync(uploaded.path, target);
            const at = nowIso();
            const mimeType = String(uploaded.mimetype || '').slice(0, 120) ||
              'application/octet-stream';
            const id = db.prepare(`
              INSERT INTO file_library_files (
                folder_id, name, stored_name, size_bytes, mime_type, sha256,
                uploaded_by_user_id, created_at, updated_at
              ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            `).run(
              folderId,
              name,
              storedName,
              uploaded.size,
              mimeType,
              sha256,
              req.auth.user.id,
              at,
              at,
            ).lastInsertRowid;
            return serializeFile(getFileRow(db, id), req.auth.user);
          })();
          notifyFilesChanged({ everyone: false });
          return res.status(201).json({ ok: true, file });
        } catch (uploadError) {
          removeQuietly(uploaded.path);
          if (storedName) {
            try {
              const target = storedPath(storedName);
              if (fs.existsSync(target)) removeQuietly(target);
            } catch (_) {
              // Nothing was moved.
            }
          }
          if (uploadError?.fileLibrary) return fail(res, uploadError);
          return next(uploadError);
        }
      });
    },
  );

  app.get(
    '/api/files/items/:fileId/content',
    downloadRateLimit,
    authRequired,
    requireAccess('view'),
    (req, res) => {
      const id = idParam(req, res, 'fileId', 'file_not_found');
      if (id === null) return undefined;
      const file = getFileRow(db, id);
      if (!file) {
        return apiError(res, 404, 'file_not_found', 'That file could not be found.');
      }
      let absolute;
      try {
        absolute = storedPath(file.stored_name);
      } catch (error) {
        return fail(res, error);
      }
      if (!fs.existsSync(absolute)) {
        return apiError(res, 410, 'file_content_missing', 'This file is missing from the server.');
      }
      // Always a download, never rendered: the content is whatever a member
      // uploaded.
      res.setHeader('Content-Type', 'application/octet-stream');
      res.setHeader('X-Content-Type-Options', 'nosniff');
      res.setHeader(
        'Content-Disposition',
        `attachment; filename*=UTF-8''${encodeURIComponent(file.name)}`,
      );
      res.setHeader('Cache-Control', 'private, no-store');
      res.setHeader('X-Yappa-Sha256', file.sha256);
      return res.sendFile(absolute, { dotfiles: 'deny' });
    },
  );

  app.patch(
    '/api/files/items/:fileId',
    authRequired,
    requireAccess('view'),
    contentRateLimit,
    (req, res) => {
      const id = idParam(req, res, 'fileId', 'file_not_found');
      if (id === null) return undefined;
      try {
        const file = updateFile(db, { id, body: req.body, user: req.auth.user });
        notifyFilesChanged({ everyone: false });
        return res.json({ ok: true, file });
      } catch (error) {
        return fail(res, error);
      }
    },
  );

  app.delete(
    '/api/files/items/:fileId',
    authRequired,
    requireAccess('view'),
    contentRateLimit,
    (req, res) => {
      const id = idParam(req, res, 'fileId', 'file_not_found');
      if (id === null) return undefined;
      let storedName;
      try {
        storedName = deleteFile(db, { id, user: req.auth.user });
      } catch (error) {
        return fail(res, error);
      }
      removeStored([storedName]);
      notifyFilesChanged({ everyone: false });
      return res.json({ ok: true });
    },
  );
}

module.exports = {
  FILE_LIBRARY_ROLES,
  MAX_NAME_LENGTH,
  accessFor,
  cleanName,
  createFileLibraryTables,
  describeLibraryFor,
  readSettings,
  registerFileLibraryRoutes,
  usedBytes,
};
