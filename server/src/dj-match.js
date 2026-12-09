'use strict';

// Song matching for the DJ app. This is a port of the matching used by the
// Synopti Discord music bot (DiscordVoiceBot/src/music.js and policy.js), so
// a request finds the same recording here as it does there:
//
// * A YouTube or SoundCloud link plays that exact upload.
// * A Spotify track, album or playlist link is read from Spotify's public
//   embed metadata (title, artists, duration, explicit flag, ISRC). Spotify
//   audio is never streamed; each track is matched to a YouTube upload when it
//   is about to play.
// * A Spotify match gathers YouTube Music catalog results and ordinary
//   YouTube results for several queries, then scores every candidate on
//   title coverage, primary artist, duration and version labels. Remixes,
//   covers, live, sped up, slowed, instrumental and clean edits are refused
//   unless the Spotify title asks for them, and an explicit Spotify track only
//   accepts a candidate whose metadata marks it explicit.
// * A plain text search plays YouTube's top result, as in Synopti.
// * When Synopti's rules refuse everything, progressively looser tiers
//   (close, loose, best effort) and a second round of searches keep the room
//   playing: a song is only skipped when no upload resembles it at all.
//
// Everything that reaches the network is passed in as a provider so the
// matching itself is pure and testable. Providers live in dj-sources.js.

const SEARCH_MAX_LENGTH = 500;
const MAX_IMPORTED_TRACKS = 1000;

function parseMusicInput(input) {
  const value = String(input ?? '').trim();
  if (!value || value.length > SEARCH_MAX_LENGTH) {
    throw matchError('Enter a YouTube, Spotify, or SoundCloud link, or a short song search.');
  }
  if (!/^https?:\/\//i.test(value)) {
    if (/^[a-z][a-z0-9+.-]*:/i.test(value) || /^\W/.test(value)) {
      throw matchError('Use a YouTube, Spotify, or SoundCloud HTTPS link, or a song name.');
    }
    return { kind: 'search', query: value };
  }
  let url;
  try {
    url = new URL(value);
  } catch {
    throw matchError('That link could not be read.');
  }
  if (url.protocol !== 'https:' || url.port || url.username || url.password) {
    throw matchError('Use a normal HTTPS music link.');
  }
  if (['youtube.com', 'www.youtube.com', 'music.youtube.com', 'm.youtube.com', 'youtu.be'].includes(url.hostname)) {
    const id = url.hostname === 'youtu.be'
      ? url.pathname.slice(1).split('/')[0]
      : url.searchParams.get('v') || url.pathname.match(/^\/(?:shorts|live)\/([\w-]+)/)?.[1];
    const list = url.searchParams.get('list');
    if (id && /^[\w-]{11}$/.test(id)) return { kind: 'youtube', url: `https://www.youtube.com/watch?v=${id}` };
    if (list && /^[\w-]{10,100}$/.test(list)) return { kind: 'playlist', url: `https://www.youtube.com/playlist?list=${list}` };
    throw matchError('That YouTube link does not identify a video or playlist.');
  }
  if (url.hostname === 'open.spotify.com') {
    const match = url.pathname.match(/^\/(?:intl-[a-z]+\/)?(track|album|playlist)\/([A-Za-z0-9]{22})\/?$/);
    if (match) return { kind: 'spotify', type: match[1], url: `https://open.spotify.com/${match[1]}/${match[2]}` };
  }
  if (['soundcloud.com', 'www.soundcloud.com', 'm.soundcloud.com'].includes(url.hostname)) {
    const match = url.pathname.match(/^\/([A-Za-z0-9_-]+)\/([A-Za-z0-9_-]+)\/?$/);
    if (match) return { kind: 'soundcloud', url: `https://soundcloud.com/${match[1]}/${match[2]}` };
    throw matchError('That SoundCloud link does not identify a track.');
  }
  throw matchError('Supported links: YouTube, public Spotify tracks/albums/playlists, and SoundCloud tracks.');
}

function matchError(message, code = 'dj_request_invalid') {
  const error = new Error(message);
  error.djMatch = { status: 400, code, message };
  return error;
}

// Cover art hosts the backend will fetch on a client's behalf: Spotify,
// YouTube, YouTube Music, SoundCloud, and the two lookup services used when
// the source has no album cover (Apple's iTunes Search and Deezer).
function safeArtwork(value) {
  try {
    const url = new URL(value);
    const host = url.hostname;
    const allowed = url.protocol === 'https:' && !url.port && !url.username && !url.password &&
      (['i.scdn.co', 'i.ytimg.com', 'img.youtube.com', 'lh3.googleusercontent.com'].includes(host) ||
        ['.spotifycdn.com', '.sndcdn.com', '.ytimg.com', '.mzstatic.com', '.dzcdn.net'].some((suffix) => host.endsWith(suffix)));
    if (!allowed) return null;
    // YouTube Music hands out 60 or 120 pixel covers; the same address serves
    // any size.
    if (host === 'lh3.googleusercontent.com') {
      url.pathname = url.pathname.replace(/=w\d+-h\d+(?=-|$)/, '=w544-h544');
    }
    return url.toString();
  } catch {
    return null;
  }
}

