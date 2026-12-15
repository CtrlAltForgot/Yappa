'use strict';

// Server calendar: one optional calendar per server, with a server time zone,
// role-based view and edit permissions, and plaintext events stored in the
// server database. Timed events are stored as UTC instants; all-day events are
// stored as calendar dates. The server does every time-zone conversion so the
// desktop client needs no time-zone database.
//
// Unless the owner picks a zone, the calendar follows the time zone of the
// machine that hosts the server. The backend runs in a container whose own
// clock zone is UTC, so the host's zone comes from YAPPA_HOST_TIMEZONE (an
// operator override), then a one-line file that the host-side scripts
// (start-yappa.sh, update-in-place.sh and the backend-updater helper, which
// refreshes it every minute) write into the data folder, then TZ, then the
// process's own zone.

const { accessRole, hasPermission } = require('./roles');

const CALENDAR_ROLES = Object.freeze(['owner', 'member']);
const DEFAULT_VIEW_ROLES = Object.freeze(['owner', 'member']);
const DEFAULT_EDIT_ROLES = Object.freeze(['owner']);
const MAX_TITLE_LENGTH = 120;
const MAX_DESCRIPTION_LENGTH = 2000;
const MAX_LOCATION_LENGTH = 200;
const MAX_STORED_EVENTS = 5000;
const MAX_QUERY_RANGE_DAYS = 100;
const MAX_QUERY_EVENTS = 1000;
const MAX_EVENT_SPAN_DAYS = 366;
const MAX_EVENT_ATTACHMENTS = 10;
// Uploads that never made it onto an event are removed after this long.
const ORPHAN_ATTACHMENT_MS = 24 * 60 * 60 * 1000;
const DAY_MS = 24 * 60 * 60 * 1000;
const EVENT_COLOR_PATTERN = /^#[0-9a-f]{6}$/;

const formatterCache = new Map();

function formatterFor(timeZone) {
  let formatter = formatterCache.get(timeZone);
  if (!formatter) {
    formatter = new Intl.DateTimeFormat('en-US', {
      timeZone,
      hourCycle: 'h23',
      year: 'numeric',
      month: '2-digit',
      day: '2-digit',
      hour: '2-digit',
      minute: '2-digit',
      second: '2-digit',
    });
    formatterCache.set(timeZone, formatter);
  }
  return formatter;
}

function isValidTimeZone(value) {
  if (typeof value !== 'string') return false;
  if (value.length === 0 || value.length > 64) return false;
  if (!/^[A-Za-z0-9_+\-/]+$/.test(value)) return false;
  try {
    formatterFor(value);
    return true;
  } catch {
    return false;
  }
}

const HOST_TIME_ZONE_CACHE_MS = 30 * 1000;
const hostTimeZoneState = { file: null, value: null, readAt: 0 };

// Where the host-side scripts leave the host's time zone. Set once at start.
function configureHostTimeZone({ file } = {}) {
  hostTimeZoneState.file = file || null;
  hostTimeZoneState.value = null;
  hostTimeZoneState.readAt = 0;
}

function readHostTimeZoneFile(file) {
  if (!file) return null;
  const fs = require('fs');
  try {
    const stat = fs.lstatSync(file);
    if (!stat.isFile() || stat.size > 256) return null;
    const value = fs.readFileSync(file, 'utf8').split(/\r?\n/, 1)[0].trim();
    return isValidTimeZone(value) ? value : null;
  } catch {
    return null;
  }
}

function environmentTimeZone(value) {
  const zone = String(value || '').trim().replace(/^:/, '');
  return isValidTimeZone(zone) ? zone : null;
}

// The IANA time zone of the machine hosting this server. Never throws.
function hostTimeZone({ now = Date.now() } = {}) {
  if (
    hostTimeZoneState.value &&
    now - hostTimeZoneState.readAt < HOST_TIME_ZONE_CACHE_MS
  ) {
    return hostTimeZoneState.value;
  }
  let processZone = null;
  try {
    processZone = environmentTimeZone(
      Intl.DateTimeFormat().resolvedOptions().timeZone,
    );
  } catch {
    processZone = null;
  }
  // YAPPA_HOST_TIMEZONE in .env is an operator's override of the detection.
  const value =
    environmentTimeZone(process.env.YAPPA_HOST_TIMEZONE) ||
    readHostTimeZoneFile(hostTimeZoneState.file) ||
    environmentTimeZone(process.env.TZ) ||
    processZone ||
    'UTC';
  hostTimeZoneState.value = value;
  hostTimeZoneState.readAt = now;
  return value;
}

function listTimeZones() {
  const zones = new Set(['UTC']);
  if (typeof Intl.supportedValuesOf === 'function') {
    for (const zone of Intl.supportedValuesOf('timeZone')) {
      zones.add(zone);
    }
  }
  return [...zones].sort((a, b) => a.localeCompare(b));
}

// The wall-clock reading of a UTC instant in a time zone.
function wallPartsAt(utcMs, timeZone) {
  const parts = {};
  for (const part of formatterFor(timeZone).formatToParts(new Date(utcMs))) {
    if (part.type !== 'literal') parts[part.type] = Number(part.value);
  }
  return {
    year: parts.year,
    month: parts.month,
    day: parts.day,
    hour: parts.hour,
    minute: parts.minute,
    second: parts.second,
  };
}

