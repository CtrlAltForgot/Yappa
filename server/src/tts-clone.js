'use strict';

// Custom (cloned) voices for text to speech: the client for the cloning
// engine and the preparation of reference clips.
//
// Cloning needs a large speech model and wants a GPU, so it does not run in
// the backend container. The backend talks to a separate worker over HTTP,
// using the protocol of the worker in src/voice-worker (taken from the
// Synopti bot, see docs/internal/TTS.md):
//
//   GET  /status                       readiness, as JSON
//   POST /activity   { guildId, active }   keeps the model loaded while in use
//   POST /synthesize { text, voiceId, reference? }   answers audio/wav
//
// The worker remembers a voice by its id; it answers 409 when it has not
// seen that id yet (or forgot it), and the request is then repeated with the
// reference clip attached.

const fs = require('fs');
const { spawn } = require('child_process');

const REFERENCE_RATE = 24000;
const REFERENCE_MIN_SECONDS = 6;
const REFERENCE_SECONDS = 15;
const REFERENCE_MAX_INPUT_SECONDS = 300;
const ACTIVITY_THRESHOLD = 10 ** (-45 / 20);
const QUIET_THRESHOLD = 10 ** (-50 / 20);
const STATUS_TTL_MS = 15 * 1000;
// Steadier sampling than Chatterbox's defaults (temperature 0.8, top_p 1),
// which sometimes make up words that were not in the text. Both are within
// what the worker accepts for V3 (speech_settings.py).
const SPEECH_SETTINGS = Object.freeze({ temperature: 0.6, top_p: 0.9 });
const SYNTH_TIMEOUT_MS = 50 * 1000;
const MAX_CLONE_CHARS = 450;
// The worker keys "who is using me" by a Discord-style numeric id.
const ACTIVITY_ID = '900000000000000001';

function cloneError(code, message) {
  const error = new Error(message);
  error.clone = code;
  return error;
}

function referenceError(message) {
  const error = new Error(message);
  error.reference = true;
  return error;
}

/** Decodes any audio file FFmpeg understands to mono 24 kHz 16-bit samples. */
function decodeAudio(inputPath, { ffmpeg = process.env.YAPPA_TTS_FFMPEG || 'ffmpeg' } = {}) {
  return new Promise((resolve, reject) => {
    const maxBytes = (REFERENCE_MAX_INPUT_SECONDS + 1) * REFERENCE_RATE * 2;
    let child;
    try {
      child = spawn(ffmpeg, [
        '-nostdin', '-v', 'error', '-protocol_whitelist', 'file,pipe',
        '-i', inputPath, '-t', String(REFERENCE_MAX_INPUT_SECONDS + 1), '-vn',
        '-ac', '1', '-ar', String(REFERENCE_RATE),
        '-c:a', 'pcm_s16le', '-f', 's16le', 'pipe:1',
      ], { stdio: ['ignore', 'pipe', 'ignore'] });
    } catch (error) {
      reject(error);
      return;
    }
    const chunks = [];
    let size = 0;
    let settled = false;
    const finish = (error, value) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      if (error) reject(error);
      else resolve(value);
    };
    const timer = setTimeout(() => {
      child.kill('SIGKILL');
      finish(referenceError('That recording took too long to read.'));
    }, 45000);
    child.stdout.on('data', (chunk) => {
      size += chunk.length;
      if (size > maxBytes + 65536) {
        child.kill('SIGKILL');
        return;
      }
      chunks.push(chunk);
    });
    child.on('error', (error) => finish(error));
    child.on('close', (code) => {
      if (code !== 0 && size === 0) {
        finish(referenceError('That file is not audio Yappa can read. Try a WAV, MP3, OGG, FLAC or M4A file.'));
        return;
      }
      const buffer = Buffer.concat(chunks);
      finish(null, buffer.subarray(0, buffer.length - (buffer.length % 2)));
    });
  });
}

function wavFromPcm(pcm, rate = REFERENCE_RATE) {
  const header = Buffer.alloc(44);
  header.write('RIFF', 0, 'ascii');
  header.writeUInt32LE(36 + pcm.length, 4);
  header.write('WAVE', 8, 'ascii');
  header.write('fmt ', 12, 'ascii');
  header.writeUInt32LE(16, 16);
  header.writeUInt16LE(1, 20);
  header.writeUInt16LE(1, 22);
  header.writeUInt32LE(rate, 24);
  header.writeUInt32LE(rate * 2, 28);
  header.writeUInt16LE(2, 32);
  header.writeUInt16LE(16, 34);
  header.write('data', 36, 'ascii');
  header.writeUInt32LE(pcm.length, 40);
  return Buffer.concat([header, pcm]);
}

