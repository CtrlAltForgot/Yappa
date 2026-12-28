'use strict';

// Network and process providers for the DJ app. Song matching (dj-match.js)
// is pure and receives these as plain functions, which keeps it testable
// without YouTube access.
//
// Tools come from the backend Docker image (see server/Dockerfile): yt-dlp
// and ytmusicapi in a Python virtual environment, plus FFmpeg. yt-dlp uses
// Node, which the image already has, as its JavaScript runtime for YouTube.
// Audio is fetched once per song into `<data>/dj/cache` as a 320 kbps MP3 so
// every client downloads the same file and plays it from the same position.

const crypto = require('crypto');
const fs = require('fs');
const path = require('path');
const { execFile, spawn } = require('child_process');

const YTDLP = process.env.YAPPA_DJ_YTDLP || 'yt-dlp';
const PYTHON = process.env.YAPPA_DJ_PYTHON || (fs.existsSync('/opt/dj-tools/bin/python') ? '/opt/dj-tools/bin/python' : 'python3');
const FFMPEG = process.env.YAPPA_DJ_FFMPEG || 'ffmpeg';
const FFPROBE = process.env.YAPPA_DJ_FFPROBE || 'ffprobe';
const YTDLP_ARGS = Object.freeze([
  '--ignore-config', '--no-warnings', '--no-cache-dir', '--no-progress',
  '--socket-timeout', '15', '--retries', '2', '--js-runtimes', 'node',
]);
const SEARCH_SCRIPT = path.join(__dirname, 'dj-ytmusic-search.py');
const LYRICS_SCRIPT = path.join(__dirname, 'dj-ytmusic-lyrics.py');
const MAX_DOWNLOAD_BYTES = 150 * 1024 * 1024;
const MP3_BITRATE = '320k';

// Bounds how many helper processes run at once so a burst of searches cannot
// exhaust the server.
class Limiter {
  constructor(max) {
    this.max = max;
    this.active = 0;
    this.waiting = [];
  }

  async run(task) {
    if (this.active >= this.max) {
      if (this.waiting.length >= 50) throw new Error('busy');
      await new Promise((resolve) => this.waiting.push(resolve));
    }
    this.active += 1;
    try {
      return await task();
    } finally {
      this.active -= 1;
      this.waiting.shift()?.();
    }
  }
}

// Failures are logged without arguments or URLs (they can carry signed
// media credentials): only yt-dlp's error line, with links removed.
let logger = () => {};
function setLogger(fn) {
  logger = typeof fn === 'function' ? fn : () => {};
}

function helperProblem(error) {
  const line = String(error?.stderr || error?.message || '')
    .split(/\r?\n/).map((l) => l.trim()).filter(Boolean)
    .find((l) => /error/i.test(l)) || String(error?.message || 'failed');
  return line.replace(/https?:\/\/\S+/g, '<link>').slice(0, 300);
}

const lookupLimiter = new Limiter(3);
const downloadLimiter = new Limiter(2);

function run(file, args, { timeout, maxBuffer = 8 * 1024 * 1024 } = {}) {
  return new Promise((resolve, reject) => {
    execFile(file, args, {
      timeout,
      maxBuffer,
      killSignal: 'SIGKILL',
      env: { ...process.env, PYTHONDONTWRITEBYTECODE: '1' },
      windowsHide: true,
    }, (error, stdout, stderr) => {
      if (error) {
        // Never log arguments or stderr: media URLs carry signed credentials.
        const failure = new Error('helper_failed');
        failure.stderr = String(stderr || '').slice(0, 2000);
        return reject(failure);
      }
      resolve(String(stdout));
    });
  });
}

async function toolsAvailable() {
  try {
    await Promise.all([
      run(YTDLP, ['--version'], { timeout: 15000 }),
      run(FFMPEG, ['-version'], { timeout: 15000 }),
      run(FFPROBE, ['-version'], { timeout: 15000 }),
    ]);
    return true;
  } catch {
    return false;
  }
}

function providerError(message, code = 'dj_provider_failed') {
  const error = new Error(message);
  error.djMatch = { status: 502, code, message };
  return error;
}