function wallAsUtcMs(wall) {
  return Date.UTC(
    wall.year,
    wall.month - 1,
    wall.day,
    wall.hour || 0,
    wall.minute || 0,
    wall.second || 0,
  );
}

function offsetAt(utcMs, timeZone) {
  const truncated = Math.floor(utcMs / 1000) * 1000;
  return wallAsUtcMs(wallPartsAt(truncated, timeZone)) - truncated;
}

function sameWall(a, b) {
  return (
    a.year === b.year &&
    a.month === b.month &&
    a.day === b.day &&
    a.hour === b.hour &&
    a.minute === b.minute
  );
}

// Converts a wall-clock time in a zone to a UTC instant. A time that occurs
// twice (clocks going back) resolves to its first occurrence; a time that
// never occurs (clocks going forward) moves forward by the size of the gap.
function wallToUtcMs(wall, timeZone) {
  const naive = wallAsUtcMs({ ...wall, second: 0 });
  const offsetBefore = offsetAt(naive - DAY_MS, timeZone);
  const offsetAfter = offsetAt(naive + DAY_MS, timeZone);
  const candidates = [...new Set([offsetBefore, offsetAfter])]
    .map((offset) => naive - offset)
    .filter((candidate) => sameWall(wallPartsAt(candidate, timeZone), wall))
    .sort((a, b) => a - b);
  if (candidates.length > 0) return candidates[0];
  return naive - offsetBefore;
}

function pad(value, length = 2) {
  return String(value).padStart(length, '0');
}

function formatDate(parts) {
  return `${pad(parts.year, 4)}-${pad(parts.month)}-${pad(parts.day)}`;
}

function formatWall(utcMs, timeZone) {
  const wall = wallPartsAt(utcMs, timeZone);
  return `${formatDate(wall)}T${pad(wall.hour)}:${pad(wall.minute)}`;
}

function parseDate(value) {
  if (typeof value !== 'string') return null;
  const match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(value);
  if (!match) return null;
  const parts = {
    year: Number(match[1]),
    month: Number(match[2]),
    day: Number(match[3]),
  };
  if (parts.year < 1970 || parts.year > 2200) return null;
  const check = new Date(Date.UTC(parts.year, parts.month - 1, parts.day));
  if (
    check.getUTCFullYear() !== parts.year ||
    check.getUTCMonth() !== parts.month - 1 ||
    check.getUTCDate() !== parts.day
  ) {
    return null;
  }
  return parts;
}

function parseWall(value) {
  if (typeof value !== 'string') return null;
  const match = /^(\d{4}-\d{2}-\d{2})T(\d{2}):(\d{2})$/.exec(value);
  if (!match) return null;
  const date = parseDate(match[1]);
  const hour = Number(match[2]);
  const minute = Number(match[3]);
  if (!date || hour > 23 || minute > 59) return null;
  return { ...date, hour, minute };
}

function dateToDayNumber(parts) {
  return Math.round(Date.UTC(parts.year, parts.month - 1, parts.day) / DAY_MS);
}

function addDays(parts, days) {
  const shifted = new Date(
    Date.UTC(parts.year, parts.month - 1, parts.day) + days * DAY_MS,
  );
  return {
    year: shifted.getUTCFullYear(),
    month: shifted.getUTCMonth() + 1,
    day: shifted.getUTCDate(),
  };
}

function normalizeRoles(input, { fallback, within = CALENDAR_ROLES }) {
  if (!Array.isArray(input)) return null;
  const roles = new Set(['owner']);
  for (const value of input) {
    const role = String(value || '').trim().toLowerCase();
    if (!CALENDAR_ROLES.includes(role)) return null;
    if (within.includes(role)) roles.add(role);
  }
  const ordered = CALENDAR_ROLES.filter((role) => roles.has(role));
  return ordered.length > 0 ? ordered : [...fallback];
}

function parseRoles(json, fallback) {
  try {
    const parsed = JSON.parse(json);
    return normalizeRoles(parsed, { fallback }) || [...fallback];
  } catch {
    return [...fallback];
  }
}

