'use strict';

const { outranks } = require('./roles');

// Owner moderation tools: bulk message clearing for the /clear command, and
// kicking a member. A kick signs every one of their devices out and takes
// them off the member list until they sign in again.

const MAX_CLEAR_COUNT = 1000;
const MAX_CLEAR_PER_REQUEST = 10000;
const MAX_BROADCAST_IDS = 2000;
const SQL_CHUNK = 400;

function chunked(values, size) {
  const chunks = [];
  for (let index = 0; index < values.length; index += size) {
    chunks.push(values.slice(index, index + size));
  }
  return chunks;
}

function placeholders(count) {
  return new Array(count).fill('?').join(', ');
}

// Reads which messages a clear request selects. Exactly one of `count`,
// `since` or `all` must be present; `userId` optionally narrows it to one
// author.
function parseClearRequest(body) {
  const hasCount = body?.count !== undefined && body?.count !== null;
  const hasSince = body?.since !== undefined && body?.since !== null;
  const hasAll = body?.all !== undefined && body?.all !== null;
  if ([hasCount, hasSince, hasAll].filter(Boolean).length !== 1) {
    return { error: 'Choose a number of messages, a starting time, or all.' };
  }

  const selection = { count: null, since: null, userId: null };
  if (hasCount) {
    if (
      !Number.isInteger(body.count) ||
      body.count < 1 ||
      body.count > MAX_CLEAR_COUNT
    ) {
      return {
        error: `Clear between 1 and ${MAX_CLEAR_COUNT} messages at a time.`,
      };
    }
    selection.count = body.count;
  } else if (hasSince) {
    const parsed =
      typeof body.since === 'string' && body.since.length <= 40
        ? Date.parse(body.since)
        : Number.NaN;
    if (!Number.isFinite(parsed)) {
      return { error: 'The starting time is not valid.' };
    }
    selection.since = new Date(parsed).toISOString();
  } else if (body.all !== true) {
    return { error: 'Choose a number of messages, a starting time, or all.' };
  }

  if (body?.userId !== undefined && body?.userId !== null) {
    const raw = String(body.userId);
    if (!/^[0-9]{1,15}$/.test(raw)) {
      return { error: 'That member could not be found.', status: 404 };
    }
    selection.userId = Number(raw);
  }
  return { selection };
}

