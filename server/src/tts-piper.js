'use strict';

// Runs Piper (the same local speech engine the Synopti bot uses) for the TTS
// feature. One Python worker process is started the first time someone
// speaks and stops itself after a quiet period, so an idle server spends no
// memory or CPU on speech. Requests are answered one at a time.

const { spawn } = require('child_process');
const fs = require('fs');
const os = require('os');
const path = require('path');

const WORKER_SCRIPT = path.join(__dirname, 'tts-piper-worker.py');
const DEFAULT_PYTHON = '/opt/tts-tools/bin/python3';
const IDLE_STOP_MS = 10 * 60 * 1000;
const REQUEST_TIMEOUT_MS = 60 * 1000;
const START_TIMEOUT_MS = 30 * 1000;
const MAX_AUDIO_BYTES = 24 * 1024 * 1024;

function pythonPath() {
  if (process.env.YAPPA_TTS_PYTHON) return process.env.YAPPA_TTS_PYTHON;
  return fs.existsSync(DEFAULT_PYTHON) ? DEFAULT_PYTHON : 'python3';
}

function threadCount() {
  const configured = Number(process.env.YAPPA_TTS_THREADS);
  if (Number.isInteger(configured) && configured >= 1 && configured <= 16) return configured;
  // Half the cores, at most four: fast enough for speech, and the rest of
  // the box (Yappa itself, other containers) keeps working.
  return Math.max(1, Math.min(4, Math.floor((os.cpus()?.length || 2) / 2)));
}

class PiperEngine {
  constructor({ log = () => {} } = {}) {
    this.log = log;
    this.child = null;
    this.buffer = Buffer.alloc(0);
    this.pending = null;
    this.queue = [];
    this.nextId = 1;
    this.idleTimer = null;
    this.ready = null;
  }

  /** Whether Piper is installed. Checked once, then remembered. */
  async available() {
    if (this.ready == null) {
      this.ready = this.request({ op: 'ping' }, START_TIMEOUT_MS).then(
        () => true,
        (error) => {
          this.log('speech tools are not installed', error?.message);
          return false;
        },
      );
    }
    return this.ready;
  }

  /** Forget a failed check, for example after the image was rebuilt. */
  recheck() {
    this.ready = null;
    return this.available();
  }

  /** WAV audio for `text` in the voice stored at `model`. */
  synthesize({ model, text, speaker = null, speed = null }) {
    return this.request({ model, text, speaker, speed }, REQUEST_TIMEOUT_MS);
  }

  request(body, timeoutMs) {
    return new Promise((resolve, reject) => {
      this.queue.push({ body, timeoutMs, resolve, reject });
      this.pump();
    });
  }

  pump() {
    if (this.pending || this.queue.length === 0) return;
    const job = this.queue.shift();
    let child;
    try {
      child = this.ensureChild();
    } catch (error) {
      job.reject(error);
      queueMicrotask(() => this.pump());
      return;
    }
    const id = String(this.nextId++);
    this.pending = { ...job, id, header: null };
    this.pending.timer = setTimeout(() => {
      this.failPending(new Error('The speech engine took too long.'));
      this.stop();
    }, job.timeoutMs);
    clearTimeout(this.idleTimer);
    try {
      child.stdin.write(`${JSON.stringify({ ...job.body, id })}\n`);
    } catch (error) {
      this.failPending(error);
      this.stop();
    }
  }

  ensureChild() {
    if (this.child) return this.child;
    const child = spawn(pythonPath(), [WORKER_SCRIPT], {
      stdio: ['pipe', 'pipe', 'pipe'],
      env: {
        PATH: process.env.PATH || '',
        HOME: os.tmpdir(),
        PYTHONDONTWRITEBYTECODE: '1',
        PYTHONUNBUFFERED: '1',
        YAPPA_TTS_THREADS: String(threadCount()),
        ...(process.env.YAPPA_TTS_LOADED_VOICES
          ? { YAPPA_TTS_LOADED_VOICES: process.env.YAPPA_TTS_LOADED_VOICES }
          : {}),
        ...(process.env.YAPPA_TTS_FAKE ? { YAPPA_TTS_FAKE: process.env.YAPPA_TTS_FAKE } : {}),
      },
    });
    this.child = child;
    this.buffer = Buffer.alloc(0);
    child.stdout.on('data', (chunk) => {
      if (this.child !== child) return;
      this.buffer = Buffer.concat([this.buffer, chunk]);
      this.consume();
    });
    // The worker never logs message text; keep only a short tail for errors.
    let stderrTail = '';
    child.stderr.on('data', (chunk) => {
      stderrTail = (stderrTail + chunk.toString('utf8')).slice(-400);
    });
    child.stdin.on('error', () => {});
    const gone = (why) => {
      if (this.child !== child) return;
      this.child = null;
      this.buffer = Buffer.alloc(0);
      if (this.pending) {
        const detail = stderrTail.trim().split('\n').pop() || why;
        this.failPending(new Error(`The speech engine stopped (${detail}).`));
      }
      this.pump();
    };
    child.on('error', (error) => gone(error.code || error.message));
    child.on('exit', (code, signal) => gone(signal || `exit ${code}`));
    return child;
  }