function createCalendarTables(db) {
  db.exec(`
  CREATE TABLE IF NOT EXISTS calendar_settings (
    id INTEGER PRIMARY KEY CHECK (id = 1),
    enabled INTEGER NOT NULL DEFAULT 0,
    timezone TEXT NOT NULL DEFAULT 'UTC',
    view_roles_json TEXT NOT NULL DEFAULT '["owner","member"]',
    edit_roles_json TEXT NOT NULL DEFAULT '["owner"]',
    updated_at TEXT NOT NULL
  );

  CREATE TABLE IF NOT EXISTS calendar_events (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    title TEXT NOT NULL,
    description TEXT NOT NULL DEFAULT '',
    location TEXT NOT NULL DEFAULT '',
    all_day INTEGER NOT NULL DEFAULT 0,
    starts_at TEXT NOT NULL,
    ends_at TEXT NOT NULL,
    created_by_user_id INTEGER,
    updated_by_user_id INTEGER,
    created_at TEXT NOT NULL,
    updated_at TEXT NOT NULL,
    FOREIGN KEY (created_by_user_id) REFERENCES users(id) ON DELETE SET NULL,
    FOREIGN KEY (updated_by_user_id) REFERENCES users(id) ON DELETE SET NULL
  );

  CREATE INDEX IF NOT EXISTS idx_calendar_events_range
    ON calendar_events (all_day, starts_at, ends_at);

  -- Schema 11: files and pictures attached to events. A row with no event is
  -- an upload waiting for its event to be saved.
  CREATE TABLE IF NOT EXISTS calendar_attachments (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    event_id INTEGER,
    uploader_user_id INTEGER,
    kind TEXT NOT NULL,
    original_name TEXT NOT NULL,
    relative_path TEXT NOT NULL UNIQUE,
    mime_type TEXT NOT NULL,
    size_bytes INTEGER NOT NULL CHECK (size_bytes >= 0),
    position INTEGER NOT NULL DEFAULT 0,
    created_at TEXT NOT NULL,
    FOREIGN KEY (event_id) REFERENCES calendar_events(id) ON DELETE SET NULL,
    FOREIGN KEY (uploader_user_id) REFERENCES users(id) ON DELETE SET NULL
  );

  CREATE INDEX IF NOT EXISTS idx_calendar_attachments_event
    ON calendar_attachments (event_id, position);
  `);

  // Schema 11: an optional colour per event. Checked by structure so a
  // database that reached a later number on a parallel branch still gets it.
  const eventColumns = db
    .prepare('PRAGMA table_info(calendar_events)')
    .all()
    .map((column) => column.name);
  if (!eventColumns.includes('color')) {
    db.exec(
      "ALTER TABLE calendar_events ADD COLUMN color TEXT NOT NULL DEFAULT ''",
    );
  }

  // Schema 21: the calendar follows the host's time zone unless the owner
  // chose one. A calendar still on the old 'UTC' default never had a zone
  // picked, so it follows the host; any other stored zone was a choice and
  // stays. Checked by structure like the colour column.
  const settingsColumns = db
    .prepare('PRAGMA table_info(calendar_settings)')
    .all()
    .map((column) => column.name);
  if (!settingsColumns.includes('timezone_mode')) {
    db.exec(
      "ALTER TABLE calendar_settings ADD COLUMN timezone_mode TEXT NOT NULL DEFAULT 'host'",
    );
    db.exec(
      "UPDATE calendar_settings SET timezone_mode = CASE WHEN timezone = 'UTC' THEN 'host' ELSE 'custom' END",
    );
  }
}

// Bytes held by calendar attachments, counted against the server's file
// storage limit together with chat attachments.
function calendarAttachmentBytes(db) {
  return Number(
    db
      .prepare(
        'SELECT COALESCE(SUM(size_bytes), 0) AS total FROM calendar_attachments',
      )
      .get().total || 0,
  );
}

function readSettings(db) {
  let row = db.prepare('SELECT * FROM calendar_settings WHERE id = 1').get();
  if (!row) {
    db.prepare(`
      INSERT OR IGNORE INTO calendar_settings (id, updated_at) VALUES (1, ?)
    `).run(new Date().toISOString());
    row = db.prepare('SELECT * FROM calendar_settings WHERE id = 1').get();
  }
  const viewRoles = parseRoles(row.view_roles_json, DEFAULT_VIEW_ROLES);
  const editRoles = parseRoles(row.edit_roles_json, DEFAULT_EDIT_ROLES).filter(
    (role) => viewRoles.includes(role),
  );
  const customTimezone = isValidTimeZone(row.timezone) ? row.timezone : 'UTC';
  const timezoneMode = row.timezone_mode === 'custom' ? 'custom' : 'host';
  const hostTimezone = hostTimeZone();
  return {
    enabled: Number(row.enabled) === 1,
    // The zone every date and time on the calendar is read in.
    timezone: timezoneMode === 'custom' ? customTimezone : hostTimezone,
    timezoneMode,
    customTimezone,
    hostTimezone,
    viewRoles,
    editRoles,
    updatedAt: row.updated_at,
  };
}

function accessFor(user, settings) {
  const role = accessRole(user);
  // Managers of the calendar see and edit all of it whatever the lists say.
  const owner = hasPermission(user, 'manageCalendar');
  const canView =
    settings.enabled && (owner || settings.viewRoles.includes(role));
  const canEdit =
    canView && (owner || settings.editRoles.includes(role));
  return { canManage: owner, canView, canEdit };
}

// What one account may know about the calendar. Accounts that cannot view it
// learn nothing about its configuration.
function describeCalendarFor(user, settings) {
  const access = accessFor(user, settings);
  // The current date on the calendar's own clock, so clients can mark today
  // without a time-zone database.
  const today = formatDate(wallPartsAt(Date.now(), settings.timezone));
  if (access.canManage) {
    return {
      enabled: settings.enabled,
      timezone: settings.timezone,
      timezoneMode: settings.timezoneMode,
      hostTimezone: settings.hostTimezone,
      today,
      viewRoles: settings.viewRoles,
      editRoles: settings.editRoles,
      availableRoles: [...CALENDAR_ROLES],
      ...access,
    };
  }
  if (access.canView) {
    return { enabled: true, timezone: settings.timezone, today, ...access };
  }
  return { enabled: false, canManage: false, canView: false, canEdit: false };
}

function calendarError(status, code, message) {
  const error = new Error(message);
  error.calendar = { status, code, message };
  return error;
}