function registerModerationRoutes({
  app,
  db,
  io,
  authRequired,
  requirePermission,
  contentRateLimit,
  accountRateLimit,
  apiError,
  toId,
  nowIso,
  removeAttachmentFile,
  clearSessionsForUser,
  disconnectUserSockets,
  emitPresence,
  serverName,
}) {
  app.post(
    '/api/channels/:channelId/messages/clear',
    authRequired,
    requirePermission('manageMessages'),
    contentRateLimit,
    (req, res) => {
      const rawChannelId = String(req.params.channelId || '');
      if (!/^[0-9]{1,15}$/.test(rawChannelId)) {
        return apiError(res, 400, 'invalid_channel_id', 'Invalid channel id.');
      }
      const channelId = Number(rawChannelId);
      const channel = db
        .prepare('SELECT id, type, encryption_mode FROM channels WHERE id = ?')
        .get(channelId);
      if (!channel || channel.type !== 'text') {
        return apiError(
          res,
          404,
          'channel_not_found',
          'That text channel could not be found.',
        );
      }
      if (channel.encryption_mode !== 'legacy') {
        // The server cannot read or selectively remove encrypted history.
        return apiError(
          res,
          409,
          'clear_unsupported_encrypted_channel',
          'Messages in encrypted channels cannot be cleared yet.',
        );
      }

      const parsed = parseClearRequest(req.body);
      if (parsed.error) {
        return apiError(
          res,
          parsed.status || 400,
          parsed.status === 404 ? 'user_not_found' : 'invalid_clear_request',
          parsed.error,
        );
      }
      const { selection } = parsed;
      if (
        selection.userId !== null &&
        !db.prepare('SELECT 1 FROM users WHERE id = ?').get(selection.userId)
      ) {
        return apiError(
          res,
          404,
          'user_not_found',
          'That member could not be found.',
        );
      }

      const conditions = ['channel_id = ?'];
      const parameters = [channelId];
      if (selection.userId !== null) {
        conditions.push('user_id = ?');
        parameters.push(selection.userId);
      }
      if (selection.since !== null) {
        conditions.push('created_at >= ?');
        parameters.push(selection.since);
      }
      const limit = selection.count ?? MAX_CLEAR_PER_REQUEST;
      const ids = db
        .prepare(`
          SELECT id FROM messages
          WHERE ${conditions.join(' AND ')}
          ORDER BY id DESC
          LIMIT ?
        `)
        .pluck()
        .all(...parameters, limit + 1);
      const more = selection.count === null && ids.length > limit;
      if (ids.length > limit) ids.length = limit;

      const deletedAt = nowIso();
      const attachmentPaths = [];
      db.transaction(() => {
        for (const group of chunked(ids, SQL_CHUNK)) {
          const marks = placeholders(group.length);
          attachmentPaths.push(
            ...db
              .prepare(`
                SELECT relative_path FROM attachments
                WHERE message_id IN (${marks})
              `)
              .pluck()
              .all(...group),
          );
          db.prepare(`
            UPDATE attachments
            SET deleted_at = COALESCE(deleted_at, ?), message_id = NULL
            WHERE message_id IN (${marks})
          `).run(deletedAt, ...group);
          db.prepare(`DELETE FROM messages WHERE id IN (${marks})`).run(
            ...group,
          );
        }
      })();
      for (const relativePath of attachmentPaths) {
        removeAttachmentFile(relativePath);
      }

      if (ids.length > 0) {
        io.emit(
          'message:bulk-delete',
          ids.length <= MAX_BROADCAST_IDS
            ? { channelId: toId(channelId), messageIds: ids.map(toId) }
            : { channelId: toId(channelId), reload: true },
        );
      }

      return res.json({
        ok: true,
        channelId: toId(channelId),
        deletedCount: ids.length,
        more,
      });
    },
  );

  app.post(
    '/api/admin/members/:userId/kick',
    authRequired,
    requirePermission('manageMembers'),
    accountRateLimit,
    (req, res) => {
      const raw = String(req.params.userId || '');
      const target = /^[0-9]{1,15}$/.test(raw)
        ? db
            .prepare('SELECT id, username, role FROM users WHERE id = ?')
            .get(Number(raw))
        : null;
      if (!target) {
        return apiError(
          res,
          404,
          'user_not_found',
          'That member could not be found.',
        );
      }
      if (Number(target.id) === Number(req.auth.user.id)) {
        return apiError(
          res,
          400,
          'cannot_kick_self',
          'You cannot kick yourself.',
        );
      }
      if (target.role === 'owner') {
        return apiError(
          res,
          403,
          'cannot_kick_owner',
          'The server owner cannot be kicked.',
        );
      }
      if (!outranks(req.auth.user, target)) {
        return apiError(
          res,
          403,
          'cannot_kick_equal_role',
          'Only the server owner can kick an admin.',
        );
      }

      const signedOutSessions = db
        .prepare('SELECT COUNT(*) FROM sessions WHERE user_id = ?')
        .pluck()
        .get(target.id);
      // A kicked member comes back as a plain member if they return.
      db.prepare("UPDATE users SET kicked_at = ?, role = 'member' WHERE id = ?").run(
        new Date().toISOString(),
        target.id,
      );
      clearSessionsForUser(target.id);
      disconnectUserSockets(target.id, {
        reason: 'kicked',
        message: `You were kicked from ${serverName()}.`,
      });
      emitPresence();

      return res.json({
        ok: true,
        userId: toId(target.id),
        signedOutSessions: Number(signedOutSessions),
      });
    },
  );
}

module.exports = {
  MAX_CLEAR_COUNT,
  parseClearRequest,
  registerModerationRoutes,
};
