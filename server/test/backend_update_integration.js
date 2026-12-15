// Owner-triggered backend updates: the backend's request/status contract, its
// authorization, and the host helper (backend-updater.sh) driving
// update-in-place.sh against a stand-in deployment with stand-in curl and
// Docker commands.
const assert = require('assert');
const crypto = require('crypto');
const fs = require('fs');
const http = require('http');
const os = require('os');
const path = require('path');
const { spawn, spawnSync } = require('child_process');

const nacl = require('tweetnacl');

const {
  compareTags,
  createBackendUpdater,
  parseLatestRelease,
  REQUEST_FILE,
  STATUS_FILE,
} = require('../src/backend-update');

const serverRoot = path.resolve(__dirname, '..');
const testDir = fs.mkdtempSync(path.join(os.tmpdir(), 'yappa-backend-update-'));
const COMMIT_A = 'a'.repeat(40);
const COMMIT_B = 'b'.repeat(40);
const COMMIT_C = 'c'.repeat(40);

function releaseJson(tag, commit) {
  return [
    {
      tag_name: tag,
      draft: false,
      prerelease: true,
      target_commitish: 'main',
      published_at: '2026-12-09T10:00:00Z',
      html_url: `https://github.com/CtrlAltForgot/Yappa/releases/tag/${tag}`,
      body: `Unsigned pre-alpha test build.\n\nExact source commit: \`${commit}\`\n`,
    },
  ];
}

function checkReleaseParsing() {
  const parsed = parseLatestRelease(
    releaseJson('v0.1.0-dev.20261209.6', COMMIT_A),
    'CtrlAltForgot/Yappa',
  );
  assert.deepEqual(parsed, {
    tag: 'v0.1.0-dev.20261209.6',
    commit: COMMIT_A,
    publishedAt: '2026-12-09T10:00:00.000Z',
    url: 'https://github.com/CtrlAltForgot/Yappa/releases/tag/v0.1.0-dev.20261209.6',
  });
  const unsafe = releaseJson('v1; rm -rf /', COMMIT_A);
  assert.equal(parseLatestRelease(unsafe, 'CtrlAltForgot/Yappa'), null);
  const noCommit = releaseJson('v0.1.0-dev.20261209.6', COMMIT_A);
  noCommit[0].body = 'no commit here';
  assert.equal(parseLatestRelease(noCommit, 'CtrlAltForgot/Yappa'), null);
  const draft = releaseJson('v0.1.0-dev.20261209.6', COMMIT_A);
  draft[0].draft = true;
  assert.equal(parseLatestRelease(draft, 'CtrlAltForgot/Yappa'), null);
  assert.equal(parseLatestRelease({}, 'CtrlAltForgot/Yappa'), null);
  // GitHub's list order is not release order; the highest version wins.
  const listed = [
    ...releaseJson('v0.1.0-dev.20261209.9', COMMIT_A),
    ...releaseJson('v0.1.0-dev.20261209.10', COMMIT_B),
    ...releaseJson('v0.1.0-dev.20261208.12', COMMIT_C),
  ];
  assert.equal(parseLatestRelease(listed, 'CtrlAltForgot/Yappa').tag, 'v0.1.0-dev.20261209.10');
  assert.ok(compareTags('v0.1.0', 'v0.1.0-dev.20261209.10') > 0);
  assert.ok(compareTags('v0.1.0-dev.20261210', 'v0.1.0-dev.20261209.10') > 0);
}

