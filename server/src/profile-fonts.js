'use strict';

// Fonts that ship inside the Yappa client. A member may pick one of these for
// how their name and/or their messages look to everyone on this server, and
// the server may pick one for its own name (branding.font). Keep the ids in
// sync with client/lib/app/yappa_fonts.dart.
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

// Fonts a server may show its own name in (branding.font): every profile
// font, plus display faces that are offered for server names only.
const BRANDING_FONT_IDS = Object.freeze([
  ...PROFILE_FONT_IDS,
  'unifraktur',
  'pirata-one',
  'grenze-gotisch',
  'cinzel',
]);

const PROFILE_FONT_ID_SET = new Set(PROFILE_FONT_IDS);
const BRANDING_FONT_ID_SET = new Set(BRANDING_FONT_IDS);

// Returns { ok: true, value } with value null (use the reader's own font) or
// a known id, or { ok: false } for anything else.
function parseProfileFont(raw) {
  return parseFontId(raw, PROFILE_FONT_ID_SET);
}

// The same for a server's name font.
function parseBrandingFont(raw) {
  return parseFontId(raw, BRANDING_FONT_ID_SET);
}

function parseFontId(raw, allowed) {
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
  return allowed.has(id) ? { ok: true, value: id } : { ok: false };
}

// A stored id that this server no longer recognizes reads back as null.
function storedProfileFont(value) {
  const id = String(value || '').trim().toLowerCase();
  return PROFILE_FONT_ID_SET.has(id) ? id : null;
}

function storedBrandingFont(value) {
  const id = String(value || '').trim().toLowerCase();
  return BRANDING_FONT_ID_SET.has(id) ? id : null;
}

module.exports = {
  BRANDING_FONT_IDS,
  PROFILE_FONT_IDS,
  parseBrandingFont,
  parseProfileFont,
  storedBrandingFont,
  storedProfileFont,
};
