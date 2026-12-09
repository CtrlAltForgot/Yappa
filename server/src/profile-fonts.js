'use strict';

// Fonts that ship inside the Yappa client. A member may pick one of these for
// how their name and/or their messages look to everyone on this server. Keep
// the ids in sync with client/lib/app/yappa_fonts.dart.
const PROFILE_FONT_IDS = Object.freeze([
  'inter',
  'nunito',
  'lexend',
  'atkinson',
  'space-grotesk',
  'lora',
  'jetbrains-mono',
  'comfortaa',
  'caveat',
  'pacifico',
  'press-start',
]);

const PROFILE_FONT_ID_SET = new Set(PROFILE_FONT_IDS);

// Returns { ok: true, value } with value null (use the reader's own font) or
// a known id, or { ok: false } for anything else.
function parseProfileFont(raw) {
  if (raw === null || raw === undefined || raw === '') {
    return { ok: true, value: null };
  }
  if (typeof raw !== 'string') {
    return { ok: false };
  }
  const id = raw.trim().toLowerCase();
  if (!id) {
    return { ok: true, value: null };
  }
  return PROFILE_FONT_ID_SET.has(id) ? { ok: true, value: id } : { ok: false };
}

// A stored id that this server no longer recognizes reads back as null.
function storedProfileFont(value) {
  const id = String(value || '').trim().toLowerCase();
  return PROFILE_FONT_ID_SET.has(id) ? id : null;
}

module.exports = {
  PROFILE_FONT_IDS,
  parseProfileFont,
  storedProfileFont,
};
