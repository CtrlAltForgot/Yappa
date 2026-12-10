'use strict';

const { outranks } = require('./roles');

// Voice moderation: taking a member out of a call, and server mute and
// server deafen.
//
// A server mute or deafen belongs to the account, not to one call or one
// device: it follows the member between voice decks and across reconnects
// until someone with the moderateVoice permission lifts it. It is kept in
// memory, so a backend restart also lifts it.
//
// The server applies it to the voice state it reports for the member (a
// server-muted member is always shown muted, whatever their app sends), and
// Yappa clients act on that: the member's own app closes their microphone or
// their speakers, and everyone else's app plays a server-muted member at
// zero volume. Removing someone from a call drops them from the deck's
// membership, which rotates the call's media keys away from their device.

const ACTIONS = Object.freeze(['disconnect', 'mute', 'deafen']);

function createVoiceModerationState() {
  const flagsByUserId = new Map();

  function flagsFor(userId) {
    const flags = flagsByUserId.get(Number(userId));
    return {
      serverMuted: Boolean(flags?.serverMuted),
      serverDeafened: Boolean(flags?.serverDeafened),
    };
  }

  function setFlag(userId, key, enabled) {
    const next = { ...flagsFor(userId), [key]: Boolean(enabled) };
    if (next.serverMuted || next.serverDeafened) {
      flagsByUserId.set(Number(userId), next);
    } else {
      flagsByUserId.delete(Number(userId));
    }
    return next;
  }

  // What a member's own mute choices become under their server flags. A
  // deafened member is muted too, the same as when someone deafens
  // themselves.
  function enforce(userId, voiceState = {}) {
    const flags = flagsFor(userId);
    if (!flags.serverMuted && !flags.serverDeafened) return voiceState;
    return {
      ...voiceState,
      micMuted: true,
      audioMuted: flags.serverDeafened ? true : Boolean(voiceState.audioMuted),
      speaking: false,
    };
  }

  function clear(userId) {
    flagsByUserId.delete(Number(userId));
  }

  return { flagsFor, setFlag, enforce, clear };
}

function registerVoiceModerationRoutes({
  app,
  db,
  authRequired,
  requirePermission,
  rateLimit,
  apiError,
  toId,
  state,
  // applyVoiceFlags(userId): re-applies the flags to the member's live voice
  // state and tells everyone.
  applyVoiceFlags,
  // disconnectFromVoice(userId): takes every device of the member out of
  // their call; returns the channel id they were in, or null.
  disconnectFromVoice,
  // notifyUser(userId, payload): sends voice:moderation to their devices.
  notifyUser,
}) {
  app.post(
    '/api/admin/voice/members/:userId',
    authRequired,
    requirePermission('moderateVoice'),
    rateLimit,
    (req, res) => {
      const action = String(req.body?.action || '');
      if (!ACTIONS.includes(action)) {
        return apiError(
          res,
          400,
          'invalid_voice_moderation_action',
          'Choose disconnect, mute or deafen.',
        );
      }
      const enabled = req.body?.enabled;
      if (action !== 'disconnect' && typeof enabled !== 'boolean') {
        return apiError(
          res,
          400,
          'invalid_voice_moderation_action',
          'Say whether to turn it on or off.',
        );
      }

      const raw = String(req.params.userId || '');
      const target = /^[0-9]{1,15}$/.test(raw)
        ? db
            .prepare(
              'SELECT id, username, role FROM users WHERE id = ? AND kicked_at IS NULL',
            )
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
          'cannot_moderate_self',
          'Use your own call controls for that.',
        );
      }
      if (!outranks(req.auth.user, target)) {
        return apiError(
          res,
          403,
          'cannot_moderate_equal_role',
          'You can only do that to someone with a lower role than yours.',
        );
      }

      if (action === 'disconnect') {
        const channelId = disconnectFromVoice(target.id);
        if (channelId === null) {
          return apiError(
            res,
            409,
            'member_not_in_voice',
            'That member is not in a call.',
          );
        }
        notifyUser(target.id, {
          action: 'disconnect',
          channelId: toId(channelId),
          message: 'You were disconnected from the call.',
        });
        return res.json({
          ok: true,
          userId: toId(target.id),
          action,
          channelId: toId(channelId),
          ...state.flagsFor(target.id),
        });
      }

      const key = action === 'mute' ? 'serverMuted' : 'serverDeafened';
      const flags = state.setFlag(target.id, key, enabled);
      applyVoiceFlags(target.id);
      const what = action === 'mute' ? 'server muted' : 'server deafened';
      notifyUser(target.id, {
        action,
        enabled,
        ...flags,
        message: enabled
          ? `You were ${what}.`
          : `You are no longer ${what}.`,
      });
      return res.json({
        ok: true,
        userId: toId(target.id),
        action,
        enabled,
        ...flags,
      });
    },
  );
}

module.exports = {
  createVoiceModerationState,
  registerVoiceModerationRoutes,
};