async function checkUpdaterModule() {
  const dataDir = fs.mkdtempSync(path.join(testDir, 'module-'));
  let clock = Date.parse('2026-12-09T12:00:00Z');
  let latest = releaseJson('v0.1.0-dev.20261209.6', COMMIT_B);
  let fetches = 0;
  const updater = createBackendUpdater({
    dataDir,
    now: () => clock,
    log: () => {},
    fetchImpl: async () => {
      fetches += 1;
      return new Response(JSON.stringify(latest), { status: 200 });
    },
  });
  const writeStatus = (fields) =>
    fs.writeFileSync(
      path.join(dataDir, STATUS_FILE),
      JSON.stringify({
        schema: 1,
        helperVersion: 1,
        heartbeatAt: new Date(clock).toISOString(),
        state: 'idle',
        installedTag: 'v0.1.0-dev.20261209.5',
        installedCommit: COMMIT_A,
        ...fields,
      }),
    );

  // No helper yet: nothing can be requested.
  await updater.fetchLatestRelease();
  let state = updater.describe();
  assert.equal(state.helper.installed, false);
  assert.equal(state.updateAvailable, true);
  assert.throws(
    () => updater.requestUpdate(),
    (error) => error.backendUpdate.code === 'updater_not_installed',
  );

  // A stale heartbeat counts as not connected.
  writeStatus({ heartbeatAt: new Date(clock - 10 * 60 * 1000).toISOString() });
  assert.equal(updater.describe().helper.connected, false);

  writeStatus({});
  state = updater.describe();
  assert.equal(state.helper.connected, true);
  assert.equal(state.installed.tag, 'v0.1.0-dev.20261209.5');
  assert.equal(state.latest.tag, 'v0.1.0-dev.20261209.6');
  assert.equal(state.updateAvailable, true);

  const { requestId } = updater.requestUpdate();
  const request = JSON.parse(
    fs.readFileSync(path.join(dataDir, REQUEST_FILE), 'utf8'),
  );
  assert.equal(request.requestId, requestId);
  assert.equal(request.mode, 'manual');
  assert.deepEqual(Object.keys(request).sort(), ['mode', 'requestId', 'requestedAt']);
  assert.throws(
    () => updater.requestUpdate(),
    (error) => error.backendUpdate.code === 'update_already_requested',
  );

  // A request the helper never collected is withdrawn after ten minutes.
  clock += 11 * 60 * 1000;
  writeStatus({});
  assert.equal(updater.describe().pendingRequest, null);
  assert.equal(fs.existsSync(path.join(dataDir, REQUEST_FILE)), false);

  // While updating, a second request is refused and a missed heartbeat is fine.
  writeStatus({
    state: 'updating',
    startedAt: new Date(clock).toISOString(),
    heartbeatAt: new Date(clock).toISOString(),
  });
  clock += 20 * 60 * 1000;
  assert.equal(updater.describe().helper.connected, true);
  assert.throws(
    () => updater.requestUpdate(),
    (error) => error.backendUpdate.code === 'update_in_progress',
  );

  // Automatic updates: off by default, request once when on, never retry a
  // release that already failed here.
  writeStatus({});
  await updater.autoUpdateTick();
  assert.equal(fs.existsSync(path.join(dataDir, REQUEST_FILE)), false);
  updater.writeSettings({ autoUpdate: true });
  assert.equal(updater.readSettings().autoUpdate, true);
  clock += 2 * 60 * 1000;
  await updater.autoUpdateTick();
  const autoRequest = JSON.parse(
    fs.readFileSync(path.join(dataDir, REQUEST_FILE), 'utf8'),
  );
  assert.equal(autoRequest.mode, 'auto');
  fs.unlinkSync(path.join(dataDir, REQUEST_FILE));
  writeStatus({ state: 'rolled_back', targetCommit: COMMIT_B });
  clock += 2 * 60 * 1000;
  await updater.autoUpdateTick();
  assert.equal(fs.existsSync(path.join(dataDir, REQUEST_FILE)), false);
  writeStatus({
    state: 'succeeded',
    installedTag: 'v0.1.0-dev.20261209.6',
    installedCommit: COMMIT_B,
  });
  clock += 2 * 60 * 1000;
  await updater.autoUpdateTick();
  assert.equal(fs.existsSync(path.join(dataDir, REQUEST_FILE)), false);
  assert.equal(updater.describe().updateAvailable, false);

  // Status text from the host is bounded and stripped of control characters.
  writeStatus({ state: 'nonsense', phase: `a\u0000b${'x'.repeat(500)}` });
  state = updater.describe();
  assert.equal(state.progress.state, 'idle');
  assert.equal(state.progress.phase.length, 200);
  assert.ok(!state.progress.phase.includes('\u0000'));
  assert.ok(fetches >= 1);
  latest = [];
}

// ---------------------------------------------------------------------------
// Host helper against a stand-in deployment.

