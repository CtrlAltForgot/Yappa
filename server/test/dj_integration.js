'use strict';

// DJ app: schema 15 migration, the Synopti matching port, and the HTTP and
// realtime flow (queue, synced start, votes, voteskip, playlists, autoplay,
// audio access) with fake music providers, so it runs without YouTube.

const assert = require('assert');
const fs = require('fs');
const os = require('os');
const path = require('path');
const express = require('express');

const { createDb, CURRENT_SCHEMA_VERSION } = require('../src/db');
const dj = require('../src/dj');
const match = require('../src/dj-match');
const artwork = require('../src/dj-artwork');
const lyrics = require('../src/dj-lyrics');

const testDir = fs.mkdtempSync(path.join(os.tmpdir(), 'yappa-dj-test-'));

function checkMigration() {
  const dbPath = path.join(testDir, 'schema14.db');
  const defaults = { serverName: 'DJ test', serverDescription: 'Schema 14' };
  let db = createDb(dbPath, defaults);
  db.exec(`
    DROP TABLE dj_history; DROP TABLE dj_playlist_tracks; DROP TABLE dj_playlists;
    DROP TABLE dj_queue; DROP TABLE dj_settings;
    DELETE FROM server_app_placements WHERE app_id = 'dj';
    DELETE FROM schema_migrations WHERE version >= 15;
    INSERT OR IGNORE INTO schema_migrations (version, applied_at) VALUES (14, '2026-12-09T00:00:00.000Z');
  `);
  db.close();
  db = createDb(dbPath, defaults);
  try {
    assert.ok(CURRENT_SCHEMA_VERSION >= 15);
    assert.equal(db.prepare('SELECT MAX(version) AS v FROM schema_migrations').get().v, CURRENT_SCHEMA_VERSION);
    assert.ok(db.prepare("SELECT app_id FROM server_app_placements WHERE app_id = 'dj'").get());
    const settings = dj.readSettings(db);
    assert.equal(settings.enabled, false);
    assert.deepEqual(settings.viewRoles, ['owner', 'member']);
    assert.equal(settings.maxTrackSeconds, 900);
  } finally {
    db.close();
  }
}

function checkInputParsing() {
  assert.deepEqual(match.parseMusicInput('https://youtu.be/dQw4w9WgXcQ'), { kind: 'youtube', url: 'https://www.youtube.com/watch?v=dQw4w9WgXcQ' });
  assert.deepEqual(match.parseMusicInput('https://music.youtube.com/watch?v=dQw4w9WgXcQ&list=x'), { kind: 'youtube', url: 'https://www.youtube.com/watch?v=dQw4w9WgXcQ' });
  assert.equal(match.parseMusicInput('https://open.spotify.com/intl-de/track/1UESI2oDxXpRuekc013MFU').type, 'track');
  assert.equal(match.parseMusicInput('never gonna give you up').kind, 'search');
  for (const bad of ['file:///etc/passwd', 'http://youtube.com/watch?v=dQw4w9WgXcQ', 'https://evil.example/x', '', 'x'.repeat(501), '-rf']) {
    assert.throws(() => match.parseMusicInput(bad), (e) => !!e.djMatch);
  }
}

async function checkSpotifyMatching() {
  const track = {
    title: 'Super Soakers', spotifyTitle: 'Super Soakers', spotifyArtists: ['Sauce Twinz'],
    spotifyExplicit: false, duration: 226, source: 'Spotify match',
  };
  const entries = [
    { id: 'aaaaaaaaaa1', title: 'Super Soakers (Slowed + Reverb)', channel: 'Sauce Twinz', duration: 260 },
    { id: 'aaaaaaaaaa2', title: 'Super Soakers', channel: 'Sauce Twinz - Topic', duration: 225, description: 'Provided to YouTube by Distro' },
    { id: 'aaaaaaaaaa3', title: 'Super Soakers', channel: 'Random Uploads', duration: 400 },
    { id: 'aaaaaaaaaa4', title: 'Totally different song', channel: 'Sauce Twinz', duration: 226 },
    { id: 'aaaaaaaaaa5', title: 'Sauce Twinz - Super Soakers (Clean)', channel: 'Sauce Twinz', duration: 224 },
  ];
  const candidates = await match.matchCandidates(track, {
    metadata: async () => ({ entries }),
    searchMusic: async () => [],
  });
  // The strict match leads; the labelled clean cut is only a last resort
  // behind it, and the slowed edit, wrong length and other song never appear.
  assert.deepEqual(candidates.map((c) => c.url), ['https://www.youtube.com/watch?v=aaaaaaaaaa2', 'https://www.youtube.com/watch?v=aaaaaaaaaa5']);
  assert.deepEqual(candidates.map((c) => c.match.tier), ['strict', 'best-effort']);
  assert.equal(candidates[0].title, 'Super Soakers');
  assert.equal(candidates[0].artist, 'Sauce Twinz');

  // An explicit Spotify track only accepts candidates marked explicit, and
  // YouTube Music's flag counts.
  const explicit = await match.matchCandidates({ ...track, spotifyExplicit: true }, {
    metadata: async () => ({ entries }),
    searchMusic: async () => [{ id: 'aaaaaaaaaa2', title: 'Super Soakers', artists: ['Sauce Twinz'], duration: 225, explicit: true }],
  });
  assert.deepEqual(explicit.map((c) => [c.url.slice(-11), c.match.tier]), [['aaaaaaaaaa2', 'strict'], ['aaaaaaaaaa5', 'best-effort']]);
  // Nothing passes the strict rules: the lenient pass still finds the same
  // version, never the labelled clean edit, a remix or a far-off length.
  const loose = await match.matchCandidates({ ...track, spotifyExplicit: true }, {
    metadata: async () => ({ entries }), searchMusic: async () => [],
  });
  assert.equal(loose[0].url, 'https://www.youtube.com/watch?v=aaaaaaaaaa2');
  assert.equal(loose[0].match.fallback, true);
  assert.equal(loose[0].match.tier, 'close');
  assert.ok(!loose.some((c) => /aaaaaaaaaa[13]/.test(c.url)));
  assert.equal(loose.at(-1).url, 'https://www.youtube.com/watch?v=aaaaaaaaaa5');
  assert.equal(loose.at(-1).match.tier, 'best-effort');
  const unattributed = await match.matchCandidates(
    { title: 'Xtal', spotifyTitle: 'Xtal', spotifyArtists: ['Aphex Twin'], spotifyExplicit: false, duration: 294 },
    {
      metadata: async () => ({ entries: [
        { id: 'bbbbbbbbbb1', title: 'Xtal', channel: 'ambient archive', duration: 291 },
        { id: 'bbbbbbbbbb2', title: 'Xtal (Remix)', channel: 'Aphex Twin', duration: 294 },
        { id: 'bbbbbbbbbb3', title: 'Xtal', channel: 'someone', duration: 200 },
      ] }),
      searchMusic: async () => [],
    },
  );
  assert.deepEqual(unattributed.map((c) => c.url), ['https://www.youtube.com/watch?v=bbbbbbbbbb1']);
  const nothing = await match.matchCandidates({ ...track, spotifyTitle: 'Entirely Other', title: 'Entirely Other' }, {
    metadata: async () => ({ entries }), searchMusic: async () => [],
  });
  assert.equal(nothing.length, 0);

  assert.equal(match.isCleanMatch('Song (Live at Wembley)', 'Song'), false);
  assert.equal(match.isCleanMatch('Song (Live at Wembley)', 'Song - Live'), true);

  const resolved = await match.resolveRequest('https://open.spotify.com/album/1UESI2oDxXpRuekc013MFU', {
    metadata: async () => { throw new Error('unused'); },
    spotifyData: async () => ({
      name: 'Album', trackList: [
        { title: 'One', subtitle: 'Artist A', duration: 200000, isExplicit: true },
        { title: '', subtitle: 'skipped' },
      ],
    }),
  });
  assert.equal(resolved.tracks.length, 1);
  assert.equal(resolved.tracks[0].spotifyExplicit, true);
  assert.equal(resolved.tracks[0].duration, 200);
}

