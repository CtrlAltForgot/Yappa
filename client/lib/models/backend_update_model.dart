/// What a server reports about updating its own backend: the release it runs,
/// the newest published release, whether the host updater is set up, and the
/// progress of the current or last update.
class BackendRelease {
  final String tag;
  final String commit;
  final DateTime? publishedAt;
  final DateTime? installedAt;
  final String? url;

  const BackendRelease({
    required this.tag,
    required this.commit,
    this.publishedAt,
    this.installedAt,
    this.url,
  });

  static BackendRelease? tryParse(Object? value) {
    if (value is! Map) return null;
    final tag = (value['tag'] ?? '').toString();
    final commit = (value['commit'] ?? '').toString();
    if (tag.isEmpty || commit.isEmpty) return null;
    return BackendRelease(
      tag: tag,
      commit: commit,
      publishedAt: DateTime.tryParse((value['publishedAt'] ?? '').toString()),
      installedAt: DateTime.tryParse((value['installedAt'] ?? '').toString()),
      url: value['url']?.toString(),
    );
  }

  /// The tag without its leading "v", as people read versions.
  String get label => tag.startsWith('v') ? tag.substring(1) : tag;
}

enum BackendUpdateProgressState {
  idle,
  updating,
  succeeded,
  failed,
  rolledBack,
  upToDate;

  static BackendUpdateProgressState parse(Object? value) {
    switch (value) {
      case 'updating':
        return BackendUpdateProgressState.updating;
      case 'succeeded':
        return BackendUpdateProgressState.succeeded;
      case 'failed':
        return BackendUpdateProgressState.failed;
      case 'rolled_back':
        return BackendUpdateProgressState.rolledBack;
      case 'up_to_date':
        return BackendUpdateProgressState.upToDate;
      default:
        return BackendUpdateProgressState.idle;
    }
  }
}

class BackendUpdateProgress {
  final BackendUpdateProgressState state;
  final String? phase;
  final String? error;
  final String? requestId;
  final bool automatic;
  final DateTime? startedAt;
  final DateTime? finishedAt;
  final String? targetTag;

  const BackendUpdateProgress({
    required this.state,
    this.phase,
    this.error,
    this.requestId,
    this.automatic = false,
    this.startedAt,
    this.finishedAt,
    this.targetTag,
  });

  static BackendUpdateProgress? tryParse(Object? value) {
    if (value is! Map) return null;
    String? text(String key) {
      final raw = value[key];
      if (raw == null) return null;
      final result = raw.toString().trim();
      return result.isEmpty ? null : result;
    }

    return BackendUpdateProgress(
      state: BackendUpdateProgressState.parse(value['state']),
      phase: text('phase'),
      error: text('error'),
      requestId: text('requestId'),
      automatic: value['requestMode'] == 'auto',
      startedAt: DateTime.tryParse(text('startedAt') ?? ''),
      finishedAt: DateTime.tryParse(text('finishedAt') ?? ''),
      targetTag: text('targetTag'),
    );
  }
}

class BackendUpdateStatus {
  final bool helperInstalled;
  final bool helperConnected;
  final DateTime? helperLastSeenAt;
  final BackendRelease? installed;
  final BackendRelease? latest;
  final String? latestError;
  final bool updateAvailable;
  final bool autoUpdate;
  final bool requestPending;
  final BackendUpdateProgress? progress;

  const BackendUpdateStatus({
    required this.helperInstalled,
    required this.helperConnected,
    this.helperLastSeenAt,
    this.installed,
    this.latest,
    this.latestError,
    required this.updateAvailable,
    required this.autoUpdate,
    required this.requestPending,
    this.progress,
  });

  factory BackendUpdateStatus.fromJson(Map<String, dynamic> json) {
    final helper = json['helper'];
    final helperMap = helper is Map ? helper : const {};
    return BackendUpdateStatus(
      helperInstalled: helperMap['installed'] == true,
      helperConnected: helperMap['connected'] == true,
      helperLastSeenAt: DateTime.tryParse(
        (helperMap['lastSeenAt'] ?? '').toString(),
      ),
      installed: BackendRelease.tryParse(json['installed']),
      latest: BackendRelease.tryParse(json['latest']),
      latestError: json['latestError']?.toString(),
      updateAvailable: json['updateAvailable'] == true,
      autoUpdate: json['autoUpdate'] == true,
      requestPending: json['pendingRequest'] is Map,
      progress: BackendUpdateProgress.tryParse(json['progress']),
    );
  }

  /// True while an update is waiting to start or running.
  bool get busy =>
      requestPending || progress?.state == BackendUpdateProgressState.updating;
}
