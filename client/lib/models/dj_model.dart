/// What this account may know about and do with a server's DJ app.
class ServerDj {
  final bool enabled;
  final bool canManage;
  final bool canView;
  final bool canQueue;
  final bool toolsReady;
  final List<String> viewRoles;
  final List<String> queueRoles;
  final List<String> availableRoles;
  final int maxTrackSeconds;
  final int maxQueuePerUser;
  final int skipPercent;
  final DjPlaylistRef? autoplayPlaylist;

  /// Whether this backend can look up lyrics (older ones cannot).
  final bool lyrics;

  /// Spotify app the owner registered so members can import their own
  /// playlists. Null when imports are not set up.
  final String? spotifyClientId;

  const ServerDj({
    required this.enabled,
    required this.canManage,
    required this.canView,
    required this.canQueue,
    this.toolsReady = true,
    this.viewRoles = const <String>[],
    this.queueRoles = const <String>[],
    this.availableRoles = const <String>[],
    this.maxTrackSeconds = 900,
    this.maxQueuePerUser = 10,
    this.skipPercent = 50,
    this.autoplayPlaylist,
    this.lyrics = false,
    this.spotifyClientId,
  });

  /// The DJ is off, hidden from this account, or the server is too old.
  static const unavailable = ServerDj(
    enabled: false,
    canManage: false,
    canView: false,
    canQueue: false,
  );

  factory ServerDj.fromJson(Map<String, dynamic> json) {
    List<String> roles(Object? value) => value is List
        ? value.map((role) => role.toString()).toList(growable: false)
        : const <String>[];
    int number(Object? value, int fallback) =>
        value is num ? value.toInt() : fallback;
    return ServerDj(
      enabled: json['enabled'] == true,
      canManage: json['canManage'] == true,
      canView: json['canView'] == true,
      canQueue: json['canQueue'] == true,
      toolsReady: json['toolsReady'] != false,
      viewRoles: roles(json['viewRoles']),
      queueRoles: roles(json['queueRoles']),
      availableRoles: roles(json['availableRoles']),
      maxTrackSeconds: number(json['maxTrackSeconds'], 900),
      maxQueuePerUser: number(json['maxQueuePerUser'], 10),
      skipPercent: number(json['skipPercent'], 50),
      autoplayPlaylist: DjPlaylistRef.tryParse(json['autoplayPlaylist']),
      lyrics: json['lyrics'] == true,
      spotifyClientId: _text(json['spotifyClientId']),
    );
  }
}

class DjPerson {
  final String id;
  final String displayName;

  const DjPerson({required this.id, required this.displayName});

  static DjPerson? tryParse(Object? value) {
    if (value is! Map) return null;
    final id = (value['id'] ?? '').toString();
    if (id.isEmpty) return null;
    return DjPerson(
      id: id,
      displayName: (value['displayName'] ?? '').toString(),
    );
  }
}

class DjPlaylistRef {
  final String id;
  final String name;

  const DjPlaylistRef({required this.id, required this.name});

  static DjPlaylistRef? tryParse(Object? value) {
    if (value is! Map) return null;
    final id = (value['id'] ?? '').toString();
    if (id.isEmpty) return null;
    return DjPlaylistRef(id: id, name: (value['name'] ?? '').toString());
  }
}

String? _text(Object? value) {
  final text = value?.toString().trim();
  return text == null || text.isEmpty ? null : text;
}

List<String> _ids(Object? value) => value is List
    ? value.map((v) => v.toString()).toList(growable: false)
    : const <String>[];

/// A song as the DJ app shows it: queued, in a playlist, in history, or a
/// search result.
class DjTrack {
  final String id;
  final String title;
  final String? artist;
  final String? artwork;
  final double durationSeconds;
  final String? source;
  final String? link;
  final DjPerson? by;
  final bool ready;
  final bool explicit;
  final int likes;
  final int dislikes;
  final String? endReason;

  /// History only: this person's own rating, `like`, `dislike` or `none`.
  final String myVote;

  /// Popular songs only: how often it played lately, and the history entry
  /// to queue it again from.
  final int plays;
  final String? historyId;