function applySettingsPatch(db, body) {
  const current = readSettings(db);
  const next = { ...current };

  if (body?.enabled !== undefined) {
    if (typeof body.enabled !== 'boolean') {
      throw calendarError(
        400,
        'invalid_calendar_enabled',
        'The calendar can only be turned on or off.',
      );
    }
    next.enabled = body.enabled;
  }
  if (body?.timezone !== undefined) {
    if (!isValidTimeZone(body.timezone)) {
      throw calendarError(
        400,
        'invalid_calendar_timezone',
        'Choose a time zone from the list.',
      );
    }
    // Picking a zone means the calendar stops following the host.
    next.customTimezone = body.timezone;
    next.timezoneMode = 'custom';
  }
  if (body?.timezoneMode !== undefined) {
    if (body.timezoneMode !== 'host' && body.timezoneMode !== 'custom') {
      throw calendarError(
        400,
        'invalid_calendar_timezone_mode',
        "Choose the server's time zone or a specific one.",
      );
    }
    next.timezoneMode = body.timezoneMode;
  }
  if (body?.viewRoles !== undefined) {
    const roles = normalizeRoles(body.viewRoles, {
      fallback: DEFAULT_VIEW_ROLES,
    });
    if (!roles) {
      throw calendarError(
        400,
        'invalid_calendar_roles',
        'One of those roles does not exist on this server.',
      );
    }
    next.viewRoles = roles;
  }
  if (body?.editRoles !== undefined) {
    const roles = normalizeRoles(body.editRoles, {
      fallback: DEFAULT_EDIT_ROLES,
    });
    if (!roles) {
      throw calendarError(
        400,
        'invalid_calendar_roles',
        'One of those roles does not exist on this server.',
      );
    }
    next.editRoles = roles;
  }
  // Nobody can edit a calendar they are not allowed to see.
  next.editRoles = next.editRoles.filter((role) =>
    next.viewRoles.includes(role),
  );

  db.prepare(`
    UPDATE calendar_settings
    SET enabled = ?, timezone = ?, timezone_mode = ?, view_roles_json = ?,
        edit_roles_json = ?, updated_at = ?
    WHERE id = 1
  `).run(
    next.enabled ? 1 : 0,
    next.customTimezone,
    next.timezoneMode,
    JSON.stringify(next.viewRoles),
    JSON.stringify(next.editRoles),
    new Date().toISOString(),
  );
  return readSettings(db);
}

function cleanText(value, { max, field, required = false }) {
  if (value === undefined || value === null) {
    if (required) {
      throw calendarError(
        400,
        `invalid_event_${field}`,
        `An event needs a ${field}.`,
      );
    }
    return '';
  }
  if (typeof value !== 'string') {
    throw calendarError(
      400,
      `invalid_event_${field}`,
      `The event ${field} must be text.`,
    );
  }
  // Drop control characters other than line breaks and tabs.
  const cleaned = value
    .replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/g, '')
    .replace(/\r\n?/g, '\n')
    .trim();
  if (required && cleaned.length === 0) {
    throw calendarError(
      400,
      `invalid_event_${field}`,
      `An event needs a ${field}.`,
    );
  }
  if ([...cleaned].length > max) {
    throw calendarError(
      400,
      `invalid_event_${field}`,
      `The event ${field} can be at most ${max} characters.`,
    );
  }
  return cleaned;
}

// Validates an event body and returns the values to store.
function normalizeEventInput(body, timeZone) {
  const title = cleanText(body?.title, {
    max: MAX_TITLE_LENGTH,
    field: 'title',
    required: true,
  }).replace(/\s*\n\s*/g, ' ');
  const description = cleanText(body?.description, {
    max: MAX_DESCRIPTION_LENGTH,
    field: 'description',
  });
  const location = cleanText(body?.location, {
    max: MAX_LOCATION_LENGTH,
    field: 'location',
  }).replace(/\s*\n\s*/g, ' ');

  let color = '';
  if (body?.color !== undefined && body?.color !== null && body?.color !== '') {
    color = typeof body.color === 'string' ? body.color.trim().toLowerCase() : '';
    if (!EVENT_COLOR_PATTERN.test(color)) {
      throw calendarError(
        400,
        'invalid_event_color',
        'Choose one of the event colours.',
      );
    }
  }

  let attachmentIds = null;
  if (body?.attachmentIds !== undefined) {
    if (
      !Array.isArray(body.attachmentIds) ||
      body.attachmentIds.length > MAX_EVENT_ATTACHMENTS ||
      !body.attachmentIds.every((value) => /^[0-9]{1,15}$/.test(String(value)))
    ) {
      throw calendarError(
        400,
        'invalid_event_attachments',
        `An event can have at most ${MAX_EVENT_ATTACHMENTS} files.`,
      );
    }
    attachmentIds = [...new Set(body.attachmentIds.map((value) => Number(value)))];
  }

  if (typeof body?.allDay !== 'boolean') {
    throw calendarError(
      400,
      'invalid_event_time',
      'Say whether the event lasts all day.',
    );
  }

  if (body.allDay) {
    const start = parseDate(body.start);
    const end = parseDate(body.end);
    if (!start || !end) {
      throw calendarError(
        400,
        'invalid_event_time',
        'All-day events need a start and end date.',
      );
    }
    const span = dateToDayNumber(end) - dateToDayNumber(start);
    if (span < 0) {
      throw calendarError(
        400,
        'invalid_event_time',
        'The event cannot end before it starts.',
      );
    }
    if (span > MAX_EVENT_SPAN_DAYS) {
      throw calendarError(
        400,
        'invalid_event_time',
        'An event can last at most a year.',
      );
    }
    return {
      title,
      description,
      location,
      color,
      attachmentIds,
      allDay: true,
      startsAt: formatDate(start),
      endsAt: formatDate(end),
    };
  }

  const start = parseWall(body.start);
  const end = parseWall(body.end);
  if (!start || !end) {
    throw calendarError(
      400,
      'invalid_event_time',
      'Events need a start and end date and time.',
    );
  }
  const startMs = wallToUtcMs(start, timeZone);
  const endMs = wallToUtcMs(end, timeZone);
  if (endMs < startMs) {
    throw calendarError(
      400,
      'invalid_event_time',
      'The event cannot end before it starts.',
    );
  }
  if (endMs - startMs > MAX_EVENT_SPAN_DAYS * DAY_MS) {
    throw calendarError(
      400,
      'invalid_event_time',
      'An event can last at most a year.',
    );
  }
  return {
    title,
    description,
    location,
    color,
    attachmentIds,
    allDay: false,
    startsAt: new Date(startMs).toISOString(),
    endsAt: new Date(endMs).toISOString(),
  };
}