// Songs the stricter rules used to skip: censored titles, featured credits
// in the Spotify title, release notes, differently spelled artists, and
// uploads that only a second round of searches finds.
async function checkHardMatches() {
  const problems = {
    title: "F**kin' Problems (feat. Drake, 2 Chainz & Kendrick Lamar)",
    spotifyTitle: "F**kin' Problems (feat. Drake, 2 Chainz & Kendrick Lamar)",
    spotifyArtists: ['A$AP Rocky', 'Drake', '2 Chainz', 'Kendrick Lamar'],
    spotifyExplicit: true, duration: 234, source: 'Spotify match',
  };
  let found = await match.matchCandidates(problems, {
    metadata: async () => ({ entries: [
      { id: 'ccccccccc01', title: "ASAP Rocky - Fuckin' Problems ft. Drake", channel: 'ASAPROCKYUPTOWN', duration: 240 },
      { id: 'ccccccccc02', title: "Fuckin' Problems (Karaoke Version)", channel: 'Karaoke Hits', duration: 234 },
      { id: 'ccccccccc03', title: "A$AP Rocky - F**kin' Problems (Clean)", channel: 'Radio Edits', duration: 233 },
    ] }),
    searchMusic: async () => [],
  });
  assert.equal(found[0].url, 'https://www.youtube.com/watch?v=ccccccccc01');
  assert.equal(found[0].match.tier, 'close');
  assert.ok(!found.some((c) => c.url.endsWith('ccccccccc02')), 'a karaoke version is never a match');
  assert.equal(found.at(-1).url, 'https://www.youtube.com/watch?v=ccccccccc03');

  // A catalog song supplies the album cover even when the import had none.
  found = await match.matchCandidates(problems, {
    metadata: async () => ({ entries: [] }),
    searchMusic: async () => [{
      id: 'ccccccccc04', title: "F**kin' Problems (feat. Drake, 2 Chainz & Kendrick Lamar)", artists: ['A$AP Rocky'],
      duration: 234, explicit: true, thumbnail: 'https://lh3.googleusercontent.com/cover=w120-h120-l90-rj',
    }],
  });
  assert.equal(found[0].match.tier, 'strict');
  assert.equal(found[0].catalogArtwork, 'https://lh3.googleusercontent.com/cover=w544-h544-l90-rj');
  assert.equal(found[0].artwork, found[0].catalogArtwork);

  // Nothing in the first searches: the second round asks differently.
  const asked = [];
  found = await match.matchCandidates({
    title: 'Heroes - 2017 Remaster', spotifyTitle: 'Heroes - 2017 Remaster', spotifyArtists: ['David Bowie'],
    spotifyExplicit: false, spotifyIsrc: 'USJT11700001', duration: 371,
  }, {
    metadata: async (target) => {
      asked.push(target);
      return target.includes('lyrics')
        ? { entries: [{ id: 'ccccccccc05', title: 'David Bowie Heroes (lyrics)', channel: 'lyric vids', duration: 368 }] }
        : { entries: [] };
    },
    searchMusic: async () => [],
  });
  assert.deepEqual(found.map((c) => c.url), ['https://www.youtube.com/watch?v=ccccccccc05']);
  assert.ok(asked.includes('ytsearch20:David Bowie - Heroes'));
  assert.ok(asked.includes('ytsearch20:"USJT11700001"'));

  // Only a live recording exists: play it instead of skipping. A cover or a
  // remix is still refused.
  found = await match.matchCandidates({
    title: 'Hallelujah', spotifyTitle: 'Hallelujah', spotifyArtists: ['Jeff Buckley'], spotifyExplicit: false, duration: 413,
  }, {
    metadata: async () => ({ entries: [
      { id: 'ccccccccc06', title: 'Jeff Buckley - Hallelujah (Live in Chicago)', channel: 'Jeff Buckley', duration: 480 },
      { id: 'ccccccccc07', title: 'Hallelujah (Jeff Buckley cover)', channel: 'Busker', duration: 410 },
      { id: 'ccccccccc08', title: 'Jeff Buckley - Hallelujah (Club Remix)', channel: 'DJ', duration: 413 },
    ] }),
    searchMusic: async () => [],
  });
  assert.deepEqual(found.map((c) => [c.url.slice(-11), c.match.tier]), [['ccccccccc06', 'best-effort']]);

  // A dead YouTube link is replaced by another upload of the same song.
  const replacement = await match.alternativeCandidates(
    { title: 'Rick Astley - Never Gonna Give You Up (Official Video)', artist: 'Rick Astley', url: 'https://www.youtube.com/watch?v=ccccccccc09', duration: 213 },
    {
      metadata: async () => ({ entries: [
        { id: 'ccccccccc09', title: 'Rick Astley - Never Gonna Give You Up (Official Video)', channel: 'Rick Astley', duration: 213 },
        { id: 'ccccccccc10', title: 'Never Gonna Give You Up', channel: 'Rick Astley - Topic', duration: 214 },
      ] }),
      searchMusic: async () => [],
    },
  );
  assert.deepEqual(replacement.map((c) => c.url), ['https://www.youtube.com/watch?v=ccccccccc10']);
  assert.equal(replacement[0].match.replacement, true);

  assert.equal(match.coreTitle('Come Together - Remastered 2009'), 'Come Together');
  assert.equal(match.coreTitle('Stereo Hearts (feat. Adam Levine)'), 'Stereo Hearts');
  assert.equal(match.titleCoverage('N****s In Paris', ['Niggas in Paris']), 1);
  assert.equal(match.creditsArtist(['Drake'], 'Drakeo the Ruler'), false);
}