  const DjTrack({
    required this.id,
    required this.title,
    this.artist,
    this.artwork,
    this.durationSeconds = 0,
    this.source,
    this.link,
    this.by,
    this.ready = false,
    this.explicit = false,
    this.likes = 0,
    this.dislikes = 0,
    this.endReason,
    this.myVote = 'none',
    this.plays = 0,
    this.historyId,
  });

  factory DjTrack.fromJson(Map<String, dynamic> json) {
    return DjTrack(
      id: (json['id'] ?? '').toString(),
      title: _text(json['title']) ?? 'Untitled track',
      artist: _text(json['artist']),
      artwork: _text(json['artwork']),
      durationSeconds: json['duration'] is num
          ? (json['duration'] as num).toDouble()
          : 0,
      source: _text(json['source']),
      link: _text(json['link']),
      by: DjPerson.tryParse(json['queuedBy'] ?? json['addedBy']),
      ready: json['ready'] == true,
      explicit: json['explicit'] == true,
      likes: json['likes'] is num ? (json['likes'] as num).toInt() : 0,
      dislikes: json['dislikes'] is num ? (json['dislikes'] as num).toInt() : 0,
      endReason: _text(json['endReason']),
      myVote: _text(json['myVote']) ?? 'none',
      plays: json['plays'] is num ? (json['plays'] as num).toInt() : 0,
      historyId: _text(json['historyId']),
    );
  }
}

/// The song everyone is hearing.
class DjNowPlaying {
  final String playId;
  final String audioKey;
  final String title;
  final String? artist;
  final String? artwork;
  final String? source;
  final String? link;
  final String? matchedTitle;
  final int durationMs;

  /// Server clock, milliseconds since the epoch.
  final int startedAt;

  /// Where the owner paused the song, or null while it plays.
  final int? pausedAt;
  final DjPerson? queuedBy;
  final bool autoplay;
  final List<String> likes;
  final List<String> dislikes;
  final List<String> skipVotes;

  const DjNowPlaying({
    required this.playId,
    required this.audioKey,
    required this.title,
    required this.durationMs,
    required this.startedAt,
    this.pausedAt,
    this.artist,
    this.artwork,
    this.source,
    this.link,
    this.matchedTitle,
    this.queuedBy,
    this.autoplay = false,
    this.likes = const <String>[],
    this.dislikes = const <String>[],
    this.skipVotes = const <String>[],
  });

  static DjNowPlaying? tryParse(Object? value) {
    if (value is! Map) return null;
    final json = Map<String, dynamic>.from(value);
    final playId = _text(json['playId']);
    final audioKey = _text(json['audioKey']);
    if (playId == null || audioKey == null) return null;
    return DjNowPlaying(
      playId: playId,
      audioKey: audioKey,
      title: _text(json['title']) ?? 'Untitled track',
      artist: _text(json['artist']),
      artwork: _text(json['artwork']),
      source: _text(json['source']),
      link: _text(json['link']),
      matchedTitle: _text(json['matchedTitle']),
      durationMs: json['durationMs'] is num
          ? (json['durationMs'] as num).toInt()
          : 0,
      startedAt: json['startedAt'] is num
          ? (json['startedAt'] as num).toInt()
          : 0,
      pausedAt: json['pausedAt'] is num
          ? (json['pausedAt'] as num).toInt()
          : null,
      queuedBy: DjPerson.tryParse(json['queuedBy']),
      autoplay: json['autoplay'] == true,
      likes: _ids(json['likes']),
      dislikes: _ids(json['dislikes']),
      skipVotes: _ids(json['skipVotes']),
    );
  }
}

/// One line of a song's lyrics. An empty [text] is a pause in the singing.
class DjLyricLine {
  /// When the line starts, in milliseconds into the song. Null when the
  /// lyrics have no times.
  final int? atMs;
  final String text;

  const DjLyricLine({required this.atMs, required this.text});
}

/// A song's lyrics as the server found them.
class DjLyrics {
  /// True when every line has a time that fits the audio being played.
  final bool synced;
  final bool instrumental;
  final List<DjLyricLine> lines;

  /// Where they came from, for the credit under them.
  final String? source;

  const DjLyrics({
    this.synced = false,
    this.instrumental = false,
    this.lines = const <DjLyricLine>[],
    this.source,
  });

