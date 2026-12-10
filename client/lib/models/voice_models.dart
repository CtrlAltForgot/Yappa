class VoicePresenceState {
  final bool micMuted;
  final bool audioMuted;
  final bool cameraEnabled;
  final bool screenShareEnabled;
  final bool speaking;

  /// Muted by someone who moderates voice. The member cannot unmute, and
  /// [micMuted] is always true while this is.
  final bool serverMuted;

  /// Deafened by someone who moderates voice. [audioMuted] and [micMuted]
  /// are always true while this is.
  final bool serverDeafened;

  const VoicePresenceState({
    required this.micMuted,
    required this.audioMuted,
    required this.cameraEnabled,
    required this.screenShareEnabled,
    required this.speaking,
    this.serverMuted = false,
    this.serverDeafened = false,
  });

  const VoicePresenceState.defaults()
    : micMuted = false,
      audioMuted = false,
      cameraEnabled = false,
      screenShareEnabled = false,
      speaking = false,
      serverMuted = false,
      serverDeafened = false;

  factory VoicePresenceState.fromJson(Map<String, dynamic> json) {
    return VoicePresenceState(
      micMuted: json['micMuted'] == true,
      audioMuted: json['audioMuted'] == true,
      cameraEnabled: json['cameraEnabled'] == true,
      screenShareEnabled: json['screenShareEnabled'] == true,
      speaking: json['speaking'] == true,
      serverMuted: json['serverMuted'] == true,
      serverDeafened: json['serverDeafened'] == true,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'micMuted': micMuted,
      'audioMuted': audioMuted,
      'cameraEnabled': cameraEnabled,
      'screenShareEnabled': screenShareEnabled,
      'speaking': speaking,
      'serverMuted': serverMuted,
      'serverDeafened': serverDeafened,
    };
  }

  VoicePresenceState copyWith({
    bool? micMuted,
    bool? audioMuted,
    bool? cameraEnabled,
    bool? screenShareEnabled,
    bool? speaking,
    bool? serverMuted,
    bool? serverDeafened,
  }) {
    return VoicePresenceState(
      micMuted: micMuted ?? this.micMuted,
      audioMuted: audioMuted ?? this.audioMuted,
      cameraEnabled: cameraEnabled ?? this.cameraEnabled,
      screenShareEnabled: screenShareEnabled ?? this.screenShareEnabled,
      speaking: speaking ?? this.speaking,
      serverMuted: serverMuted ?? this.serverMuted,
      serverDeafened: serverDeafened ?? this.serverDeafened,
    );
  }
}

class VoiceDeckState {
  final String channelId;
  final String channelName;
  final int occupancy;
  final DateTime? activeSince;

  const VoiceDeckState({
    required this.channelId,
    required this.channelName,
    required this.occupancy,
    required this.activeSince,
  });

  factory VoiceDeckState.fromJson(Map<String, dynamic> json) {
    return VoiceDeckState(
      channelId: (json['channelId'] ?? '').toString(),
      channelName: (json['channelName'] ?? '').toString(),
      occupancy: switch (json['occupancy']) {
        int value => value,
        num value => value.toInt(),
        String value => int.tryParse(value) ?? 0,
        _ => 0,
      },
      activeSince: json['activeSince'] == null
          ? null
          : DateTime.tryParse(json['activeSince'].toString()),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'channelId': channelId,
      'channelName': channelName,
      'occupancy': occupancy,
      'activeSince': activeSince?.toIso8601String(),
    };
  }

  VoiceDeckState copyWith({
    String? channelId,
    String? channelName,
    int? occupancy,
    DateTime? activeSince,
    bool clearActiveSince = false,
  }) {
    return VoiceDeckState(
      channelId: channelId ?? this.channelId,
      channelName: channelName ?? this.channelName,
      occupancy: occupancy ?? this.occupancy,
      activeSince: clearActiveSince ? null : (activeSince ?? this.activeSince),
    );
  }
}
