'use strict';

// Per-voice-channel quality settings (schema 16).
//
// Stored as JSON in channels.voice_settings; NULL means "all defaults".
// Clients apply these when they publish in the channel; the member limit is
// the one setting the server enforces itself (voice:join).
//
// Defaults favour quality: a mono Opus voice stream is transparent at
// 96 kbps, and continuous transmission avoids clipped word starts. Neither
// choice adds delay: WebRTC audio latency does not depend on bitrate.

const AUDIO_BITRATE_MIN_KBPS = 16;
const AUDIO_BITRATE_MAX_KBPS = 256;
const USER_LIMIT_MAX = 99;

const CAMERA_QUALITIES = ['360p', '720p', '1080p'];
// Ordered lowest to highest; the names match the client's own screen share
// presets, and a channel value is a ceiling on what a member may pick.
const SCREEN_SHARE_QUALITIES = [
  'efficient720p30',
  'balanced1080p30',
  'smooth1080p60',
  'high1440p60',
];

const DEFAULT_VOICE_SETTINGS = Object.freeze({
  audioBitrateKbps: 96,
  audioDtx: false,
  cameraQuality: '720p',
  screenShareMaxQuality: 'high1440p60',
  userLimit: 0,
});

function isPlainObject(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value);
}

function invalid(message) {
  return {
    ok: false,
    status: 400,
    code: 'invalid_voice_settings',
    message,
  };
}

/** Stored JSON (or anything else) to a complete, valid settings object. */
function storedVoiceSettings(raw) {
  let parsed = raw;
  if (typeof raw === 'string') {
    try {
      parsed = JSON.parse(raw);
    } catch (_) {
      parsed = null;
    }
  }
  const settings = { ...DEFAULT_VOICE_SETTINGS };
  if (!isPlainObject(parsed)) {
    return settings;
  }
  const merged = parseVoiceSettingsPatch(parsed, settings, { lenient: true });
  return merged.ok ? merged.value : settings;
}

/**
 * Applies a partial update from an API request on top of `current`.
 * Unknown keys are rejected so a typo never looks like a saved setting.
 * With `lenient`, bad or unknown stored values fall back to `current`.
 */
function parseVoiceSettingsPatch(patch, current, { lenient = false } = {}) {
  if (!isPlainObject(patch)) {
    return invalid('Voice settings must be an object.');
  }
  const next = { ...current };

  for (const [key, value] of Object.entries(patch)) {
    switch (key) {
      case 'audioBitrateKbps': {
        if (
          !Number.isInteger(value) ||
          value < AUDIO_BITRATE_MIN_KBPS ||
          value > AUDIO_BITRATE_MAX_KBPS
        ) {
          if (lenient) break;
          return invalid(
            `Audio bitrate must be ${AUDIO_BITRATE_MIN_KBPS}-${AUDIO_BITRATE_MAX_KBPS} kbps.`,
          );
        }
        next.audioBitrateKbps = value;
        break;
      }
      case 'audioDtx': {
        if (typeof value !== 'boolean') {
          if (lenient) break;
          return invalid('audioDtx must be true or false.');
        }
        next.audioDtx = value;
        break;
      }
      case 'cameraQuality': {
        if (!CAMERA_QUALITIES.includes(value)) {
          if (lenient) break;
          return invalid(
            `Camera quality must be one of: ${CAMERA_QUALITIES.join(', ')}.`,
          );
        }
        next.cameraQuality = value;
        break;
      }
      case 'screenShareMaxQuality': {
        if (!SCREEN_SHARE_QUALITIES.includes(value)) {
          if (lenient) break;
          return invalid(
            `Screen share quality must be one of: ${SCREEN_SHARE_QUALITIES.join(', ')}.`,
          );
        }
        next.screenShareMaxQuality = value;
        break;
      }
      case 'userLimit': {
        if (!Number.isInteger(value) || value < 0 || value > USER_LIMIT_MAX) {
          if (lenient) break;
          return invalid(
            `Member limit must be 0 (no limit) to ${USER_LIMIT_MAX}.`,
          );
        }
        next.userLimit = value;
        break;
      }
      default:
        if (lenient) break;
        return invalid(`Unknown voice setting: ${String(key).slice(0, 40)}.`);
    }
  }

  return { ok: true, value: next };
}

/** What to store: NULL when everything is at its default. */
function serializeVoiceSettingsForStorage(settings) {
  const isDefault = Object.keys(DEFAULT_VOICE_SETTINGS).every(
    (key) => settings[key] === DEFAULT_VOICE_SETTINGS[key],
  );
  return isDefault ? null : JSON.stringify(settings);
}

module.exports = {
  AUDIO_BITRATE_MAX_KBPS,
  AUDIO_BITRATE_MIN_KBPS,
  CAMERA_QUALITIES,
  DEFAULT_VOICE_SETTINGS,
  SCREEN_SHARE_QUALITIES,
  USER_LIMIT_MAX,
  parseVoiceSettingsPatch,
  serializeVoiceSettingsForStorage,
  storedVoiceSettings,
};