  static DjLyrics? tryParse(Object? value) {
    if (value is! Map) return null;
    final rows = value['lines'];
    final lines = <DjLyricLine>[
      if (rows is List)
        for (final row in rows)
          if (row is Map)
            DjLyricLine(
              atMs: row['at'] is num ? (row['at'] as num).toInt() : null,
              text: (row['text'] ?? '').toString(),
            ),
    ];
    return DjLyrics(
      synced:
          value['synced'] == true &&
          lines.isNotEmpty &&
          lines.every((line) => line.atMs != null),
      instrumental: value['instrumental'] == true,
      lines: List.unmodifiable(lines),
      source: _text(value['source']),
    );
  }

  /// The line being sung at [positionMs], or -1 before the first one or
  /// when the lyrics have no times. Lines are in order of time.
  int lineAt(int positionMs) {
    if (!synced) return -1;
    var low = 0;
    var high = lines.length;
    while (low < high) {
      final middle = (low + high) >> 1;
      if (lines[middle].atMs! <= positionMs) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return low - 1;
  }
}

/// Everything the DJ room shows, as the server last reported it.
class DjRoomState {
  final String status;
  final int serverTime;
  final List<String> listeners;
  final int skipNeeded;
  final DjPlaylistRef? autoplayPlaylist;
  final DjNowPlaying? current;
  final List<String> upNext;
  final List<DjTrack> queue;

  /// Songs waiting in total. [queue] only carries the first hundred.
  final int queueLength;

  const DjRoomState({
    required this.status,
    required this.serverTime,
    this.listeners = const <String>[],
    this.skipNeeded = 1,
    this.autoplayPlaylist,
    this.current,
    this.upNext = const <String>[],
    this.queue = const <DjTrack>[],
    this.queueLength = 0,
  });

  static const empty = DjRoomState(status: 'idle', serverTime: 0);

  bool get preparing => status == 'preparing';
  bool get paused => current?.pausedAt != null;

  factory DjRoomState.fromJson(Map<String, dynamic> json) {
    final queue = json['queue'];
    final items = queue is List
        ? [
            for (final item in queue)
              if (item is Map)
                DjTrack.fromJson(Map<String, dynamic>.from(item)),
          ]
        : const <DjTrack>[];
    final total = json['queueLength'];
    return DjRoomState(
      status: _text(json['status']) ?? 'idle',
      serverTime: json['serverTime'] is num
          ? (json['serverTime'] as num).toInt()
          : 0,
      listeners: _ids(json['listeners']),
      skipNeeded: json['skipNeeded'] is num
          ? (json['skipNeeded'] as num).toInt()
          : 1,
      autoplayPlaylist: DjPlaylistRef.tryParse(json['autoplayPlaylist']),
      current: DjNowPlaying.tryParse(json['current']),
      upNext: _ids(json['upNext']),
      queue: items,
      queueLength: total is num && total.toInt() > items.length
          ? total.toInt()
          : items.length,
    );
  }
}

class DjPlaylist {
  final String id;
  final String name;
  final int trackCount;
  final DjPerson? createdBy;
  final bool canChange;

  const DjPlaylist({
    required this.id,
    required this.name,
    this.trackCount = 0,
    this.createdBy,
    this.canChange = false,
  });

  factory DjPlaylist.fromJson(Map<String, dynamic> json) => DjPlaylist(
    id: (json['id'] ?? '').toString(),
    name: _text(json['name']) ?? 'Playlist',
    trackCount: json['trackCount'] is num
        ? (json['trackCount'] as num).toInt()
        : 0,
    createdBy: DjPerson.tryParse(json['createdBy']),
    canChange: json['canChange'] == true,
  );
}

/// "3:07" for a length in seconds.
String formatDjDuration(double seconds) {
  if (seconds <= 0 || !seconds.isFinite) return '';
  final total = seconds.round();
  final hours = total ~/ 3600;
  final minutes = (total % 3600) ~/ 60;
  final secs = (total % 60).toString().padLeft(2, '0');
  return hours > 0
      ? '$hours:${minutes.toString().padLeft(2, '0')}:$secs'
      : '$minutes:$secs';
}
