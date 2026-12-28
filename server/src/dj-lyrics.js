'use strict';

// Synced lyrics for the DJ app.
//
//   1. LRCLIB, an open community lyrics database that needs no account.
//   2. YouTube Music's lyrics for the exact upload being played.
//
// Timed lyrics only line up with the recording they were timed to, so they
// count as synced only when that recording is as long as the audio Yappa
// plays (within SYNC_TOLERANCE_SECONDS). Lyrics of another cut are still
// useful to read, so they are kept as plain text without times.
//
// Only the song's artist, title and length (LRCLIB) or its video id (YouTube
// Music) leave the server. `fetchJson` and `videoLyrics` are passed in
// (dj-sources.js) so this stays testable offline.

const match = require('./dj-match');
const { agreement } = require('./dj-artwork');

const SYNC_TOLERANCE_SECONDS = 3;
const MAX_LINES = 600;
const MAX_LINE_LENGTH = 300;

function cleanLine(text) {
  // eslint-disable-next-line no-control-regex
  return String(text ?? '').replace(/[\u0000-\u001f\u007f\u200b-\u200f\u202a-\u202e\u2066-\u2069]/g, ' ')
    .replace(/\s+/g, ' ').trim().slice(0, MAX_LINE_LENGTH);
}

// Orders timed lines and drops what cannot be shown. An empty line is kept:
// it marks where the singing pauses. Null when nothing usable is left.
function tidyLines(lines, durationMs) {
  const kept = lines
    .map(({ at, text }) => ({ at: Math.max(0, Math.round(Number(at))), text: cleanLine(text) }))
    .filter(({ at }) => Number.isFinite(at) && (!durationMs || at < durationMs))
    .sort((a, b) => a.at - b.at)
    .filter((line, index, all) => line.text || (index > 0 && all[index - 1].text))
    .slice(0, MAX_LINES);
  return kept.filter((line) => line.text).length >= 2 ? kept : null;
}

// Reads LRC text: "[mm:ss.xx] words", several times on one line, word times
// in <> (dropped) and an [offset:ms] tag (positive shows lyrics sooner).
function parseLrc(text, durationMs) {
  const lines = [];
  let offset = 0;
  for (const raw of String(text || '').slice(0, 200000).split(/\r?\n/)) {
    const tag = raw.match(/^\s*\[offset:\s*([+-]?\d{1,6})\s*\]/i);
    if (tag) {
      offset = Number(tag[1]);
      continue;
    }
    let rest = raw.trimStart();
    const times = [];
    for (;;) {
      const time = rest.match(/^\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]\s*/);
      if (!time) break;
      times.push(Number(time[1]) * 60000 + Number(time[2]) * 1000 + Number(`0.${time[3] || 0}`) * 1000);
      rest = rest.slice(time[0].length);
    }
    const words = rest.replace(/<\d{1,3}:\d{1,2}(?:[.:]\d{1,3})?>/g, ' ');
    for (const at of times) lines.push({ at, text: words });
  }
  return tidyLines(lines.map(({ at, text: words }) => ({ at: at - offset, text: words })), durationMs);
}

function plainLines(text) {
  const lines = String(text || '').slice(0, 200000).split(/\r?\n/).map(cleanLine)
    .filter((line, index, all) => line || (index > 0 && all[index - 1]))
    .slice(0, MAX_LINES);
  while (lines.length && !lines.at(-1)) lines.pop();
  return lines.length ? lines.map((line) => ({ at: null, text: line })) : null;
}

function readRow(song, row) {
  if (!row || typeof row !== 'object') return null;
  const duration = Number(row.duration) || 0;
  const score = agreement(song, {
    title: row.trackName || row.name,
    artist: row.artistName,
    album: row.albumName,
    duration,
  });
  if (score == null) return null;
  const off = duration && song.duration ? Math.abs(duration - song.duration) : Infinity;
  const fits = off <= SYNC_TOLERANCE_SECONDS;
  const synced = fits && row.syncedLyrics ? parseLrc(row.syncedLyrics, song.duration * 1000) : null;
  const plain = synced ? null : plainLines(row.plainLyrics)
    || (parseLrc(row.syncedLyrics) || []).map(({ text }) => ({ at: null, text }));
  return { off, score, synced, plain: plain?.length ? plain : null, instrumental: row.instrumental === true && fits };
}

const closest = (rows) => rows.sort((a, b) => a.off - b.off || b.score - a.score)[0] || null;

// `song` is dj-match's guessSong() with `duration` set to the length in
// seconds of the audio being played. Returns { synced, instrumental, lines,
// source, complete }; `lines` is null when nothing was found, and `complete`
// is false when a service failed, so the caller tries again soon instead of
// recording "no lyrics exist".
async function findLyrics({ song, videoId }, { fetchJson, videoLyrics }) {
  const names = match.artistNames(song?.artists || []);
  let complete = true;
  let plain = null;
  let instrumental = false;
  const attempt = async (run) => {
    try {
      return await run();
    } catch {
      complete = false;
      return null;
    }
  };

  if (song?.title && names.length && fetchJson) {
    const title = match.coreTitle(song.title);
    const query = (path, values) => `https://lrclib.net/api/${path}?${new URLSearchParams(values)}`;
    const steps = [
      query('get', { track_name: title, artist_name: names[0], duration: String(Math.round(song.duration)) }),
      query('search', { track_name: title, artist_name: names[0] }),
      query('search', { q: `${names[0]} ${title}` }),
    ];
    for (const url of steps) {
      const data = await attempt(() => fetchJson(url));
      const rows = (Array.isArray(data) ? data : [data]).slice(0, 50)
        .map((row) => readRow(song, row)).filter(Boolean);
      const timed = closest(rows.filter((row) => row.synced));
      if (timed) return { synced: true, instrumental: false, lines: timed.synced, source: 'LRCLIB', complete: true };
      plain ||= closest(rows.filter((row) => row.plain))?.plain || null;
      instrumental ||= rows.some((row) => row.instrumental);
    }
  }

  if (videoId && videoLyrics && !instrumental) {
    const found = await attempt(() => videoLyrics(videoId));
    const lines = Array.isArray(found?.lines) ? tidyLines(found.lines, song?.duration ? song.duration * 1000 : 0) : null;
    if (lines) return { synced: true, instrumental: false, lines, source: 'YouTube Music', complete: true };
    if (!plain) {
      const text = plainLines(found?.text);
      if (text) return { synced: false, instrumental: false, lines: text, source: 'YouTube Music', complete };
    }
  }
  if (plain) return { synced: false, instrumental: false, lines: plain, source: 'LRCLIB', complete };
  return { synced: false, instrumental, lines: null, source: instrumental ? 'LRCLIB' : null, complete: complete || instrumental };
}

module.exports = { findLyrics, parseLrc };