async function metadata(target, playlist = false) {
  try {
    const stdout = await lookupLimiter.run(() => run(YTDLP, [
      ...YTDLP_ARGS, '--dump-single-json', '--skip-download', '--flat-playlist',
      '--playlist-end', '1001', ...(playlist ? [] : ['--no-playlist']), '--', target,
    ], { timeout: 120000, maxBuffer: 64 * 1024 * 1024 }));
    return JSON.parse(stdout);
  } catch (error) {
    logger('lookup failed', helperProblem(error));
    throw providerError('The music provider could not load this request. It may be unavailable or blocking this server; try another link.');
  }
}

const musicCache = new Map();
const MUSIC_CACHE_MS = 5 * 60_000;

async function searchMusic(query) {
  const key = String(query || '').trim().toLocaleLowerCase();
  if (!key) return [];
  const cached = musicCache.get(key);
  if (cached && cached.expires > Date.now()) return cached.promise;
  const promise = lookupLimiter.run(() => run(PYTHON, [SEARCH_SCRIPT, String(query)], { timeout: 20000, maxBuffer: 1024 * 1024 }))
    .then((stdout) => {
      const rows = JSON.parse(stdout);
      return Array.isArray(rows)
        ? rows.filter((row) => row && /^[\w-]{11}$/.test(row.id) && row.available !== false)
        : [];
    })
    .catch((error) => {
      logger('YouTube Music search failed', helperProblem(error));
      return [];
    });
  if (musicCache.size >= 200) musicCache.delete(musicCache.keys().next().value);
  musicCache.set(key, { expires: Date.now() + MUSIC_CACHE_MS, promise });
  return promise;
}

// JSON from the cover (dj-artwork.js) and lyrics (dj-lyrics.js) lookup
// services. Requests to each
// host are spaced out: Apple allows roughly 20 searches a minute per address.
const JSON_HOSTS = Object.freeze({ 'itunes.apple.com': 3200, 'api.deezer.com': 250, 'lrclib.net': 250 });
const jsonQueues = new Map();

function fetchJson(target) {
  const url = new URL(target);
  const gap = JSON_HOSTS[url.hostname];
  if (url.protocol !== 'https:' || url.port || gap == null) return Promise.reject(new Error('host_not_allowed'));
  const queue = jsonQueues.get(url.hostname) || { tail: Promise.resolve(), waiting: 0 };
  jsonQueues.set(url.hostname, queue);
  if (queue.waiting >= 30) return Promise.reject(new Error('busy'));
  queue.waiting += 1;
  const result = queue.tail.then(async () => {
    const res = await fetch(url, {
      headers: { Accept: 'application/json', 'User-Agent': 'Mozilla/5.0 (compatible; music-cover-lookup)' },
      // LRCLIB's search can take several seconds.
      signal: AbortSignal.timeout(url.hostname === 'lrclib.net' ? 15000 : 8000),
      redirect: 'error',
    });
    // LRCLIB answers "no such song" with a 404.
    if (res.status === 404 && url.hostname === 'lrclib.net') return null;
    if (!res.ok) throw new Error(`lookup_http_${res.status}`);
    const text = await res.text();
    if (text.length > 2 * 1024 * 1024) throw new Error('lookup_too_large');
    const data = JSON.parse(text);
    // Deezer reports failures (rate limit, unknown ISRC) inside a 200 reply.
    if (data?.error) {
      if (Number(data.error.code) === 800) return null;
      throw new Error('lookup_refused');
    }
    return data;
  });
  queue.tail = result.catch(() => {}).then(() => {
    queue.waiting -= 1;
    return new Promise((resolve) => {
      const timer = setTimeout(resolve, gap);
      timer.unref?.();
    });
  });
  return result;
}

function findArtwork(song) {
  return require('./dj-artwork').findArtwork(song, { fetchJson, searchMusic });
}

async function videoLyrics(videoId) {
  if (!/^[\w-]{11}$/.test(String(videoId || ''))) return null;
  try {
    return JSON.parse(await lookupLimiter.run(() => run(PYTHON, [LYRICS_SCRIPT, videoId], { timeout: 20000, maxBuffer: 1024 * 1024 })));
  } catch (error) {
    logger('YouTube Music lyrics failed', helperProblem(error));
    throw error;
  }
}

function findLyrics(request) {
  return require('./dj-lyrics').findLyrics(request, { fetchJson, videoLyrics });
}