const EVENT_SELECT = `
  SELECT calendar_events.*,
         creators.username AS creator_username,
         creators.display_name AS creator_display_name
  FROM calendar_events
  LEFT JOIN users AS creators
    ON creators.id = calendar_events.created_by_user_id
`;

function serializeAttachment(row, viewerUserId, signUrl) {
  return {
    id: String(row.id),
    kind: row.kind,
    name: row.original_name,
    mimeType: row.mime_type,
    sizeBytes: Number(row.size_bytes),
    url: signUrl ? signUrl(row.id, viewerUserId) : null,
  };
}

function attachmentsByEvent(db, eventIds) {
  const map = new Map();
  if (eventIds.length === 0) return map;
  const placeholders = eventIds.map(() => '?').join(', ');
  const rows = db
    .prepare(`
      SELECT * FROM calendar_attachments
      WHERE event_id IN (${placeholders})
      ORDER BY event_id ASC, position ASC, id ASC
    `)
    .all(...eventIds);
  for (const row of rows) {
    const list = map.get(Number(row.event_id)) || [];
    list.push(row);
    map.set(Number(row.event_id), list);
  }
  return map;
}

function serializeEvent(row, timeZone, attachments = [], viewer = {}) {
  const allDay = Number(row.all_day) === 1;
  const base = {
    id: String(row.id),
    title: row.title,
    description: row.description,
    location: row.location,
    color: row.color || '',
    attachments: attachments.map((attachment) =>
      serializeAttachment(attachment, viewer.userId, viewer.signUrl),
    ),
    allDay,
    createdBy: row.created_by_user_id
      ? {
          id: String(row.created_by_user_id),
          name:
            row.creator_display_name || row.creator_username || 'Former member',
        }
      : null,
    createdAt: row.created_at,
    updatedAt: row.updated_at,
  };
  if (allDay) {
    return {
      ...base,
      startsAt: null,
      endsAt: null,
      startLocal: row.starts_at,
      endLocal: row.ends_at,
    };
  }
  return {
    ...base,
    startsAt: row.starts_at,
    endsAt: row.ends_at,
    startLocal: formatWall(Date.parse(row.starts_at), timeZone),
    endLocal: formatWall(Date.parse(row.ends_at), timeZone),
  };
}

function getEvent(db, id, timeZone, viewer = {}) {
  const row = db.prepare(`${EVENT_SELECT} WHERE calendar_events.id = ?`).get(id);
  if (!row) return null;
  const attachments = attachmentsByEvent(db, [Number(row.id)]);
  return serializeEvent(
    row,
    timeZone,
    attachments.get(Number(row.id)) || [],
    viewer,
  );
}

// Events that touch the inclusive calendar-date range [from, to].
function listEvents(db, { from, to, timeZone, viewer = {} }) {
  const fromDate = parseDate(from);
  const toDate = parseDate(to);
  if (!fromDate || !toDate) {
    throw calendarError(
      400,
      'invalid_calendar_range',
      'Ask for events between two dates.',
    );
  }
  const days = dateToDayNumber(toDate) - dateToDayNumber(fromDate);
  if (days < 0 || days > MAX_QUERY_RANGE_DAYS) {
    throw calendarError(
      400,
      'invalid_calendar_range',
      `Ask for at most ${MAX_QUERY_RANGE_DAYS} days of events at a time.`,
    );
  }
  const rangeStart = new Date(
    wallToUtcMs({ ...fromDate, hour: 0, minute: 0 }, timeZone),
  ).toISOString();
  const rangeEnd = new Date(
    wallToUtcMs({ ...addDays(toDate, 1), hour: 0, minute: 0 }, timeZone),
  ).toISOString();

  const rows = db
    .prepare(`
      ${EVENT_SELECT}
      WHERE (calendar_events.all_day = 0
             AND calendar_events.starts_at < ?
             AND calendar_events.ends_at >= ?)
         OR (calendar_events.all_day = 1
             AND calendar_events.starts_at <= ?
             AND calendar_events.ends_at >= ?)
      ORDER BY calendar_events.all_day DESC,
               calendar_events.starts_at ASC,
               calendar_events.id ASC
      LIMIT ?
    `)
    .all(
      rangeEnd,
      rangeStart,
      formatDate(toDate),
      formatDate(fromDate),
      MAX_QUERY_EVENTS,
    );
  const attachments = attachmentsByEvent(
    db,
    rows.map((row) => Number(row.id)),
  );
  return rows.map((row) =>
    serializeEvent(row, timeZone, attachments.get(Number(row.id)) || [], viewer),
  );
}