function writeExecutable(file, text) {
  fs.writeFileSync(file, text, { mode: 0o755 });
}

function makeSourceTarball(file, commit, marker, schema = 13) {
  const root = fs.mkdtempSync(path.join(testDir, 'source-'));
  const server = path.join(root, `Yappa-${commit}`, 'server');
  fs.mkdirSync(path.join(server, 'src'), { recursive: true });
  fs.writeFileSync(path.join(server, 'src', 'server.js'), `// ${marker}\n`);
  fs.writeFileSync(path.join(server, 'package.json'), `{"name":"${marker}"}\n`);
  fs.writeFileSync(path.join(server, 'package-lock.json'), '{}\n');
  fs.writeFileSync(
    path.join(server, 'install-manifest.json'),
    `{\n  "release": {\n    "databaseSchemaVersion": ${schema},\n    "x": 1\n  }\n}\n`,
  );
  for (const name of ['backend-updater.sh', 'update-in-place.sh', 'livekit-config.sh']) {
    fs.copyFileSync(path.join(serverRoot, name), path.join(server, name));
  }
  fs.appendFileSync(path.join(server, 'backend-updater.sh'), `# ${marker}\n`);
  const result = spawnSync('tar', ['-czf', file, '-C', root, `Yappa-${commit}`]);
  assert.equal(result.status, 0, String(result.stderr));
}

function setUpHost() {
  const host = fs.mkdtempSync(path.join(testDir, 'host-'));
  const deploy = path.join(host, 'yappa');
  const fixtures = path.join(host, 'fixtures');
  const bin = path.join(host, 'bin');
  for (const dir of [deploy, fixtures, bin]) fs.mkdirSync(dir);
  fs.mkdirSync(path.join(deploy, 'src'));
  fs.mkdirSync(path.join(deploy, 'data'));
  fs.writeFileSync(path.join(deploy, 'src', 'server.js'), '// original\n');
  fs.writeFileSync(path.join(deploy, 'package.json'), '{"name":"original"}\n');
  fs.writeFileSync(path.join(deploy, 'package-lock.json'), '{}\n');
  fs.writeFileSync(path.join(deploy, 'docker-compose.yml'), 'services: {}\n');
  fs.writeFileSync(path.join(deploy, 'Dockerfile'), 'FROM scratch\n');
  fs.writeFileSync(path.join(deploy, '.env'), 'SECRET=keep\n');
  fs.writeFileSync(path.join(deploy, 'data', 'newchat.db'), 'database\n');
  const helperDir = path.join(deploy, 'backend-updater');
  fs.mkdirSync(helperDir);
  for (const name of ['backend-updater.sh', 'update-in-place.sh']) {
    fs.copyFileSync(path.join(serverRoot, name), path.join(helperDir, name));
    fs.chmodSync(path.join(helperDir, name), 0o700);
  }

  // Stand-in curl: serves fixture files for the GitHub URLs it is given.
  writeExecutable(
    path.join(bin, 'curl'),
    `#!/usr/bin/env bash
out=""; url=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -o) out="$2"; shift 2 ;;
    -H|--proto|--max-time|--retry) shift 2 ;;
    -*) shift ;;
    *) url="$1"; shift ;;
  esac
done
echo "$url" >> "${fixtures}/curl.log"
case "$url" in
  file://*) src="\${url#file://}" ;;
  */releases\\?per_page=100) src="${fixtures}/releases.json" ;;
  */releases/tags/*) src="${fixtures}/release-\${url##*/}.json" ;;
  */git/ref/tags/*) src="${fixtures}/ref.json" ;;
  */tar.gz/*) src="${fixtures}/source-\${url##*/}.tar.gz" ;;
  *) exit 22 ;;
esac
[[ -f "$src" ]] || exit 22
if [[ -n "$out" ]]; then cp "$src" "$out"; else cat "$src"; fi
`,
  );
  // Stand-in Docker: always builds; health comes from a fixture file.
  writeExecutable(
    path.join(bin, 'docker'),
    `#!/usr/bin/env bash
echo "$*" >> "${fixtures}/docker.log"
case "$1" in
  compose) exit 0 ;;
  inspect)
    # "flaky": the first two health checks fail (the new backend), later
    # ones pass (the previous backend put back).
    if grep -q flaky "${fixtures}/health"; then
      n=$(( $(cat "${fixtures}/inspects" 2>/dev/null || echo 0) + 1 ))
      echo "$n" > "${fixtures}/inspects"
      if (( n <= 2 )); then echo unhealthy; else echo healthy; fi
    else
      cat "${fixtures}/health"
    fi ;;
  *) exit 0 ;;
esac
`,
  );
  fs.writeFileSync(path.join(fixtures, 'health'), 'healthy\n');
  return { host, deploy, fixtures, bin, helperDir };
}