// Album covers: what the sources give, and the lookup for the rest.
async function checkArtwork() {
  // Spotify's embed keeps a single track's cover under visualIdentity, on
  // more than one image host; a playlist's own picture is not a song cover.
  const single = match.spotifyTrackFrom({
    name: 'One', artists: [{ name: 'Artist A' }], duration: 200000,
    visualIdentity: { image: [
      { url: 'https://image-cdn-fa.spotifycdn.com/image/small', maxWidth: 64 },
      { url: 'https://image-cdn-fa.spotifycdn.com/image/large', maxWidth: 640 },
    ] },
  }, null, 'https://open.spotify.com/track/1UESI2oDxXpRuekc013MFU');
  assert.equal(single.artwork, 'https://image-cdn-fa.spotifycdn.com/image/large');
  const playlist = { type: 'playlist', coverArt: { sources: [{ url: 'https://i.scdn.co/image/playlist' }] } };
  assert.equal(match.spotifyTrackFrom({ title: 'One', subtitle: 'Artist A' }, playlist, 'x').artwork, null);
  const album = { type: 'album', coverArt: { sources: [{ url: 'https://i.scdn.co/image/album' }] } };
  assert.equal(match.spotifyTrackFrom({ title: 'One', subtitle: 'Artist A' }, album, 'x').artwork, 'https://i.scdn.co/image/album');
  assert.equal(match.safeArtwork('https://i.scdn.co.evil.example/x.jpg'), null);
  assert.equal(match.safeArtwork('https://is1-ssl.mzstatic.com:8443/x.jpg'), null);

  const song = { title: "F**kin' Problems (feat. Drake)", artists: ['A$AP Rocky', 'Drake'], isrc: 'USRC11201241', duration: 234, explicit: true, exact: true };
  const itunes = { results: [
    { trackName: "Fuckin' Problems (Karaoke Version)", artistName: 'ASAP Rocky Tribute', trackTimeMillis: 234000, artworkUrl100: 'https://is1-ssl.mzstatic.com/image/thumb/karaoke/100x100bb.jpg' },
    { trackName: 'Problems', artistName: 'Someone Else', trackTimeMillis: 234000, artworkUrl100: 'https://is1-ssl.mzstatic.com/image/thumb/other/100x100bb.jpg' },
    { trackName: "F**kin' Problems (feat. Drake, 2 Chainz & Kendrick Lamar)", artistName: 'A$AP Rocky', trackTimeMillis: 233900, trackExplicitness: 'explicit', artworkUrl100: 'https://is1-ssl.mzstatic.com/image/thumb/right/100x100bb.jpg' },
  ] };
  const asked = [];
  // The recording code answers first.
  let art = await artwork.findArtwork(song, { fetchJson: async (url) => {
    asked.push(url);
    return { title: "F**kin' Problems", artist: { name: 'A$AP Rocky' }, album: { cover_xl: 'https://cdn-images.dzcdn.net/images/cover/abc/1000x1000-000000-80-0-0.jpg' } };
  } });
  assert.deepEqual(asked, ['https://api.deezer.com/track/isrc:USRC11201241']);
  assert.equal(art.source, 'deezer-isrc');
  assert.equal(art.artwork, 'https://cdn-images.dzcdn.net/images/cover/abc/1000x1000-000000-80-0-0.jpg');
  // Unknown code: the title search picks the right release, at full size.
  art = await artwork.findArtwork(song, { fetchJson: async (url) => (url.includes('itunes') ? itunes : null) });
  assert.deepEqual(art, { artwork: 'https://is1-ssl.mzstatic.com/image/thumb/right/600x600bb.jpg', source: 'itunes', complete: true });
  // Nothing agrees: no cover rather than a wrong one, and YouTube Music is asked last.
  art = await artwork.findArtwork({ ...song, isrc: null }, {
    fetchJson: async (url) => (url.includes('itunes') ? { results: itunes.results.slice(0, 2) } : { data: [] }),
    searchMusic: async () => [{ id: 'ccccccccc11', title: "F**kin' Problems", artists: ['A$AP Rocky'], duration: 234, thumbnail: 'https://lh3.googleusercontent.com/ytm=w60-h60-l90-rj' }],
  });
  assert.equal(art.source, 'ytmusic');
  assert.equal(art.artwork, 'https://lh3.googleusercontent.com/ytm=w544-h544-l90-rj');
  art = await artwork.findArtwork({ ...song, isrc: null }, { fetchJson: async () => ({ results: [], data: [] }) });
  assert.deepEqual(art, { artwork: null, source: null, complete: true });
  // A failing service is reported, so the miss is not remembered.
  art = await artwork.findArtwork(song, { fetchJson: async () => { throw new Error('down'); } });
  assert.deepEqual(art, { artwork: null, source: null, complete: false });
}

