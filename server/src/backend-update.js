'use strict';

// Owner-triggered and automatic backend updates.
//
// The backend never updates itself and has no access to Docker or the host.
// It only writes a small request file into its own data folder. The host-side
// helper (server/backend-updater.sh, run by root's cron) picks the request up,
// resolves and verifies the newest published release on its own, runs
// update-in-place.sh, and reports progress back through a status file that it
// replaces atomically. See docs/maintainers/BACKEND_UPDATES.md.

const crypto = require('crypto');
const fs = require('fs');
const path = require('path');

const REQUEST_FILE = 'backend-update-request.json';
const STATUS_FILE = 'backend-update-status.json';
const SETTINGS_FILE = 'backend-update-settings.json';
const INFO_FILE = 'backend-info.json';

const TAG_PATTERN = /^v[0-9]+\.[0-9]+\.[0-9]+(-dev\.[0-9]{8}(\.[0-9]+)?)?$/;
const COMMIT_PATTERN = /^[a-f0-9]{40}$/;
const BODY_COMMIT_PATTERN = /Exact source commit:\s*`?([a-f0-9]{40})`?/;
const STATES = new Set([
  'idle',
  'updating',
  'succeeded',
  'failed',
  'rolled_back',
  'up_to_date',
]);

// The helper writes a heartbeat every minute from cron.
const HELPER_STALE_MS = 5 * 60 * 1000;
// A single update (download, image build, data copy, restart) is bounded.
const UPDATE_STALE_MS = 60 * 60 * 1000;
// A request the helper has not collected within this time is withdrawn.
const REQUEST_STALE_MS = 10 * 60 * 1000;
const RELEASE_CACHE_MS = 60 * 60 * 1000;
const RELEASE_REFRESH_MIN_MS = 60 * 1000;
const AUTO_CHECK_INTERVAL_MS = 60 * 60 * 1000;
const AUTO_FIRST_CHECK_MS = 2 * 60 * 1000;

function shortText(value, max = 300) {
  if (typeof value !== 'string') return null;
  const text = value.replace(/[^\x20-\x7e]/g, '').trim();
  if (!text) return null;
  return text.slice(0, max);
}

function isoOrNull(value) {
  if (typeof value !== 'string') return null;
  const time = Date.parse(value);
  return Number.isFinite(time) ? new Date(time).toISOString() : null;
}

function readSmallJson(filePath, maxBytes = 16 * 1024) {
  try {
    const stat = fs.lstatSync(filePath);
    if (!stat.isFile() || stat.size > maxBytes) return null;
    return JSON.parse(fs.readFileSync(filePath, 'utf8'));
  } catch (_) {
    return null;
  }
}

function writeJsonAtomically(filePath, value) {
  const temp = `${filePath}.${crypto.randomBytes(6).toString('hex')}.tmp`;
  fs.writeFileSync(temp, `${JSON.stringify(value, null, 2)}\n`, {
    mode: 0o644,
    flag: 'wx',
  });
  fs.renameSync(temp, filePath);
}

// Orders release tags by version. GitHub's release list is not in release
// order (it sorts ".9" before ".10"), so the newest release is chosen by tag.
function tagSortKey(tag) {
  const match = TAG_PATTERN.exec(tag);
  if (!match) return null;
  const numbers = tag.slice(1).split(/[.-]/).filter((part) => /^\d+$/.test(part));
  const [major, minor, patch, date = null, build = '0'] = numbers;
  // A release without "-dev" is newer than every dev build of that version.
  return [
    Number(major),
    Number(minor),
    Number(patch),
    date === null ? Number.MAX_SAFE_INTEGER : Number(date),
    Number(build),
  ];
}

function compareTags(left, right) {
  const a = tagSortKey(left);
  const b = tagSortKey(right);
  for (let index = 0; index < a.length; index += 1) {
    if (a[index] !== b[index]) return a[index] - b[index];
  }
  return 0;
}