function setLatest(env, tag, commit, refCommit = commit) {
  // GitHub lists ".9" before ".10"; an older release is listed first so the
  // helper has to pick the newest by version.
  const older = releaseJson('v0.1.0-dev.20261209.1', COMMIT_A)[0];
  const listed = [older, ...releaseJson(tag, commit)];
  fs.writeFileSync(
    path.join(env.fixtures, 'releases.json'),
    JSON.stringify(listed, null, 2),
  );
  for (const release of listed) {
    fs.writeFileSync(
      path.join(env.fixtures, `release-${release.tag_name}.json`),
      JSON.stringify(release, null, 2),
    );
  }
  fs.writeFileSync(
    path.join(env.fixtures, 'ref.json'),
    JSON.stringify(
      { ref: `refs/tags/${tag}`, object: { sha: refCommit, type: 'commit' } },
      null,
      2,
    ),
  );
}

function runHelper(env) {
  const result = spawnSync(
    'bash',
    [path.join(env.helperDir, 'backend-updater.sh'), 'run'],
    {
      env: {
        ...process.env,
        PATH: `${env.bin}:${process.env.PATH}`,
        YAPPA_DEPLOY_DIR: env.deploy,
        YAPPA_UPDATER_TEST_NON_ROOT: '1',
        YAPPA_UPDATE_HEALTH_ATTEMPTS: '2',
        YAPPA_UPDATE_HEALTH_DELAY: '0',
      },
      encoding: 'utf8',
    },
  );
  assert.equal(result.status, 0, `${result.stdout}\n${result.stderr}`);
  return JSON.parse(
    fs.readFileSync(path.join(env.deploy, 'data', STATUS_FILE), 'utf8'),
  );
}

function request(env, mode = 'manual') {
  fs.writeFileSync(
    path.join(env.deploy, 'data', REQUEST_FILE),
    JSON.stringify({
      requestId: crypto.randomBytes(12).toString('base64url'),
      mode,
      requestedAt: new Date().toISOString(),
    }),
  );
}

function deployed(env, file) {
  return fs.readFileSync(path.join(env.deploy, file), 'utf8');
}