let spotifyClient = null;
function spotifyData(url) {
  if (!spotifyClient) {
    const spotifyInfo = require('spotify-url-info');
    spotifyClient = spotifyInfo(async (target, options) => {
      const host = new URL(target).hostname;
      if (!['open.spotify.com', 'embed.spotify.com'].includes(host)) {
        throw new Error('Invalid Spotify metadata host.');
      }
      const res = await fetch(target, { ...options, signal: AbortSignal.timeout(15000), redirect: 'error' });
      if (!res.ok) throw new Error('Spotify metadata is temporarily unavailable.');
      return res;
    });
  }
  return spotifyClient.getData(url);
}

function removeQuietly(file) {
  try {
    fs.rmSync(file, { force: true });
  } catch {}
}

async function probeDurationMs(file) {
  const stdout = await run(FFPROBE, [
    '-v', 'error', '-show_entries', 'format=duration',
    '-of', 'default=noprint_wrappers=1:nokey=1', file,
  ], { timeout: 30000 });
  const seconds = Number(stdout.trim());
  if (!Number.isFinite(seconds) || seconds <= 0) throw new Error('probe_failed');
  return Math.round(seconds * 1000);
}

function transcode(input, output, maxSeconds) {
  return new Promise((resolve, reject) => {
    const child = spawn(FFMPEG, [
      '-hide_banner', '-loglevel', 'error', '-nostdin', '-y',
      '-i', input, '-map', '0:a:0', '-vn', '-sn', '-dn', '-map_metadata', '-1',
      '-t', String(maxSeconds + 5),
      '-c:a', 'libmp3lame', '-b:a', MP3_BITRATE, '-ar', '48000', '-ac', '2',
      '-f', 'mp3', output,
    ], { stdio: ['ignore', 'ignore', 'ignore'], windowsHide: true });
    const timer = setTimeout(() => child.kill('SIGKILL'), 5 * 60_000);
    child.on('error', (error) => {
      clearTimeout(timer);
      reject(error);
    });
    child.on('close', (code) => {
      clearTimeout(timer);
      if (code === 0) resolve();
      else reject(new Error('transcode_failed'));
    });
  });
}

// Fetches one song and leaves `<cacheRoot>/<key>.mp3`. Returns its length.
async function prepareAudio(url, { cacheRoot, workRoot, key, maxSeconds }) {
  const output = path.join(cacheRoot, `${key}.mp3`);
  if (fs.existsSync(output)) {
    return { file: output, durationMs: await probeDurationMs(output) };
  }
  return downloadLimiter.run(async () => {
    const stem = crypto.randomBytes(12).toString('hex');
    const pattern = path.join(workRoot, `${stem}.%(ext)s`);
    const temp = path.join(workRoot, `${stem}.out.mp3`);
    try {
      const printed = await run(YTDLP, [
        ...YTDLP_ARGS, '--no-playlist', '-f', 'bestaudio/best',
        '--max-filesize', String(MAX_DOWNLOAD_BYTES),
        '--match-filters', `!is_live & duration <=? ${Math.floor(maxSeconds)}`,
        '--no-part', '--no-mtime', '-o', pattern,
        '--print', 'after_move:filepath', '--', url,
      ], { timeout: 4 * 60_000, maxBuffer: 1024 * 1024 });
      const downloaded = printed.split(/\r?\n/).map((line) => line.trim()).filter(Boolean).at(-1);
      const resolvedWork = path.resolve(workRoot);
      if (!downloaded || !path.resolve(downloaded).startsWith(`${resolvedWork}${path.sep}`) || !fs.existsSync(downloaded)) {
        throw new Error('download_missing');
      }
      try {
        await transcode(downloaded, temp, maxSeconds);
      } finally {
        removeQuietly(downloaded);
      }
      const durationMs = await probeDurationMs(temp);
      fs.renameSync(temp, output);
      return { file: output, durationMs };
    } catch (error) {
      logger('song download failed', helperProblem(error));
      removeQuietly(temp);
      for (const name of fs.readdirSync(workRoot)) {
        if (name.startsWith(stem)) removeQuietly(path.join(workRoot, name));
      }
      throw error;
    }
  });
}

module.exports = {
  Limiter,
  MP3_BITRATE,
  fetchJson,
  findArtwork,
  findLyrics,
  metadata,
  prepareAudio,
  searchMusic,
  setLogger,
  spotifyData,
  toolsAvailable,
};
