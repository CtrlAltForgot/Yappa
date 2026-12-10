/// What this account may do in the server's Watch app.
class WatchInfo {
  final bool enabled;
  final bool memberControl;
  final bool canManage;
  final bool canView;
  final bool canControl;

  const WatchInfo({
    this.enabled = false,
    this.memberControl = true,
    this.canManage = false,
    this.canView = false,
    this.canControl = false,
  });

  static const unavailable = WatchInfo();

  factory WatchInfo.fromJson(Map<String, dynamic> json) => WatchInfo(
    enabled: json['enabled'] == true,
    memberControl: json['memberControl'] != false,
    canManage: json['canManage'] == true,
    canView: json['canView'] == true,
    canControl: json['canControl'] == true,
  );
}

/// The one line everyone gets, for the sidebar: is something on, and how
/// many people are there.
class WatchActivity {
  final bool active;
  final bool playing;
  final String? title;
  final int viewers;

  const WatchActivity({
    this.active = false,
    this.playing = false,
    this.title,
    this.viewers = 0,
  });

  static const idle = WatchActivity();

  factory WatchActivity.fromJson(Map<String, dynamic> json) => WatchActivity(
    active: json['active'] == true,
    playing: json['playing'] == true,
    title: json['title']?.toString(),
    viewers: (json['viewers'] as num?)?.toInt() ?? 0,
  );
}

class WatchPerson {
  final String id;
  final String name;

  const WatchPerson({required this.id, required this.name});

  static WatchPerson? maybe(Object? json) {
    if (json is! Map) return null;
    return WatchPerson(
      id: (json['id'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
    );
  }
}

class WatchVideo {
  final String videoId;
  final String title;
  final String? channel;
  final int durationMs;
  final bool live;
  final String thumbnail;

  const WatchVideo({
    required this.videoId,
    required this.title,
    this.channel,
    this.durationMs = 0,
    this.live = false,
    this.thumbnail = '',
  });

  factory WatchVideo.fromJson(Map<String, dynamic> json) => WatchVideo(
    videoId: (json['videoId'] ?? '').toString(),
    title: (json['title'] ?? '').toString(),
    channel: json['channel']?.toString(),
    durationMs: (json['durationMs'] as num?)?.toInt() ?? 0,
    live: json['live'] == true,
    thumbnail: (json['thumbnail'] ?? '').toString(),
  );
}

/// The video that is on. [playId] changes every time a video starts, even
/// the same video twice in a row.
class WatchCurrent {
  final int playId;
  final WatchVideo video;
  final WatchPerson? addedBy;

  const WatchCurrent({required this.playId, required this.video, this.addedBy});

  factory WatchCurrent.fromJson(Map<String, dynamic> json) => WatchCurrent(
    playId: (json['playId'] as num?)?.toInt() ?? 0,
    video: WatchVideo.fromJson(json),
    addedBy: WatchPerson.maybe(json['addedBy']),
  );

  WatchCurrent withDuration(int durationMs) => WatchCurrent(
    playId: playId,
    addedBy: addedBy,
    video: WatchVideo(
      videoId: video.videoId,
      title: video.title,
      channel: video.channel,
      durationMs: durationMs,
      live: video.live,
      thumbnail: video.thumbnail,
    ),
  );
}

class WatchQueueItem {
  final int id;
  final WatchVideo video;
  final WatchPerson? addedBy;

  const WatchQueueItem({required this.id, required this.video, this.addedBy});

  factory WatchQueueItem.fromJson(Map<String, dynamic> json) => WatchQueueItem(
    id: (json['id'] as num?)?.toInt() ?? 0,
    video: WatchVideo.fromJson(json),
    addedBy: WatchPerson.maybe(json['addedBy']),
  );
}

/// What someone last did, for the "Paused by Sam" line.
class WatchAction {
  final String kind;
  final WatchPerson? by;
  final int at;

  const WatchAction({required this.kind, this.by, this.at = 0});

  static WatchAction? maybe(Object? json) {
    if (json is! Map) return null;
    return WatchAction(
      kind: (json['kind'] ?? '').toString(),
      by: WatchPerson.maybe(json['by']),
      at: (json['at'] as num?)?.toInt() ?? 0,
    );
  }
}

/// The shared room. The video was at [positionMs] when the server's clock
/// read [anchorAt]; while [playing] it has moved on since.
class WatchRoomState {
  final int serverTime;
  final int revision;
  final WatchCurrent? current;
  final bool playing;
  final int positionMs;
  final int anchorAt;
  final List<WatchQueueItem> queue;
  final List<WatchPerson> viewers;
  final WatchAction? lastAction;

  const WatchRoomState({
    this.serverTime = 0,
    this.revision = 0,
    this.current,
    this.playing = false,
    this.positionMs = 0,
    this.anchorAt = 0,
    this.queue = const [],
    this.viewers = const [],
    this.lastAction,
  });

  static const empty = WatchRoomState();

  factory WatchRoomState.fromJson(Map<String, dynamic> json) {
    List<Map<String, dynamic>> maps(Object? value) => value is List
        ? value
              .whereType<Map>()
              .map((item) => Map<String, dynamic>.from(item))
              .toList()
        : const [];
    final current = json['current'];
    return WatchRoomState(
      serverTime: (json['serverTime'] as num?)?.toInt() ?? 0,
      revision: (json['revision'] as num?)?.toInt() ?? 0,
      current: current is Map
          ? WatchCurrent.fromJson(Map<String, dynamic>.from(current))
          : null,
      playing: json['playing'] == true,
      positionMs: (json['positionMs'] as num?)?.toInt() ?? 0,
      anchorAt: (json['anchorAt'] as num?)?.toInt() ?? 0,
      queue: maps(json['queue']).map(WatchQueueItem.fromJson).toList(),
      viewers: maps(
        json['viewers'],
      ).map((item) => WatchPerson.maybe(item)!).toList(),
      lastAction: WatchAction.maybe(json['lastAction']),
    );
  }

  /// Where the video should be when the server's clock reads [serverNow].
  int positionAt(int serverNow) {
    final video = current?.video;
    if (video == null) return 0;
    var value = positionMs;
    if (playing) value += (serverNow - anchorAt).clamp(0, 1 << 40);
    if (video.durationMs > 0 && value > video.durationMs) {
      value = video.durationMs;
    }
    return value < 0 ? 0 : value;
  }

  WatchRoomState copyWith({
    WatchCurrent? current,
    bool? playing,
    int? positionMs,
    int? anchorAt,
  }) => WatchRoomState(
    serverTime: serverTime,
    revision: revision,
    current: current ?? this.current,
    playing: playing ?? this.playing,
    positionMs: positionMs ?? this.positionMs,
    anchorAt: anchorAt ?? this.anchorAt,
    queue: queue,
    viewers: viewers,
    lastAction: lastAction,
  );
}