// Points the event's attachments at exactly [attachmentIds], in that order.
// New ones must be this account's own pending uploads. Returns the stored
// paths of attachments that were taken off, for the caller to delete.
function setEventAttachments(db, { eventId, attachmentIds, userId }) {
  if (attachmentIds === null) return [];
  const current = db
    .prepare('SELECT * FROM calendar_attachments WHERE event_id = ?')
    .all(eventId);
  const currentIds = new Set(current.map((row) => Number(row.id)));
  for (const id of attachmentIds) {
    if (currentIds.has(id)) continue;
    const pending = db
      .prepare(`
        SELECT id FROM calendar_attachments
        WHERE id = ? AND event_id IS NULL AND uploader_user_id = ?
      `)
      .get(id, userId);
    if (!pending) {
      throw calendarError(
        400,
        'invalid_event_attachments',
        'One of those files is no longer available. Attach it again.',
      );
    }
  }
  const link = db.prepare(`
    UPDATE calendar_attachments SET event_id = ?, position = ? WHERE id = ?
  `);
  attachmentIds.forEach((id, index) => link.run(eventId, index, id));
  const keep = new Set(attachmentIds);
  const removed = current.filter((row) => !keep.has(Number(row.id)));
  const drop = db.prepare('DELETE FROM calendar_attachments WHERE id = ?');
  for (const row of removed) drop.run(row.id);
  return removed.map((row) => row.relative_path);
}

function eventAttachmentPaths(db, eventId) {
  return db
    .prepare('SELECT relative_path FROM calendar_attachments WHERE event_id = ?')
    .all(eventId)
    .map((row) => row.relative_path);
}

// Pending uploads older than a day, and attachments whose event is gone.
function takeOrphanedAttachments(db, now = Date.now()) {
  const cutoff = new Date(now - ORPHAN_ATTACHMENT_MS).toISOString();
  const rows = db
    .prepare(`
      SELECT id, relative_path FROM calendar_attachments
      WHERE event_id IS NULL AND created_at < ?
      LIMIT 500
    `)
    .all(cutoff);
  const drop = db.prepare('DELETE FROM calendar_attachments WHERE id = ?');
  for (const row of rows) drop.run(row.id);
  return rows.map((row) => row.relative_path);
}

function createEvent(db, { input, userId, timeZone, viewer = {} }) {
  const total = db
    .prepare('SELECT COUNT(*) AS value FROM calendar_events')
    .get().value;
  if (Number(total) >= MAX_STORED_EVENTS) {
    throw calendarError(
      409,
      'calendar_full',
      'This calendar is full. Delete old events before adding more.',
    );
  }
  const now = new Date().toISOString();
  const result = db
    .prepare(`
      INSERT INTO calendar_events (
        title, description, location, color, all_day, starts_at, ends_at,
        created_by_user_id, updated_by_user_id, created_at, updated_at
      )
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    `)
    .run(
      input.title,
      input.description,
      input.location,
      input.color || '',
      input.allDay ? 1 : 0,
      input.startsAt,
      input.endsAt,
      userId,
      userId,
      now,
      now,
    );
  const eventId = Number(result.lastInsertRowid);
  setEventAttachments(db, {
    eventId,
    attachmentIds: input.attachmentIds,
    userId,
  });
  return getEvent(db, eventId, timeZone, viewer);
}

// Returns the updated event and the stored paths of removed attachments, or
// null when the event does not exist.
function updateEvent(db, { id, input, userId, timeZone, viewer = {} }) {
  const result = db
    .prepare(`
      UPDATE calendar_events
      SET title = ?, description = ?, location = ?, color = ?, all_day = ?,
          starts_at = ?, ends_at = ?, updated_by_user_id = ?, updated_at = ?
      WHERE id = ?
    `)
    .run(
      input.title,
      input.description,
      input.location,
      input.color || '',
      input.allDay ? 1 : 0,
      input.startsAt,
      input.endsAt,
      userId,
      new Date().toISOString(),
      id,
    );
  if (result.changes === 0) return null;
  const removedPaths = setEventAttachments(db, {
    eventId: id,
    attachmentIds: input.attachmentIds,
    userId,
  });
  return { event: getEvent(db, id, timeZone, viewer), removedPaths };
}

// Returns the stored paths of the event's attachments, or null when the event
// does not exist.
function deleteEvent(db, id) {
  const paths = eventAttachmentPaths(db, id);
  db.prepare('DELETE FROM calendar_attachments WHERE event_id = ?').run(id);
  const deleted =
    db.prepare('DELETE FROM calendar_events WHERE id = ?').run(id).changes > 0;
  return deleted ? paths : null;
}

