'use strict';

// Album covers for the DJ app when the source did not give one.
//
// A Spotify import already carries Spotify's album image, and a YouTube Music
// catalog match carries the album cover too. Everything else (a Spotify link
// read from the public embed, a plain YouTube video, a song stored before
// covers were kept) is looked up here by recording code, artist and title:
//
//   1. Deezer by ISRC, which names the exact recording.
//   2. Apple's iTunes Search by artist and title.
//   3. Deezer search by artist and title.
//   4. YouTube Music song search.
//
// A result is only used when its title and artist agree with the song, so a
// wrong cover is never shown; the caller falls back to the video thumbnail.
// Only the song's ISRC, artist and title leave the server. `fetchJson` and
// `searchMusic` are passed in (dj-sources.js) so this stays testable offline.

const match = require('./dj-match');

function agreement(song, found) {
  if (!found.title || !found.artist) return null;
  const forward = match.titleCoverage(song.title, [found.title]);
  const backward = match.titleCoverage(found.title, [song.title]);
  if (forward < 0.8 || backward < 0.5) return null;
  if (!match.creditsArtist(match.artistNames(song.artists), found.artist)) return null;
  // Karaoke, cover and remix releases have their own artwork.
  if (match.variantGap([found.title, found.album || ''], song.title).extra.length) return null;
  const expected = Number(song.duration) || 0;
  const length = Number(found.duration) || 0;
  const diff = expected && length ? Math.abs(expected - length) : null;
  // A guess read from a video title needs the length to agree as well.
  if (!song.exact && diff != null && diff > Math.max(30, expected * 0.2)) return null;
  let score = forward + backward * 0.5;
  if (diff != null) score += diff <= 5 ? 0.3 : diff <= 15 ? 0.15 : diff > 60 ? -0.3 : 0;
  if (typeof song.explicit === 'boolean' && typeof found.explicit === 'boolean') score += song.explicit === found.explicit ? 0.05 : -0.05;
  if (found.compilation) score -= 0.2;
  return score;
}

function best(song, rows) {
  let winner = null;
  for (const row of rows) {
    const artwork = match.safeArtwork(row.artwork);
    if (!artwork) continue;
    const score = agreement(song, row);
    if (score != null && (!winner || score > winner.score)) winner = { artwork, score };
  }
  return winner?.artwork || null;
}

function deezerRow(x) {
  const cover = x?.album?.cover_big || x?.album?.cover_xl || x?.album?.cover_medium || '';
  return {
    title: x?.title,
    artist: [x?.artist?.name, ...(Array.isArray(x?.contributors) ? x.contributors.map((c) => c?.name) : [])].filter(Boolean).join(', '),
    album: x?.album?.title,
    duration: x?.duration,
    explicit: typeof x?.explicit_lyrics === 'boolean' ? x.explicit_lyrics : null,
    // An album without a cover gets an address with an empty picture id.
    artwork: /\/cover\/\//.test(cover) ? null : cover,
  };
}

function itunesRow(x) {
  return {
    title: x?.trackName,
    artist: x?.artistName,
    album: x?.collectionName,
    duration: Number(x?.trackTimeMillis) / 1000 || 0,
    explicit: x?.trackExplicitness === 'explicit' ? true : x?.trackExplicitness === 'cleaned' ? false : null,
    compilation: /^various artists$/i.test(String(x?.collectionArtistName || '')),
    artwork: typeof x?.artworkUrl100 === 'string' ? x.artworkUrl100.replace(/\/\d+x\d+(bb)?(\.\w+)$/, '/600x600bb$2') : null,
  };
}

// Returns { artwork, source, complete }. `complete` is false when a lookup
// service failed, so the caller knows to try again soon rather than record
// "no cover exists".
async function findArtwork(song, { fetchJson, searchMusic }) {
  const names = match.artistNames(song?.artists || []);
  if (!song?.title || !names.length) return { artwork: null, source: null, complete: true };
  const core = match.coreTitle(song.title);
  const primary = names[0];
  let complete = true;
  const attempt = async (source, run) => {
    try {
      const artwork = await run();
      return artwork ? { artwork, source, complete: true } : null;
    } catch {
      complete = false;
      return null;
    }
  };
  const steps = [
    ...(song.isrc && /^[A-Z0-9]{12}$/.test(song.isrc) && fetchJson ? [['deezer-isrc', async () => {
      const data = await fetchJson(`https://api.deezer.com/track/isrc:${song.isrc}`);
      // The code names the recording; only guard against a mislabelled row.
      const row = deezerRow(data);
      return row.artwork && match.titleCoverage(song.title, [row.title]) >= 0.5 ? match.safeArtwork(row.artwork) : null;
    }]] : []),
    ...(fetchJson ? [
      ['itunes', async () => {
        const data = await fetchJson(`https://itunes.apple.com/search?media=music&entity=song&limit=15&term=${encodeURIComponent(`${primary} ${core}`)}`);
        return best(song, (data?.results || []).map(itunesRow));
      }],
      ['deezer', async () => {
        const quoted = (text) => text.replace(/"/g, ' ');
        const data = await fetchJson(`https://api.deezer.com/search?limit=15&q=${encodeURIComponent(`artist:"${quoted(primary)}" track:"${quoted(core)}"`)}`);
        return best(song, (data?.data || []).map(deezerRow));
      }],
    ] : []),
    ...(searchMusic ? [['ytmusic', async () => {
      const rows = await searchMusic(`${core} ${primary}`);
      return best(song, (rows || []).map((row) => ({
        title: row.title,
        artist: (row.artists || []).join(', '),
        album: row.album,
        duration: row.duration,
        explicit: typeof row.explicit === 'boolean' ? row.explicit : null,
        artwork: row.thumbnail,
      })));
    }]] : []),
  ];
  for (const [source, run] of steps) {
    const found = await attempt(source, run);
    if (found) return found;
  }
  return { artwork: null, source: null, complete };
}

module.exports = { agreement, findArtwork };
