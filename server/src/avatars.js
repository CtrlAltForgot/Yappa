'use strict';

// Profile pictures are stored as files under the server's data folder and
// served from /uploads/<serverId>/avatars/. Older servers kept them inside
// the users table as base64 data URIs, which capped them at the JSON body
// limit and resent the whole picture with every member list.

const fs = require('fs');
const path = require('path');

const AVATAR_DEFAULT_MAX_BYTES = 20 * 1024 * 1024;

// The type is decided by the file's own leading bytes, never by the name or
// the Content-Type the uploader chose.
function sniffAvatarType(bytes) {
  if (!bytes || bytes.length < 12) return null;
  if (
    bytes[0] === 0x89 && bytes[1] === 0x50 && bytes[2] === 0x4e &&
    bytes[3] === 0x47 && bytes[4] === 0x0d && bytes[5] === 0x0a &&
    bytes[6] === 0x1a && bytes[7] === 0x0a
  ) {
    return { mimeType: 'image/png', extension: 'png' };
  }
  if (bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff) {
    return { mimeType: 'image/jpeg', extension: 'jpg' };
  }
  const head = Buffer.from(bytes.subarray(0, 12)).toString('latin1');
  if (head.startsWith('GIF87a') || head.startsWith('GIF89a')) {
    return { mimeType: 'image/gif', extension: 'gif' };
  }
  if (head.startsWith('RIFF') && head.slice(8, 12) === 'WEBP') {
    return { mimeType: 'image/webp', extension: 'webp' };
  }
  return null;
}

function sniffAvatarFile(filePath) {
  const handle = fs.openSync(filePath, 'r');
  try {
    const head = Buffer.alloc(12);
    const read = fs.readSync(handle, head, 0, 12, 0);
    return sniffAvatarType(head.subarray(0, read));
  } finally {
    fs.closeSync(handle);
  }
}

// Returns the decoded bytes of a base64 image data URI, or null.
function decodeAvatarDataUri(value) {
  const text = String(value || '');
  if (!text.startsWith('data:image/')) return null;
  const comma = text.indexOf(',');
  if (comma < 0) return null;
  const header = text.slice(5, comma).toLowerCase();
  if (!header.split(';').includes('base64')) return null;
  const bytes = Buffer.from(text.slice(comma + 1), 'base64');
  return bytes.length > 0 ? bytes : null;
}

function avatarFileName(userId, extension, uniquePart) {
  const safeUser = String(userId).replace(/[^0-9A-Za-z_-]/g, '');
  return `u${safeUser}_${Date.now()}_${uniquePart}.${extension}`;
}

function createAvatarStore({ avatarsRoot, urlPrefix, randomId, logFailure }) {
  fs.mkdirSync(avatarsRoot, { recursive: true });
  const root = path.resolve(avatarsRoot);

  function isStoredUrl(value) {
    const text = String(value || '');
    if (!text.startsWith(`${urlPrefix}/`)) return false;
    const name = text.slice(urlPrefix.length + 1);
    return /^[0-9A-Za-z_.-]+$/.test(name) && !name.startsWith('.');
  }

  function pathForUrl(value) {
    if (!isStoredUrl(value)) return null;
    return path.join(root, String(value).slice(urlPrefix.length + 1));
  }

  function urlForFile(fileName) {
    return `${urlPrefix}/${fileName}`;
  }

  function remove(value) {
    const filePath = pathForUrl(value);
    if (!filePath) return;
    try {
      fs.rmSync(filePath, { force: true });
    } catch (error) {
      if (logFailure) logFailure('avatar cleanup', error);
    }
  }

  // Gives an uploaded temporary file its final name. Returns the public
  // URL, or null (after deleting the file) when it is not a picture.
  function adoptUpload(userId, temporaryPath) {
    let type = null;
    try {
      type = sniffAvatarFile(temporaryPath);
    } catch (_) {
      type = null;
    }
    if (!type) {
      fs.rmSync(temporaryPath, { force: true });
      return null;
    }
    const fileName = avatarFileName(userId, type.extension, randomId('av'));
    fs.renameSync(temporaryPath, path.join(root, fileName));
    return { url: urlForFile(fileName), ...type };
  }

  function saveBytes(userId, bytes) {
    const type = sniffAvatarType(bytes);
    if (!type) return null;
    const fileName = avatarFileName(userId, type.extension, randomId('av'));
    fs.writeFileSync(path.join(root, fileName), bytes, { mode: 0o600 });
    return { url: urlForFile(fileName), ...type };
  }

  // Moves pictures an older server kept inside the database out to files.
  // Safe to run on every start: rows already pointing at a file are skipped,
  // and a value that is not a readable picture is left as it is.
  function migrateInlineAvatars(db) {
    const rows = db
      .prepare("SELECT id, avatar_url FROM users WHERE avatar_url LIKE 'data:image/%'")
      .all();
    let moved = 0;
    for (const row of rows) {
      try {
        const bytes = decodeAvatarDataUri(row.avatar_url);
        const saved = bytes ? saveBytes(row.id, bytes) : null;
        if (!saved) continue;
        db.prepare('UPDATE users SET avatar_url = ? WHERE id = ?')
          .run(saved.url, row.id);
        moved += 1;
      } catch (error) {
        if (logFailure) logFailure('avatar migration', error);
      }
    }
    return moved;
  }

  // Deletes upload leftovers and pictures no account points at any more.
  function removeOrphans(db) {
    const used = new Set(
      db
        .prepare('SELECT avatar_url FROM users WHERE avatar_url IS NOT NULL')
        .all()
        .map((row) => pathForUrl(row.avatar_url))
        .filter(Boolean)
        .map((filePath) => path.basename(filePath)),
    );
    const cutoff = Date.now() - 60 * 60 * 1000;
    let removed = 0;
    for (const name of fs.readdirSync(root)) {
      if (used.has(name)) continue;
      const filePath = path.join(root, name);
      try {
        const stats = fs.statSync(filePath);
        if (!stats.isFile() || stats.mtimeMs > cutoff) continue;
        fs.rmSync(filePath, { force: true });
        removed += 1;
      } catch (error) {
        if (logFailure) logFailure('avatar cleanup', error);
      }
    }
    return removed;
  }

  return {
    root,
    isStoredUrl,
    pathForUrl,
    remove,
    adoptUpload,
    saveBytes,
    migrateInlineAvatars,
    removeOrphans,
  };
}

module.exports = {
  AVATAR_DEFAULT_MAX_BYTES,
  createAvatarStore,
  decodeAvatarDataUri,
  sniffAvatarType,
};