function checkHostHelper() {
  if (spawnSync('bash', ['-c', 'command -v flock']).status !== 0) {
    console.log('Skipping host helper checks: flock is not installed.');
    return;
  }
  const env = setUpHost();
  makeSourceTarball(path.join(env.fixtures, `source-${COMMIT_B}.tar.gz`), COMMIT_B, 'release-b');
  makeSourceTarball(path.join(env.fixtures, `source-${COMMIT_C}.tar.gz`), COMMIT_C, 'release-c');
  const COMMIT_D = 'd'.repeat(40);
  makeSourceTarball(path.join(env.fixtures, `source-${COMMIT_D}.tar.gz`), COMMIT_D, 'release-d', 12);
  // The running backend reports database version 13.
  fs.writeFileSync(
    path.join(env.deploy, 'data', 'backend-info.json'),
    '{"schemaVersion": 13, "startedAt": "2026-12-09T13:00:00Z"}',
  );
  setLatest(env, 'v0.1.0-dev.20261209.10', COMMIT_B);

  // A heartbeat run never writes through a link the container planted.
  const victim = path.join(env.host, 'victim');
  fs.writeFileSync(victim, 'untouched\n');
  fs.symlinkSync(victim, path.join(env.deploy, 'data', STATUS_FILE));
  fs.symlinkSync(victim, path.join(env.deploy, 'data', 'host-timezone'));
  let status = runHelper(env);
  assert.equal(fs.readFileSync(victim, 'utf8'), 'untouched\n');
  assert.ok(!fs.lstatSync(path.join(env.deploy, 'data', STATUS_FILE)).isSymbolicLink());
  // Every run records the host's time zone for the server calendar, also
  // through a rename rather than the link.
  const hostZonePath = path.join(env.deploy, 'data', 'host-timezone');
  assert.ok(!fs.lstatSync(hostZonePath).isSymbolicLink());
  assert.match(fs.readFileSync(hostZonePath, 'utf8'), /^[A-Za-z0-9_+\-/]+\n$/);
  assert.equal(status.state, 'idle');
  assert.equal(status.installedTag, null);
  assert.ok(Date.now() - Date.parse(status.heartbeatAt) < 60000);
  assert.ok(!fs.existsSync(path.join(env.fixtures, 'curl.log')), 'no request, no download');

  // A request installs the newest release, even if the request asks for
  // something else: only its id and mode are read.
  fs.writeFileSync(
    path.join(env.deploy, 'data', REQUEST_FILE),
    '{"requestId":"manualrequest01","mode":"manual","tag":"v9.9.9","url":"https://evil.example/x"}',
  );
  status = runHelper(env);
  assert.equal(status.state, 'succeeded', JSON.stringify(status));
  assert.equal(status.requestId, 'manualrequest01');
  assert.equal(status.installedTag, 'v0.1.0-dev.20261209.10');
  assert.equal(status.installedCommit, COMMIT_B);
  assert.equal(deployed(env, 'src/server.js'), '// release-b\n');
  assert.equal(deployed(env, '.env'), 'SECRET=keep\n');
  assert.equal(deployed(env, 'data/newchat.db'), 'database\n');
  assert.ok(!fs.existsSync(path.join(env.deploy, 'data', REQUEST_FILE)));
  assert.ok(!fs.readFileSync(path.join(env.fixtures, 'curl.log'), 'utf8').includes('evil'));
  // The helper scripts were refreshed from the same verified commit.
  assert.ok(deployed(env, 'backend-updater/backend-updater.sh').includes('# release-b'));
  const backups = fs.readdirSync(path.join(env.host, 'yappa-update-backups'));
  assert.equal(backups.length, 1);
  // The proxy is restarted after the backend is recreated, so it resolves the
  // new container.
  assert.match(
    fs.readFileSync(path.join(env.fixtures, 'docker.log'), 'utf8'),
    /^restart yappa-proxy$/m,
  );

  // A heartbeat keeps the finished result.
  status = runHelper(env);
  assert.equal(status.state, 'succeeded');

  // Asking again with nothing newer changes nothing.
  request(env);
  status = runHelper(env);
  assert.equal(status.state, 'up_to_date');

  // A release older than the running code (lower database version) is
  // refused before anything changes.
  setLatest(env, 'v0.1.0-dev.20261209.11', COMMIT_D);
  request(env);
  status = runHelper(env);
  assert.equal(status.state, 'failed', JSON.stringify(status));
  assert.match(status.error, /older than the one the server runs/);
  assert.equal(deployed(env, 'src/server.js'), '// release-b\n');
  assert.equal(status.installedCommit, COMMIT_B);

  // A tag that does not point at the commit the release names is refused.
  setLatest(env, 'v0.1.0-dev.20261209.11', COMMIT_C, COMMIT_A);
  request(env);
  status = runHelper(env);
  assert.equal(status.state, 'failed');
  assert.match(status.error, /does not point at the commit/);
  assert.equal(deployed(env, 'src/server.js'), '// release-b\n');

  // A release whose backend does not become healthy is rolled back.
  setLatest(env, 'v0.1.0-dev.20261209.11', COMMIT_C);
  fs.writeFileSync(path.join(env.fixtures, 'health'), 'flaky\n');
  request(env, 'auto');
  status = runHelper(env);
  assert.equal(status.state, 'rolled_back', JSON.stringify(status));
  assert.equal(status.requestMode, 'auto');
  assert.equal(status.targetCommit, COMMIT_C);
  assert.equal(status.installedCommit, COMMIT_B);
  assert.equal(deployed(env, 'src/server.js'), '// release-b\n');

  // Running update-in-place.sh by hand forgets the release record, since the
  // helper can no longer know which release is installed.
  fs.writeFileSync(path.join(env.fixtures, 'health'), 'healthy\n');
  const manual = spawnSync(
    'bash',
    [path.join(env.helperDir, 'update-in-place.sh'), COMMIT_C],
    {
      env: {
        ...process.env,
        PATH: `${env.bin}:${process.env.PATH}`,
        YAPPA_DEPLOY_DIR: env.deploy,
        YAPPA_UPDATE_SOURCE_URL: `file://${path.join(env.fixtures, `source-${COMMIT_C}.tar.gz`)}`,
        YAPPA_UPDATE_HEALTH_ATTEMPTS: '2',
        YAPPA_UPDATE_HEALTH_DELAY: '0',
      },
      encoding: 'utf8',
    },
  );
  assert.equal(manual.status, 0, `${manual.stdout}\n${manual.stderr}`);
  assert.equal(deployed(env, 'src/server.js'), '// release-c\n');
  assert.ok(!fs.existsSync(path.join(env.helperDir, 'installed-release')));
  status = runHelper(env);
  assert.equal(status.installedTag, null);
}