/**
 * Picks the part of a recording the cloning engine learns from: up to 15
 * seconds, starting where the person starts speaking. Nothing is denoised
 * or re-pitched. Throws a reference error with a message for the person
 * when the recording will not make a usable voice.
 */
function selectReference(pcm, rate = REFERENCE_RATE) {
  const samples = Math.floor(pcm.length / 2);
  const totalSeconds = samples / rate;
  if (totalSeconds < REFERENCE_MIN_SECONDS) {
    throw referenceError(`Record or upload at least ${REFERENCE_MIN_SECONDS} seconds of speech.`);
  }
  if (totalSeconds > REFERENCE_MAX_INPUT_SECONDS) {
    throw referenceError('That recording is longer than 5 minutes. Use a shorter one.');
  }
  const frame = Math.max(1, Math.floor(rate / 50));
  const levels = [];
  for (let start = 0; start < samples; start += frame) {
    const end = Math.min(samples, start + frame);
    let sum = 0;
    for (let i = start; i < end; i += 1) {
      const value = pcm.readInt16LE(i * 2) / 32768;
      sum += value * value;
    }
    levels.push(Math.sqrt(sum / (end - start)));
  }
  const firstActive = levels.findIndex((level) => level >= ACTIVITY_THRESHOLD);
  if (firstActive < 0) throw referenceError('That recording is silent. Check the microphone and try again.');
  // Start a moment before the first sound, unless that leaves too little.
  let beginFrame = Math.max(0, firstActive - 5);
  const minFrames = Math.ceil((REFERENCE_MIN_SECONDS * rate) / frame);
  if (levels.length - beginFrame < minFrames) beginFrame = Math.max(0, levels.length - minFrames);
  const endFrame = Math.min(levels.length, beginFrame + Math.round((REFERENCE_SECONDS * rate) / frame));
  const chosen = levels.slice(beginFrame, endFrame);
  const active = chosen.filter((level) => level >= ACTIVITY_THRESHOLD).length;
  const rms = Math.sqrt(chosen.reduce((sum, level) => sum + level * level, 0) / chosen.length);
  if (rms < QUIET_THRESHOLD) throw referenceError('That recording is too quiet to learn a voice from.');
  if (active / chosen.length < 0.3) {
    throw referenceError('That recording is mostly silence. Speak for the whole recording and try again.');
  }
  const begin = beginFrame * frame;
  const end = Math.min(samples, endFrame * frame);
  return {
    pcm: pcm.subarray(begin * 2, end * 2),
    seconds: Math.round(((end - begin) / rate) * 100) / 100,
  };
}

/** Turns an uploaded or recorded file into the WAV the cloning engine wants. */
async function prepareReference(inputPath, options) {
  const pcm = await decodeAudio(inputPath, options);
  const chosen = selectReference(pcm);
  return { wav: wavFromPcm(chosen.pcm), seconds: chosen.seconds };
}

class CloneEngine {
  constructor({
    url = process.env.YAPPA_TTS_CLONE_URL || '',
    token = process.env.YAPPA_TTS_CLONE_TOKEN || '',
    fetchImpl = (...args) => fetch(...args),
    log = () => {},
  } = {}) {
    this.url = '';
    try {
      const parsed = new URL(String(url || '').trim());
      if (parsed.protocol === 'http:' || parsed.protocol === 'https:') {
        this.url = parsed.toString().replace(/\/+$/, '');
      }
    } catch {
      this.url = '';
    }
    this.token = String(token || '').trim();
    this.fetch = fetchImpl;
    this.log = log;
    this.lastStatus = this.offline(this.configured ? 'Not checked yet' : 'Not set up');
    this.statusAt = 0;
    this.pendingStatus = null;
  }

  get configured() {
    return Boolean(this.url && this.token);
  }

  offline(reason) {
    return { configured: this.configured, available: false, warm: false, busy: false, model: '', reason };
  }

  headers() {
    return { authorization: `Bearer ${this.token}`, 'content-type': 'application/json' };
  }

