'use strict';

// Watch app: link parsing, the shared room (start, play, pause, seek, end,
// queue), who may control it, and the "only moves while someone watches"
// rule. Video lookups are faked, so it runs without YouTube.

const assert = require('assert');
const fs = require('fs');
const os = require('os');
const path = require('path');
const express = require('express');

const { createDb } = require('../src/db');
const watch = require('../src/watch');

const testDir = fs.mkdtempSync(path.join(os.tmpdir(), 'yappa-watch-test-'));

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
        last(event) { return this.received.filter((e) => e.event === event).at(-1)?.payload; },
      };
      sockets.set(id, socket);
      return socket;
    },
  };
}

function checkParsing() {
  const id = 'dQw4w9WgXcQ';
  for (const link of [
    id,
    `https://www.youtube.com/watch?v=${id}`,
    `https://youtu.be/${id}?t=42`,
    `https://m.youtube.com/watch?v=${id}&list=PLabcdefghij`,
    `https://www.youtube.com/shorts/${id}`,
    `https://www.youtube.com/embed/${id}`,
    `https://www.youtube.com/live/${id}?feature=share`,
    `https://music.youtube.com/watch?v=${id}`,
  ]) {
    assert.deepEqual(watch.parseWatchInput(link), { videoId: id }, link);
  }
  assert.deepEqual(
    watch.parseWatchInput('https://www.youtube.com/playlist?list=PLabcdefghij'),
    { playlistId: 'PLabcdefghij' },
  );
  assert.deepEqual(watch.parseWatchInput('  cat videos  '), { query: 'cat videos' });
  // Eleven plain letters are words, not a video id.
  assert.deepEqual(watch.parseWatchInput('abcdefghijk'), { query: 'abcdefghijk' });
  for (const bad of ['', 'x'.repeat(501), 'https://evil.example/watch?v=dQw4w9WgXcQ', `http://www.youtube.com/watch?v=${id}`, 'https://www.youtube.com/feed/library']) {
    assert.throws(() => watch.parseWatchInput(bad), (e) => !!e.watch, bad);
  }
  assert.equal(watch.videoFromEntry({ id: 'bad' }), null);
  assert.deepEqual(
    watch.videoFromEntry({ id, title: ' A\u0000 video ', channel: 'Chan', duration: 12.4 }),
    { videoId: id, title: 'A video', channel: 'Chan', durationMs: 12400, live: false },
  );
  assert.equal(watch.videoFromEntry({ id, title: 'Live', is_live: true, duration: 50 }).durationMs, 0);
}

function checkTablesOnExistingDatabase() {
  const dbPath = path.join(testDir, 'existing.db');
  const defaults = { serverName: 'Watch test', serverDescription: '' };
  let db = createDb(dbPath, defaults);
  const version = db.prepare('SELECT MAX(version) AS v FROM schema_migrations').get().v;
  db.exec(`
    DROP TABLE watch_settings; DROP TABLE watch_queue; DROP TABLE watch_state;
    DELETE FROM server_app_placements WHERE app_id = 'watch';
  `);
  db.close();
  // A server that updates gets the tables and the sidebar entry without a
  // schema number change.
  db = createDb(dbPath, defaults);
  try {
    assert.equal(db.prepare('SELECT MAX(version) AS v FROM schema_migrations').get().v, version);
    assert.ok(db.prepare("SELECT app_id FROM server_app_placements WHERE app_id = 'watch'").get());
    assert.deepEqual(
      { ...watch.readSettings(db), updatedAt: null },
      { enabled: true, memberControl: true, updatedAt: null },
    );
  } finally {
    db.close();
  }
}