// A video thumbnail is a frame of the upload, not the album cover, so a real
// cover replaces it whenever one can be found.
function isVideoThumbnail(value) {
  try {
    const host = new URL(value).hostname;
    return host === 'img.youtube.com' || host === 'i.ytimg.com' || host.endsWith('.ytimg.com');
  } catch {
    return false;
  }
}

function largestImage(list) {
  if (!Array.isArray(list)) return null;
  const size = (x) => Number(x?.width ?? x?.maxWidth ?? x?.height ?? x?.maxHeight) || 0;
  return [...list].filter((x) => x?.url).sort((a, b) => size(b) - size(a))[0]?.url || null;
}

function spotifyArtwork(track, root) {
  // A playlist's own picture is not the cover of the songs in it.
  const rootIsPlaylist = root && root !== track && (root.type === 'playlist' || /playlist/i.test(String(root.uri || '')));
  const sources = [
    track?.image, track?.thumbnail, largestImage(track?.coverArt?.sources),
    largestImage(track?.visualIdentity?.image), largestImage(track?.images),
    largestImage(track?.album?.images), track?.album?.image,
    largestImage(track?.albumOfTrack?.coverArt?.sources),
    ...(rootIsPlaylist ? [] : [
      root?.image, largestImage(root?.coverArt?.sources),
      largestImage(root?.visualIdentity?.image), largestImage(root?.images),
    ]),
  ];
  return sources.map(safeArtwork).find(Boolean) || null;
}

function spotifyExplicit(track) {
  const value = track?.explicit ?? track?.isExplicit ?? track?.is_explicit ?? track?.explicitContent ?? track?.contentRating?.label ?? track?.contentRating;
  if (typeof value === 'boolean') return value;
  if (typeof value === 'number') return value === 1 ? true : value === 0 ? false : null;
  if (typeof value === 'string') {
    if (/^(?:explicit|true|yes|1)$/i.test(value.trim())) return true;
    if (/^(?:clean|not explicit|false|no|0)$/i.test(value.trim())) return false;
  }
  return null;
}

function spotifyRecordingId(track) {
  const value = track?.external_ids?.isrc ?? track?.externalIds?.isrc ?? track?.externalId?.isrc ?? track?.isrc;
  return typeof value === 'string' && /^[A-Z0-9]{12}$/i.test(value.trim()) ? value.trim().toUpperCase() : null;
}

function cleanText(value, max = 200) {
  return String(value ?? '').replace(/[\u0000-\u001f\u007f]/g, ' ').replace(/\s+/g, ' ').trim().slice(0, max);
}

function youtubeTrack(x) {
  if (!x?.id || !/^[\w-]{11}$/.test(x.id)) throw matchError('YouTube returned an unavailable track.', 'dj_track_unavailable');
  const artist = x.artist || (Array.isArray(x.artists) ? x.artists.join(', ') : null) || x.channel || x.uploader || null;
  const artwork = safeArtwork(x.thumbnail || x.thumbnails?.at?.(-1)?.url);
  return {
    title: cleanText(x.title || 'YouTube track'),
    url: `https://www.youtube.com/watch?v=${x.id}`,
    duration: Number(x.duration) || 0,
    source: 'YouTube',
    isLive: !!x.is_live || x.live_status === 'is_live',
    ...(artist ? { artist: cleanText(artist) } : {}),
    ...(artwork ? { artwork } : {}),
  };
}

function soundcloudTrack(x, url) {
  if (!x?.title) throw matchError('SoundCloud did not return an available track.', 'dj_track_unavailable');
  const artist = x.artist || x.uploader || x.creator || null;
  const artwork = safeArtwork(x.thumbnail || x.artwork_url);
  return {
    title: cleanText(x.title),
    url,
    duration: Number(x.duration) || 0,
    source: 'SoundCloud',
    isLive: !!x.is_live,
    ...(artist ? { artist: cleanText(artist) } : {}),
    ...(artwork ? { artwork } : {}),
  };
}

function spotifyTrackFrom(x, root, sourceUrl) {
  const title = cleanText(x?.title || x?.name);
  const artists = (Array.isArray(x?.artists)
    ? x.artists.map((a) => (typeof a === 'string' ? a : a?.name))
    : x?.subtitle ? [x.subtitle] : []).map((a) => cleanText(a, 120)).filter(Boolean);
  if (!title || !artists.length) return null;
  const isrc = spotifyRecordingId(x);
  const durationMs = Number(x?.duration ?? x?.duration_ms) || 0;
  return {
    title,
    artist: artists.join(', '),
    spotifyTitle: title,
    spotifyArtists: artists,
    spotifyExplicit: spotifyExplicit(x),
    ...(isrc ? { spotifyIsrc: isrc } : {}),
    spotifyUrl: sourceUrl,
    artwork: spotifyArtwork(x, root),
    duration: durationMs / 1000,
    source: 'Spotify match',
  };
}

