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

function safeArtwork(value) {
  try {
    const url = new URL(value);
    return url.protocol === 'https:' &&
      (['i.scdn.co', 'image-cdn-ak.spotifycdn.com', 'i.ytimg.com', 'img.youtube.com', 'lh3.googleusercontent.com'].includes(url.hostname) ||
        url.hostname.endsWith('.sndcdn.com') || url.hostname.endsWith('.ytimg.com'))
      ? url.toString()
      : null;
  } catch {
    return null;
  }
}

function spotifyArtwork(track, root) {
  const sources = [
    track?.image, track?.thumbnail, track?.coverArt?.sources?.at?.(-1)?.url,
    track?.album?.images?.[0]?.url, track?.album?.image,
    track?.albumOfTrack?.coverArt?.sources?.at?.(-1)?.url,
    root?.image, root?.coverArt?.sources?.at?.(-1)?.url,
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
  const uniqueQueries = [...new Set(queries)];
  const candidates = new Map();
  const isrcSearchIds = new Set();
  // Gather the full result set before choosing. Returning the first playable
  // ISRC-query result let a clean or radio cut win before the explicit search
  // had even run; search provenance alone does not identify the audio.
  const [musicResults, searchResults] = await Promise.all([
    Promise.resolve().then(() => searchMusic(baseQuery)).catch(() => []),
    Promise.all(uniqueQueries.map(async (query) => {
      try {
        return { query, data: await metadata(`ytsearch20:${query}`, true) };
      } catch {
        return { query, data: null };
      }
    })),
  ]);
  for (const { query, data } of searchResults) {
    for (const candidate of data?.entries || []) {
      if (candidate?.id && !candidate.is_live) {
        candidates.set(candidate.id, candidate);
        if (isrc && query.toUpperCase().includes(isrc)) isrcSearchIds.add(candidate.id);
      }
    }
  }
  // YouTube Music exposes an explicit flag for catalog songs. Attach it to the
  // same video IDs from ordinary search, or admit a catalog result directly
  // when ordinary search omitted it. This catches radio edits that carry no
  // "Clean" label.
  for (const row of musicResults || []) {
    if (!row?.id || typeof row.explicit !== 'boolean') continue;
    const catalogCandidate = { id: row.id, title: row.title, artists: row.artists, artist: row.artists?.join(', '), duration: Number(row.duration) || 0, thumbnail: row.thumbnail, ytmusicExplicit: row.explicit, ytmusicSearchMatch: true };
    const existing = candidates.get(row.id);
    candidates.set(row.id, existing ? { ...existing, ytmusicExplicit: row.explicit, ytmusicSearchMatch: true, ytmusicTitle: row.title } : catalogCandidate);
  }
  const ranked = [...candidates.values()].map((candidate) => {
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
  let ordered = track.spotifyExplicit === true ? markedExplicit : [...isrcMatched, ...ordinary];
  let fallback = false;
  if (!ordered.length) {
    // Synopti's rules above refuse anything they cannot prove. For a room
    // that should keep playing, fall back to the closest same-version upload:
    // most title words, a close length, and the artist where it is known.
    ordered = lenientCandidates(track, [...candidates.values()], spotifyTitle, spotifyArtists);
    fallback = ordered.length > 0;
  }
  return ordered.map((m) => {
    const source = youtubeTrack(m.candidate);
    return {
      url: source.url,
      title: spotifyTitle,
      artist: spotifyArtists.join(', '),
      duration: source.duration,
      artwork: track.artwork || source.artwork || null,
      matchedTitle: cleanText(m.candidate.title),
      match: { score: Number(m.score.toFixed(3)), isrcSearch: m.candidate.spotifyIsrcSearchMatch === true, ytmusicExplicit: m.candidate.ytmusicExplicit === true, fallback },
    };
  });
}

// Looser second pass, used only when nothing passes Synopti's rules. Still
// refuses other versions (remix, live, sped up...) and lengths that are far
// off, and needs most of the title. The artist may be missing from the
// upload if the length is very close.
function lenientCandidates(track, candidates, spotifyTitle, spotifyArtists) {
  const titleWords = contentWords(coreSpotifyTitle(spotifyTitle || String(track.title || '')));
  if (!titleWords.length) return [];
  const expected = Number(track.duration) || 0;
  const primary = artistNames(spotifyArtists)[0] || '';
  const artistWords = contentWords(primary);
  const artistCompact = compact(primary);
  const out = [];
  for (const candidate of candidates) {
    const titles = [candidate.title, candidate.ytmusicTitle].filter(Boolean);
    if (!titles.length || !titles.some((title) => isCleanMatch(title, spotifyTitle))) continue;
    // Never swap an explicit song for a labelled clean edit.
    if (track.spotifyExplicit === true && candidateEdit(candidate) === 'clean') continue;
    const words = new Set(contentWords(titles.join(' ')));
    const coverage = titleWords.filter((word) => titleWordMatches(word, words)).length / titleWords.length;
    if (coverage < 0.6) continue;
    const length = Number(candidate.duration) || 0;
    const diff = expected && length ? Math.abs(length - expected) : null;
    if (diff != null && diff > Math.max(20, expected * 0.15)) continue;
    const publisher = [candidate.title, candidate.artist, candidate.artists, candidate.creator, candidate.channel, candidate.uploader].flat().filter(Boolean).join(' ');
    const publisherWords = new Set(contentWords(publisher));
    const artistHit = !primary || (artistCompact && compact(publisher).includes(artistCompact)) ||
      (artistWords.length && artistWords.filter((word) => publisherWords.has(word)).length / artistWords.length >= 0.5);
    if (!artistHit && !(diff != null && diff <= 8)) continue;
    const durationScore = diff == null ? 0.4 : 1 - Math.min(1, diff / Math.max(20, expected * 0.15));
    const score = coverage * 0.45 + (artistHit ? 0.3 : 0) + durationScore * 0.2 + (candidate.ytmusicSearchMatch ? 0.05 : 0);
    out.push({ candidate: { ...candidate, spotifyIsrcSearchMatch: false }, score });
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
  candidateEdit,
  isCleanMatch,
  matchCandidates,
  parseMusicInput,
  resolveRequest,
  safeArtwork,
  scoreSpotifyCandidate,
  searchCatalog,
  spotifyTrackFrom,
};