// The room: covers reach listeners and history, stored songs without one
// are filled in, and a dead link is replaced instead of skipped.
async function checkRoomCovers() {
  const db = createDb(path.join(testDir, 'covers.db'), { serverName: 'Covers', serverDescription: '' });
  const root = path.join(testDir, 'covers');
  const io = fakeIo();
  const lookedUp = [];
  const providers = {
    ...fakeProviders(testDir),
    metadata: async (target) => (target.startsWith('ytsearch20:')
      ? { entries: [
        { id: 'ddddddddd01', title: 'Artist A - First Song', channel: 'Artist A', duration: 200, thumbnails: [{ url: 'https://i.ytimg.com/vi/ddddddddd01/hq720.jpg' }] },
        { id: 'ddddddddd02', title: 'Dead Song', channel: 'Band B - Topic', duration: 100 },
      ] }
      : { entries: [] }),
    searchMusic: async () => [],
    findArtwork: async (song) => {
      lookedUp.push(song.title);
      if (song.title === 'Down Song') return { artwork: null, source: null, complete: false };
      if (song.title === 'No Cover Song') return { artwork: null, source: null, complete: true };
      return { artwork: `https://is1-ssl.mzstatic.com/image/thumb/${encodeURIComponent(song.title)}/600x600bb.jpg`, source: 'itunes', complete: true };
    },
  };
  try {
    dj.readSettings(db);
    db.prepare('UPDATE dj_settings SET enabled = 1 WHERE id = 1').run();
    const runtime = new dj.DjRuntime({ db, io, cacheRoot: path.join(root, 'cache'), workRoot: path.join(root, 'work'), providers });
    await runtime.checkTools();
    const queue = db.prepare('INSERT INTO dj_queue (position, track_json, queued_by_user_id, created_at) VALUES (?, ?, NULL, ?)');
    const spotify = (title, extra = {}) => ({ title, artist: 'Artist A', spotifyTitle: title, spotifyArtists: ['Artist A'], spotifyExplicit: false, duration: 200, source: 'Spotify match', ...extra });
    const at = new Date().toISOString();
    queue.run(1, JSON.stringify(spotify('First Song')), at);
    // Stored with only a video thumbnail, and its link no longer plays.
    queue.run(2, JSON.stringify({ title: 'Band B - Dead Song (Official Video)', artist: 'Band B', url: 'https://www.youtube.com/watch?v=broken00001', duration: 100, source: 'YouTube', artwork: 'https://i.ytimg.com/vi/broken00001/hq720.jpg' }), at);
    queue.run(3, JSON.stringify(spotify('Own Cover Song', { artwork: 'https://i.scdn.co/image/own' })), at);
    queue.run(4, JSON.stringify(spotify('No Cover Song')), at);
    queue.run(5, JSON.stringify(spotify('Down Song')), at);

    runtime.setListening('s1', 1, true);
    await runtime.chain;
    let state = runtime.snapshot();
    assert.equal(state.current.title, 'First Song');
    assert.equal(state.current.artwork, 'https://is1-ssl.mzstatic.com/image/thumb/First%20Song/600x600bb.jpg');
    assert.equal(JSON.parse(db.prepare('SELECT track_json FROM dj_history ORDER BY id DESC LIMIT 1').get().track_json).artwork, state.current.artwork);

    // The backfill covers the waiting songs; one with its own cover is left alone.
    await runtime.backfillArt();
    state = runtime.snapshot();
    assert.deepEqual(state.queue.map((t) => t.artwork), [
      'https://is1-ssl.mzstatic.com/image/thumb/Dead%20Song/600x600bb.jpg',
      'https://i.scdn.co/image/own',
      null,
      null,
    ]);
    assert.ok(!lookedUp.includes('Own Cover Song'));
    // "No cover exists" is remembered; a failed lookup is retried.
    const before = lookedUp.length;
    await runtime.backfillArt();
    assert.deepEqual(lookedUp.slice(before), ['Down Song']);
    if (runtime.artTimer) clearTimeout(runtime.artTimer);

    // The dead link plays from the other upload of the same song.
    await runtime.enqueueWork(() => runtime.advance('skipped'));
    state = runtime.snapshot();
    assert.equal(state.current.title, 'Band B - Dead Song (Official Video)');
    assert.equal(state.current.matchedTitle, 'Dead Song');
    assert.equal(state.current.artwork, 'https://is1-ssl.mzstatic.com/image/thumb/Dead%20Song/600x600bb.jpg');
    assert.ok(providers.prepared.includes('https://www.youtube.com/watch?v=ddddddddd02'));
    if (runtime.timer) clearTimeout(runtime.timer);
    if (runtime.artTimer) clearTimeout(runtime.artTimer);
  } finally {
    db.close();
  }
}

// Lyrics: reading LRC, only trusting times from a recording of the same
// length, and falling back to the exact upload on YouTube Music. The words
// here are made up.
async function checkLyrics() {
  assert.deepEqual(
    lyrics.parseLrc('[ar:Band]\n[offset:+500]\n[00:10.50] <00:10.50> Paper <00:11.00> boats\n[00:02.5][01:00.000]Hello pond\n[00:20.00]\n[00:21.00]\n[99:00.00]Too late\nno time', 120000),
    [{ at: 2000, text: 'Hello pond' }, { at: 10000, text: 'Paper boats' }, { at: 19500, text: '' }, { at: 59500, text: 'Hello pond' }],
  );
  assert.equal(lyrics.parseLrc('[00:01.00]Only one'), null);
  assert.equal(lyrics.parseLrc('just words\nand more'), null);

  const song = { title: 'Paper Boats (feat. Someone)', artists: ['Band'], duration: 200, exact: true };
  const row = (extra) => ({ trackName: 'Paper Boats', artistName: 'Band', albumName: 'Ponds', duration: 200, instrumental: false, plainLyrics: 'One\nTwo', syncedLyrics: '[00:01.00]One\n[00:02.00]Two', ...extra });
  const asked = [];
  let found = await lyrics.findLyrics({ song, videoId: 'aaaaaaaaaaa' }, {
    fetchJson: async (url) => { asked.push(url); return row(); },
    videoLyrics: async () => { throw new Error('unused'); },
  });
  assert.deepEqual(found, { synced: true, instrumental: false, lines: [{ at: 1000, text: 'One' }, { at: 2000, text: 'Two' }], source: 'LRCLIB', complete: true });
  assert.deepEqual(asked, ['https://lrclib.net/api/get?track_name=Paper+Boats&artist_name=Band&duration=200']);

  // Search picks the recording closest in length; other artists, remixes
  // and cuts of another length never supply times.
  const rows = [
    row({ artistName: 'Other People', syncedLyrics: '[00:01.00]Wrong\n[00:02.00]Song' }),
    row({ trackName: 'Paper Boats (Remix)' }),
    row({ duration: 202.5, syncedLyrics: '[00:03.00]Far\n[00:04.00]Far' }),
    row({ duration: 200.5, syncedLyrics: '[00:05.00]Near\n[00:06.00]Near' }),
  ];
  found = await lyrics.findLyrics({ song }, { fetchJson: async (url) => (url.includes('/get?') ? null : rows) });
  assert.equal(found.lines[0].text, 'Near');
  const longer = async (url) => (url.includes('/get?') ? null : [row({ duration: 230 })]);
  found = await lyrics.findLyrics({ song }, { fetchJson: longer });
  assert.deepEqual(found, { synced: false, instrumental: false, lines: [{ at: null, text: 'One' }, { at: null, text: 'Two' }], source: 'LRCLIB', complete: true });
  found = await lyrics.findLyrics({ song, videoId: 'aaaaaaaaaaa' }, {
    fetchJson: longer, videoLyrics: async () => ({ lines: [{ at: 700, text: 'One' }, { at: 1700, text: 'Two' }] }),
  });
  assert.deepEqual([found.synced, found.source, found.lines[0].at], [true, 'YouTube Music', 700]);

  found = await lyrics.findLyrics({ song }, { fetchJson: async () => [row({ instrumental: true, plainLyrics: null, syncedLyrics: null })] });
  assert.deepEqual([found.instrumental, found.lines, found.complete], [true, null, true]);
  found = await lyrics.findLyrics({ song }, { fetchJson: async () => null });
  assert.deepEqual(found, { synced: false, instrumental: false, lines: null, source: null, complete: true });
  found = await lyrics.findLyrics({ song }, { fetchJson: async () => { throw new Error('down'); } });
  assert.equal(found.complete, false);
}

