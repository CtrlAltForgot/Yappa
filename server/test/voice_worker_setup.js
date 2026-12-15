'use strict';

// Checks src/voice-worker/setup.sh --auto, which new installs and the Server
// Updates helper run so owners never have to: it skips machines that cannot
// run the worker, sets it up where they can, does nothing while nothing
// changed, rebuilds after an update changed the worker, and leaves alone a
// worker the owner removed. Docker is a stand-in that logs its calls.

const assert = require('assert/strict');
const { spawnSync } = require('child_process');
const fs = require('fs');
const os = require('os');
const path = require('path');

const source = path.resolve(__dirname, '..', 'src', 'voice-worker');
const root = fs.mkdtempSync(path.join(os.tmpdir(), 'yappa-voice-setup-'));
const deploy = path.join(root, 'yappa');
const bin = path.join(root, 'bin');
const models = path.join(root, 'models');
const calls = path.join(root, 'docker-calls.log');

fs.mkdirSync(path.join(deploy, 'src'), { recursive: true });
fs.cpSync(source, path.join(deploy, 'src', 'voice-worker'), { recursive: true });
fs.mkdirSync(path.join(deploy, 'data'));
fs.writeFileSync(path.join(deploy, 'docker-compose.yml'), 'services: {}\n');
fs.writeFileSync(path.join(deploy, '.env'), 'JWT_SECRET=x\n');
fs.mkdirSync(bin);
fs.writeFileSync(path.join(bin, 'docker'), `#!/usr/bin/env bash
printf '%s\\n' "$*" >> "${calls}"
case "$1" in
  info) [[ -f "${root}/gpu" ]] && echo " Runtimes: io.containerd.runc.v2 nvidia runc"; exit 0 ;;
  compose) exit 0 ;;
  image) exit 1 ;;
  build) exit 0 ;;
  inspect)
    if [[ "$*" == *State.Running* ]]; then echo true; exit 0; fi
    [[ "$*" == *yappa-voice* ]] && exit 0
    exit 1 ;;
  restart|logs) exit 0 ;;
esac
exit 0
`, { mode: 0o755 });
fs.writeFileSync(path.join(bin, 'sleep'), '#!/bin/sh\nexit 0\n', { mode: 0o755 });

function auto(extra = []) {
  fs.writeFileSync(calls, '');
  const result = spawnSync('bash', [path.join(deploy, 'src', 'voice-worker', 'setup.sh'), '--auto', ...extra], {
    env: { ...process.env, PATH: `${bin}:${process.env.PATH}`, YAPPA_DEPLOY_DIR: deploy },
    encoding: 'utf8',
  });
  return {
    status: result.status,
    out: `${result.stdout}${result.stderr}`,
    docker: fs.readFileSync(calls, 'utf8').trim().split('\n').filter(Boolean),
    state: fs.existsSync(path.join(deploy, 'voice-worker-state.txt'))
      ? fs.readFileSync(path.join(deploy, 'voice-worker-state.txt'), 'utf8').trim()
      : '',
  };
}

try {
  // No model files: skipped, never an error, nothing built.
  let r = auto();
  assert.equal(r.status, 0, r.out);
  assert.match(r.out, /not set up: no model files/);
  assert.match(r.state, /^skipped /);
  assert.ok(!r.docker.some((line) => line.startsWith('build')));
  assert.ok(!fs.existsSync(path.join(deploy, 'docker-compose.override.yml')));

  // Model files named in .env, but no NVIDIA runtime: skipped, and not
  // looked at again within the hour.
  fs.mkdirSync(path.join(models, 'v3'), { recursive: true });
  fs.appendFileSync(path.join(deploy, '.env'), `YAPPA_VOICE_MODELS=${models}\n`);
  r = auto();
  assert.equal(r.status, 0, r.out);
  assert.match(r.out, /no NVIDIA runtime/);
  r = auto();
  assert.equal(r.status, 0);
  assert.equal(r.out, '');
  assert.ok(!r.docker.includes('info'));

  // A GPU appears (an hour later): set up, and the backend pointed at it.
  fs.writeFileSync(path.join(root, 'gpu'), '');
  fs.writeFileSync(path.join(deploy, 'voice-worker-state.txt'), r.state.replace(/^(\S+ \S+) \d+/, '$1 1'));
  r = auto();
  assert.equal(r.status, 0, r.out);
  assert.match(r.state, /^ready /);
  assert.ok(r.docker.some((line) => line.startsWith('build ') && line.includes('yappa-voice-worker:local')));
  const override = fs.readFileSync(path.join(deploy, 'docker-compose.override.yml'), 'utf8');
  assert.match(override, /Managed by src\/voice-worker\/setup.sh/);
  assert.ok(override.includes(`${models}:/models`));
  const env = fs.readFileSync(path.join(deploy, '.env'), 'utf8');
  assert.match(env, /^YAPPA_TTS_CLONE_URL=http:\/\/yappa-voice:8799$/m);
  assert.match(env, /^YAPPA_TTS_CLONE_TOKEN=[a-f0-9]{64}$/m);

  // Nothing changed: the once-a-minute run does nothing.
  r = auto();
  assert.equal(r.status, 0);
  assert.equal(r.out, '');
  assert.ok(!r.docker.some((line) => line.startsWith('build')));

  // An update changed the worker: rebuilt.
  fs.appendFileSync(path.join(deploy, 'src', 'voice-worker', 'server.py'), '\n# changed\n');
  r = auto();
  assert.equal(r.status, 0, r.out);
  assert.ok(r.docker.some((line) => line.startsWith('build ')));
  assert.match(r.state, /^ready /);

  // The owner removed it: the automatic run leaves it out.
  const removed = spawnSync('bash', [path.join(deploy, 'src', 'voice-worker', 'setup.sh'), '--remove'], {
    env: { ...process.env, PATH: `${bin}:${process.env.PATH}`, YAPPA_DEPLOY_DIR: deploy },
    encoding: 'utf8',
  });
  assert.equal(removed.status, 0, removed.stderr);
  r = auto();
  assert.equal(r.status, 0);
  assert.ok(!r.docker.some((line) => line.startsWith('build')));
  assert.ok(!fs.existsSync(path.join(deploy, 'docker-compose.override.yml')));

  // An override file the owner wrote is never replaced.
  fs.writeFileSync(path.join(deploy, 'voice-worker-state.txt'), '');
  fs.writeFileSync(path.join(deploy, 'docker-compose.override.yml'), 'services: {mine: {}}\n');
  r = auto();
  assert.equal(r.status, 0, r.out);
  assert.match(r.out, /was not written by this script/);
  assert.equal(fs.readFileSync(path.join(deploy, 'docker-compose.override.yml'), 'utf8'), 'services: {mine: {}}\n');

  console.log('Voice worker setup checks passed.');
} finally {
  fs.rmSync(root, { recursive: true, force: true });
}