async function checkRoom() {
  const dbPath = path.join(testDir, 'room.db');
  let db = createDb(dbPath, { serverName: 'Room', serverDescription: '' });
  const now = new Date().toISOString();
  const addUser = db.prepare(`INSERT INTO users (username, password_hash, display_name, role, created_at) VALUES (?, 'x', ?, ?, ?)`);
  const users = {
    owner: { id: Number(addUser.run('owner', 'Owner', 'owner', now).lastInsertRowid), role: 'owner', username: 'owner' },
    member: { id: Number(addUser.run('member', 'Mem', 'member', now).lastInsertRowid), role: 'member', username: 'member' },
    other: { id: Number(addUser.run('other', 'Other', 'member', now).lastInsertRowid), role: 'member', username: 'other' },
  };
  const io = fakeIo();
  let clock = 1_000_000;
  const lookups = [];
  let metadataWorks = true;
  const videos = {
    aaaaaaaaaa1: { id: 'aaaaaaaaaa1', title: 'First', channel: 'One', duration: 100 },
    aaaaaaaaaa2: { id: 'aaaaaaaaaa2', title: 'Second', channel: 'Two', duration: 200 },
    aaaaaaaaaa3: { id: 'aaaaaaaaaa3', title: 'Third', channel: 'Three', duration: 300 },
    aaaaaaaaaa4: { id: 'aaaaaaaaaa4', title: 'Locked', playable_in_embed: false, duration: 10 },
    aaaaaaaaaa5: { id: 'aaaaaaaaaa5', title: 'Adult', age_limit: 18, duration: 10 },
  };
  const providers = {
    metadata: async (target, playlist) => {
      lookups.push(target);
      if (!metadataWorks) throw new Error('down');
      if (target.startsWith('ytsearch')) return { entries: [videos.aaaaaaaaaa2, { id: 'nope' }, videos.aaaaaaaaaa3] };
      if (playlist) return { entries: [videos.aaaaaaaaaa1, videos.aaaaaaaaaa2, videos.aaaaaaaaaa3] };
      const found = videos[new URL(target).searchParams.get('v')];
      if (!found) throw new Error('missing');
      return found;
    },
    oembed: async (videoId) => {
      if (videoId === 'zzzzzzzzzz9') throw new Error('gone');
      return { title: 'From oEmbed', author_name: 'Someone' };
    },
  };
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
  const register = () => watch.registerWatchRoutes({
    app, db, io, authRequired, managerOnly: ownerOnly,
    settingsRateLimit: pass, contentRateLimit: pass, lookupRateLimit: pass,
    apiError, providers, now: () => clock,
  });
  const runtime = register();
  const server = app.listen(0);
  await new Promise((resolve) => server.once('listening', resolve));
  const base = `http://127.0.0.1:${server.address().port}`;
  const call = async (who, method, url, body) => {
    const res = await fetch(`${base}${url}`, {
      method,
      headers: { 'x-user': who, 'content-type': 'application/json' },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
    return { status: res.status, body: await res.json() };
  };
  const state = async () => (await call('member', 'GET', '/api/watch/state')).body.state;
  const join = (id, who) => {
    const socket = io.sockets.sockets.get(id) || io.add(id, { id: users[who].id });
    if (!socket.handlers['watch:watching']) watch.registerWatchSocket(socket, runtime, db);
    socket.handlers['watch:watching']({ watching: true });
    return socket;
  };

  try {
    // On by default, and members may control it.
    let r = await call('member', 'GET', '/api/watch');
    assert.deepEqual(r.body.watch, { enabled: true, memberControl: true, canManage: false, canView: true, canControl: true });
    assert.deepEqual(r.body.activity, { active: false, playing: false, title: null, viewers: 0 });
    assert.equal((await call('member', 'POST', '/api/watch/play')).status, 409);

    // Search results, without the entry YouTube returned broken.
    r = await call('member', 'GET', '/api/watch/search?q=cats');
    assert.deepEqual(r.body.results.map((v) => v.title), ['Second', 'Third']);
    assert.equal(r.body.results[0].thumbnail, 'https://i.ytimg.com/vi/aaaaaaaaaa2/mqdefault.jpg');
    assert.equal((await call('member', 'POST', '/api/watch/queue', { input: 'cats' })).body.error.code, 'watch_link_required');

    // Videos that cannot play in an embedded player are refused up front.
    assert.equal((await call('member', 'POST', '/api/watch/queue', { videoId: 'aaaaaaaaaa4' })).body.error.code, 'watch_not_embeddable');
    assert.equal((await call('member', 'POST', '/api/watch/queue', { videoId: 'aaaaaaaaaa5' })).body.error.code, 'watch_age_restricted');
    assert.equal((await call('member', 'POST', '/api/watch/queue', { videoId: '../../etc' })).status, 400);

    // The first video starts at once, but the room waits for a viewer.
    r = await call('member', 'POST', '/api/watch/queue', { input: 'https://youtu.be/aaaaaaaaaa1' });
    assert.deepEqual([r.status, r.body.added, r.body.startedNow], [200, 1, true]);
    let s = await state();
    assert.deepEqual([s.current.title, s.current.durationMs, s.playing, s.positionMs], ['First', 100000, false, 0]);
    assert.deepEqual(s.current.addedBy, { id: String(users.member.id), name: 'Mem' });
    clock += 60_000;
    assert.equal((await state()).positionMs, 0);

    const bystander = io.add('s-other', { id: users.other.id });
    watch.registerWatchSocket(bystander, runtime, db);
    const memberSocket = join('s-member', 'member');
    s = memberSocket.last('watch:state');
    assert.deepEqual([s.playing, s.positionMs, s.viewers.map((v) => v.name)], [true, 0, ['Mem']]);
    clock += 10_000;
    s = await state();
    assert.deepEqual([s.playing, s.positionMs, s.serverTime, s.anchorAt], [true, 10_000, clock, clock]);

    // More videos wait in line; a second tab of the same person is one viewer.
    await call('other', 'POST', '/api/watch/queue', { videoId: 'aaaaaaaaaa2' });
    await call('owner', 'POST', '/api/watch/queue', { videoId: 'aaaaaaaaaa3' });
    join('s-member-2', 'member');
    s = await state();
    assert.deepEqual(s.queue.map((q) => q.title), ['Second', 'Third']);
    assert.equal(s.viewers.length, 1);
    // People outside the tab only hear the short sidebar line.
    assert.equal(bystander.last('watch:state'), undefined);
    assert.deepEqual(bystander.last('watch:activity'), { active: true, playing: true, title: 'First', viewers: 1 });

    // Pause keeps the viewer's own, more exact, reading when it is close.
    r = await call('member', 'POST', '/api/watch/pause', { positionMs: 10_400 });
    assert.equal(r.status, 200);
    clock += 30_000;
    s = await state();
    assert.deepEqual([s.playing, s.positionMs, s.lastAction.kind, s.lastAction.by.name], [false, 10_400, 'pause', 'Mem']);
    // A reading far from the server's is ignored.
    await call('member', 'POST', '/api/watch/play', { positionMs: 90_000 });
    s = await state();
    assert.deepEqual([s.playing, s.positionMs], [true, 10_400]);
    await call('member', 'POST', '/api/watch/seek', { positionMs: 50_000 });
    clock += 1_000;
    s = memberSocket.last('watch:state');
    assert.deepEqual([s.playing, s.positionMs, s.lastAction.kind], [true, 50_000, 'seek']);
    assert.equal((await call('member', 'POST', '/api/watch/seek', { positionMs: -5 })).status, 400);
    // Past the end is held at the end.
    await call('member', 'POST', '/api/watch/seek', { positionMs: 999_000 });
    assert.equal((await state()).positionMs, 100_000);
    await call('member', 'POST', '/api/watch/seek', { positionMs: 50_000 });

    // "It ended" is only believed near the end, and only for this play.
    const playId = (await state()).current.playId;
    assert.equal((await call('member', 'POST', '/api/watch/ended', { playId })).body.advanced, false);
    clock += 45_000;
    assert.equal((await call('member', 'POST', '/api/watch/ended', { playId: playId + 7 })).body.advanced, false);
    assert.equal((await call('member', 'POST', '/api/watch/ended', { playId })).body.advanced, true);
    s = await state();
    assert.deepEqual([s.current.title, s.playing, s.positionMs, s.queue.length], ['Second', true, 0, 1]);
    assert.equal((await call('member', 'POST', '/api/watch/ended', { playId })).body.advanced, false);

    // Queue: reorder, jump, remove own, clear.
    await call('member', 'POST', '/api/watch/queue', { videoId: 'aaaaaaaaaa1' });
    s = await state();
    assert.deepEqual(s.queue.map((q) => q.title), ['Third', 'First']);
    await call('member', 'PATCH', `/api/watch/queue/${s.queue[1].id}`, { toIndex: 0 });
    s = await state();
    assert.deepEqual(s.queue.map((q) => q.title), ['First', 'Third']);
    await call('member', 'POST', `/api/watch/queue/${s.queue[1].id}/play`);
    s = await state();
    assert.deepEqual([s.current.title, s.queue.map((q) => q.title)], ['Third', ['First']]);
    assert.equal((await call('member', 'POST', '/api/watch/queue/99999/play')).status, 404);

    // Everyone leaving pauses the room where it was; coming back resumes.
    clock += 20_000;
    memberSocket.handlers['watch:watching']({ watching: false });
    assert.equal((await state()).playing, true);
    io.sockets.sockets.get('s-member-2').handlers.disconnect();
    clock += 500_000;
    s = await state();
    assert.deepEqual([s.playing, s.positionMs, s.viewers.length], [false, 20_000, 0]);
    assert.deepEqual(bystander.last('watch:activity'), { active: true, playing: false, title: 'Third', viewers: 0 });

    // Looking at the room without joining: its state arrives, but nobody
    // counts as a viewer and the room stays paused.
    const looker = io.add('s-looker', { id: users.member.id });
    watch.registerWatchSocket(looker, runtime, db);
    looker.handlers['watch:watching']({ watching: false, observing: true });
    assert.equal(looker.last('watch:state').current.title, 'Third');
    s = await state();
    assert.deepEqual([s.playing, s.viewers.length], [false, 0]);
    await call('owner', 'POST', '/api/watch/seek', { positionMs: 21_000 });
    assert.equal(looker.last('watch:state').positionMs, 21_000);
    await call('owner', 'POST', '/api/watch/seek', { positionMs: 20_000 });
    looker.handlers.disconnect();
    assert.equal(runtime.observers.size, 0);

    // A backend restart keeps the video, its place and the wish to resume.
    const restarted = new watch.WatchRuntime({ db, io, providers, now: () => clock });
    assert.deepEqual(
      [restarted.current.title, restarted.playing, restarted.position(), restarted.resumeWhenWatched],
      ['Third', false, 20_000, true],
    );
  } finally {
    await new Promise((resolve) => server.close(resolve));
    db.close();
  }

  // Member control off, then the app off.
  db = createDb(dbPath, { serverName: 'Room', serverDescription: '' });
  const io2 = fakeIo();
  const app2 = express();
  app2.use(express.json());
  const runtime2 = watch.registerWatchRoutes({
    app: app2, db, io: io2, authRequired, managerOnly: ownerOnly,
    settingsRateLimit: pass, contentRateLimit: pass, lookupRateLimit: pass,
    apiError, providers, now: () => clock,
  });
  const server2 = app2.listen(0);
  await new Promise((resolve) => server2.once('listening', resolve));
  const base2 = `http://127.0.0.1:${server2.address().port}`;
  const call2 = async (who, method, url, body) => {
    const res = await fetch(`${base2}${url}`, {
      method,
      headers: { 'x-user': who, 'content-type': 'application/json' },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
    return { status: res.status, body: await res.json() };
  };
  try {
    const socket = io2.add('s1', { id: users.member.id });
    watch.registerWatchSocket(socket, runtime2, db);
    socket.handlers['watch:watching']({ watching: true });
    let s = socket.last('watch:state');
    assert.deepEqual([s.current.title, s.playing, s.positionMs], ['Third', true, 20_000]);

    assert.equal((await call2('member', 'PATCH', '/api/watch/settings', { memberControl: false })).status, 403);
    assert.equal((await call2('owner', 'PATCH', '/api/watch/settings', { memberControl: 'no' })).status, 400);
    let r = await call2('owner', 'PATCH', '/api/watch/settings', { memberControl: false });
    assert.equal(r.body.watch.memberControl, false);
    assert.equal((await call2('member', 'GET', '/api/watch')).body.watch.canControl, false);
    for (const [method, url] of [['POST', '/api/watch/pause'], ['POST', '/api/watch/seek'], ['POST', '/api/watch/skip'], ['POST', '/api/watch/queue/clear']]) {
      assert.equal((await call2('member', method, url, { positionMs: 1 })).body.error.code, 'watch_control_forbidden', url);
    }
    // Members still add videos, and remove only their own.
    await call2('other', 'POST', '/api/watch/queue', { videoId: 'aaaaaaaaaa2' });
    s = (await call2('member', 'GET', '/api/watch/state')).body.state;
    assert.deepEqual(s.queue.map((q) => [q.title, q.addedBy.name]), [['First', 'Mem'], ['Second', 'Other']]);
    assert.equal((await call2('member', 'DELETE', `/api/watch/queue/${s.queue[1].id}`)).status, 403);
    assert.equal((await call2('member', 'DELETE', `/api/watch/queue/${s.queue[0].id}`)).status, 200);
    assert.equal((await call2('owner', 'POST', '/api/watch/pause')).status, 200);

    // A playlist link adds its videos; lookups falling back to YouTube's
    // basic answer give a video with no length, which a viewer fills in.
    r = await call2('owner', 'POST', '/api/watch/queue', { input: 'https://www.youtube.com/playlist?list=PLabcdefghij' });
    assert.equal(r.body.added, 3);
    await call2('owner', 'POST', '/api/watch/queue/clear');
    metadataWorks = false;
    assert.equal((await call2('owner', 'POST', '/api/watch/queue', { videoId: 'zzzzzzzzzz9' })).body.error.code, 'watch_lookup_failed');
    await call2('owner', 'POST', '/api/watch/queue', { videoId: 'bbbbbbbbbb1' });
    s = (await call2('owner', 'GET', '/api/watch/state')).body.state;
    assert.deepEqual(s.queue.map((q) => [q.title, q.channel, q.durationMs]), [['From oEmbed', 'Someone', 0]]);
    await call2('owner', 'POST', `/api/watch/queue/${s.queue[0].id}/play`);
    s = (await call2('owner', 'GET', '/api/watch/state')).body.state;
    assert.equal((await call2('member', 'POST', '/api/watch/duration', { playId: s.current.playId, durationMs: 5 })).body.accepted, false);
    assert.equal((await call2('member', 'POST', '/api/watch/duration', { playId: s.current.playId, durationMs: 61_000 })).body.accepted, true);
    assert.equal((await call2('member', 'POST', '/api/watch/duration', { playId: s.current.playId, durationMs: 99_000 })).body.accepted, false);
    assert.equal((await call2('owner', 'GET', '/api/watch/state')).body.state.current.durationMs, 61_000);

    // The last video ending leaves an empty room.
    await call2('owner', 'POST', '/api/watch/skip');
    s = (await call2('owner', 'GET', '/api/watch/state')).body.state;
    assert.deepEqual([s.current, s.playing, s.queue.length], [null, false, 0]);

    // Turned off: the room is emptied and members are refused.
    await call2('owner', 'POST', '/api/watch/queue', { videoId: 'bbbbbbbbbb1' });
    r = await call2('owner', 'PATCH', '/api/watch/settings', { enabled: false });
    assert.deepEqual([r.body.watch.enabled, r.body.watch.canManage, r.body.watch.canView], [false, true, false]);
    assert.ok(io2.emitted.some((e) => e.event === 'watch:changed'));
    assert.deepEqual((await call2('member', 'GET', '/api/watch')).body.watch, { enabled: false, canManage: false, canView: false, canControl: false });
    assert.equal((await call2('member', 'GET', '/api/watch/state')).status, 403);
    assert.equal((await call2('member', 'POST', '/api/watch/queue', { videoId: 'bbbbbbbbbb1' })).status, 403);
    assert.equal(runtime2.current, null);
    socket.handlers['watch:watching']({ watching: true });
    assert.equal(runtime2.watchers.size, 0);
    clearInterval(runtime2.saveTimer);
    clearTimeout(runtime2.endTimer);
  } finally {
    await new Promise((resolve) => server2.close(resolve));
    db.close();
  }
}

async function checkEndTimer() {
  const db = createDb(path.join(testDir, 'timer.db'), { serverName: 'Timer', serverDescription: '' });
  const userId = Number(db.prepare(`INSERT INTO users (username, password_hash, display_name, role, created_at) VALUES ('a', 'x', 'A', 'owner', ?)`).run(new Date().toISOString()).lastInsertRowid);
  const io = fakeIo();
  try {
    const runtime = new watch.WatchRuntime({ db, io, providers: {} });
    io.add('s', { id: userId });
    runtime.setWatching('s', userId, true);
    runtime.add([
      { videoId: 'aaaaaaaaaa1', title: 'Short', durationMs: 1000 },
      { videoId: 'aaaaaaaaaa2', title: 'Next', durationMs: 60_000 },
    ], { id: userId });
    assert.equal(runtime.current.title, 'Short');
    runtime.seek(null, 900);
    // Without anyone reporting the end, the server moves on by itself.
    await new Promise((resolve) => setTimeout(resolve, 1900));
    assert.equal(runtime.current.title, 'Next');
    runtime.dropSocket('s');
    assert.equal(runtime.playing, false);
    assert.equal(runtime.endTimer, null);
  } finally {
    db.close();
  }
}

async function run() {
  try {
    checkParsing();
    checkTablesOnExistingDatabase();
    await checkRoom();
    await checkEndTimer();
    console.log('Watch integration test passed');
  } finally {
    fs.rmSync(testDir, { recursive: true, force: true });
  }
}

run().catch((error) => {
  console.error(error);
  process.exit(1);
});
