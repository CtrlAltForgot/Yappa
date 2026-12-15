'use strict';

// Turns a typed chat message into the words the TTS voice says. Ported from
// the Synopti bot (DiscordVoiceBot/src/policy.js) so Yappa reads messages the
// same way: links, code blocks and commands are not read out, chat shorthand
// and typed faces are spoken as words, and long messages are cut into chunks.

const EMOJI_WORDS = require('./tts-emoji');

const LONGEST_EMOJI = Math.max(...[...EMOJI_WORDS.keys()].map((key) => key.length));

/**
 * Says emoji as words, by their shortcode (😭 is "sob"). Skin tones and
 * variation selectors are ignored, and a run of the same emoji is said once.
 */
function verbalizeEmoji(text) {
  const plain = text.replace(/[\u{1F3FB}-\u{1F3FF}\uFE0F]/gu, '');
  let out = '';
  let last = null;
  for (let i = 0; i < plain.length;) {
    let matched = null;
    for (let length = Math.min(LONGEST_EMOJI, plain.length - i); length > 0; length -= 1) {
      const said = EMOJI_WORDS.get(plain.slice(i, i + length));
      if (said) {
        matched = { said, key: plain.slice(i, i + length) };
        break;
      }
    }
    if (matched) {
      if (matched.key !== last) out += ` ${matched.said} `;
      last = matched.key;
      i += matched.key.length;
      continue;
    }
    const char = String.fromCodePoint(plain.codePointAt(i));
    if (!/\s/.test(char)) last = null;
    out += char;
    i += char.length;
  }
  return out;
}

const CHAT_EXPANSIONS = new Map([
  ['afaik', 'as far as I know'], ['afk', 'away from keyboard'], ['asap', 'as soon as possible'], ['asf', 'as fuck'],
  ['bff', 'best friends forever'], ['brb', 'be right back'], ['btw', 'by the way'], ['bc', 'because'], ['cuz', 'because'],
  ['dm', 'direct message'], ['fomo', 'fear of missing out'], ['ffs', "for fuck's sake"], ['frfr', 'for real for real'],
  ['fr', 'for real'], ['fwiw', 'for what it is worth'], ['fyi', 'for your information'], ['gaf', 'give a fuck'],
  ['ggs', 'good games'], ['gg', 'good game'], ['gj', 'good job'], ['hbd', 'happy birthday'], ['hbu', 'how about you'],
  ['hmu', 'hit me up'], ['idc', "I don't care"], ['idgaf', "I don't give a fuck"], ['idk', "I don't know"],
  ['ik', 'I know'], ['ikr', 'I know, right'], ['ilyt', 'I love you too'], ['ily', 'I love you'], ['imo', 'in my opinion'],
  ['imho', 'in my humble opinion'], ['irl', 'in real life'], ['istg', 'I swear to God'], ['jk', 'just kidding'],
  ['fml', 'fuck my life'], ['lmao', 'laughing my ass off'], ['lmfao', 'laughing my fucking ass off'],
  ['lmk', 'let me know'], ['mb', 'my bad'], ['ngl', 'not gonna lie'], ['np', 'no problem'], ['nvm', 'never mind'],
  ['omfg', 'oh my fucking God'], ['omg', 'oh my God'], ['oml', 'oh my Lord'], ['omw', 'on my way'], ['pls', 'please'],
  ['plz', 'please'], ['rofl', 'rolling on the floor laughing'], ['rn', 'right now'], ['smh', 'shaking my head'],
  ['stfu', 'shut the fuck up'], ['tbf', 'to be fair'], ['tbh', 'to be honest'], ['thx', 'thanks'],
  ['tmi', 'too much information'], ['ttyl', 'talk to you later'], ['ty', 'thank you'], ['wbu', 'what about you'],
  ['wdym', 'what do you mean'], ['wth', 'what the heck'], ['wya', 'where you at'], ['wyd', 'what are you doing'],
  ['wym', 'what do you mean'], ['yw', 'you are welcome'],
]);

const CHAT_EXPANSION_PATTERNS = [...CHAT_EXPANSIONS].map(([short, long]) => [new RegExp(`\\b${short}\\b`, 'gi'), long]);