// The update rebuilds livekit.yaml from .env with the release's generator,
// so a LiveKit configuration fix reaches servers that only press the update
// button. A LiveKit that does not stay up gets its previous file back.
function checkLiveKitRefresh() {
  const env = setUpHost();
  const COMMIT_E = 'e'.repeat(40);
  makeSourceTarball(path.join(env.fixtures, `source-${COMMIT_E}.tar.gz`), COMMIT_E, 'release-e');
  fs.writeFileSync(
    path.join(env.deploy, '.env'),
    [
      'LIVEKIT_PUBLIC_HOST=203.0.113.9',
      'LIVEKIT_API_KEY=lk_test',
      'LIVEKIT_API_SECRET=secret123',
      'LIVEKIT_UDP_PORT=7885',
      'LIVEKIT_RTC_INTERFACE=br0',
      '',
    ].join('\n'),
  );
  const oldConfig = 'rtc:\n  udp_port: 7885\n';
  fs.writeFileSync(path.join(env.deploy, 'livekit.yaml'), oldConfig, { mode: 0o640 });
  // Stand-in Docker: LiveKit's restart count comes from a fixture; "crash"
  // makes it climb on every look, like a LiveKit that cannot start.
  writeExecutable(
    path.join(env.bin, 'docker'),
    `#!/usr/bin/env bash
echo "$*" >> "${env.fixtures}/docker.log"
case "$1" in
  compose) exit 0 ;;
  inspect)
    if [[ "$*" == *yappa-livekit* ]]; then
      if grep -q crash "${env.fixtures}/livekit"; then
        n=$(( $(cat "${env.fixtures}/restarts" 2>/dev/null || echo 0) + 1 ))
        echo "$n" > "${env.fixtures}/restarts"
        echo "true $n"
      else
        echo "true 0"
      fi
    else
      echo healthy
    fi ;;
  *) exit 0 ;;
esac
`,
  );
  const update = () =>
    spawnSync('bash', [path.join(env.helperDir, 'update-in-place.sh'), COMMIT_E], {
      env: {
        ...process.env,
        PATH: `${env.bin}:${process.env.PATH}`,
        YAPPA_DEPLOY_DIR: env.deploy,
        YAPPA_UPDATE_SOURCE_URL: `file://${path.join(env.fixtures, `source-${COMMIT_E}.tar.gz`)}`,
        YAPPA_UPDATE_HEALTH_ATTEMPTS: '2',
        YAPPA_UPDATE_HEALTH_DELAY: '0',
        YAPPA_UPDATE_LIVEKIT_SETTLE_SECONDS: '1',
      },
      encoding: 'utf8',
    });

  // A LiveKit that keeps restarting gets the previous file back, and the
  // backend update still goes through.
  fs.writeFileSync(path.join(env.fixtures, 'livekit'), 'crash\n');
  let result = update();
  assert.equal(result.status, 0, `${result.stdout}\n${result.stderr}`);
  assert.match(result.stdout, /previous one was put back/);
  assert.equal(deployed(env, 'livekit.yaml'), oldConfig);
  assert.equal(deployed(env, 'src/server.js'), '// release-e\n');

  // A LiveKit that stays up keeps the rebuilt file, with its owner and mode.
  fs.writeFileSync(path.join(env.fixtures, 'livekit'), 'steady\n');
  result = update();
  assert.equal(result.status, 0, `${result.stdout}\n${result.stderr}`);
  assert.match(result.stdout, /LiveKit restarted with the new configuration/);
  const config = deployed(env, 'livekit.yaml');
  assert.match(config, /  udp_port: 7885\n  interfaces:\n    includes:\n      - br0\n/);
  assert.match(config, /keys:\n  lk_test: secret123\n$/);
  assert.equal(fs.statSync(path.join(env.deploy, 'livekit.yaml')).mode & 0o777, 0o640);
  assert.equal(deployed(env, 'livekit.yaml.previous'), oldConfig);
  assert.match(
    fs.readFileSync(path.join(env.fixtures, 'docker.log'), 'utf8'),
    /^restart yappa-livekit$/m,
  );

  // Nothing to change: LiveKit is left alone.
  fs.writeFileSync(path.join(env.fixtures, 'docker.log'), '');
  result = update();
  assert.equal(result.status, 0, `${result.stdout}\n${result.stderr}`);
  assert.doesNotMatch(
    fs.readFileSync(path.join(env.fixtures, 'docker.log'), 'utf8'),
    /yappa-livekit/,
  );
}