  consume() {
    const pending = this.pending;
    if (!pending) {
      this.buffer = Buffer.alloc(0);
      return;
    }
    if (!pending.header) {
      const newline = this.buffer.indexOf(0x0a);
      if (newline < 0) {
        if (this.buffer.length > 65536) {
          this.failPending(new Error('The speech engine sent an invalid reply.'));
          this.stop();
        }
        return;
      }
      let header;
      try {
        header = JSON.parse(this.buffer.subarray(0, newline).toString('utf8'));
      } catch {
        header = null;
      }
      const bytes = Number(header?.bytes || 0);
      if (!header || header.id !== pending.id || !Number.isInteger(bytes) || bytes < 0 || bytes > MAX_AUDIO_BYTES) {
        this.failPending(new Error('The speech engine sent an invalid reply.'));
        this.stop();
        return;
      }
      pending.header = header;
      this.buffer = this.buffer.subarray(newline + 1);
    }
    const need = Number(pending.header.bytes || 0);
    if (this.buffer.length < need) return;
    const audio = Buffer.from(this.buffer.subarray(0, need));
    this.buffer = this.buffer.subarray(need);
    const header = pending.header;
    clearTimeout(pending.timer);
    this.pending = null;
    if (header.ok) pending.resolve(audio);
    else pending.reject(new Error(`The speech engine could not say that (${header.error || 'error'}).`));
    this.scheduleIdleStop();
    this.pump();
  }

  failPending(error) {
    const pending = this.pending;
    if (!pending) return;
    clearTimeout(pending.timer);
    this.pending = null;
    pending.reject(error);
  }

  scheduleIdleStop() {
    clearTimeout(this.idleTimer);
    this.idleTimer = setTimeout(() => {
      if (!this.pending && this.queue.length === 0) this.stop();
    }, IDLE_STOP_MS);
    this.idleTimer.unref?.();
  }

  /** Stops the worker; the next request starts a fresh one. */
  stop() {
    clearTimeout(this.idleTimer);
    const child = this.child;
    this.child = null;
    this.buffer = Buffer.alloc(0);
    if (child) {
      try {
        child.kill('SIGKILL');
      } catch {
        // Already gone.
      }
    }
    if (this.pending) this.failPending(new Error('The speech engine was stopped.'));
    queueMicrotask(() => this.pump());
  }
}

/**
 * Shrinks a WAV to a small mono MP3 with FFmpeg (already in the image for
 * the DJ app), so listeners on slower connections hear speech sooner.
 * Returns null when FFmpeg is missing or fails; the WAV is sent instead.
 */
// EBU R128 loudness normalization to -16 LUFS (the usual level for spoken
// audio), with a -1.5 dBTP ceiling so loud clips are not clipped. A short
// silence pad keeps loudnorm from cutting the last syllable.
const LOUDNESS_FILTER = 'apad=pad_dur=0.15,loudnorm=I=-16:TP=-1.5:LRA=11';

async function encodeMp3(wav, { timeoutMs = 15000 } = {}) {
  // Every clip at the same loudness, whichever voice made it: Piper voices
  // and cloned voices come out at very different levels. A clip loudnorm
  // cannot measure (pure silence) is encoded as it is.
  return await runMp3Encoder(wav, ['-af', LOUDNESS_FILTER, '-ar', '24000'], timeoutMs)
    ?? await runMp3Encoder(wav, [], timeoutMs);
}

function runMp3Encoder(wav, filters, timeoutMs) {
  return new Promise((resolve) => {
    let child;
    try {
      child = spawn(process.env.YAPPA_TTS_FFMPEG || 'ffmpeg', [
        '-nostdin', '-v', 'error', '-f', 'wav', '-i', 'pipe:0',
        '-vn', ...filters,
        '-ac', '1', '-c:a', 'libmp3lame', '-b:a', '64k', '-f', 'mp3', 'pipe:1',
      ], { stdio: ['pipe', 'pipe', 'ignore'] });
    } catch {
      resolve(null);
      return;
    }
    const chunks = [];
    let size = 0;
    let done = false;
    const finish = (value) => {
      if (done) return;
      done = true;
      clearTimeout(timer);
      resolve(value);
    };
    const timer = setTimeout(() => {
      try { child.kill('SIGKILL'); } catch { /* gone */ }
      finish(null);
    }, timeoutMs);
    child.stdout.on('data', (chunk) => {
      size += chunk.length;
      if (size <= MAX_AUDIO_BYTES) chunks.push(chunk);
    });
    child.on('error', () => finish(null));
    child.on('close', (code) => finish(code === 0 && size > 0 && size <= MAX_AUDIO_BYTES ? Buffer.concat(chunks) : null));
    child.stdin.on('error', () => {});
    child.stdin.end(wav);
  });
}

module.exports = { PiperEngine, encodeMp3, threadCount };