// Turns what a member typed into one or more tracks to queue. Spotify tracks
// stay unmatched until they are about to play, as in Synopti.
async function resolveRequest(input, { metadata, spotifyData, maxTracks = MAX_IMPORTED_TRACKS }) {
  const parsed = parseMusicInput(input);
  if (parsed.kind === 'spotify') {
    let data;
    try {
      data = await spotifyData(parsed.url);
    } catch {
      throw matchError('Spotify could not read this link. Check that it is public.', 'dj_provider_failed');
    }
    const items = data?.trackList || [data];
    const tracks = items.map((x) => spotifyTrackFrom(x, data, parsed.url)).filter(Boolean);
    if (!tracks.length) throw matchError('Spotify returned no accessible tracks.', 'dj_provider_failed');
    if (tracks.length > maxTracks) throw matchError(`This request has more than ${maxTracks} tracks.`, 'dj_request_too_large');
    const note = parsed.type === 'track'
      ? 'Spotify track will be matched on YouTube.'
      : "Imported tracks from Spotify's public preview, which can leave some out.";
    return { tracks, note };
  }
  if (parsed.kind === 'soundcloud') {
    const data = await metadata(parsed.url, false);
    let canonicalUrl = parsed.url;
    try {
      const resolved = parseMusicInput(data.webpage_url || data.original_url || parsed.url);
      if (resolved.kind === 'soundcloud') canonicalUrl = resolved.url;
    } catch {}
    return { tracks: [soundcloudTrack(data, canonicalUrl)], note: '' };
  }
  const data = await metadata(parsed.kind === 'search' ? `ytsearch1:${parsed.query}` : parsed.url, parsed.kind === 'playlist');
  const items = data?.entries || [data];
  if (items.length > maxTracks) throw matchError(`This playlist has more than ${maxTracks} tracks. Use a smaller playlist or single links.`, 'dj_request_too_large');
  if (!items.length || items.some((x) => !x || x.availability === 'private' || x.availability === 'premium_only')) {
    throw matchError('The request contains unavailable tracks. Use individual links.', 'dj_track_unavailable');
  }
  const tracks = items.map(youtubeTrack);
  if (tracks.some((t) => t.isLive)) throw matchError('Live streams cannot be queued.', 'dj_track_live');
  return {
    tracks,
    note: parsed.kind === 'playlist' ? 'Only tracks exposed by YouTube can be imported; hidden items are skipped.' : '',
  };
}

// Results a member can pick from: YouTube Music catalog songs first, then
// ordinary YouTube videos that the catalog did not already list.
async function searchCatalog(query, { metadata, searchMusic, limit = 12 }) {
  const parsed = parseMusicInput(query);
  if (parsed.kind !== 'search') {
    const { tracks } = await resolveRequest(query, { metadata, spotifyData: async () => { throw new Error('no'); }, maxTracks: limit })
      .catch(() => ({ tracks: [] }));
    return tracks.slice(0, limit);
  }
  const [music, videos] = await Promise.all([
    Promise.resolve().then(() => searchMusic(parsed.query)).catch(() => []),
    Promise.resolve().then(() => metadata(`ytsearch10:${parsed.query}`, true)).catch(() => null),
  ]);
  const results = [];
  const seen = new Set();
  for (const row of music || []) {
    if (!row?.id || seen.has(row.id) || row.available === false) continue;
    try {
      results.push({ ...youtubeTrack({ ...row, artist: row.artists?.join(', ') }), source: 'YouTube Music', explicit: row.explicit === true });
      seen.add(row.id);
    } catch {}
  }
  for (const entry of videos?.entries || []) {
    if (!entry?.id || seen.has(entry.id)) continue;
    try {
      const track = youtubeTrack(entry);
      if (track.isLive) continue;
      results.push(track);
      seen.add(entry.id);
    } catch {}
  }
  return results.slice(0, limit);
}