  /** The worker's readiness; cached for a few seconds. Never throws. */
  async status({ fresh = false } = {}) {
    if (!this.configured) return this.lastStatus;
    if (!fresh && Date.now() - this.statusAt < STATUS_TTL_MS) return this.lastStatus;
    if (this.pendingStatus) return this.pendingStatus;
    this.pendingStatus = (async () => {
      let next;
      try {
        const response = await this.fetch(`${this.url}/status`, {
          headers: this.headers(), signal: AbortSignal.timeout(4000),
        });
        if (response.status === 401) next = this.offline('The engine rejected the access token');
        else if (!response.ok) next = this.offline('The engine did not answer properly');
        else {
          const body = await response.json();
          next = {
            configured: true,
            available: body.available === true,
            warm: body.warm === true,
            busy: body.busy === true,
            model: String(body.model || '').slice(0, 80),
            reason: body.available === true ? null : describeUnready(body),
          };
        }
      } catch {
        next = this.offline('The engine could not be reached');
      }
      this.lastStatus = next;
      this.statusAt = Date.now();
      this.pendingStatus = null;
      return next;
    })();
    return this.pendingStatus;
  }

  /** Tells the worker whether a custom voice is wanted soon, so it can load its model. */
  async activity(active) {
    if (!this.configured) return;
    try {
      await this.fetch(`${this.url}/activity`, {
        method: 'POST',
        headers: this.headers(),
        body: JSON.stringify({ guildId: ACTIVITY_ID, active: Boolean(active) }),
        signal: AbortSignal.timeout(3000),
      });
    } catch {
      // The next status check reports an unreachable worker.
    }
  }

  async post(body) {
    let response;
    try {
      response = await this.fetch(`${this.url}/synthesize`, {
        method: 'POST',
        headers: this.headers(),
        body: JSON.stringify(body),
        signal: AbortSignal.timeout(SYNTH_TIMEOUT_MS),
      });
    } catch {
      this.statusAt = 0;
      throw cloneError('unreachable', 'The voice cloning engine could not be reached.');
    }
    return response;
  }

  /** Speaks `text` in the voice of the reference clip. Resolves a WAV buffer. */
  async synthesize({ text, voiceId, referencePath }) {
    if (!this.configured) throw cloneError('unconfigured', 'No voice cloning engine is set up.');
    const words = String(text || '').slice(0, MAX_CLONE_CHARS);
    if (!words) throw cloneError('failed', 'Nothing to say.');
    let response = await this.post({ text: words, voiceId, speechSettings: SPEECH_SETTINGS });
    if (response.status === 409) {
      const reference = (await fs.promises.readFile(referencePath)).toString('base64');
      response = await this.post({ text: words, voiceId, reference, speechSettings: SPEECH_SETTINGS });
    }
    if (response.status === 429 || response.status === 503) {
      this.statusAt = 0;
      throw cloneError('busy', 'The voice cloning engine is busy.');
    }
    if (!response.ok) {
      this.statusAt = 0;
      throw cloneError('failed', `The voice cloning engine answered ${response.status}.`);
    }
    const wav = Buffer.from(await response.arrayBuffer());
    if (wav.length < 44 || wav.toString('ascii', 0, 4) !== 'RIFF') {
      throw cloneError('failed', 'The voice cloning engine returned something that is not audio.');
    }
    return wav;
  }
}

/** Why the worker cannot take a clip, with the numbers that explain it. */
function describeUnready(body) {
  const reason = String(body.reason || 'The engine is not ready').slice(0, 120);
  const free = Number(body.freeMiB);
  if (/memory/i.test(reason) && Number.isFinite(free) && free >= 0) {
    return body.warm === true
      ? `${reason} (${Math.round(free)} MB free)`
      : `${reason} (${Math.round(free)} MB free; loading the model needs about 5000 MB)`;
  }
  const util = Number(body.utilization);
  if (/GPU is busy/i.test(reason) && Number.isFinite(util)) return `${reason} (${Math.round(util)}% in use)`;
  return reason;
}

module.exports = {
  ACTIVITY_ID,
  REFERENCE_MIN_SECONDS,
  REFERENCE_RATE,
  REFERENCE_SECONDS,
  CloneEngine,
  decodeAudio,
  prepareReference,
  selectReference,
  wavFromPcm,
};