const TYPED_FACES = [
  [/:['’]-?D/gi, 'tears of joy face'], [/T_T|;_;|:'\(|:'-\(/gi, 'crying face'],
  [/>:-?\(|>:\(/g, 'angry face'], [/>_<|>\.<|<\._/g, 'frustrated face'], [/D:|:-?\(|=\(/g, 'sad face'],
  [/:-?\)|=\)|\(:/g, 'smiley face'], [/;-?[)D]/gi, 'winking face'], [/:-?D|=D|xD|XD/gi, 'laughing face'],
  [/;-?[pP]|:-?[pP]/g, 'silly face'], [/:-?[/]/g, 'bummed face'], [/:-?\|/g, 'neutral face'],
  [/:-?[oO]|[oO]_[oO]|o_O|O_o/gi, 'surprised face'], [/:[3]/g, 'cat face'],
  [/-_-/g, 'unimpressed face'], [/\._\./g, 'blank face'], [/\^_\^|\^\^/g, 'happy face'],
];

function expandChatShorthand(text) {
  let out = text;
  for (const [pattern, replacement] of TYPED_FACES) out = out.replace(pattern, replacement);
  for (const [pattern, long] of CHAT_EXPANSION_PATTERNS) out = out.replace(pattern, long);
  return out;
}

function isImageLink(value) {
  try {
    const url = new URL(value);
    if (url.protocol !== 'http:' && url.protocol !== 'https:') return false;
    return /\.(?:apng|avif|bmp|gif|jpe?g|png|svg|webp)$/i.test(url.pathname)
      || /(^|\.)(?:tenor\.com|giphy\.com)$/i.test(url.hostname);
  } catch {
    return false;
  }
}

function verbalizeIpv4(text) {
  const digits = ['zero', 'one', 'two', 'three', 'four', 'five', 'six', 'seven', 'eight', 'nine'];
  return text.replace(/(?<![\p{L}\p{N}_.])(\d{1,3}(?:\.\d{1,3}){3})(?![\p{L}\p{N}_.])/gu, (address) => {
    const octets = address.split('.');
    if (octets.some((octet) => Number(octet) > 255)) return address;
    return octets.map((octet) => [...octet].map((digit) => digits[Number(digit)]).join(' ')).join(' dot ');
  });
}

function abbreviateLargeNumbers(text) {
  const units = ['', 'Thousand', 'Million', 'Billion', 'Trillion', 'Quadrillion', 'Quintillion'];
  return text.replace(/(^|[^\p{L}\p{N}])([+-]?)(\d[\d,]*(?:\.\d+)?)(?![\p{L}\p{N}])/gu, (_all, before, sign, raw) => {
    const n = Number(raw.replaceAll(',', ''));
    if (!Number.isFinite(n) || Math.abs(n) < 10000) return `${before}${sign}${raw}`;
    const power = Math.min(5, Math.floor(Math.log10(Math.abs(n)) / 3));
    const scaled = Math.abs(n) / (1000 ** power);
    const value = Number(scaled.toFixed(1)).toString();
    return `${before}${sign === '-' ? 'minus ' : sign === '+' ? 'plus ' : ''}${value} ${units[power]}`;
  });
}

/**
 * The words to say for a typed message, or '' when nothing should be said
 * (empty, only a command, or only markup).
 */
function speechText(raw, { hasImage = false, maxChars = 1000 } = {}) {
  let imageAnnounced = false;
  let text = String(raw || '')
    .replace(/```[\s\S]*?```/g, ' code block ')
    .replace(/https?:\/\/[^\s<>]+/gi, (link) => {
      const url = link.replace(/[)\],.!?]+$/, '');
      if (isImageLink(url)) {
        imageAnnounced = true;
        return ' sent an image ';
      }
      return ' link ';
    })
    .replace(/<a?:([\w]+):\d+>/g, '$1')
    .replace(/<3/gi, ' heart ')
    .replace(/<[^>]+>/g, '')
    // eslint-disable-next-line no-control-regex
    .replace(/[\u0000-\u001f\u007f]/g, ' ')
    .replace(/\s+/g, ' ')
    .trim();
  text = verbalizeEmoji(text).replace(/\s+/g, ' ').trim();
  if (hasImage && !imageAnnounced) text = `${text}${text ? ' ' : ''}sent an image`;
  if (!text || /^[/!.$]/.test(text) || /^\?[a-z][\w-]*(?:\s|$)/i.test(text)) return '';
  if (text === '?') text = 'what?';
  text = expandChatShorthand(text);
  return abbreviateLargeNumbers(verbalizeIpv4(text)).slice(0, maxChars).trim();
}

/** Cuts speech into chunks of at most `max` characters at word breaks. */
function splitSpeech(text, max = 220) {
  const parts = [];
  let rest = String(text || '').trim();
  while (rest.length > max) {
    let cut = rest.lastIndexOf(' ', max);
    if (cut < max * 0.55) cut = max;
    else if (rest.slice(cut).trimStart().length < max * 0.25) {
      const balanced = rest.lastIndexOf(' ', Math.floor(rest.length / 2));
      if (balanced >= max * 0.4) cut = balanced;
    }
    parts.push(rest.slice(0, cut).trim());
    rest = rest.slice(cut).trimStart();
  }
  if (rest) parts.push(rest);
  return parts;
}

/** "Name says: " when the speaker changed since the last spoken message. */
function speakerPrefix(userId, displayName, lastUserId, enabled = true) {
  if (!enabled || userId == null || String(userId) === String(lastUserId)) return '';
  const name = String(displayName || 'Someone').replace(/[@`*_~|>]/g, '').slice(0, 80).trim() || 'Someone';
  return `${name} says: `;
}

/** Length of a PCM WAV in seconds, or null when it is not one. */
function wavDurationSeconds(audio) {
  if (!Buffer.isBuffer(audio) || audio.length < 44
    || audio.toString('ascii', 0, 4) !== 'RIFF' || audio.toString('ascii', 8, 12) !== 'WAVE') return null;
  let bytesPerSecond = null;
  for (let offset = 12; offset + 8 <= audio.length;) {
    const size = audio.readUInt32LE(offset + 4);
    const start = offset + 8;
    const chunk = audio.toString('ascii', offset, offset + 4);
    if (chunk === 'fmt ' && size >= 16 && start + 16 <= audio.length) {
      if (audio.readUInt16LE(start) !== 1) return null;
      bytesPerSecond = audio.readUInt32LE(start + 8);
      if (!bytesPerSecond) return null;
    }
    if (chunk === 'data') {
      if (bytesPerSecond == null) return null;
      // Streamed WAVs may leave the data size as 0 or 0xFFFFFFFF.
      const dataBytes = size === 0 || start + size > audio.length ? audio.length - start : size;
      return dataBytes / bytesPerSecond;
    }
    offset = start + size + (size & 1);
  }
  return null;
}

/** The longest a clip for `text` should reasonably be; longer is runaway output. */
function speechDurationLimitSeconds(text) {
  const words = String(text).trim().split(/\s+/).filter(Boolean);
  const longest = words.reduce((max, word) => Math.max(max, word.length), 0);
  return Math.max(8, 3 + words.length * 0.8, 3 + longest * 0.28);
}

/**
 * How long a cloned voice may take to say `text`. Chatterbox sometimes keeps
 * talking after the text ends and makes up words; a natural reading is about
 * three words a second, so anything well past that is cut off.
 */
function clonedSpeechLimitSeconds(text) {
  const value = String(text).trim();
  const words = value.split(/\s+/).filter(Boolean).length;
  return Math.max(2.5, 1.2 + words * 0.55, 1.2 + value.length * 0.075);
}

/**
 * Makes cloned voices end where the text ends: without a full stop the
 * model tends to run on.
 */
function endSentence(text) {
  const value = String(text).trim();
  return /[.!?…]["')\]]*$/.test(value) ? value : `${value}.`;
}

/**
 * Cuts a 16-bit PCM WAV to at most `maxSeconds`, fading out the last 80 ms
 * so the cut does not click. Returns the WAV as it is when it is shorter or
 * not a format this understands.
 */
function trimWav(audio, maxSeconds) {
  if (!Buffer.isBuffer(audio) || audio.toString('ascii', 0, 4) !== 'RIFF') return audio;
  let format = null;
  for (let offset = 12; offset + 8 <= audio.length;) {
    const size = audio.readUInt32LE(offset + 4);
    const start = offset + 8;
    const chunk = audio.toString('ascii', offset, offset + 4);
    if (chunk === 'fmt ' && size >= 16 && start + 16 <= audio.length) {
      format = {
        pcm: audio.readUInt16LE(start) === 1,
        channels: audio.readUInt16LE(start + 2),
        rate: audio.readUInt32LE(start + 4),
        bits: audio.readUInt16LE(start + 14),
      };
    }
    if (chunk === 'data') {
      if (!format || !format.pcm || format.bits !== 16 || !format.rate || !format.channels) return audio;
      const frame = format.channels * 2;
      const dataBytes = size === 0 || start + size > audio.length ? audio.length - start : size;
      const keep = Math.floor((maxSeconds * format.rate)) * frame;
      if (dataBytes <= keep) return audio;
      const out = Buffer.from(audio.subarray(0, start + keep));
      out.writeUInt32LE(keep, offset + 4);
      out.writeUInt32LE(out.length - 8, 4);
      const fadeFrames = Math.min(Math.floor(format.rate * 0.08), keep / frame);
      for (let i = 0; i < fadeFrames; i += 1) {
        const gain = i / fadeFrames;
        const at = start + keep - (i + 1) * frame;
        for (let c = 0; c < format.channels; c += 1) {
          const pos = at + c * 2;
          out.writeInt16LE(Math.round(out.readInt16LE(pos) * gain), pos);
        }
      }
      return out;
    }
    offset = start + size + (size & 1);
  }
  return audio;
}

module.exports = {
  clonedSpeechLimitSeconds,
  endSentence,
  trimWav,
  speechText,
  splitSpeech,
  speakerPrefix,
  expandChatShorthand,
  abbreviateLargeNumbers,
  wavDurationSeconds,
  speechDurationLimitSeconds,
  verbalizeEmoji,
};