// Every acceptable YouTube upload for a queued track, best first. The caller
// tries them in order and plays the first one it can fetch, which is what
// Synopti's playable() does with stream URLs.
//
// Tiers, each only adding uploads the ones before it did not take:
//   strict       Synopti's rules (scoreSpotifyCandidate).
//   close        same version, most of the title, close length, the artist
//                unless the length is within 8 s.
//   loose        same version (an unlabelled radio edit or clean cut counts),
//                half the title, any credited artist, length within 35%.
//   best-effort  the same song in another cut (live, acoustic, clean) rather
//                than nothing. Never a cover, remix, instrumental or a
//                sped-up/slowed edit.
// When strict and close find nothing, a second round of searches (shorter
// title, "artist - title", lyrics/audio uploads, the bare ISRC) runs first.
async function matchCandidates(track, { metadata, searchMusic }) {
  if (track.url) {
    const parsed = parseMusicInput(track.url);
    if (parsed.kind !== 'youtube' && parsed.kind !== 'soundcloud') {
      throw matchError('Direct playback requires a YouTube or SoundCloud track link.');
    }
    return [{ url: parsed.url, title: track.title, artist: track.artist || null, duration: Number(track.duration) || 0, artwork: track.artwork || null, match: null }];
  }
  const spotifyTitle = track.spotifyTitle || String(track.title || '').split(' — ')[0];
  const spotifyArtists = track.spotifyArtists || String(track.artist || '').split(/,\s*/).filter(Boolean);
  const baseQuery = `${spotifyTitle} ${spotifyArtists.join(' ')}`;
  const isrc = spotifyRecordingId({ isrc: track.spotifyIsrc });
  const queries = track.spotifyExplicit === true
    ? [...(isrc ? [`${baseQuery} ${isrc}`] : []), `${baseQuery} explicit`, `${baseQuery} uncensored`, baseQuery]
    : [...(isrc ? [`${baseQuery} ${isrc}`] : []), `${baseQuery} official audio`, baseQuery];
  const candidates = new Map();
  const isrcSearchIds = new Set();
  const asked = new Set();
  // Gather the full result set before choosing. Returning the first playable
  // ISRC-query result let a clean or radio cut win before the explicit search
  // had even run; search provenance alone does not identify the audio.
  const gather = async (musicQueries, videoQueries) => {
    const fresh = (list, kind) => [...new Set(list.map((q) => q.replace(/\s+/g, ' ').trim()).filter(Boolean))]
      .filter((q) => !asked.has(`${kind}:${q.toLowerCase()}`) && asked.add(`${kind}:${q.toLowerCase()}`));
    const [musicResults, searchResults] = await Promise.all([
      Promise.all(fresh(musicQueries, 'm').map((query) => Promise.resolve().then(() => searchMusic(query)).catch(() => []))),
      Promise.all(fresh(videoQueries, 'v').map(async (query) => {
        try {
          return { query, data: await metadata(`ytsearch20:${query}`, true) };
        } catch {
          return { query, data: null };
        }
      })),
    ]);
    for (const { query, data } of searchResults) {
      for (const candidate of data?.entries || []) {
        if (candidate?.id && /^[\w-]{11}$/.test(candidate.id) && !candidate.is_live && candidate.live_status !== 'is_live') {
          candidates.set(candidate.id, { ...candidates.get(candidate.id), ...candidate });
          if (isrc && query.toUpperCase().includes(isrc)) isrcSearchIds.add(candidate.id);
        }
      }
    }
    // YouTube Music exposes an explicit flag for catalog songs. Attach it to
    // the same video IDs from ordinary search, or admit a catalog result
    // directly when ordinary search omitted it. This catches radio edits
    // that carry no "Clean" label.
    for (const row of musicResults.flat()) {
      if (!row?.id || !/^[\w-]{11}$/.test(row.id) || row.available === false) continue;
      const flags = {
        ...(typeof row.explicit === 'boolean' ? { ytmusicExplicit: row.explicit } : {}),
        ytmusicSearchMatch: true,
        ytmusicTitle: row.title,
        ...(row.thumbnail ? { ytmusicThumbnail: row.thumbnail } : {}),
      };
      const existing = candidates.get(row.id);
      candidates.set(row.id, existing
        ? { ...existing, ...flags }
        : { id: row.id, title: row.title, artists: row.artists, artist: row.artists?.join(', '), duration: Number(row.duration) || 0, thumbnail: row.thumbnail, ...flags });
    }
  };
  const strictAndClose = () => {
    const pool = [...candidates.values()];
    const ranked = pool.map((candidate) => {
      // A catalog row without an explicit flag was never considered by
      // Synopti; leave those to the looser tiers.
      if (candidate.ytmusicSearchMatch && typeof candidate.ytmusicExplicit !== 'boolean' && !candidate.channel && !candidate.uploader) return null;
      const identified = { ...candidate, spotifyIsrcSearchMatch: isrcSearchIds.has(candidate.id) };
      const match = scoreSpotifyCandidate(track, identified, spotifyTitle, spotifyArtists);
      return match ? { ...match, candidate: identified } : null;
    }).filter(Boolean).sort((a, b) => b.score - a.score);
    const markedExplicit = track.spotifyExplicit === true
      ? ranked.filter((x) => candidateEdit(x.candidate) === 'explicit')
        .sort((a, b) => Number(b.candidate.ytmusicExplicit === true) - Number(a.candidate.ytmusicExplicit === true) || b.score - a.score)
      : [];
    const isrcMatched = ranked.filter((x) => x.candidate.spotifyIsrcSearchMatch);
    const ordinary = ranked.filter((x) => !x.candidate.spotifyIsrcSearchMatch);
    const strict = track.spotifyExplicit === true ? markedExplicit : [...isrcMatched, ...ordinary];
    return [
      ...strict.map((m) => ({ ...m, tier: 'strict' })),
      ...tierCandidates(track, pool, spotifyTitle, spotifyArtists, 'close'),
    ];
  };

  await gather([baseQuery], queries);
  let ordered = strictAndClose();
  if (!ordered.length) {
    const core = coreTitle(spotifyTitle);
    const primary = artistNames(spotifyArtists)[0] || '';
    await gather(
      [`${core} ${primary}`, `${primary} ${core}`],
      [`${primary} - ${core}`, `${core} ${primary} lyrics`, `${core} ${primary} audio`, ...(isrc ? [`"${isrc}"`] : [])],
    );
    ordered = strictAndClose();
  }
  const pool = [...candidates.values()];
  ordered.push(
    ...tierCandidates(track, pool, spotifyTitle, spotifyArtists, 'loose'),
    ...tierCandidates(track, pool, spotifyTitle, spotifyArtists, 'best-effort'),
  );
  const seen = new Set();
  return ordered.filter((m) => !seen.has(m.candidate.id) && seen.add(m.candidate.id)).map((m) => {
    const source = youtubeTrack(m.candidate);
    const catalogArtwork = safeArtwork(m.candidate.ytmusicThumbnail);
    return {
      url: source.url,
      title: spotifyTitle,
      artist: spotifyArtists.join(', '),
      duration: source.duration,
      artwork: track.artwork || catalogArtwork || source.artwork || null,
      // Kept apart so the caller can prefer an album cover over a video frame.
      catalogArtwork: catalogArtwork || null,
      videoArtwork: source.artwork && isVideoThumbnail(source.artwork) ? source.artwork : null,
      matchedTitle: cleanText(m.candidate.title),
      match: {
        score: Number(m.score.toFixed(3)),
        isrcSearch: isrcSearchIds.has(m.candidate.id),
        ytmusicExplicit: m.candidate.ytmusicExplicit === true,
        tier: m.tier,
        fallback: m.tier !== 'strict',
      },
    };
  });
}