function parseLatestRelease(releases, repository) {
  if (!Array.isArray(releases)) return null;
  const pagePrefix = `https://github.com/${repository}/releases/`;
  let newest = null;
  for (const entry of releases) {
    if (!entry || typeof entry !== 'object' || entry.draft === true) continue;
    const tag = String(entry.tag_name || '');
    if (!TAG_PATTERN.test(tag)) continue;
    let commit = String(entry.target_commitish || '').toLowerCase();
    if (!COMMIT_PATTERN.test(commit)) {
      const match = BODY_COMMIT_PATTERN.exec(String(entry.body || ''));
      if (!match) continue;
      commit = match[1];
    }
    if (newest && compareTags(tag, newest.tag) <= 0) continue;
    const pageUrl = String(entry.html_url || '');
    newest = {
      tag,
      commit,
      publishedAt: isoOrNull(entry.published_at),
      url: pageUrl.startsWith(pagePrefix) ? pageUrl : null,
    };
  }
  return newest;
}

function createBackendUpdater({
  dataDir,
  repository = 'CtrlAltForgot/Yappa',
  releasesUrl = null,
  fetchImpl = globalThis.fetch,
  now = () => Date.now(),
  log = (line) => console.log(line),
}) {
  const requestPath = path.join(dataDir, REQUEST_FILE);
  const statusPath = path.join(dataDir, STATUS_FILE);
  const settingsPath = path.join(dataDir, SETTINGS_FILE);
  const latestUrl =
    releasesUrl ||
    `https://api.github.com/repos/${repository}/releases?per_page=100`;

  let releaseCache = null;
  let releaseCheckedAt = 0;
  let releaseError = null;
  let releaseInFlight = null;
  let autoTimer = null;
  let autoFirstTimer = null;

  function writeBackendInfo({ schemaVersion }) {
    try {
      writeJsonAtomically(path.join(dataDir, INFO_FILE), {
        schemaVersion,
        startedAt: new Date(now()).toISOString(),
      });
    } catch (_) {
      log('[backend-update] could not record the database version.');
    }
  }

  function readSettings() {
    const raw = readSmallJson(settingsPath) || {};
    return {
      autoUpdate: raw.autoUpdate === true,
      updatedAt: isoOrNull(raw.updatedAt),
    };
  }

  function writeSettings({ autoUpdate }) {
    writeJsonAtomically(settingsPath, {
      autoUpdate: autoUpdate === true,
      updatedAt: new Date(now()).toISOString(),
    });
    return readSettings();
  }

  function readHelperStatus() {
    const raw = readSmallJson(statusPath);
    if (!raw || typeof raw !== 'object' || raw.schema !== 1) return null;
    const state = STATES.has(raw.state) ? raw.state : 'idle';
    const tagOrNull = (value) =>
      typeof value === 'string' && TAG_PATTERN.test(value) ? value : null;
    const commitOrNull = (value) =>
      typeof value === 'string' && COMMIT_PATTERN.test(value) ? value : null;
    return {
      helperVersion: Number.isSafeInteger(raw.helperVersion)
        ? raw.helperVersion
        : null,
      heartbeatAt: isoOrNull(raw.heartbeatAt),
      state,
      phase: shortText(raw.phase, 200),
      error: shortText(raw.error, 400),
      requestId: shortText(raw.requestId, 64),
      requestMode: raw.requestMode === 'auto' ? 'auto' : 'manual',
      startedAt: isoOrNull(raw.startedAt),
      finishedAt: isoOrNull(raw.finishedAt),
      targetTag: tagOrNull(raw.targetTag),
      targetCommit: commitOrNull(raw.targetCommit),
      installedTag: tagOrNull(raw.installedTag),
      installedCommit: commitOrNull(raw.installedCommit),
      installedAt: isoOrNull(raw.installedAt),
    };
  }

  function readPendingRequest() {
    const raw = readSmallJson(requestPath, 2048);
    if (!raw || typeof raw.requestId !== 'string') return null;
    const requestedAt = isoOrNull(raw.requestedAt);
    if (
      requestedAt &&
      now() - Date.parse(requestedAt) > REQUEST_STALE_MS
    ) {
      // The helper stopped running; withdraw so the owner can try again.
      try {
        fs.unlinkSync(requestPath);
      } catch (_) {
        // Already collected.
      }
      return null;
    }
    return {
      requestId: raw.requestId,
      mode: raw.mode === 'auto' ? 'auto' : 'manual',
      requestedAt,
    };
  }

  function helperConnected(status) {
    if (!status?.heartbeatAt) return false;
    const age = now() - Date.parse(status.heartbeatAt);
    if (age <= HELPER_STALE_MS) return true;
    // While the helper is busy updating, cron runs skip the heartbeat, and the
    // backend itself is restarted; allow the whole update window.
    return (
      status.state === 'updating' &&
      status.startedAt != null &&
      now() - Date.parse(status.startedAt) <= UPDATE_STALE_MS
    );
  }

  async function fetchLatestRelease({ force = false } = {}) {
    const age = now() - releaseCheckedAt;
    if (releaseCheckedAt && age < RELEASE_CACHE_MS && !force) {
      return releaseCache;
    }
    if (releaseCheckedAt && age < RELEASE_REFRESH_MIN_MS) return releaseCache;
    if (releaseInFlight) return releaseInFlight;
    releaseInFlight = (async () => {
      try {
        const response = await fetchImpl(latestUrl, {
          headers: {
            Accept: 'application/vnd.github+json',
            'User-Agent': 'yappa-backend',
          },
          signal: AbortSignal.timeout(10000),
        });
        if (!response.ok) throw new Error(`status ${response.status}`);
        const text = await response.text();
        if (text.length > 2 * 1024 * 1024) throw new Error('too large');
        releaseCache = parseLatestRelease(JSON.parse(text), repository);
        releaseError = null;
      } catch (_) {
        releaseError = 'GitHub could not be reached to check for updates.';
      } finally {
        releaseCheckedAt = now();
        releaseInFlight = null;
      }
      return releaseCache;
    })();
    return releaseInFlight;
  }

  function describe() {
    const status = readHelperStatus();
    const pending = readPendingRequest();
    const settings = readSettings();
    const installed =
      status?.installedTag && status?.installedCommit
        ? {
            tag: status.installedTag,
            commit: status.installedCommit,
            installedAt: status.installedAt,
          }
        : null;
    const latest = releaseCache;
    const connected = helperConnected(status);
    return {
      helper: {
        installed: status != null,
        connected,
        version: status?.helperVersion ?? null,
        lastSeenAt: status?.heartbeatAt ?? null,
      },
      installed,
      latest,
      latestCheckedAt: releaseCheckedAt
        ? new Date(releaseCheckedAt).toISOString()
        : null,
      latestError: releaseError,
      updateAvailable:
        latest != null && (installed == null || installed.commit !== latest.commit),
      autoUpdate: settings.autoUpdate,
      pendingRequest: pending,
      progress: status
        ? {
            state: status.state,
            phase: status.phase,
            error: status.error,
            requestId: status.requestId,
            requestMode: status.requestMode,
            startedAt: status.startedAt,
            finishedAt: status.finishedAt,
            targetTag: status.targetTag,
            targetCommit: status.targetCommit,
          }
        : null,
    };
  }

  function updateError(status, code, message) {
    const error = new Error(message);
    error.backendUpdate = { status, code, message };
    return error;
  }

  function requestUpdate({ mode = 'manual' } = {}) {
    const status = readHelperStatus();
    if (!helperConnected(status)) {
      throw updateError(
        409,
        'updater_not_installed',
        'The host updater is not running on this server yet. Install it once on the server; see the Yappa deployment guide.',
      );
    }
    if (status.state === 'updating') {
      throw updateError(409, 'update_in_progress', 'An update is already running.');
    }
    if (readPendingRequest()) {
      throw updateError(409, 'update_already_requested', 'An update has already been requested.');
    }
    const requestId = crypto.randomBytes(16).toString('base64url');
    const requestedAt = new Date(now()).toISOString();
    writeJsonAtomically(requestPath, {
      requestId,
      mode: mode === 'auto' ? 'auto' : 'manual',
      requestedAt,
    });
    log(`[backend-update] update requested (mode=${mode === 'auto' ? 'auto' : 'manual'}).`);
    return { requestId, requestedAt };
  }

  async function autoUpdateTick() {
    try {
      if (!readSettings().autoUpdate) return;
      const status = readHelperStatus();
      if (!helperConnected(status) || status.state === 'updating') return;
      if (readPendingRequest()) return;
      const latest = await fetchLatestRelease({ force: true });
      if (!latest) return;
      if (status.installedCommit === latest.commit) return;
      // Never retry automatically a release that already failed here; the
      // owner can still start it by hand.
      if (
        status.targetCommit === latest.commit &&
        (status.state === 'failed' || status.state === 'rolled_back')
      ) {
        return;
      }
      requestUpdate({ mode: 'auto' });
    } catch (_) {
      log('[backend-update] automatic update check failed.');
    }
  }

  function startAutoUpdates() {
    stopAutoUpdates();
    autoFirstTimer = setTimeout(autoUpdateTick, AUTO_FIRST_CHECK_MS);
    autoFirstTimer.unref?.();
    autoTimer = setInterval(autoUpdateTick, AUTO_CHECK_INTERVAL_MS);
    autoTimer.unref?.();
  }

  function stopAutoUpdates() {
    if (autoFirstTimer) clearTimeout(autoFirstTimer);
    if (autoTimer) clearInterval(autoTimer);
    autoFirstTimer = null;
    autoTimer = null;
  }

  return {
    describe,
    writeBackendInfo,
    fetchLatestRelease,
    readSettings,
    writeSettings,
    requestUpdate,
    autoUpdateTick,
    startAutoUpdates,
    stopAutoUpdates,
  };
}

