'use strict';

// Server calendar: one optional calendar per server, with a server time zone,
// role-based view and edit permissions, and plaintext events stored in the
// server database. Timed events are stored as UTC instants; all-day events are
// stored as calendar dates. The server does every time-zone conversion so the
// desktop client needs no time-zone database.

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
const DAY_MS = 24 * 60 * 60 * 1000;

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
  `);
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
  return {
    enabled: Number(row.enabled) === 1,
    timezone: isValidTimeZone(row.timezone) ? row.timezone : 'UTC',
    viewRoles,
    editRoles,
    updatedAt: row.updated_at,
  };
}

function accessFor(user, settings) {
  const role = String(user?.role || '');
  const owner = role === 'owner';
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
    next.timezone = body.timezone;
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
    SET enabled = ?, timezone = ?, view_roles_json = ?, edit_roles_json = ?,
        updated_at = ?
    WHERE id = 1
  `).run(
    next.enabled ? 1 : 0,
    next.timezone,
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

function serializeEvent(row, timeZone) {
  const allDay = Number(row.all_day) === 1;
  const base = {
    id: String(row.id),
    title: row.title,
    description: row.description,
    location: row.location,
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

function getEvent(db, id, timeZone) {
  const row = db.prepare(`${EVENT_SELECT} WHERE calendar_events.id = ?`).get(id);
  return row ? serializeEvent(row, timeZone) : null;
}

// Events that touch the inclusive calendar-date range [from, to].
function listEvents(db, { from, to, timeZone }) {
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
  return rows.map((row) => serializeEvent(row, timeZone));
}

function createEvent(db, { input, userId, timeZone }) {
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
        title, description, location, all_day, starts_at, ends_at,
        created_by_user_id, updated_by_user_id, created_at, updated_at
      )
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    `)
    .run(
      input.title,
      input.description,
      input.location,
      input.allDay ? 1 : 0,
      input.startsAt,
      input.endsAt,
      userId,
      userId,
      now,
      now,
    );
  return getEvent(db, result.lastInsertRowid, timeZone);
}

function updateEvent(db, { id, input, userId, timeZone }) {
  const result = db
    .prepare(`
      UPDATE calendar_events
      SET title = ?, description = ?, location = ?, all_day = ?,
          starts_at = ?, ends_at = ?, updated_by_user_id = ?, updated_at = ?
      WHERE id = ?
    `)
    .run(
      input.title,
      input.description,
      input.location,
      input.allDay ? 1 : 0,
      input.startsAt,
      input.endsAt,
      userId,
      new Date().toISOString(),
      id,
    );
  if (result.changes === 0) return null;
  return getEvent(db, id, timeZone);
}

function deleteEvent(db, id) {
  return db.prepare('DELETE FROM calendar_events WHERE id = ?').run(id).changes > 0;
}

// Registers the calendar HTTP API on an Express app.
function registerCalendarRoutes({
  app,
  db,
  authRequired,
  ownerOnly,
  settingsRateLimit,
  contentRateLimit,
  requireDurableStorage,
  apiError,
  notifyCalendarChanged,
}) {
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

  app.get('/api/calendar/timezones', authRequired, ownerOnly, (_req, res) => {
    res.json({ ok: true, timezones: listTimeZones() });
  });

  app.patch(
    '/api/calendar/settings',
    authRequired,
    ownerOnly,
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
        const event = createEvent(db, {
          input: normalizeEventInput(req.body, req.calendar.timezone),
          userId: req.auth.user.id,
          timeZone: req.calendar.timezone,
        });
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
        const event = updateEvent(db, {
          id,
          input: normalizeEventInput(req.body, req.calendar.timezone),
          userId: req.auth.user.id,
          timeZone: req.calendar.timezone,
        });
        if (!event) {
          return apiError(
            res,
            404,
            'event_not_found',
            'That event could not be found.',
          );
        }
        notifyCalendarChanged({ everyone: false });
        return res.json({ ok: true, event });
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
      if (!deleteEvent(db, id)) {
        return apiError(
          res,
          404,
          'event_not_found',
          'That event could not be found.',
        );
      }
      notifyCalendarChanged({ everyone: false });
      return res.json({ ok: true });
    },
  );
}

module.exports = {
  CALENDAR_ROLES,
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