// A stored YouTube or SoundCloud link can stop working (removed, private,
// blocked for the server's country). Rather than skip the song, look for the
// same recording elsewhere, working out the artist and title from what was
// stored.
async function alternativeCandidates(track, providers) {
  const song = guessSong(track);
  if (!song) return [];
  const original = track.url ? parseMusicInput(track.url).url : null;
  const found = await matchCandidates({
    title: song.title,
    spotifyTitle: song.title,
    spotifyArtists: song.artists,
    duration: Number(track.duration) || 0,
    artwork: track.artwork && !isVideoThumbnail(track.artwork) ? track.artwork : null,
  }, providers);
  return found.filter((c) => c.url !== original).map((c) => ({ ...c, title: track.title, artist: track.artist || c.artist, match: { ...c.match, replacement: true } }));
}

// The song a stored track most likely is: Spotify's own names when present,
// otherwise the artist and title read from a video title such as
// "Artist - Title (Official Video)".
function guessSong(track) {
  if (track?.spotifyTitle && track.spotifyArtists?.length) {
    return {
      title: track.spotifyTitle,
      artists: track.spotifyArtists,
      isrc: spotifyRecordingId({ isrc: track.spotifyIsrc }),
      explicit: typeof track.spotifyExplicit === 'boolean' ? track.spotifyExplicit : null,
      duration: Number(track.duration) || 0,
      exact: true,
    };
  }
  let title = String(track?.title || '')
    .replace(/\s*[([][^)\]]*\b(?:official|video|audio|lyrics?|visuali[sz]er|explicit|hd|hq|4k|mv|full album|out now)\b[^)\]]*[)\]]/gi, ' ')
    .replace(/\s*[|｜].*$/, ' ')
    .replace(/\s+/g, ' ').trim();
  let artist = String(track?.artist || '').replace(/\s+-\s+Topic$/i, '').replace(/\s*VEVO$/i, '').replace(/\s+official$/i, '').trim();
  const split = title.match(/^(.{1,80}?)\s+[-–—]\s+(.+)$/);
  if (split && !/^\d+$/.test(split[1])) {
    artist = split[1].trim();
    title = split[2].replace(/^["“](.+)["”]$/, '$1').trim();
  }
  if (!title || !artist) return null;
  return { title, artists: artistNames(artist.replace(/\s+(?:x|feat\.?|ft\.?|featuring)\s+/gi, ', ')), isrc: null, explicit: null, duration: Number(track?.duration) || 0, exact: false };
}

const SOFT_VARIANTS = new Set(['radio-edit', 'clean-edit', 'extended']);
const OTHER_SONG_VARIANTS = new Set(['remix', 'cover', 'instrumental', 'speed-up', 'slow-down', 'bass-boost', 'reverb']);

// The song's own name: featured credits and release notes ("2011 Remaster",
// "Album Version", "From the Motion Picture...") are dropped, because uploads
// rarely repeat them.
function coreTitle(value = '') {
  const notes = 'remaster(?:ed)?|bonus track|album version|single version|original mix|original version|deluxe|mono|stereo|explicit|soundtrack|motion picture';
  const core = coreSpotifyTitle(value)
    .replace(/\s*[([]\s*(?:feat\.?|ft\.?|featuring|with)\s[^)\]]*[)\]]/gi, ' ')
    .replace(/\s*[([]\s*from\s[^)\]]*[)\]]/gi, ' ')
    .replace(new RegExp(`\\s*[([][^)\\]]*\\b(?:${notes})\\b[^)\\]]*[)\\]]`, 'gi'), ' ')
    .replace(new RegExp(`\\s+[-–—]\\s+(?:(?:[^-–—]*\\b(?:${notes})\\b)|from\\s|feat\\.?\\s|ft\\.?\\s|featuring\\s|with\\s).*$`, 'i'), ' ')
    .replace(/\s+(?:feat\.?|ft\.?|featuring)\s.*$/i, ' ')
    .replace(/\s+/g, ' ').trim();
  return core || String(value).trim();
}

// Title words with censoring kept ("f**kin") so they can be compared with an
// uncensored spelling.
function titleWords(value) {
  const words = (String(value ?? '').normalize('NFKD').replace(/\p{M}/gu, '').replace(/([a-z])([A-Z])/g, '$1 $2').toLowerCase().match(/[\p{L}\p{N}*]+/gu) || [])
    .filter((word) => /[\p{L}\p{N}]/u.test(word))
    .map((word) => (['feat', 'ft', 'featuring'].includes(word) ? 'featuring' : word));
  const content = words.filter((word) => !genericWords.has(word));
  return content.length ? content : words;
}