// ---------------------------------------------------------------------------
// HTTP routes.

const port = 4193;
const baseUrl = `http://127.0.0.1:${port}`;
const password = 'strong-passphrase';
const routeDataDir = fs.mkdtempSync(path.join(testDir, 'routes-'));
const dbPath = path.join(routeDataDir, 'test.db');

function identity(username) {
  const mediaKeyPair = crypto.generateKeyPairSync('x25519');
  return {
    username,
    keyPair: nacl.sign.keyPair(),
    mediaPublicKey: mediaKeyPair.publicKey.export({ format: 'jwk' }).x,
    mediaDeviceId: `device_${crypto.randomBytes(18).toString('base64url')}`,
    token: null,
  };
}

async function signIn(who) {
  const challenge = (
    await (await fetch(`${baseUrl}/api/auth/yuid/challenge`)).json()
  ).challenge;
  const sign = (text) =>
    Buffer.from(
      nacl.sign.detached(
        new Uint8Array(Buffer.from(text, 'utf8')),
        who.keyPair.secretKey,
      ),
    ).toString('base64url');
  const response = await fetch(`${baseUrl}/api/auth/session`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({
      username: who.username,
      password,
      yuidPublicKey: Buffer.from(who.keyPair.publicKey).toString('base64url'),
      yuidSignature: sign(
        `yappa-auth-v1|${challenge.serverId}|${who.username}|${challenge.nonce}`,
      ),
      yuidNonce: challenge.nonce,
      mediaDeviceId: who.mediaDeviceId,
      mediaPublicKey: who.mediaPublicKey,
      mediaDeviceSignature: sign(
        `yappa-media-device-v1|${challenge.serverId}|${who.username}|` +
          `${challenge.nonce}|${who.mediaPublicKey}|${who.mediaDeviceId}`,
      ),
      deviceName: 'Backend update integration test',
    }),
  });
  assert.equal(response.status, 201);
  who.token = (await response.json()).token;
}