// ---- HTTP flow with fake providers ----

function fakeIo() {
  const sockets = new Map();
  return {
    sockets: { sockets },
    emitted: [],
    emit(event, payload) {
      this.emitted.push({ event, payload });
    },
    add(id, user) {
      const socket = {
        id, user, received: [],
        handlers: {},
        emit(event, payload) { this.received.push({ event, payload }); },
        on(event, handler) { this.handlers[event] = handler; },
      };
      sockets.set(id, socket);
      return socket;
    },
  };
}

function fakeProviders(dir) {
  const prepared = [];
  const lyricsAsked = [];
  return {
    prepared,
    lyricsAsked,
    findLyrics: async (request) => {
      lyricsAsked.push(request);
      if (request.videoId !== 'aaaaaaaaaaa') return { synced: false, instrumental: false, lines: null, source: null, complete: false };
      return { synced: true, instrumental: false, lines: [{ at: 500, text: 'La' }, { at: 900, text: 'Da' }], source: 'LRCLIB', complete: true };
    },
    toolsAvailable: async () => true,
    metadata: async (target) => {
      if (target.startsWith('ytsearch1:')) {
        const q = target.slice(10);
        return { entries: [{ id: 'search00001', title: `Top result for ${q}`, channel: 'Someone', duration: 180 }] };
      }
      if (target.startsWith('ytsearch10:')) {
        return { entries: [{ id: 'vid00000001', title: 'A video', channel: 'Someone', duration: 200 }] };
      }
      const id = new URL(target).searchParams.get('v');
      if (id === 'toolong0001') return { id, title: 'Long mix', duration: 10_000 };
      if (id === 'broken00001') return { id, title: 'Broken', duration: 100 };
      return { id, title: `Video ${id}`, channel: 'Uploader', duration: 120 };
    },
    searchMusic: async () => [{ id: 'music000001', title: 'Catalog Song', artists: ['Band'], duration: 210, explicit: false }],
    spotifyData: async () => { throw new Error('no network'); },
    prepareAudio: async (url, { cacheRoot, key }) => {
      if (url.includes('broken00001')) throw new Error('fetch failed');
      prepared.push(url);
      fs.writeFileSync(path.join(cacheRoot, `${key}.mp3`), Buffer.from('ID3fake-mp3'));
      return { durationMs: 60_000 };
    },
  };
}