function registerBackendUpdateRoutes({
  app,
  updater,
  authRequired,
  ownerOnly,
  rateLimit,
  apiError,
}) {
  function fail(res, error) {
    if (error?.backendUpdate) {
      const { status, code, message } = error.backendUpdate;
      return apiError(res, status, code, message);
    }
    throw error;
  }

  app.get(
    '/api/server/backend-update',
    authRequired,
    ownerOnly,
    async (req, res) => {
      await updater.fetchLatestRelease({ force: req.query.refresh === '1' });
      res.json({ ok: true, update: updater.describe() });
    },
  );

  app.post(
    '/api/server/backend-update',
    authRequired,
    ownerOnly,
    rateLimit,
    (_req, res) => {
      try {
        updater.requestUpdate({ mode: 'manual' });
      } catch (error) {
        return fail(res, error);
      }
      return res.status(202).json({ ok: true, update: updater.describe() });
    },
  );

  app.patch(
    '/api/server/backend-update/settings',
    authRequired,
    ownerOnly,
    rateLimit,
    (req, res) => {
      if (typeof req.body?.autoUpdate !== 'boolean') {
        return apiError(
          res,
          400,
          'invalid_auto_update',
          'autoUpdate must be true or false.',
        );
      }
      updater.writeSettings({ autoUpdate: req.body.autoUpdate });
      if (req.body.autoUpdate) {
        // Check soon rather than waiting for the next hourly check.
        setTimeout(() => updater.autoUpdateTick(), 1000).unref?.();
      }
      return res.json({ ok: true, update: updater.describe() });
    },
  );
}

module.exports = {
  compareTags,
  createBackendUpdater,
  parseLatestRelease,
  registerBackendUpdateRoutes,
  REQUEST_FILE,
  STATUS_FILE,
  SETTINGS_FILE,
  INFO_FILE,
};