// Registers the calendar HTTP API on an Express app.
function registerCalendarRoutes({
  app,
  db,
  authRequired,
  managerOnly,
  settingsRateLimit,
  contentRateLimit,
  requireDurableStorage,
  apiError,
  notifyCalendarChanged,
  attachments,
  hostTimeZoneFile,
}) {
  const fs = require('fs');
  const path = require('path');

  configureHostTimeZone({ file: hostTimeZoneFile });
  // A calendar that follows the host moves with it; tell clients when the
  // host's zone changes so they refetch dates and times.
  {
    let lastHostZone = hostTimeZone();
    const watch = setInterval(() => {
      try {
        const zone = hostTimeZone();
        if (zone === lastHostZone) return;
        lastHostZone = zone;
        const settings = readSettings(db);
        if (settings.enabled && settings.timezoneMode === 'host') {
          notifyCalendarChanged({ everyone: true });
        }
      } catch {
        // Checked again on the next tick.
      }
    }, HOST_TIME_ZONE_CACHE_MS);
    watch.unref?.();
  }

  function removeStoredFiles(relativePaths) {
    if (!attachments) return;
    const root = path.resolve(attachments.root);
    for (const relativePath of relativePaths) {
      const absolute = path.resolve(attachments.dataRoot, relativePath);
      if (!absolute.startsWith(`${root}${path.sep}`)) continue;
      fs.unlink(absolute, () => {});
    }
  }

  function viewerFor(req) {
    return { userId: req.auth.user.id, signUrl: attachments?.sign };
  }

  if (attachments) {
    const sweep = () => {
      try {
        removeStoredFiles(takeOrphanedAttachments(db));
      } catch {
        // Retried on the next sweep.
      }
    };
    const timer = setInterval(sweep, 60 * 60 * 1000);
    timer.unref?.();
    setImmediate(sweep);
  }

  function fail(res, error) {
    if (error?.calendar) {
      return apiError(
        res,
        error.calendar.status,
        error.calendar.code,
        error.calendar.message,
      );
    }
    throw error;
  }

  function requireAccess(kind) {
    return (req, res, next) => {
      const settings = readSettings(db);
      const access = accessFor(req.auth.user, settings);
      if (!access.canView) {
        // The same answer whether the calendar is off or hidden from this
        // role, so its existence is not disclosed.
        return apiError(
          res,
          403,
          'calendar_unavailable',
          'This server calendar is not available to you.',
        );
      }
      if (kind === 'edit' && !access.canEdit) {
        return apiError(
          res,
          403,
          'calendar_edit_forbidden',
          'You can view this calendar but not change it.',
        );
      }
      req.calendar = settings;
      next();
    };
  }

  function parseEventId(req, res) {
    const raw = String(req.params.eventId || '');
    if (!/^[0-9]{1,15}$/.test(raw)) {
      apiError(res, 404, 'event_not_found', 'That event could not be found.');
      return null;
    }
    return Number(raw);
  }

  app.get('/api/calendar', authRequired, (req, res) => {
    res.json({
      ok: true,
      calendar: describeCalendarFor(req.auth.user, readSettings(db)),
    });
  });

  app.get('/api/calendar/timezones', authRequired, managerOnly, (_req, res) => {
    res.json({ ok: true, timezones: listTimeZones() });
  });

  app.patch(
    '/api/calendar/settings',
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
      notifyCalendarChanged({ everyone: true });
      return res.json({
        ok: true,
        calendar: describeCalendarFor(req.auth.user, settings),
      });
    },
  );

  app.get(
    '/api/calendar/events',
    authRequired,
    requireAccess('view'),
    (req, res) => {
      try {
        const events = listEvents(db, {
          from: String(req.query.from || ''),
          to: String(req.query.to || ''),
          timeZone: req.calendar.timezone,
          viewer: viewerFor(req),
        });
        return res.json({
          ok: true,
          timezone: req.calendar.timezone,
          events,
        });
      } catch (error) {
        return fail(res, error);
      }
    },
  );

  app.post(
    '/api/calendar/events',
    authRequired,
    requireAccess('edit'),
    contentRateLimit,
    (req, res) => {
      if (!requireDurableStorage(req, res)) return undefined;
      try {
        const input = normalizeEventInput(req.body, req.calendar.timezone);
        const event = db.transaction(() =>
          createEvent(db, {
            input,
            userId: req.auth.user.id,
            timeZone: req.calendar.timezone,
            viewer: viewerFor(req),
          }),
        )();
        notifyCalendarChanged({ everyone: false });
        return res.status(201).json({ ok: true, event });
      } catch (error) {
        return fail(res, error);
      }
    },
  );

  app.patch(
    '/api/calendar/events/:eventId',
    authRequired,
    requireAccess('edit'),
    contentRateLimit,
    (req, res) => {
      const id = parseEventId(req, res);
      if (id === null) return undefined;
      if (!requireDurableStorage(req, res)) return undefined;
      try {
        const input = normalizeEventInput(req.body, req.calendar.timezone);
        const updated = db.transaction(() =>
          updateEvent(db, {
            id,
            input,
            userId: req.auth.user.id,
            timeZone: req.calendar.timezone,
            viewer: viewerFor(req),
          }),
        )();
        if (!updated) {
          return apiError(
            res,
            404,
            'event_not_found',
            'That event could not be found.',
          );
        }
        removeStoredFiles(updated.removedPaths);
        notifyCalendarChanged({ everyone: false });
        return res.json({ ok: true, event: updated.event });
      } catch (error) {
        return fail(res, error);
      }
    },
  );

  app.delete(
    '/api/calendar/events/:eventId',
    authRequired,
    requireAccess('edit'),
    contentRateLimit,
    (req, res) => {
      const id = parseEventId(req, res);
      if (id === null) return undefined;
      const removedPaths = db.transaction(() => deleteEvent(db, id))();
      if (removedPaths === null) {
        return apiError(
          res,
          404,
          'event_not_found',
          'That event could not be found.',
        );
      }
      removeStoredFiles(removedPaths);
      notifyCalendarChanged({ everyone: false });
      return res.json({ ok: true });
    },
  );

  if (!attachments) return;

  // Uploads a file for an event that is being written. It stays pending until
  // an event is saved with its id, and is removed after a day otherwise.
  app.post(
    '/api/calendar/attachments',
    authRequired,
    requireAccess('edit'),
    attachments.uploadRateLimit,
    attachments.upload,
    (req, res) => {
      const uploadedFile = req.file;
      if (!uploadedFile) {
        return apiError(res, 400, 'missing_file', 'No file was uploaded.');
      }
      const discard = () => fs.unlink(uploadedFile.path, () => {});
      if (!requireDurableStorage(req, res, { uploadedFile, incomingBytes: 0 })) {
        return undefined;
      }
      let checked;
      try {
        checked = attachments.validateUpload(uploadedFile, {
          storedBytes: calendarAttachmentBytes(db),
        });
      } catch (error) {
        discard();
        return fail(res, error);
      }
      const relativePath = path.relative(attachments.dataRoot, uploadedFile.path);
      let row;
      try {
        const name = [...String(uploadedFile.originalname || 'file')]
          .filter((char) => char >= ' ' && char !== '\u007f')
          .join('')
          .slice(0, 200) || 'file';
        const result = db
          .prepare(`
            INSERT INTO calendar_attachments (
              event_id, uploader_user_id, kind, original_name, relative_path,
              mime_type, size_bytes, position, created_at
            )
            VALUES (NULL, ?, ?, ?, ?, ?, ?, 0, ?)
          `)
          .run(
            req.auth.user.id,
            checked.kind,
            name,
            relativePath,
            checked.mimeType,
            uploadedFile.size,
            new Date().toISOString(),
          );
        row = db
          .prepare('SELECT * FROM calendar_attachments WHERE id = ?')
          .get(result.lastInsertRowid);
      } catch (error) {
        discard();
        throw error;
      }
      return res.status(201).json({
        ok: true,
        attachment: serializeAttachment(row, req.auth.user.id, attachments.sign),
      });
    },
  );

  // Serves an attachment through a short-lived signed link, so images can be
  // loaded without the session token. The account behind the link must still
  // be able to view the calendar.
  app.get(
    '/api/calendar/attachments/:attachmentId/content',
    attachments.downloadRateLimit,
    (req, res) => {
      const denied = () =>
        apiError(
          res,
          403,
          'attachment_access_denied',
          'This attachment is not available to that account.',
        );
      const raw = String(req.params.attachmentId || '');
      if (!/^[0-9]{1,15}$/.test(raw)) return denied();
      const attachmentId = Number(raw);
      const userId = Number(req.query.user);
      const expires = Number(req.query.expires);
      if (
        !attachments.verifyGrant({
          attachmentId,
          userId,
          expires,
          signature: String(req.query.signature || ''),
        })
      ) {
        return denied();
      }
      const user = attachments.activeUser(userId);
      if (!user || !accessFor(user, readSettings(db)).canView) {
        return denied();
      }
      const row = db
        .prepare('SELECT * FROM calendar_attachments WHERE id = ?')
        .get(attachmentId);
      if (
        !row ||
        (row.event_id === null && Number(row.uploader_user_id) !== userId)
      ) {
        return apiError(res, 404, 'attachment_not_found', 'Attachment not found.');
      }
      const root = path.resolve(attachments.root);
      const absolute = path.resolve(attachments.dataRoot, row.relative_path);
      if (!absolute.startsWith(`${root}${path.sep}`)) return denied();
      res.setHeader('Content-Type', row.mime_type);
      res.setHeader('X-Content-Type-Options', 'nosniff');
      res.setHeader(
        'Content-Disposition',
        `inline; filename*=UTF-8''${encodeURIComponent(row.original_name)}`,
      );
      res.setHeader(
        'Cache-Control',
        `private, max-age=${Math.max(
          0,
          Math.min(3600, expires - Math.floor(Date.now() / 1000)),
        )}`,
      );
      return res.sendFile(absolute);
    },
  );
}

module.exports = {
  CALENDAR_ROLES,
  MAX_EVENT_ATTACHMENTS,
  calendarAttachmentBytes,
  configureHostTimeZone,
  hostTimeZone,
  takeOrphanedAttachments,
  MAX_QUERY_RANGE_DAYS,
  accessFor,
  createCalendarTables,
  describeCalendarFor,
  formatWall,
  isValidTimeZone,
  listTimeZones,
  readSettings,
  registerCalendarRoutes,
  wallToUtcMs,
};