async function checkHttpFlow() {
  const db = createDb(path.join(testDir, 'flow.db'), { serverName: 'Flow', serverDescription: '' });
  const now = new Date().toISOString();
  const addUser = db.prepare(`INSERT INTO users (username, password_hash, display_name, role, created_at) VALUES (?, 'x', ?, ?, ?)`);
  let ownerId;
  let memberId;
  let otherId;
  try {
    ownerId = Number(addUser.run('owner', 'Owner', 'owner', now).lastInsertRowid);
    memberId = Number(addUser.run('member', 'Member', 'member', now).lastInsertRowid);
    otherId = Number(addUser.run('other', 'Other', 'member', now).lastInsertRowid);
  } catch (error) {
    // Fall back to whatever columns the users table requires.
    const columns = db.prepare('PRAGMA table_info(users)').all();
    throw new Error(`users insert failed (${columns.map((c) => c.name).join(',')}): ${error.message}`);
  }
  const users = {
    owner: { id: ownerId, role: 'owner', username: 'owner' },
    member: { id: memberId, role: 'member', username: 'member' },
    other: { id: otherId, role: 'member', username: 'other' },
  };
  const io = fakeIo();
  const providers = fakeProviders(testDir);
  const app = express();
  app.use(express.json());
  const authRequired = (req, res, next) => {
    const who = users[req.headers['x-user']];
    if (!who) return res.status(401).json({ ok: false });
    req.auth = { user: who };
    next();
  };
  const ownerOnly = (req, res, next) => (req.auth.user.role === 'owner' ? next() : res.status(403).json({ ok: false, error: { code: 'owner_required' } }));
  const pass = (req, res, next) => next();
  const apiError = (res, status, code, message) => res.status(status).json({ ok: false, error: { code, message } });
  const runtime = dj.registerDjRoutes({
    // Relative on purpose: the default install's DB_PATH is ./data/newchat.db,
    // and res.sendFile rejects relative paths (songs never downloaded).
    app, db, io, dataRoot: path.relative(process.cwd(), path.join(testDir, 'data')), authRequired, managerOnly: ownerOnly,
    settingsRateLimit: pass, contentRateLimit: pass, lookupRateLimit: pass, downloadRateLimit: pass,
    apiError, providers, log: () => {},
  });
  assert.ok(path.isAbsolute(runtime.cacheRoot));
  const server = app.listen(0);
  await new Promise((resolve) => server.once('listening', resolve));
  const base = `http://127.0.0.1:${server.address().port}`;
  const call = async (who, method, url, body) => {
    const res = await fetch(`${base}${url}`, {
      method,
      headers: { 'x-user': who, 'content-type': 'application/json' },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
    const type = res.headers.get('content-type') || '';
    return { status: res.status, body: type.includes('json') ? await res.json() : Buffer.from(await res.arrayBuffer()) };
  };
  const settle = () => new Promise((resolve) => setTimeout(resolve, 30));

  try {
    // Off by default: members learn nothing, routes refuse.
    let r = await call('member', 'GET', '/api/dj');
    assert.deepEqual(r.body.dj, { enabled: false, canManage: false, canView: false, canQueue: false });
    assert.equal((await call('member', 'GET', '/api/dj/state')).status, 403);
    assert.equal((await call('member', 'PATCH', '/api/dj/settings', { enabled: true })).status, 403);

    r = await call('owner', 'PATCH', '/api/dj/settings', { enabled: true, maxQueuePerUser: 2, skipPercent: 50 });
    assert.equal(r.status, 200);
    assert.equal(r.body.dj.enabled, true);
    assert.equal(r.body.dj.toolsReady, true);
    assert.equal((await call('owner', 'PATCH', '/api/dj/settings', { skipPercent: 0 })).status, 400);
    assert.equal((await call('owner', 'PATCH', '/api/dj/settings', { viewRoles: ['admin'] })).status, 400);

    // Search lists catalog songs first.
    r = await call('member', 'GET', '/api/dj/search?q=catalog');
    assert.equal(r.status, 200);
    assert.deepEqual(r.body.results.map((x) => x.title), ['Catalog Song', 'A video']);

    // Cover art is only fetched from the image hosts the matcher accepts.
    for (const bad of ['https://evil.example/a.jpg', 'http://i.ytimg.com/vi/x/hq.jpg', 'https://127.0.0.1/x.png']) {
      assert.equal((await call('member', 'GET', `/api/dj/artwork?u=${encodeURIComponent(bad)}`)).status, 404);
    }

    // Nobody listening: queued songs wait.
    r = await call('member', 'POST', '/api/dj/queue', { input: 'https://youtu.be/aaaaaaaaaaa' });
    assert.equal(r.status, 200, JSON.stringify(r.body));
    r = await call('member', 'POST', '/api/dj/queue', { input: 'some song name' });
    assert.equal(r.status, 200);
    r = await call('member', 'POST', '/api/dj/queue', { input: 'https://youtu.be/bbbbbbbbbbb' });
    assert.equal(r.body.error.code, 'dj_queue_limit');
    r = await call('owner', 'POST', '/api/dj/queue', { input: 'https://youtu.be/toolong0001' });
    assert.equal(r.body.error.code, 'dj_track_too_long');
    r = await call('owner', 'POST', '/api/dj/queue', { input: 'file:///etc/passwd' });
    assert.equal(r.status, 400);
    await settle();
    r = await call('member', 'GET', '/api/dj/state');
    assert.equal(r.body.state.status, 'idle');
    assert.equal(r.body.state.queue.length, 2);
    assert.equal(r.body.state.queue[1].title, 'Top result for some song name');

    // A listener starts playback with a start time slightly in the future.
    const ownerSocket = io.add('s1', { id: ownerId });
    const memberSocket = io.add('s2', { id: memberId });
    dj.registerDjSocket(ownerSocket, runtime, db);
    dj.registerDjSocket(memberSocket, runtime, db);
    ownerSocket.handlers['dj:listen']({ listening: true });
    memberSocket.handlers['dj:listen']({ listening: true });
    await runtime.chain;
    await settle();
    r = await call('member', 'GET', '/api/dj/state');
    let state = r.body.state;
    assert.equal(state.status, 'playing');
    assert.equal(state.current.title, 'Video aaaaaaaaaaa');
    assert.ok(state.current.startedAt > state.serverTime - 100);
    assert.equal(state.current.durationMs, 60_000);
    assert.equal(state.queue.length, 1);
    assert.deepEqual(state.listeners.sort(), [String(ownerId), String(memberId)].sort());
    assert.equal(state.skipNeeded, 1);
    assert.ok(memberSocket.received.some((m) => m.event === 'dj:state'));

    // The playing song and prepared next songs can be fetched; others cannot.
    r = await call('member', 'GET', `/api/dj/audio/${state.current.audioKey}`);
    assert.equal(r.status, 200);
    assert.equal(r.body.toString(), 'ID3fake-mp3');
    assert.equal((await call('member', 'GET', `/api/dj/audio/${'0'.repeat(32)}`)).status, 404);
    assert.equal((await call('member', 'GET', '/api/dj/audio/..%2f..%2fetc')).status, 404);

    // Its lyrics too: looked up once per upload with the real length, kept,
    // and a failed lookup is not recorded as "no lyrics".
    assert.equal((await call('member', 'GET', '/api/dj')).body.dj.lyrics, true);
    const lyricsUrl = `/api/dj/lyrics/${state.current.audioKey}`;
    r = await call('member', 'GET', lyricsUrl);
    assert.equal(r.status, 200);
    assert.deepEqual(r.body.lyrics, { synced: true, instrumental: false, lines: [{ at: 500, text: 'La' }, { at: 900, text: 'Da' }], source: 'LRCLIB' });
    await call('other', 'GET', lyricsUrl);
    const lookups = providers.lyricsAsked.filter((q) => q.videoId === 'aaaaaaaaaaa');
    assert.equal(lookups.length, 1);
    assert.equal(lookups[0].song.duration, 60);
    assert.equal(db.prepare('SELECT COUNT(*) AS n FROM dj_lyrics WHERE audio_key = ?').get(state.current.audioKey).n, 1);
    assert.equal((await call('member', 'GET', `/api/dj/lyrics/${'0'.repeat(32)}`)).status, 404);
    await settle();
    r = await call('member', 'GET', '/api/dj/state');
    assert.equal(r.body.state.upNext.length, 1);
    assert.equal((await call('member', 'GET', `/api/dj/audio/${r.body.state.upNext[0]}`)).status, 200);
    const nextLyrics = await call('member', 'GET', `/api/dj/lyrics/${r.body.state.upNext[0]}`);
    assert.deepEqual([nextLyrics.status, nextLyrics.body.lyrics], [200, null]);
    assert.equal(db.prepare('SELECT COUNT(*) AS n FROM dj_lyrics').get().n, 1);

    // Votes.
    assert.equal((await call('owner', 'POST', '/api/dj/vote', { vote: 'like' })).status, 200);
    assert.equal((await call('member', 'POST', '/api/dj/vote', { vote: 'dislike' })).status, 200);
    assert.equal((await call('member', 'POST', '/api/dj/vote', { vote: 'meh' })).status, 400);
    state = (await call('member', 'GET', '/api/dj/state')).body.state;
    assert.deepEqual(state.current.likes, [String(ownerId)]);
    assert.deepEqual(state.current.dislikes, [String(memberId)]);

    // Only the owner or the queuer may skip outright.
    assert.equal((await call('other', 'POST', '/api/dj/skip')).status, 403);

    // Playlists: create, add the current song and a link, queue it.
    r = await call('member', 'POST', '/api/dj/playlists', { name: '  Chill  ' });
    assert.equal(r.status, 201);
    const playlistId = r.body.playlist.id;
    assert.equal(r.body.playlist.name, 'Chill');
    assert.equal((await call('member', 'POST', `/api/dj/playlists/${playlistId}/tracks`, { fromCurrent: true })).status, 200);
    assert.equal((await call('member', 'POST', `/api/dj/playlists/${playlistId}/tracks`, { input: 'https://youtu.be/ccccccccccc' })).status, 200);
    assert.equal((await call('other', 'PATCH', `/api/dj/playlists/${playlistId}`, { name: 'Mine now' })).status, 403);
    r = await call('other', 'GET', `/api/dj/playlists/${playlistId}`);
    assert.deepEqual(r.body.tracks.map((t) => t.title), ['Video aaaaaaaaaaa', 'Video ccccccccccc']);
    assert.equal(r.body.playlist.trackCount, 2);

    // Voteskip: two listeners at 50% need one vote.
    assert.equal((await call('member', 'POST', '/api/dj/skip-vote', { skip: true })).status, 200);
    await runtime.chain;
    await settle();
    state = (await call('member', 'GET', '/api/dj/state')).body.state;
    assert.equal(state.current.title, 'Top result for some song name');
    assert.equal(state.queue.length, 0);
    const history = (await call('member', 'GET', '/api/dj/history')).body.history;
    assert.equal(history[0].endReason, null);
    assert.equal(history[1].endReason, 'voteskip');
    assert.equal(history[1].likes, 1);
    assert.equal(history[1].dislikes, 1);

    // Ratings from History: everyone sees their own vote, can give one to a
    // song they missed, change it, or take it back. The playing song takes
    // a History rating as a live vote.
    assert.equal(history[1].myVote, 'dislike');
    let ownerHistory = (await call('owner', 'GET', '/api/dj/history')).body.history;
    assert.equal(ownerHistory[1].myVote, 'like');
    assert.equal((await call('other', 'GET', '/api/dj/history')).body.history[1].myVote, 'none');
    const pastId = history[1].id;
    assert.equal((await call('other', 'POST', `/api/dj/history/${pastId}/vote`, { vote: 'like' })).status, 200);
    assert.equal((await call('other', 'POST', `/api/dj/history/${pastId}/vote`, { vote: 'like' })).status, 200);
    assert.equal((await call('member', 'POST', `/api/dj/history/${pastId}/vote`, { vote: 'like' })).status, 200);
    assert.equal((await call('owner', 'POST', `/api/dj/history/${pastId}/vote`, { vote: 'none' })).status, 200);
    ownerHistory = (await call('owner', 'GET', '/api/dj/history')).body.history;
    assert.equal(ownerHistory[1].likes, 2);
    assert.equal(ownerHistory[1].dislikes, 0);
    assert.equal(ownerHistory[1].myVote, 'none');
    assert.equal((await call('member', 'GET', '/api/dj/history')).body.history[1].myVote, 'like');
    assert.equal((await call('member', 'POST', `/api/dj/history/${pastId}/vote`, { vote: 'meh' })).status, 400);
    assert.equal((await call('member', 'POST', '/api/dj/history/999999/vote', { vote: 'like' })).status, 404);
    assert.equal((await call('member', 'POST', '/api/dj/history/1;x/vote', { vote: 'like' })).status, 404);
    // Put the votes back as they were for the checks further down.
    await call('other', 'POST', `/api/dj/history/${pastId}/vote`, { vote: 'none' });
    await call('member', 'POST', `/api/dj/history/${pastId}/vote`, { vote: 'dislike' });
    await call('owner', 'POST', `/api/dj/history/${pastId}/vote`, { vote: 'like' });
    assert.equal((await call('owner', 'POST', `/api/dj/history/${history[0].id}/vote`, { vote: 'like' })).status, 200);
    assert.deepEqual((await call('member', 'GET', '/api/dj/state')).body.state.current.likes, [String(ownerId)]);
    assert.equal((await call('owner', 'GET', '/api/dj/history')).body.history[0].myVote, 'like');
    assert.equal((await call('owner', 'POST', `/api/dj/history/${history[0].id}/vote`, { vote: 'none' })).status, 200);

    // The queuer may skip their own song. With the queue empty and an
    // autoplay playlist set, the playlist keeps the room going.
    assert.equal((await call('owner', 'PATCH', '/api/dj/settings', { autoplayPlaylistId: playlistId })).status, 200);
    assert.equal((await call('member', 'POST', '/api/dj/skip')).status, 200);
    await runtime.chain;
    await settle();
    state = (await call('member', 'GET', '/api/dj/state')).body.state;
    assert.equal(state.status, 'playing');
    assert.equal(state.current.autoplay, true);
    assert.equal(state.autoplayPlaylist.name, 'Chill');

    // A song that cannot be fetched is skipped with a notice.
    await call('owner', 'PATCH', '/api/dj/settings', { autoplayPlaylistId: null });
    await call('owner', 'POST', '/api/dj/queue', { input: 'https://youtu.be/broken00001' });
    await call('owner', 'POST', '/api/dj/queue', { input: 'https://youtu.be/ddddddddddd' });
    await call('owner', 'POST', '/api/dj/skip');
    await runtime.chain;
    await settle();
    state = (await call('member', 'GET', '/api/dj/state')).body.state;
    assert.equal(state.current.title, 'Video ddddddddddd');
    assert.ok(memberSocket.received.some((m) => m.event === 'dj:notice' && /Broken/.test(m.payload.message)));

    // Stop leaves the room idle with songs waiting; Play starts it again.
    await call('owner', 'POST', '/api/dj/queue', { input: 'https://youtu.be/eeeeeeeeeee' });
    await call('owner', 'POST', '/api/dj/stop');
    await runtime.chain;
    state = (await call('member', 'GET', '/api/dj/state')).body.state;
    assert.equal(state.status, 'idle');
    assert.equal((await call('member', 'POST', '/api/dj/start')).status, 200);
    await runtime.chain;
    await settle();
    state = (await call('member', 'GET', '/api/dj/state')).body.state;
    assert.equal(state.status, 'playing');
    assert.equal(state.current.title, 'Video eeeeeeeeeee');
    await call('owner', 'POST', '/api/dj/queue', { input: 'https://youtu.be/ddddddddddd' });
    await call('owner', 'POST', '/api/dj/skip');
    await runtime.chain;
    await settle();

    // Owner controls: pause keeps the spot, seek moves it, back restarts the
    // song or returns to the one before.
    assert.equal((await call('member', 'POST', '/api/dj/pause', { paused: true })).status, 403);
    assert.equal((await call('owner', 'POST', '/api/dj/pause', { paused: true })).status, 200);
    state = (await call('member', 'GET', '/api/dj/state')).body.state;
    assert.equal(state.status, 'paused');
    assert.equal(state.paused, true);
    assert.equal(typeof state.current.pausedAt, 'number');
    assert.equal((await call('owner', 'POST', '/api/dj/seek', { positionMs: 30_000 })).status, 200);
    state = (await call('member', 'GET', '/api/dj/state')).body.state;
    assert.equal(state.current.pausedAt, 30_000);
    assert.equal((await call('owner', 'POST', '/api/dj/seek', { positionMs: 'x' })).status, 400);
    assert.equal((await call('owner', 'POST', '/api/dj/pause', { paused: false })).status, 200);
    state = (await call('member', 'GET', '/api/dj/state')).body.state;
    assert.equal(state.status, 'playing');
    assert.equal(state.current.pausedAt, null);
    assert.ok(Math.abs((state.serverTime - state.current.startedAt) - 30_000) < 1500);
    const beforeBack = state.current.playId;
    assert.equal((await call('owner', 'POST', '/api/dj/previous')).status, 200);
    state = (await call('member', 'GET', '/api/dj/state')).body.state;
    assert.equal(state.current.playId, beforeBack, 'back past 5 s restarts the song');
    assert.ok(state.current.startedAt >= state.serverTime);
    assert.equal((await call('owner', 'POST', '/api/dj/previous')).status, 200);
    await runtime.chain;
    await settle();
    state = (await call('member', 'GET', '/api/dj/state')).body.state;
    assert.notEqual(state.current.title, 'Video ddddddddddd');
    assert.equal(state.queue[0].title, 'Video ddddddddddd');
    await call('owner', 'POST', '/api/dj/queue/clear');

    // Queue editing.
    await call('owner', 'POST', `/api/dj/playlists/${playlistId}/queue`, { shuffle: true });
    state = (await call('member', 'GET', '/api/dj/state')).body.state;
    assert.equal(state.queue.length, 2);
    const [first, second] = state.queue;
    assert.equal((await call('member', 'DELETE', `/api/dj/queue/${first.id}`)).status, 403);
    assert.equal((await call('owner', 'PATCH', `/api/dj/queue/${second.id}`, { index: 0 })).status, 200);
    state = (await call('member', 'GET', '/api/dj/state')).body.state;
    assert.equal(state.queue[0].id, second.id);
    assert.equal((await call('owner', 'DELETE', `/api/dj/queue/${first.id}`)).status, 200);

    // Popular songs come from history: liked songs rank first, disliked-only songs drop out.
    r = await call('member', 'GET', '/api/dj/popular');
    assert.equal(r.status, 200);
    assert.ok(r.body.popular.length >= 1);
    assert.ok(r.body.popular.some((p) => p.title === 'Video aaaaaaaaaaa' && p.likes === 1));
    assert.ok(r.body.popular[0].plays >= 1);
    const popularHistoryId = r.body.popular[0].historyId;
    r = await call('member', 'POST', '/api/dj/queue', { fromHistoryId: popularHistoryId });
    assert.equal(r.status, 200, JSON.stringify(r.body));
    assert.equal((await call('member', 'POST', '/api/dj/queue', { fromHistoryId: '999999' })).status, 404);

    // Large Spotify imports: client sends metadata only, the per-person cap
    // trims instead of refusing, and 0 means no limit.
    const imported = Array.from({ length: 250 }, (_, i) => ({
      title: `Imported ${i}`,
      artist: 'Some Artist',
      spotifyTitle: `Imported ${i}`,
      spotifyArtists: ['Some Artist'],
      spotifyExplicit: false,
      duration: 180,
      url: 'https://youtu.be/sneakyurl01',
      artwork: 'https://evil.example/x.jpg',
    }));
    imported.push({ title: 'No artist' });
    assert.equal((await call('member', 'POST', '/api/dj/queue', { tracks: imported })).status, 413);
    assert.equal((await call('member', 'POST', '/api/dj/queue', { tracks: [{ title: 'x' }] })).status, 400);
    await call('owner', 'PATCH', '/api/dj/settings', { maxQueuePerUser: 5 });
    r = await call('member', 'POST', '/api/dj/queue', { tracks: imported.slice(0, 200) });
    assert.equal(r.status, 200, JSON.stringify(r.body));
    assert.ok(r.body.added <= 5);
    r = await call('owner', 'PATCH', '/api/dj/settings', { maxQueuePerUser: 0 });
    assert.equal(r.status, 200);
    assert.equal(r.body.dj.maxQueuePerUser, 0);
    assert.equal((await call('owner', 'PATCH', '/api/dj/settings', { maxQueuePerUser: -1 })).status, 400);
    r = await call('member', 'POST', '/api/dj/queue', { tracks: imported.slice(0, 249) });
    assert.equal(r.status, 200, JSON.stringify(r.body));
    assert.equal(r.body.added, 249);
    state = (await call('member', 'GET', '/api/dj/state')).body.state;
    assert.equal(state.queue.length, 100);
    assert.ok(state.queueLength > 250);
    const stored = db.prepare("SELECT track_json FROM dj_queue WHERE track_json LIKE '%Imported 7%' LIMIT 1").get();
    const storedTrack = JSON.parse(stored.track_json);
    assert.equal(storedTrack.url, undefined);
    assert.equal(storedTrack.artwork, undefined);
    assert.equal(storedTrack.source, 'Spotify match');
    r = await call('member', 'POST', '/api/dj/playlists', { name: 'Import' });
    const importId = r.body.playlist.id;
    r = await call('member', 'POST', `/api/dj/playlists/${importId}/tracks`, { tracks: imported.slice(1) });
    assert.equal(r.body.added, 249, JSON.stringify(r.body).slice(0, 300));
    await call('owner', 'POST', '/api/dj/queue/clear');

    // Spotify Client ID is a 32-character hex string, shared only with people who can queue.
    assert.equal((await call('owner', 'PATCH', '/api/dj/settings', { spotifyClientId: 'nope' })).status, 400);
    r = await call('owner', 'PATCH', '/api/dj/settings', { spotifyClientId: 'ABCDEF0123456789abcdef0123456789' });
    assert.equal(r.status, 200);
    assert.equal((await call('member', 'GET', '/api/dj')).body.dj.spotifyClientId, 'abcdef0123456789abcdef0123456789');
    r = await call('owner', 'PATCH', '/api/dj/settings', { spotifyClientId: '' });
    assert.equal(r.body.dj.spotifyClientId, null);

    // Turning the DJ off stops playback and hides it again.
    await call('owner', 'PATCH', '/api/dj/settings', { enabled: false });
    await runtime.chain;
    assert.equal(runtime.current, null);
    assert.equal((await call('member', 'GET', '/api/dj/state')).status, 403);

    // Deleting the autoplay playlist clears the setting.
    await call('owner', 'PATCH', '/api/dj/settings', { autoplayPlaylistId: playlistId });
    assert.equal((await call('member', 'DELETE', `/api/dj/playlists/${playlistId}`)).status, 403);
    await call('owner', 'PATCH', '/api/dj/settings', { enabled: true });
    assert.equal((await call('member', 'DELETE', `/api/dj/playlists/${playlistId}`)).status, 200);
    assert.equal(dj.readSettings(db).autoplayPlaylistId, null);

    memberSocket.handlers.disconnect();
    ownerSocket.handlers.disconnect();
    await runtime.chain;
  } finally {
    if (runtime.timer) clearTimeout(runtime.timer);
    server.close();
    db.close();
  }
}

(async () => {
  try {
    checkMigration();
    checkInputParsing();
    await checkSpotifyMatching();
    await checkHardMatches();
    await checkArtwork();
    await checkLyrics();
    await checkRoomCovers();
    await checkHttpFlow();
    console.log('DJ integration checks passed.');
  } finally {
    fs.rmSync(testDir, { recursive: true, force: true });
  }
})().catch((error) => {
  console.error(error);
  process.exit(1);
});