function sameWord(a, b) {
  if (a === b || adjacentTransposition(a, b)) return true;
  const stem = (word) => word.replace(/ing$/, 'in').replace(/(.{3,})s$/, '$1');
  if (!a.includes('*') && !b.includes('*')) return stem(a) === stem(b);
  const squash = (word) => word.replace(/\*+/g, '*');
  if (a.includes('*') && b.includes('*')) return squash(a) === squash(b);
  const [masked, plain] = a.includes('*') ? [a, b] : [b, a];
  const pattern = squash(masked).split('*').map((part) => part.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')).join('[\\p{L}\\p{N}]{1,6}');
  return new RegExp(`^${pattern}g?$`, 'u').test(plain) || new RegExp(`^${pattern}$`, 'u').test(stem(plain));
}

// How much of the expected title the candidate's titles contain, 0 to 1.
function titleCoverage(expectedTitle, candidateTitles) {
  const expected = titleWords(coreTitle(expectedTitle));
  if (!expected.length) return 0;
  const found = titleWords([candidateTitles].flat().filter(Boolean).join(' '));
  return expected.filter((word) => found.some((actual) => sameWord(word, actual))).length / expected.length;
}

// Whether any of the names is credited in the text. "A$AP" also matches
// "ASAP", and "The Weeknd" matches "Weeknd".
function creditsArtist(names, text) {
  const source = String(text || '');
  const haystacks = [compact(source), compact(source.replace(/\$/g, 's'))];
  const words = new Set([...contentWords(source), ...contentWords(source.replace(/\$/g, 's'))]);
  return names.some((name) => {
    const spellings = new Set([name, name.replace(/\$/g, 's'), name.replace(/^the\s+/i, ''), name.replace(/\s*&\s*/g, ' and ')]);
    return [...spellings].some((spelling) => {
      const squashed = compact(spelling);
      // Run-together channel names ("ASAPROCKYUPTOWN"); short names must match
      // as whole words so "Drake" is not found in "Drakeo".
      if (squashed.length >= 6 && haystacks.some((h) => h.includes(squashed))) return true;
      const parts = contentWords(spelling);
      if (!parts.length) return false;
      const hits = parts.filter((word) => words.has(word)).length;
      return parts.length === 1 ? hits === 1 : hits / parts.length >= 0.5 && hits >= Math.min(2, parts.length);
    });
  });
}

function variantGap(candidateTitles, expectedTitle) {
  const found = new Set(candidateTitles.flatMap((title) => [...variantSet(title)]));
  const expected = variantSet(expectedTitle);
  return {
    extra: [...found].filter((name) => !expected.has(name)),
    missing: [...expected].filter((name) => !found.has(name)),
  };
}

// The looser tiers, used after Synopti's rules. See matchCandidates.
function tierCandidates(track, candidates, spotifyTitle, spotifyArtists, tier) {
  const expectedTitle = spotifyTitle || String(track.title || '');
  if (!titleWords(coreTitle(expectedTitle)).length) return [];
  const expected = Number(track.duration) || 0;
  const names = artistNames(spotifyArtists);
  const credited = tier === 'close' ? names.slice(0, 1) : names;
  const out = [];
  for (const candidate of candidates) {
    const titles = [candidate.title, candidate.ytmusicTitle].filter(Boolean);
    if (!titles.length) continue;
    const { extra, missing } = variantGap(titles, expectedTitle);
    const edit = candidateEdit(candidate);
    const explicitWanted = track.spotifyExplicit === true;
    const coverage = titleCoverage(expectedTitle, titles);
    const length = Number(candidate.duration) || 0;
    const diff = expected && length ? Math.abs(length - expected) : null;
    const closeLength = Math.max(20, expected * 0.15);
    const publisher = [titles, candidate.artist, candidate.artists, candidate.creator, candidate.channel, candidate.uploader].flat().filter(Boolean).join(' ');
    const artistHit = !credited.length || creditsArtist(credited, publisher);
    if (tier === 'close') {
      if (extra.length || missing.length) continue;
      // Never swap an explicit song for a labelled clean edit.
      if (explicitWanted && edit === 'clean') continue;
      if (coverage < 0.6) continue;
      if (diff != null && diff > closeLength) continue;
      if (!artistHit && !(diff != null && diff <= 8)) continue;
    } else if (tier === 'loose') {
      if (extra.length || missing.some((name) => !SOFT_VARIANTS.has(name))) continue;
      if (explicitWanted && edit === 'clean') continue;
      if (coverage < 0.5) continue;
      if (diff != null && diff > Math.max(45, expected * 0.35)) continue;
      if (!artistHit && !(coverage === 1 && diff != null && diff <= 10)) continue;
    } else {
      if ([...extra, ...missing].some((name) => OTHER_SONG_VARIANTS.has(name))) continue;
      if (coverage < 0.5) continue;
      if (diff != null && (length < expected * 0.5 || length > expected * 2)) continue;
      if (!artistHit && !(coverage === 1 && diff != null && diff <= closeLength)) continue;
    }
    const durationScore = diff == null ? 0.4 : 1 - Math.min(1, diff / closeLength);
    const score = coverage * 0.45 + (artistHit && credited.length ? 0.3 : 0) + durationScore * 0.2 + (candidate.ytmusicSearchMatch ? 0.05 : 0) -
      extra.length * 0.1 - missing.length * 0.05 +
      (explicitWanted ? (edit === 'explicit' ? 0.05 : edit === 'clean' ? -0.15 : edit === 'non-explicit' ? -0.05 : 0) : 0);
    out.push({ candidate, score, tier });
  }
  return out.sort((a, b) => b.score - a.score);
}

// ---- Scoring, unchanged from Synopti's music.js ----
const variants=[
  ['remix',/\b(?:remix|rework|mashup|bootleg)\b/i],['cover',/\b(?:cover|karaoke|tribute|parody)\b/i],
  ['live',/\b(?:live|concert|session)\b/i],['acoustic',/\bacoustic\b/i],['instrumental',/\binstrumental\b/i],
  ['speed-up',/\b(?:sped[ -]?up|speed[ -]?up|nightcore)\b/i],['slow-down',/\b(?:slowed|super[ -]?slowed)\b/i],
  ['bass-boost',/\b(?:bass[\s-]*boost(?:ed)?|8d(?:\s+audio)?|chipmunk)\b/i],['reverb',/\breverb\b/i],
  ['extended',/\b(?:extended|long version|1 hour|loop)\b/i],['radio-edit',/\bradio edit\b/i],
  ['clean-edit',/\bclean(?:[ -](?:version|edit|lyrics|track))\b|[\[(]\s*clean\s*[\])]|(?:^|\s)clean\s*$/i],
];
function variantSet(title=''){return new Set(variants.filter(([,pattern])=>pattern.test(String(title))).map(([name])=>name));}
function isCleanMatch(title='',expectedTitle=''){
  const found=variantSet(title),expected=variantSet(expectedTitle);
  return found.size===expected.size&&[...found].every(name=>expected.has(name));
}
function candidateEdit(candidate){
  const title=[candidate?.title,candidate?.ytmusicTitle].filter(Boolean).join(' '),description=String(candidate?.description||''),text=[title,description].filter(Boolean).join(' ');
  if(/\bclean(?:[ -](?:version|edit|lyrics|track))\b|[\[(]\s*clean\s*[\])]|(?:^|\s)clean\s*$/i.test(title)||/\b(?:clean[ -](?:version|edit|lyrics|track)|censored|bleeped|radio[ -](?:edit|version))\b/i.test(description))return 'clean';
  if(candidate?.ytmusicExplicit===true)return 'explicit';
  if(candidate?.ytmusicExplicit===false)return 'non-explicit';
  if(Number(candidate?.age_limit??candidate?.ageLimit)>=18||/\b(?:explicit|parental advisory|uncensored|dirty version)\b/i.test(text))return 'explicit';
  return null;
}
function normalizedWords(value=''){
  return (String(value).normalize('NFKD').replace(/\p{M}/gu,'').replace(/([a-z])([A-Z])/g,'$1 $2').toLowerCase().match(/[\p{L}\p{N}]+/gu)||[])
    .map(word=>['feat','ft','featuring'].includes(word)?'featuring':word);
}
function artistNames(values){
  const entries=Array.isArray(values)?values:[values];
  return entries.flatMap(value=>String(value||'').split(/\s*(?:,|&)\s*|\s+and\s+/i)).map(name=>name.trim()).filter(Boolean);
}
const genericWords=new Set(['official','audio','video','music','lyrics','lyric','visualizer','topic','vevo','hq','hd','4k','mv']);
function contentWords(value){return normalizedWords(value).filter(word=>!genericWords.has(word));}
function compact(value){return normalizedWords(value).join('');}
function hasTrustedTopicCredits(candidate){
  return /\s-\sTopic$/i.test(String(candidate?.channel||candidate?.uploader||''))&&
    /^\s*Provided to YouTube by\b/i.test(String(candidate?.description||''));
}
function titleWordMatches(expected,candidateWords){
  return [...candidateWords].some(actual=>actual===expected||adjacentTransposition(expected,actual));
}
function adjacentTransposition(a,b){
  if(a.length<7||a.length!==b.length)return false;
  let first=-1,second=-1;
  for(let i=0;i<a.length;i++)if(a[i]!==b[i]){if(first<0)first=i;else if(second<0)second=i;else return false;}
  return second===first+1&&a[first]===b[second]&&a[second]===b[first];
}
function coreSpotifyTitle(value=''){
  // Spotify can fold soundtrack context into a track title (for example,
  // "Soviet Connection — The Theme from Grand Theft Auto IV"). YouTube uses
  // the shorter "Theme from GTA IV" form, so compare the actual song name and
  // keep the context in the search query instead of requiring every subtitle
  // word to appear in a video title.
  return String(value).replace(/\s*(?:—|–|-)\s*(?:the\s+)?theme\s+from\s+(?:grand\s+theft\s+auto|gta)\b.*$/i,'').trim();
}
function scoreSpotifyCandidate(track,candidate,spotifyTitle=track.spotifyTitle,spotifyArtists=track.spotifyArtists||[]){
  const edit=candidateEdit(candidate),expectedExplicit=typeof track.spotifyExplicit==='boolean'?track.spotifyExplicit:null;
  if(expectedExplicit!==true&&edit==='explicit')return null;
  if(edit==='clean'&&expectedExplicit!==false)return null;
  // A YouTube result appearing under an ISRC search is not proof that it is
  // the same cut: searches can return identical clean and explicit results for
  // different ISRCs. Only explicit metadata or a saved owner-confirmed URL
  // can establish the intended cut.
  if(expectedExplicit===true&&edit!=='explicit')return null;
  const titleWords=contentWords(coreSpotifyTitle(spotifyTitle||String(track.title||'').split(' — ')[0]));
  const candidateTitles=[candidate.title,candidate.ytmusicTitle].filter(Boolean);
  if(!titleWords.length||!candidateTitles.length||candidateTitles.some(title=>!isCleanMatch(title,spotifyTitle)))return null;
  // YouTube search often shortens a title to the main song name, while the
  // matching YouTube Music record keeps featured artist credits. Compare the
  // fuller catalog title when it is available, but still check both titles for
  // clean/remix/edit labels above so metadata from either source can veto it.
  const candidateWords=new Set(contentWords(candidate.ytmusicTitle||candidate.title));
  const titleCoverage=titleWords.filter(word=>titleWordMatches(word,candidateWords)).length/titleWords.length;
  if(titleCoverage<0.8)return null;
  const expectedDuration=Number(track.duration)||0,candidateDuration=Number(candidate.duration)||0;
  if(expectedDuration&&!candidateDuration)return null;
  if(expectedDuration&&candidateDuration&&Math.abs(candidateDuration-expectedDuration)>Math.max(15,expectedDuration*0.1))return null;
  // Public Spotify metadata sometimes packs all credited artists into one string
  // (for example, "Boosie Badazz, Webbie"). Split those credits so a verified
  // primary-artist channel is not rejected for lacking the featured artist's name.
  const names=artistNames(spotifyArtists);
  const primary=names[0]||'';
  const verified=candidate.channel_is_verified===true||candidate.is_verified===true;
  // Auto-generated YouTube Topic uploads often use a distributor as the
  // channel name (for example, "Release - Topic") while their description
  // contains the canonical "Provided to YouTube by … · Artist · Featured
  // Artist" credits. Only trust those credits on Topic channels with the
  // standard distributor attribution prefix; arbitrary uploader descriptions
  // must never establish artist identity.
  const trustedCredits=hasTrustedTopicCredits(candidate)?candidate.description:'';
  const publisher=[candidate.artist,candidate.artists,candidate.creator,candidate.channel,candidate.uploader,trustedCredits].flat().filter(Boolean).join(' ');
  const publisherCompact=compact(publisher),publisherWords=new Set(contentWords(publisher));
  const artistWords=contentWords(primary),artistCompact=compact(primary);
  const publisherCoverage=artistWords.length?artistWords.filter(word=>publisherWords.has(word)).length/artistWords.length:0;
  const publisherMatches=!primary||(artistWords.length===1?publisherWords.has(artistWords[0]):!!(artistCompact&&publisherCompact.includes(artistCompact))||publisherCoverage>=0.5);
  if(expectedExplicit===true&&edit==='explicit'&&!(verified||trustedCredits||publisherMatches))return null;
  const metadata=[candidate.title,publisher].filter(Boolean).join(' ');
  const metadataCompact=compact(metadata);
  const metadataWords=new Set(contentWords(metadata));
  const artistCoverage=artistWords.length?artistWords.filter(word=>metadataWords.has(word)).length/artistWords.length:0;
  // A verified YouTube artist channel plus a close title/duration match is
  // reliable attribution even when the channel uses a shortened brand name
  // (e.g. "OfficialBoosie" instead of "Boosie Badazz").
  const verifiedBrandMatch=verified&&artistWords.some(word=>word.length>=4&&publisherCompact.includes(word));
  const artistMatch=!primary||(artistCompact&&metadataCompact.includes(artistCompact))||artistCoverage>=0.5||verifiedBrandMatch;
  if(!artistMatch)return null;
  if(expectedDuration&&!candidateDuration)return null;
  if(expectedDuration&&candidateDuration&&Math.abs(candidateDuration-expectedDuration)>Math.max(15,expectedDuration*0.1))return null;
  const durationTolerance=expectedDuration?Math.max(15,expectedDuration*0.1):0;
  const durationScore=expectedDuration&&candidateDuration?1-Math.min(1,Math.abs(candidateDuration-expectedDuration)/durationTolerance):0.6;
  const score=titleCoverage*0.52+(primary?(artistCompact&&metadataCompact.includes(artistCompact)?1:Math.max(artistCoverage,verifiedBrandMatch?0.5:0)):0.75)*0.32+durationScore*0.16+(verified?0.02:0)+(expectedExplicit===true&&edit==='explicit'?0.04:0);
  return {candidate,score};
}

module.exports = {
  MAX_IMPORTED_TRACKS,
  alternativeCandidates,
  artistNames,
  candidateEdit,
  coreTitle,
  creditsArtist,
  guessSong,
  isVideoThumbnail,
  titleCoverage,
  variantGap,
  isCleanMatch,
  matchCandidates,
  parseMusicInput,
  resolveRequest,
  safeArtwork,
  scoreSpotifyCandidate,
  searchCatalog,
  spotifyTrackFrom,
};