async function call(who, method, route, body) {
  const headers = {};
  if (who?.token) headers.Authorization = `Bearer ${who.token}`;
  if (body !== undefined) headers['Content-Type'] = 'application/json';
  const response = await fetch(`${baseUrl}${route}`, {
    method,
    headers,
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  let json = {};
  try {
    json = await response.json();
  } catch (_) {
    // Some responses have no JSON body.
  }
  return { status: response.status, json };
}

async function checkRoutes() {
  const releases = http.createServer((_req, res) => {
    res.writeHead(200, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify(releaseJson('v0.1.0-dev.20261209.6', COMMIT_B)));
  });
  await new Promise((resolve) => releases.listen(0, '127.0.0.1', resolve));
  const server = spawn(process.execPath, ['src/server.js'], {
    cwd: serverRoot,
    env: {
      ...process.env,
      PORT: String(port),
      DB_PATH: dbPath,
      AUTH_RATE_LIMIT_MAX: '100',
      CHALLENGE_RATE_LIMIT_MAX: '100',
      ACCOUNT_MUTATION_RATE_LIMIT_MAX: '500',
      CORS_ORIGIN: '',
      BACKEND_UPDATE_RELEASES_URL: `http://127.0.0.1:${releases.address().port}/releases`,
    },
    stdio: ['ignore', 'ignore', 'pipe'],
  });
  let serverErrors = '';
  server.stderr.on('data', (chunk) => {
    serverErrors += chunk.toString();
  });
  try {
    for (let attempt = 0; ; attempt += 1) {
      try {
        if ((await fetch(`${baseUrl}/health`)).ok) break;
      } catch (_) {
        // Still starting.
      }
      if (attempt > 50) throw new Error(`Server did not start.\n${serverErrors}`);
      await new Promise((resolve) => setTimeout(resolve, 100));
    }
    const owner = identity('updateowner');
    const member = identity('updatemember');
    await signIn(owner);
    await signIn(member);

    const routes = [
      ['GET', '/api/server/backend-update'],
      ['POST', '/api/server/backend-update'],
      ['PATCH', '/api/server/backend-update/settings'],
    ];
    for (const [method, route] of routes) {
      assert.equal((await call(null, method, route)).status, 401, route);
      const refused = await call(member, method, route, method === 'GET' ? undefined : {});
      assert.equal(refused.status, 403, route);
      assert.equal(fs.existsSync(path.join(routeDataDir, REQUEST_FILE)), false);
    }

    const info = JSON.parse(
      fs.readFileSync(path.join(routeDataDir, 'backend-info.json'), 'utf8'),
    );
    assert.equal(info.schemaVersion, require('../src/db').CURRENT_SCHEMA_VERSION);

    let response = await call(owner, 'GET', '/api/server/backend-update');
    assert.equal(response.status, 200);
    assert.equal(response.json.update.latest.tag, 'v0.1.0-dev.20261209.6');
    assert.equal(response.json.update.helper.installed, false);
    assert.equal(response.json.update.autoUpdate, false);

    response = await call(owner, 'POST', '/api/server/backend-update', {});
    assert.equal(response.status, 409);
    assert.equal(response.json.error.code, 'updater_not_installed');

    fs.writeFileSync(
      path.join(routeDataDir, STATUS_FILE),
      JSON.stringify({
        schema: 1,
        helperVersion: 1,
        heartbeatAt: new Date().toISOString(),
        state: 'idle',
      }),
    );
    response = await call(owner, 'POST', '/api/server/backend-update', {});
    assert.equal(response.status, 202);
    assert.equal(response.json.update.pendingRequest.mode, 'manual');
    assert.ok(fs.existsSync(path.join(routeDataDir, REQUEST_FILE)));
    response = await call(owner, 'POST', '/api/server/backend-update', {});
    assert.equal(response.status, 409);
    assert.equal(response.json.error.code, 'update_already_requested');

    response = await call(owner, 'PATCH', '/api/server/backend-update/settings', {
      autoUpdate: 'yes',
    });
    assert.equal(response.status, 400);
    response = await call(owner, 'PATCH', '/api/server/backend-update/settings', {
      autoUpdate: true,
    });
    assert.equal(response.status, 200);
    assert.equal(response.json.update.autoUpdate, true);
  } finally {
    server.kill();
    releases.close();
  }
}

async function run() {
  checkReleaseParsing();
  await checkUpdaterModule();
  checkHostHelper();
  checkLiveKitRefresh();
  await checkRoutes();
  console.log('Backend update checks passed (module, host helper, routes).');
}

run()
  .catch((error) => {
    console.error(error);
    process.exitCode = 1;
  })
  .finally(() => {
    fs.rmSync(testDir, { recursive: true, force: true });
  });
