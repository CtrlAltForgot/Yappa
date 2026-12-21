import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:flutter_webrtc/yappa_portal_capture.dart';
import 'package:livekit_client/livekit_client.dart' as livekit;

import '../models/voice_channel_settings.dart';
import 'audio_preferences.dart';
import 'error_log.dart';
import 'call_connection_stats.dart';
import 'media_e2ee_coordinator.dart';
import 'noise_suppression_controller.dart';
import 'secure_lan_http_overrides.dart';
import 'sing_along.dart';
import 'video_preferences.dart';

enum VoiceTransportQualityPreset { lowLatency, balanced, highQuality }

enum VoiceScreenShareTarget { any, screen, window }

/// How the microphone is published in a deck with these settings.
livekit.AudioPublishOptions audioPublishOptionsFor(
  VoiceChannelSettings settings,
) => livekit.AudioPublishOptions(
  encoding: livekit.AudioEncoding(maxBitrate: settings.audioBitrateBps),
  dtx: settings.audioDtx,
);

/// Whether a failed media connection is worth one more try: the voice
/// server did not answer (it may be restarting, or the network blinked), as
/// opposed to refusing the call.
bool voiceJoinErrorIsTransient(Object error) {
  if (error is livekit.MediaConnectException) return true;
  if (error is TimeoutException) return true;
  if (error is livekit.ConnectException) {
    return error.statusCode == 0 || error.statusCode >= 500;
  }
  return false;
}

/// A sentence for the person when joining a call's media failed.
///
/// LiveKit's own text is empty when the server's check of the token came
/// back without a body (typically the proxy answering 502 because LiveKit
/// itself is down), which used to show as just "LiveKit [ConnectException]".
String describeVoiceJoinError(Object error) {
  if (error is livekit.ConnectException) {
    final code = error.statusCode;
    final detail = error.message.trim();
    if (code == 401 || code == 403) {
      return 'The voice server refused the call'
          '${detail.isEmpty ? '' : ': $detail'} (HTTP $code).';
    }
    if (code > 0) {
      return 'The voice server did not answer properly (HTTP $code'
          '${detail.isEmpty ? '' : ', $detail'}). It may be restarting; '
          'try again in a moment.';
    }
    return 'Could not reach the voice server'
        '${detail.isEmpty ? '' : ' ($detail)'}.';
  }
  if (error is livekit.MediaConnectException) {
    final detail = error.message.trim();
    return 'Reached the voice server, but call audio could not get through'
        '${detail.isEmpty ? '' : ' ($detail)'}.';
  }
  return error.toString().replaceFirst('Exception: ', '');
}

/// How the camera is captured in a deck with these settings.
livekit.CameraCaptureOptions cameraCaptureOptionsFor(
  VoiceChannelSettings settings,
) {
  final quality = settings.cameraQuality;
  return livekit.CameraCaptureOptions(
    maxFrameRate: quality.framesPerSecond.toDouble(),
    params: livekit.VideoParameters(
      dimensions: livekit.VideoDimensions(quality.width, quality.height),
      encoding: livekit.VideoEncoding(
        maxFramerate: quality.framesPerSecond,
        maxBitrate: quality.maxBitrate,
      ),
    ),
  );
}

typedef VoiceTransportIceCandidateCallback =
    FutureOr<void> Function(String peerId, RTCIceCandidate candidate);

/// Decides whether this device may publish microphone, camera or screen
/// media, from what has happened to its frame encryption so far.
///
/// The native cryptor reports its state only when that state changes, so it
/// says nothing new when a working key is replaced by another. The first
/// encrypted microphone frame after joining proves the cryptor runs; after
/// that, installing a real room key is what makes publishing allowed.
class MediaPublicationGate {
  bool _ready = false;
  bool _failed = false;
  bool _quarantined = false;
  bool _awaitingFirstFrame = false;

  bool get ready => _ready;
  bool get failed => _failed;
  bool get allowed =>
      mediaPublicationAllowed(localE2eeReady: _ready, e2eeFailed: _failed);

  /// Back to the state before any call.
  void reset() {
    _ready = false;
    _failed = false;
    _quarantined = false;
    _awaitingFirstFrame = false;
  }

  /// The room key is installed and the microphone is about to be published.
  void joinStarted() {
    reset();
    _awaitingFirstFrame = true;
  }

  /// The cryptor reported a successfully encrypted local frame. Returns true
  /// when this was the confirmation the join was waiting for.
  bool localFrameEncrypted() {
    if (!_awaitingFirstFrame) return false;
    _awaitingFirstFrame = false;
    _ready = !_quarantined && !_failed;
    return true;
  }

  /// A real room key was installed for every participant.
  void realKeyInstalled() {
    _quarantined = false;
    _failed = false;
    if (!_awaitingFirstFrame) _ready = true;
  }

  /// A throwaway key was installed while the room waits for its next real
  /// key. Frames stay encrypted, but nothing new may be published.
  void quarantineKeyInstalled() {
    _quarantined = true;
    _ready = false;
  }

  /// Local encryption or key coordination failed. Stays shut until the next
  /// real key is installed.
  void fail() {
    _ready = false;
    _failed = true;
    _awaitingFirstFrame = false;
  }
}

bool mediaPublicationAllowed({
  required bool localE2eeReady,
  required bool e2eeFailed,
}) => localE2eeReady && !e2eeFailed;

/// Eases one person's playback gain toward where it should be.
/// [VoiceTransportPeerState.error] for someone whose audio arrives but cannot
/// be decrypted on this device, so it plays as silence.
const cannotDecryptPeerError = "Can't decrypt their audio.";

class PeerGainFade {
  static const stepMs = 30;

  /// A change of 1.0 (silent to normal) takes this long.
  static const fullMs = 300;

  /// The next gain on the way from [now] to [target]. With no [now] (first
  /// time heard) it is the target. Without [step] the gain holds still.
  static double step(double? now, double target, {required bool step}) {
    if (now == null) return target;
    if (!step || now == target) return now;
    const delta = stepMs / fullMs;
    return now < target
        ? (now + delta > target ? target : now + delta)
        : (now - delta < target ? target : now - delta);
  }
}

class VoiceTransportPeerState {
  final String peerId;
  final bool hasRemoteAudio;
  final bool connected;
  final String connectionState;
  final String iceState;
  final String? error;

  const VoiceTransportPeerState({
    required this.peerId,
    required this.hasRemoteAudio,
    required this.connected,
    required this.connectionState,
    required this.iceState,
    this.error,
  });

  VoiceTransportPeerState copyWith({
    bool? hasRemoteAudio,
    bool? connected,
    String? connectionState,
    String? iceState,
    String? error,
    bool clearError = false,
  }) {
    return VoiceTransportPeerState(
      peerId: peerId,
      hasRemoteAudio: hasRemoteAudio ?? this.hasRemoteAudio,
      connected: connected ?? this.connected,
      connectionState: connectionState ?? this.connectionState,
      iceState: iceState ?? this.iceState,
      error: clearError ? null : (error ?? this.error),
    );
  }

  static VoiceTransportPeerState initial(String peerId) {
    return VoiceTransportPeerState(
      peerId: peerId,
      hasRemoteAudio: false,
      connected: false,
      connectionState: 'disconnected',
      iceState: 'unknown',
    );
  }
}

class VoiceTransportSnapshot {
  final bool initialized;
  final bool joining;
  final bool joined;
  final bool microphoneReady;
  final bool localTrackEnabled;
  final bool remoteAudioAttached;
  final VoiceTransportQualityPreset qualityPreset;
  final String? localPeerId;
  final String? voiceChannelId;
  final String? error;
  final Map<String, VoiceTransportPeerState> peers;

  const VoiceTransportSnapshot({
    required this.initialized,
    required this.joining,
    required this.joined,
    required this.microphoneReady,
    required this.localTrackEnabled,
    required this.remoteAudioAttached,
    required this.qualityPreset,
    required this.localPeerId,
    required this.voiceChannelId,
    required this.error,
    required this.peers,
  });

  const VoiceTransportSnapshot.idle()
    : initialized = false,
      joining = false,
      joined = false,
      microphoneReady = false,
      localTrackEnabled = false,
      remoteAudioAttached = false,
      qualityPreset = VoiceTransportQualityPreset.lowLatency,
      localPeerId = null,
      voiceChannelId = null,
      error = null,
      peers = const {};

  VoiceTransportSnapshot copyWith({
    bool? initialized,
    bool? joining,
    bool? joined,
    bool? microphoneReady,
    bool? localTrackEnabled,
    bool? remoteAudioAttached,
    VoiceTransportQualityPreset? qualityPreset,
    String? localPeerId,
    String? voiceChannelId,
    String? error,
    bool clearError = false,
    Map<String, VoiceTransportPeerState>? peers,
    bool clearLocalPeerId = false,
    bool clearVoiceChannelId = false,
  }) {
    return VoiceTransportSnapshot(
      initialized: initialized ?? this.initialized,
      joining: joining ?? this.joining,
      joined: joined ?? this.joined,
      microphoneReady: microphoneReady ?? this.microphoneReady,
      localTrackEnabled: localTrackEnabled ?? this.localTrackEnabled,
      remoteAudioAttached: remoteAudioAttached ?? this.remoteAudioAttached,
      qualityPreset: qualityPreset ?? this.qualityPreset,
      localPeerId: clearLocalPeerId ? null : (localPeerId ?? this.localPeerId),
      voiceChannelId: clearVoiceChannelId
          ? null
          : (voiceChannelId ?? this.voiceChannelId),
      error: clearError ? null : (error ?? this.error),
      peers: peers ?? this.peers,
    );
  }
}

class VoiceTransportService extends ChangeNotifier implements SingAlongVoice {
  VoiceTransportSnapshot _snapshot = const VoiceTransportSnapshot.idle();
  livekit.Room? _room;
  livekit.EventsListener<livekit.RoomEvent>? _roomEventsListener;
  livekit.BaseKeyProvider? _e2eeKeyProvider;
  livekit.LocalVideoTrack? _manualScreenShareTrack;
  bool _liveKitInitialized = false;
  bool _outputMuted = false;
  bool _manualScreenShareStopInProgress = false;
  final MediaPublicationGate _gate = MediaPublicationGate();
  Completer<void>? _pendingLocalE2eeReady;

  bool get _localE2eeReady => _gate.ready;
  bool get _e2eeFailed => _gate.failed;

  /// People whose media this device currently cannot decrypt.
  final Set<String> _undecryptableParticipantIds = <String>{};

  /// Called when another participant's media stops decrypting, so the
  /// current room key can be installed for them again.
  void Function(String participantId)? onRemoteDecryptionFailure;

  /// Called when a real room key is installed after publishing was held back
  /// (a key change, or a local encryption failure that muted the
  /// microphone), so the app can put the microphone back the way the person
  /// left it. Without this a microphone muted by a failure stayed muted for
  /// the rest of the call whenever the input mode never changed the plan
  /// (always on), while the speaking ring kept lighting up.
  void Function()? onPublicationAllowedAgain;
  final Map<String, double> _peerVolumes = <String, double>{};
  final Set<String> _silencedPeers = <String>{};
  Future<void>? _teardownFuture;
  Future<bool>? _screenShareStartFuture;

  VoiceTransportIceCandidateCallback? onLocalIceCandidate;

  VoiceTransportSnapshot get snapshot => _snapshot;
  bool get initialized => _snapshot.initialized;
  bool get joined => _snapshot.joined;
  bool get joining => _snapshot.joining;
  bool get microphoneReady => _snapshot.microphoneReady;
  bool get localTrackEnabled => _snapshot.localTrackEnabled;
  bool get localE2eeReady => _localE2eeReady;
  bool get e2eeFailed => _e2eeFailed;
  Set<String> get undecryptableParticipantIds =>
      Set<String>.unmodifiable(_undecryptableParticipantIds);
  String? get localPeerId => _snapshot.localPeerId;
  String? get voiceChannelId => _snapshot.voiceChannelId;
  Map<String, VoiceTransportPeerState> get peers => _snapshot.peers;
  String? get error => _snapshot.error;

  livekit.VideoTrack? get localCameraTrack {
    final participant = _room?.localParticipant;
    if (participant == null) {
      return null;
    }

    for (final publication in participant.videoTrackPublications) {
      if (publication.source == livekit.TrackSource.camera) {
        final track = publication.track;
        if (track != null) {
          return track;
        }
      }
    }

    return null;
  }

  livekit.VideoTrack? get localScreenShareTrack {
    final participant = _room?.localParticipant;
    if (participant != null) {
      for (final publication in participant.videoTrackPublications) {
        if (publication.source == livekit.TrackSource.screenShareVideo) {
          if (publication.muted) {
            continue;
          }
          final track = publication.track;
          if (track != null) {
            return track;
          }
        }
      }
    }

    return _manualScreenShareTrack;
  }

  Map<String, livekit.VideoTrack> get remoteCameraTracks {
    final room = _room;
    if (room == null) {
      return const {};
    }

    final tracks = <String, livekit.VideoTrack>{};

    for (final participant in room.remoteParticipants.values) {
      for (final publication in participant.videoTrackPublications) {
        if (publication.source == livekit.TrackSource.camera) {
          final track = publication.track;
          if (track != null) {
            tracks[_participantUserId(participant)] =
                track as livekit.VideoTrack;
          }
          break;
        }
      }
    }

    return Map.unmodifiable(tracks);
  }

  Map<String, livekit.VideoTrack> get remoteScreenShareTracks {
    final room = _room;
    if (room == null) {
      return const {};
    }

    final tracks = <String, livekit.VideoTrack>{};

    for (final participant in room.remoteParticipants.values) {
      for (final publication in participant.videoTrackPublications) {
        if (publication.source == livekit.TrackSource.screenShareVideo) {
          if (publication.muted) {
            continue;
          }
          final track = publication.track;
          if (track != null) {
            tracks[_participantUserId(participant)] =
                track as livekit.VideoTrack;
          }
          break;
        }
      }
    }

    return Map.unmodifiable(tracks);
  }

  bool hasPeer(String peerId) => _snapshot.peers.containsKey(peerId);

  // ---- Sing along (see sing_along.dart) ----

  final Map<String, int> _singSendDelays = <String, int>{};
  final Map<String, VoicePathStats> _singReceiveStats =
      <String, VoicePathStats>{};

  @override
  String? get localId => _room == null ? null : _snapshot.localPeerId;

  @override
  Set<String> get remoteIds {
    final room = _room;
    if (room == null) return const <String>{};
    return {
      for (final participant in room.remoteParticipants.values)
        _participantUserId(participant),
    };
  }

  @override
  Set<String> get voicingIds {
    final room = _room;
    if (room == null) return const <String>{};
    final local = _snapshot.localPeerId;
    return {
      if (local != null && (room.localParticipant?.isSpeaking ?? false)) local,
      for (final participant in room.remoteParticipants.values)
        if (participant.isSpeaking) _participantUserId(participant),
    };
  }

  static VoicePathStats _pathStats(List<StatsReport> reports) =>
      VoicePathStats.fromReports([
        for (final report in reports)
          (type: report.type, values: report.values),
      ]);

  final Map<String, CallAudioSample> _connectionSamples =
      <String, CallAudioSample>{};

  static CallAudioSample _connectionSample(List<StatsReport> reports) =>
      CallAudioSample.fromEntries([
        for (final report in reports)
          (id: report.id, type: report.type, values: report.values),
      ], fallbackNowMs: DateTime.now().millisecondsSinceEpoch.toDouble());

  /// The connection readout: this device's microphone on its way up and each
  /// person's voice on its way down, as rates since the last call. Only the
  /// readout calls this, while it is open, so a call costs nothing extra.
  Future<List<CallConnectionLine>> sampleConnection() async {
    final room = _room;
    if (room == null) {
      _connectionSamples.clear();
      return const [];
    }
    final lines = <CallConnectionLine>[];
    final seen = <String>{};

    Future<void> add(String key, String? peerId, List<StatsReport> r) async {
      final now = _connectionSample(r);
      final before = _connectionSamples[key];
      _connectionSamples[key] = now;
      seen.add(key);
      lines.add(
        CallConnectionLine(
          peerId: peerId,
          rates: before == null
              ? CallAudioRates(route: now.route, roundTripMs: now.roundTripMs)
              : CallAudioRates.between(before, now),
        ),
      );
    }

    final local = room.localParticipant;
    if (local != null) {
      for (final publication in local.audioTrackPublications) {
        if (publication.source != livekit.TrackSource.microphone) continue;
        final sender = publication.track?.sender;
        if (sender == null) continue;
        try {
          await add('up', null, await sender.getStats());
        } catch (_) {}
        break;
      }
    }
    for (final participant in room.remoteParticipants.values) {
      final peerId = _participantUserId(participant);
      for (final publication in participant.audioTrackPublications) {
        if (publication.source != livekit.TrackSource.microphone) continue;
        final receiver = publication.track?.receiver;
        if (receiver == null) continue;
        try {
          await add('down:$peerId', peerId, await receiver.getStats());
        } catch (_) {}
        break;
      }
    }
    _connectionSamples.removeWhere((key, _) => !seen.contains(key));
    return lines;
  }

  @override
  Future<double?> measureUplinkRoundTripMs() async {
    final participant = _room?.localParticipant;
    if (participant == null) return null;
    for (final publication in participant.audioTrackPublications) {
      if (publication.source != livekit.TrackSource.microphone) continue;
      final sender = publication.track?.sender;
      if (sender == null) continue;
      return _pathStats(await sender.getStats()).roundTripMs;
    }
    return null;
  }

  @override
  Future<double?> measureReceiveDelayMs(String peerId) async {
    final room = _room;
    if (room == null) return null;
    for (final participant in room.remoteParticipants.values) {
      if (_participantUserId(participant) != peerId) continue;
      for (final publication in participant.audioTrackPublications) {
        if (publication.source != livekit.TrackSource.microphone) continue;
        final receiver = publication.track?.receiver;
        if (receiver == null) continue;
        final stats = _pathStats(await receiver.getStats());
        final jitterBufferMs = stats.jitterBufferMsSince(
          _singReceiveStats[peerId],
        );
        _singReceiveStats[peerId] = stats;
        return receiveDelayMs(
          roundTripMs: stats.roundTripMs,
          jitterBufferMs: jitterBufferMs,
        );
      }
    }
    return null;
  }

  @override
  int? publishedSendDelayMs(String peerId) => _singSendDelays[peerId];

  @override
  Future<void> publishSendDelayMs(int value) async {
    final participant = _room?.localParticipant;
    if (participant == null || _room?.remoteParticipants.isEmpty != false) {
      return;
    }
    // High noise suppression holds the microphone back by its lookahead, on
    // top of what sing-along assumes for capture.
    final sendDelayMs =
        value + YappaNoiseSuppressionController.addedMicrophoneDelayMs;
    await participant.publishData(
      utf8.encode(encodeSingDelay(sendDelayMs)),
      reliable: false,
      topic: singDelayTopic,
    );
  }

  void _handleDataReceived(livekit.DataReceivedEvent event) {
    final participant = event.participant;
    if (participant == null || event.topic != singDelayTopic) return;
    final delay = decodeSingDelay(event.data);
    if (delay != null) _singSendDelays[_participantUserId(participant)] = delay;
  }

  livekit.AudioCaptureOptions _audioCaptureOptions() {
    final preferredInputDeviceId = YappaAudioPreferences.preferredInputDeviceId;

    return livekit.AudioCaptureOptions(
      deviceId:
          preferredInputDeviceId != null &&
              preferredInputDeviceId.trim().isNotEmpty
          ? preferredInputDeviceId
          : null,
      echoCancellation: YappaAudioPreferences.echoCancellation,
      noiseSuppression: YappaAudioPreferences.noiseSuppression,
      autoGainControl: YappaAudioPreferences.autoGainControl,
      stopAudioCaptureOnMute: false,
      // Rumble below the voice (desk bumps, hum) only costs bitrate.
      highPassFilter: true,
      voiceIsolation: true,
      typingNoiseDetection: true,
    );
  }

  /// The joined deck's quality settings, or the defaults outside a call.
  VoiceChannelSettings _channelSettings = VoiceChannelSettings.defaults;

  livekit.AudioPublishOptions _audioPublishOptions() =>
      audioPublishOptionsFor(_channelSettings);

  livekit.CameraCaptureOptions _cameraCaptureOptions() =>
      cameraCaptureOptionsFor(_channelSettings);

  /// Takes on settings the owner changed while this device is in the deck.
  ///
  /// The microphone bitrate changes on the live track. Camera and screen
  /// share settings apply the next time each is started, and the silence
  /// setting the next time the deck is joined (it is fixed when the
  /// microphone is published).
  Future<void> updateChannelSettings(VoiceChannelSettings settings) async {
    if (settings == _channelSettings) return;
    final bitrateChanged =
        settings.audioBitrateBps != _channelSettings.audioBitrateBps;
    _channelSettings = settings;
    if (!bitrateChanged) return;

    final publications =
        _room?.localParticipant?.audioTrackPublications ?? const [];
    for (final publication in publications) {
      if (publication.source != livekit.TrackSource.microphone) continue;
      try {
        final sender = publication.track?.sender;
        if (sender == null) continue;
        final parameters = sender.parameters;
        final encodings = parameters.encodings;
        if (encodings == null || encodings.isEmpty) continue;
        for (final encoding in encodings) {
          encoding.maxBitrate = settings.audioBitrateBps;
        }
        await sender.setParameters(parameters);
      } catch (error) {
        // Best effort: the new bitrate still applies on the next join.
        debugPrint('[YappaVoice] Could not change live bitrate: $error');
      }
    }
  }

  Future<void> initialize({
    VoiceTransportQualityPreset preset = VoiceTransportQualityPreset.lowLatency,
  }) async {
    await YappaAudioPreferences.load();

    if (!_liveKitInitialized) {
      await livekit.LiveKitClient.initialize();
      _liveKitInitialized = true;
    }

    _updateSnapshot(
      _snapshot.copyWith(
        initialized: true,
        qualityPreset: preset,
        clearError: true,
      ),
    );
  }

  Future<void> joinVoiceChannel({
    required String localPeerId,
    required String voiceChannelId,
    required String serverUrl,
    required String participantToken,
    required Uint8List encryptionKey,
    required int encryptionKeyIndex,
    required List<String> encryptionParticipantIds,
    String? roomName,
    String? lanHost,
    int? lanTlsPort,
    VoiceTransportQualityPreset? preset,
    VoiceChannelSettings channelSettings = VoiceChannelSettings.defaults,
  }) async {
    final desiredPreset = preset ?? _snapshot.qualityPreset;

    if (_snapshot.joined &&
        _snapshot.localPeerId == localPeerId &&
        _snapshot.voiceChannelId == voiceChannelId) {
      return;
    }

    await initialize(preset: desiredPreset);
    await leaveVoiceChannel();
    _channelSettings = channelSettings;

    if (encryptionKey.length != 32 ||
        encryptionKeyIndex < 0 ||
        encryptionKeyIndex >= mediaKeyRingSize ||
        encryptionParticipantIds.isEmpty) {
      throw const FormatException('Invalid end-to-end media key.');
    }
    final nativeKeyOptions = KeyProviderOptions(
      sharedKey: false,
      ratchetSalt: Uint8List.fromList('YappaMediaRatchetV1'.codeUnits),
      ratchetWindowSize: 16,
      uncryptedMagicBytes: Uint8List.fromList('YAPPA-E2EE'.codeUnits),
      failureTolerance: 0,
      keyRingSize: mediaKeyRingSize,
      discardFrameWhenCryptorNotReady: true,
    );
    final nativeKeyProvider = await frameCryptorFactory
        .createDefaultKeyProvider(nativeKeyOptions);
    final e2eeKeyProvider = livekit.BaseKeyProvider(
      nativeKeyProvider,
      nativeKeyOptions,
    );
    for (final participantId in encryptionParticipantIds.toSet()) {
      await e2eeKeyProvider.setRawKey(
        Uint8List.fromList(encryptionKey),
        participantId: participantId,
        keyIndex: encryptionKeyIndex,
      );
    }
    _e2eeKeyProvider = e2eeKeyProvider;
    _updateSnapshot(
      _snapshot.copyWith(
        joining: true,
        joined: false,
        localPeerId: localPeerId,
        voiceChannelId: voiceChannelId,
        qualityPreset: desiredPreset,
        clearError: true,
      ),
    );

    // The ML noise suppressor loads its model here, before the microphone
    // opens, so the first words of a call are already clean.
    await YappaNoiseSuppressionController.apply();

    final room = livekit.Room(
      roomOptions: livekit.RoomOptions(
        adaptiveStream: true,
        dynacast: true,
        defaultAudioCaptureOptions: _audioCaptureOptions(),
        defaultAudioPublishOptions: _audioPublishOptions(),
        defaultCameraCaptureOptions: _cameraCaptureOptions(),
        encryption: livekit.E2EEOptions(keyProvider: e2eeKeyProvider),
      ),
    );

    room.addListener(_handleRoomChanged);
    _roomEventsListener = room.createListener()
      ..on<livekit.LocalTrackUnpublishedEvent>(_handleLocalTrackUnpublished)
      ..on<livekit.TrackE2EEStateEvent>(_handleTrackE2eeState)
      ..on<livekit.DataReceivedEvent>(_handleDataReceived)
      ..on<livekit.RoomDisconnectedEvent>((_) {
        unawaited(_clearManualScreenShareTrack());
        _refreshSnapshotFromRoom(clearError: true);
      });
    _room = room;

    try {
      final serverUri = Uri.parse(serverUrl);
      final useSecureLanRoute =
          serverUri.scheme == 'wss' &&
          (lanHost ?? '').trim().isNotEmpty &&
          lanTlsPort != null;
      Future<void> connectRoom() async {
        await room.prepareConnection(serverUrl, participantToken);
        await room.connect(
          serverUrl,
          participantToken,
          connectOptions: const livekit.ConnectOptions(autoSubscribe: true),
        );
      }

      if (useSecureLanRoute) {
        await HttpOverrides.runWithHttpOverrides<Future<void>>(
          connectRoom,
          SecureLanHttpOverrides(
            expectedHost: serverUri.host,
            lanHost: lanHost!,
            lanPort: lanTlsPort,
          ),
        );
      } else {
        await connectRoom();
      }

      final localParticipant = room.localParticipant;
      if (localParticipant == null) {
        throw Exception('LiveKit connected without a local participant.');
      }

      _gate.joinStarted();
      _undecryptableParticipantIds.clear();
      _pendingLocalE2eeReady = Completer<void>();
      // The microphone starts behind a closed gate (silence is still
      // encrypted and sent, which is what proves the cryptor works); the app
      // opens it once it has applied the mute state and input mode.
      await YappaNoiseSuppressionController.setGateOpen(false);
      await localParticipant.setMicrophoneEnabled(
        true,
        audioCaptureOptions: _audioCaptureOptions(),
      );
      await _pendingLocalE2eeReady!.future.timeout(
        const Duration(seconds: 8),
        onTimeout: () => throw TimeoutException(
          'LiveKit did not confirm microphone frame encryption.',
        ),
      );

      try {
        await room.startAudio();
      } catch (_) {}

      await _applyPreferredOutputDeviceBestEffort();
      _refreshSnapshotFromRoom(clearError: true);
    } catch (error) {
      await _teardownRoom();
      _updateSnapshot(
        _snapshot.copyWith(
          joining: false,
          joined: false,
          microphoneReady: false,
          localTrackEnabled: false,
          remoteAudioAttached: false,
          peers: const {},
          error: 'Could not join LiveKit voice transport: $error',
        ),
      );
      rethrow;
    }
  }

  Future<void> leaveVoiceChannel() async {
    await _teardownRoom();
    _updateSnapshot(
      _snapshot.copyWith(
        joining: false,
        joined: false,
        microphoneReady: false,
        localTrackEnabled: false,
        remoteAudioAttached: false,
        peers: const {},
        clearError: true,
        clearLocalPeerId: true,
        clearVoiceChannelId: true,
      ),
    );
  }

  Future<void> setMuted(bool muted) async {
    final room = _room;
    final localParticipant = room?.localParticipant;
    if (room == null || localParticipant == null) {
      return;
    }
    if (!muted &&
        !mediaPublicationAllowed(
          localE2eeReady: _localE2eeReady,
          e2eeFailed: _e2eeFailed,
        )) {
      throw StateError(
        'Microphone publication requires verified media encryption.',
      );
    }

    final audioPublications = localParticipant.audioTrackPublications;
    if (audioPublications.isEmpty) {
      await localParticipant.setMicrophoneEnabled(
        !muted,
        audioCaptureOptions: _audioCaptureOptions(),
      );
      _refreshSnapshotFromRoom(clearError: true);
      return;
    }

    for (final publication in audioPublications) {
      if (muted) {
        await publication.mute(stopOnMute: false);
      } else {
        await publication.unmute(stopOnMute: false);
      }
    }

    _refreshSnapshotFromRoom(clearError: true);
  }

  Future<void> setCameraEnabled(bool enabled) async {
    final room = _room;
    final localParticipant = room?.localParticipant;
    if (room == null || localParticipant == null) {
      return;
    }
    if (enabled &&
        !mediaPublicationAllowed(
          localE2eeReady: _localE2eeReady,
          e2eeFailed: _e2eeFailed,
        )) {
      throw StateError(
        'Camera publication requires verified media encryption.',
      );
    }

    await localParticipant.setCameraEnabled(
      enabled,
      cameraCaptureOptions: _cameraCaptureOptions(),
    );
    _refreshSnapshotFromRoom(clearError: true);
  }

  Future<bool> setScreenShareEnabled(
    bool enabled, {
    VoiceScreenShareTarget preferredTarget = VoiceScreenShareTarget.any,
    String? preferredSourceId,
  }) async {
    final room = _room;
    final localParticipant = room?.localParticipant;
    if (room == null || localParticipant == null) {
      return false;
    }
    if (enabled &&
        !mediaPublicationAllowed(
          localE2eeReady: _localE2eeReady,
          e2eeFailed: _e2eeFailed,
        )) {
      throw StateError(
        'Screen publication requires verified media encryption.',
      );
    }

    final existingScreenShare = localParticipant.getTrackPublicationBySource(
      livekit.TrackSource.screenShareVideo,
    );

    if (enabled &&
        existingScreenShare != null &&
        !existingScreenShare.muted &&
        localScreenShareTrack != null) {
      _refreshSnapshotFromRoom(clearError: true);
      return true;
    }

    if (!enabled) {
      _screenShareStartFuture = null;
      await _removeLocalScreenSharePublications(localParticipant);
      _refreshSnapshotFromRoom(clearError: true);
      return true;
    }

    final inFlightStart = _screenShareStartFuture;
    if (inFlightStart != null) {
      return inFlightStart;
    }

    final startFuture = _startScreenShare(
      localParticipant,
      preferredTarget: preferredTarget,
      preferredSourceId: preferredSourceId,
    );
    _screenShareStartFuture = startFuture;

    try {
      return await startFuture;
    } finally {
      if (identical(_screenShareStartFuture, startFuture)) {
        _screenShareStartFuture = null;
      }
    }
  }

  Future<bool> _startScreenShare(
    livekit.LocalParticipant localParticipant, {
    required VoiceScreenShareTarget preferredTarget,
    String? preferredSourceId,
  }) async {
    try {
      await _removeLocalScreenSharePublications(localParticipant);
      // The member's own preference, held to the deck's ceiling.
      final quality = _channelSettings.effectiveScreenShareQuality(
        YappaVideoPreferences.screenShareQuality,
      );
      final captureParameters = livekit.VideoParameters(
        dimensions: livekit.VideoDimensions(quality.width, quality.height),
        encoding: livekit.VideoEncoding(
          maxFramerate: quality.framesPerSecond,
          maxBitrate: quality.maxBitrate,
        ),
      );

      if (_requiresManualDesktopSourceSelection) {
        var sourceId = preferredSourceId?.trim();
        if (sourceId == null || sourceId.isEmpty) {
          final selectedSource = await _pickDesktopSource(preferredTarget);
          if (selectedSource == null) {
            _refreshSnapshotFromRoom(clearError: true);
            return false;
          }
          sourceId = selectedSource.id;
        }

        await _createAndPublishScreenShareTracks(
          localParticipant,
          livekit.ScreenShareCaptureOptions(
            sourceId: sourceId,
            maxFrameRate: quality.framesPerSecond.toDouble(),
            params: captureParameters,
            // Windows loopback capture is still unstable and can tear down the
            // entire display-capture request. Establish proven screen video
            // first; system audio remains enabled on the validated Linux path.
            captureScreenAudio:
                YappaVideoPreferences.screenShareAudioSupported &&
                YappaVideoPreferences.screenShareAudio,
          ),
        );
      } else if (_useManualNativePortalScreenShareTrack) {
        await _createAndPublishScreenShareTracks(
          localParticipant,
          livekit.ScreenShareCaptureOptions(
            sourceId: 'yappa-portal',
            maxFrameRate: quality.framesPerSecond.toDouble(),
            params: captureParameters,
            captureScreenAudio: YappaVideoPreferences.screenShareAudio,
          ),
        );
      } else {
        await _createAndPublishScreenShareTracks(
          localParticipant,
          livekit.ScreenShareCaptureOptions(
            maxFrameRate: quality.framesPerSecond.toDouble(),
            params: captureParameters,
            captureScreenAudio: YappaVideoPreferences.screenShareAudio,
          ),
        );
      }

      _refreshSnapshotFromRoom(clearError: true);
      return true;
    } catch (error) {
      await _clearManualScreenShareTrack();

      if (_looksLikeCaptureCancellation(error)) {
        _refreshSnapshotFromRoom(clearError: true);
        return false;
      }

      _updateSnapshot(
        _snapshot.copyWith(error: 'Could not start screen share: $error'),
      );
      rethrow;
    }
  }

  Future<void> _createAndPublishScreenShareTracks(
    livekit.LocalParticipant localParticipant,
    livekit.ScreenShareCaptureOptions captureOptions,
  ) async {
    final tracks = captureOptions.captureScreenAudio
        ? await livekit.LocalVideoTrack.createScreenShareTracksWithAudio(
            captureOptions,
          )
        : <livekit.LocalTrack>[
            await livekit.LocalVideoTrack.createScreenShareTrack(
              captureOptions,
            ),
          ];
    livekit.LocalVideoTrack? videoTrack;

    for (final track in tracks) {
      if (track is livekit.LocalVideoTrack) {
        videoTrack = track;
        _manualScreenShareTrack = track;
        await localParticipant.publishVideoTrack(
          track,
          publishOptions: livekit.VideoPublishOptions(
            screenShareEncoding: captureOptions.params.encoding,
            simulcast: true,
            degradationPreference: livekit.DegradationPreference.balanced,
          ),
        );
      } else if (track is livekit.LocalAudioTrack) {
        await localParticipant.publishAudioTrack(track);
      }
    }

    if (videoTrack == null) {
      throw Exception(
        'The screen capture backend did not create a video track.',
      );
    }

    await _waitForScreenShareFrames(videoTrack);
  }

  Future<void> _waitForScreenShareFrames(livekit.LocalVideoTrack track) async {
    final deadline = DateTime.now().add(const Duration(minutes: 2));

    while (DateTime.now().isBefore(deadline)) {
      if (!track.isActive) {
        throw Exception('Screen selection was cancelled.');
      }

      try {
        final stats = await track.getSenderStats();
        if (stats.any((item) => (item.framesSent ?? 0) > 0)) {
          debugPrint('[YappaScreenShare] WebRTC sender is delivering frames.');
          return;
        }
      } catch (_) {
        // The sender can briefly have no stats while LiveKit attaches it.
      }

      await Future<void>.delayed(const Duration(milliseconds: 150));
    }

    throw Exception(
      'Screen capture started, but no video frames were received.',
    );
  }

  bool get _isLinuxDesktop =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.linux;

  bool get _requiresManualDesktopSourceSelection {
    if (kIsWeb) {
      return false;
    }

    if (defaultTargetPlatform == TargetPlatform.windows ||
        defaultTargetPlatform == TargetPlatform.macOS) {
      return true;
    }

    if (defaultTargetPlatform == TargetPlatform.linux) {
      return !YappaVideoPreferences.isWaylandSession;
    }

    return false;
  }

  bool get _useManualNativePortalScreenShareTrack {
    if (kIsWeb) {
      return false;
    }

    return defaultTargetPlatform == TargetPlatform.linux &&
        YappaVideoPreferences.isWaylandSession;
  }

  List<SourceType> _desktopSourceTypesFor(
    VoiceScreenShareTarget preferredTarget,
  ) {
    if (_isLinuxDesktop && YappaVideoPreferences.isWaylandSession) {
      return const <SourceType>[SourceType.Screen];
    }

    return switch (preferredTarget) {
      VoiceScreenShareTarget.window => const <SourceType>[SourceType.Window],
      VoiceScreenShareTarget.screen => const <SourceType>[SourceType.Screen],
      VoiceScreenShareTarget.any => const <SourceType>[
        SourceType.Screen,
        SourceType.Window,
      ],
    };
  }

  Future<DesktopCapturerSource?> _pickDesktopSource(
    VoiceScreenShareTarget preferredTarget,
  ) async {
    final sources = await desktopCapturer.getSources(
      types: _desktopSourceTypesFor(preferredTarget),
    );

    if (sources.isEmpty) {
      return null;
    }

    return sources.first;
  }

  Future<void> _removeLocalScreenSharePublications(
    livekit.LocalParticipant localParticipant,
  ) async {
    _manualScreenShareStopInProgress = true;

    try {
      final screenVideoPublication = localParticipant
          .getTrackPublicationBySource(livekit.TrackSource.screenShareVideo);
      if (screenVideoPublication != null) {
        await localParticipant.removePublishedTrack(screenVideoPublication.sid);
      }

      final screenAudioPublication = localParticipant
          .getTrackPublicationBySource(livekit.TrackSource.screenShareAudio);
      if (screenAudioPublication != null) {
        await localParticipant.removePublishedTrack(screenAudioPublication.sid);
      }
    } finally {
      _manualScreenShareStopInProgress = false;
      await _clearManualScreenShareTrack();
    }
  }

  Future<void> _clearManualScreenShareTrack() async {
    final track = _manualScreenShareTrack;
    _manualScreenShareTrack = null;

    if (track != null) {
      try {
        await track.stop().timeout(const Duration(seconds: 4));
      } catch (_) {}

      try {
        await track.dispose().timeout(const Duration(seconds: 4));
      } catch (_) {}
    }

    if (_useManualNativePortalScreenShareTrack) {
      try {
        await YappaPortalCapture.stop().timeout(const Duration(seconds: 4));
      } catch (_) {}
    }
  }

  void _handleLocalTrackUnpublished(livekit.LocalTrackUnpublishedEvent event) {
    if (event.publication.source != livekit.TrackSource.screenShareVideo) {
      return;
    }

    debugPrint(
      '[YappaScreenShare] Local screen track unpublished '
      '(manualStop=$_manualScreenShareStopInProgress).',
    );
    if (!_manualScreenShareStopInProgress) {
      unawaited(_clearManualScreenShareTrack());
    }
    _refreshSnapshotFromRoom(clearError: true);
  }

  void _handleTrackE2eeState(livekit.TrackE2EEStateEvent event) {
    final room = _room;
    if (room == null) return;
    final identity = event.participant.identity;
    final isLocal = identity == room.localParticipant?.identity;
    switch (event.state) {
      case livekit.E2EEState.kOk:
      case livekit.E2EEState.kKeyRatcheted:
        if (!isLocal) {
          if (_undecryptableParticipantIds.remove(identity)) {
            ErrorLog.record(
              'Decrypting $identity works again (${event.state.name}).',
              null,
              context: 'call encryption',
            );
            _refreshSnapshotFromRoom();
            notifyListeners();
          }
          return;
        }
        // Only the first confirmation after joining opens the gate. A key
        // change is confirmed by installing it, because the native cryptor
        // reports its state only when that state changes.
        if (_gate.localFrameEncrypted()) {
          final pending = _pendingLocalE2eeReady;
          if (pending != null && !pending.isCompleted) pending.complete();
        }
        notifyListeners();
      case livekit.E2EEState.kNew:
        break;
      case livekit.E2EEState.kMissingKey:
      case livekit.E2EEState.kEncryptionFailed:
      case livekit.E2EEState.kDecryptionFailed:
      case livekit.E2EEState.kInternalError:
        if (!isLocal) {
          // Someone else's frames could not be decrypted. That says nothing
          // about what this device sends, so keep publishing and ask for
          // the room key to be installed for them again.
          final added = _undecryptableParticipantIds.add(identity);
          if (added) {
            // Their speaking ring still lights up (it comes from their own
            // voice detector, not the call audio), but nothing plays here:
            // say so, in the call and the log.
            ErrorLog.record(
              'Cannot decrypt $identity (${event.state.name}).',
              null,
              context: 'call encryption',
            );
            _refreshSnapshotFromRoom();
            notifyListeners();
          }
          onRemoteDecryptionFailure?.call(identity);
          return;
        }
        ErrorLog.record(
          'Stopped sending the microphone: this device\'s call encryption '
          'reported ${event.state.name}. It resumes with the next room key.',
          null,
          context: 'call encryption',
        );
        _gate.fail();
        final pending = _pendingLocalE2eeReady;
        if (pending != null && !pending.isCompleted) {
          pending.completeError(
            StateError('LiveKit frame encryption failed: ${event.state.name}'),
          );
        }
        unawaited(_stopPublishingForE2eeFailure());
        notifyListeners();
    }
  }

  Future<void> _stopPublishingForE2eeFailure() async {
    final participant = _room?.localParticipant;
    if (participant == null) return;
    try {
      await participant.setMicrophoneEnabled(false);
    } catch (_) {}
    try {
      await participant.setCameraEnabled(false);
    } catch (_) {}
    try {
      await _removeLocalScreenSharePublications(participant);
      await _clearManualScreenShareTrack();
    } catch (_) {}
  }

  bool _looksLikeCaptureCancellation(Object error) {
    final message = error.toString().toLowerCase();
    return message.contains('cancel') ||
        message.contains('denied') ||
        message.contains('dismissed') ||
        message.contains('notallowederror') ||
        message.contains('aborterror') ||
        message.contains('permission') ||
        message.contains('closed by user');
  }

  Future<void> setOutputMuted(bool muted) async {
    _outputMuted = muted;
    _applyOutputMuteBestEffort();
    _refreshSnapshotFromRoom(clearError: true);
  }

  double peerVolumeFor(String peerId) {
    final stored = _peerVolumes[peerId];
    if (stored == null) {
      return 1.0;
    }
    return stored.clamp(0.0, 1.5).toDouble();
  }

  Future<void> setPeerVolume(String peerId, double volume) async {
    final safeVolume = volume.clamp(0.0, 1.5).toDouble();
    if ((safeVolume - 1.0).abs() < 0.001) {
      _peerVolumes.remove(peerId);
    } else {
      _peerVolumes[peerId] = safeVolume;
    }
    _applyOutputMuteBestEffort();
  }

  /// People whose audio is never played here, whatever their volume: members
  /// a voice moderator has server muted.
  Future<void> setSilencedPeers(Set<String> peerIds) async {
    if (_silencedPeers.length == peerIds.length &&
        _silencedPeers.containsAll(peerIds)) {
      return;
    }
    _silencedPeers
      ..clear()
      ..addAll(peerIds);
    _applyOutputMuteBestEffort();
  }

  Future<void> replacePeerVolumes(Map<String, double> volumes) async {
    _peerVolumes
      ..clear()
      ..addEntries(
        volumes.entries.map(
          (entry) =>
              MapEntry(entry.key, entry.value.clamp(0.0, 1.5).toDouble()),
        ),
      );
    _peerVolumes.removeWhere((peerId, volume) => (volume - 1.0).abs() < 0.001);
    _applyOutputMuteBestEffort();
  }

  Future<void> setQualityPreset(VoiceTransportQualityPreset preset) async {
    if (_snapshot.qualityPreset == preset) return;

    _updateSnapshot(
      _snapshot.copyWith(qualityPreset: preset, clearError: true),
    );
  }

  /// Installs a room key for every participant.
  ///
  /// A real key ([quarantine] false) makes publishing allowed again. A
  /// quarantine key keeps frames encrypted under a key nobody else holds and
  /// keeps the publication gate shut until the next real key.
  Future<void> updateMediaEncryptionKey({
    required Uint8List key,
    required int keyIndex,
    required List<String> participantIds,
    bool quarantine = false,
  }) async {
    final provider = _e2eeKeyProvider;
    final room = _room;
    if (provider == null || room == null) return;
    if (key.length != 32 ||
        keyIndex < 0 ||
        keyIndex >= mediaKeyRingSize ||
        participantIds.isEmpty) {
      throw const FormatException('Invalid end-to-end media key update.');
    }
    try {
      for (final participantId in participantIds.toSet()) {
        await provider.setRawKey(
          Uint8List.fromList(key),
          participantId: participantId,
          keyIndex: keyIndex,
        );
        await room.e2eeManager?.setKeyIndex(
          keyIndex,
          participantIdentity: participantId,
        );
      }
    } catch (_) {
      _gate.fail();
      await _stopPublishingForE2eeFailure();
      notifyListeners();
      rethrow;
    }
    if (!identical(_room, room)) return;

    if (quarantine) {
      _gate.quarantineKeyInstalled();
    } else {
      final wasHeldBack = !_gate.allowed;
      _gate.realKeyInstalled();
      _undecryptableParticipantIds.clear();
      if (wasHeldBack && _gate.allowed) onPublicationAllowedAgain?.call();
    }
    notifyListeners();
  }

  Future<void> suspendMediaForKeyRotation({
    required int keyIndex,
    required List<String> participantIds,
  }) async {
    final random = Random.secure();
    final quarantineKey = Uint8List.fromList(
      List<int>.generate(32, (_) => random.nextInt(256)),
    );
    try {
      await updateMediaEncryptionKey(
        key: quarantineKey,
        keyIndex: keyIndex,
        participantIds: participantIds,
        quarantine: true,
      );
    } finally {
      quarantineKey.fillRange(0, quarantineKey.length, 0);
    }
  }

  Future<void> failMediaEncryption(Object error) async {
    _gate.fail();
    final pending = _pendingLocalE2eeReady;
    if (pending != null && !pending.isCompleted) {
      pending.completeError(StateError('End-to-end media encryption failed.'));
    }
    await _stopPublishingForE2eeFailure();
    _updateSnapshot(
      _snapshot.copyWith(
        microphoneReady: false,
        localTrackEnabled: false,
        error:
            'End-to-end media encryption failed: '
            '${error.toString().replaceFirst('FormatException: ', '')}',
      ),
    );
  }

  Future<void> refreshAudioPreferences() async {
    await YappaAudioPreferences.load();
    await _applyPreferredOutputDeviceBestEffort();
    _applyOutputMuteBestEffort();
    _refreshSnapshotFromRoom(clearError: true);
  }

  Future<RTCSessionDescription> createOfferForPeer(String peerId) async {
    throw UnsupportedError(
      'Yappa now uses LiveKit SFU transport, not manual peer offers.',
    );
  }

  Future<RTCSessionDescription> createAnswerForPeer(String peerId) async {
    throw UnsupportedError(
      'Yappa now uses LiveKit SFU transport, not manual peer answers.',
    );
  }

  Future<void> applyRemoteOffer({
    required String peerId,
    required RTCSessionDescription description,
  }) async {}

  Future<void> applyRemoteAnswer({
    required String peerId,
    required RTCSessionDescription description,
  }) async {}

  Future<void> addRemoteIceCandidate({
    required String peerId,
    required RTCIceCandidate candidate,
  }) async {}

  Future<void> removePeer(String peerId) async {
    _refreshSnapshotFromRoom(clearError: true);
  }

  void _handleRoomChanged() {
    _refreshSnapshotFromRoom();
  }

  void _refreshSnapshotFromRoom({bool clearError = false}) {
    final room = _room;
    if (room == null) {
      _updateSnapshot(
        _snapshot.copyWith(
          joined: false,
          joining: false,
          microphoneReady: false,
          localTrackEnabled: false,
          remoteAudioAttached: false,
          peers: const {},
          clearError: clearError,
        ),
      );
      return;
    }

    _applyOutputMuteBestEffort();

    final remotePeerStates = <String, VoiceTransportPeerState>{};
    for (final participant in room.remoteParticipants.values) {
      final peerId = _participantUserId(participant);
      final hasRemoteAudio = participant.audioTrackPublications.any(
        (publication) =>
            publication.subscribed &&
            !publication.muted &&
            publication.track != null,
      );

      final connected =
          participant.state == livekit.ParticipantState.active ||
          participant.state == livekit.ParticipantState.joined;

      remotePeerStates[peerId] = VoiceTransportPeerState(
        peerId: peerId,
        hasRemoteAudio: hasRemoteAudio,
        connected: connected,
        connectionState: participant.state.name,
        iceState: participant.connectionQuality.name,
        error: _undecryptableParticipantIds.contains(participant.identity)
            ? cannotDecryptPeerError
            : participant.connectionQuality == livekit.ConnectionQuality.lost
            ? 'Connection quality lost.'
            : null,
      );
    }

    final localParticipant = room.localParticipant;
    final localAudioPublications =
        localParticipant?.audioTrackPublications ?? const [];
    final microphoneReady = localAudioPublications.isNotEmpty;
    final localTrackEnabled = localAudioPublications.any(
      (publication) => !publication.muted && publication.track != null,
    );

    _updateSnapshot(
      _snapshot.copyWith(
        joining: room.connectionState == livekit.ConnectionState.connecting,
        joined: room.connectionState == livekit.ConnectionState.connected,
        microphoneReady: microphoneReady,
        localTrackEnabled: localTrackEnabled,
        remoteAudioAttached: remotePeerStates.values.any(
          (peer) => peer.hasRemoteAudio,
        ),
        peers: remotePeerStates,
        clearError: clearError,
      ),
    );
  }

  final Map<String, double> _peerGainNow = <String, double>{};
  Timer? _peerGainTimer;

  void _applyOutputMuteBestEffort({bool step = false}) {
    final room = _room;
    if (room == null) {
      _peerGainTimer?.cancel();
      _peerGainTimer = null;
      return;
    }

    var fading = false;
    final present = <String>{};
    for (final participant in room.remoteParticipants.values) {
      final peerId = _participantUserId(participant);
      present.add(peerId);
      final target = _outputMuted || _silencedPeers.contains(peerId)
          ? 0.0
          : peerVolumeFor(peerId);
      // Volume changes, mute and deafen fade over a moment instead of
      // jumping. Someone heard for the first time starts at their volume.
      final gain = PeerGainFade.step(_peerGainNow[peerId], target, step: step);
      _peerGainNow[peerId] = gain;
      if (gain != target) fading = true;

      try {
        (participant as dynamic).setVolume(gain);
      } catch (_) {}

      for (final publication in participant.audioTrackPublications) {
        final track = publication.track;
        if (track == null) continue;
        try {
          (track as dynamic).setVolume(gain);
        } catch (_) {}
      }
    }
    _peerGainNow.removeWhere((peerId, _) => !present.contains(peerId));
    if (fading) {
      _peerGainTimer ??= Timer.periodic(
        const Duration(milliseconds: PeerGainFade.stepMs),
        (_) => _applyOutputMuteBestEffort(step: true),
      );
    } else {
      _peerGainTimer?.cancel();
      _peerGainTimer = null;
    }
  }

  String _participantUserId(livekit.RemoteParticipant participant) {
    final metadata = participant.metadata;
    if (metadata != null && metadata.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(metadata);
        if (decoded is Map) {
          final userId = decoded['userId']?.toString().trim() ?? '';
          if (userId.isNotEmpty) {
            return userId;
          }
        }
      } catch (_) {}
    }
    return participant.identity;
  }

  Future<void> _applyPreferredOutputDeviceBestEffort() async {
    final room = _room;
    if (room == null) return;

    await YappaAudioPreferences.load();

    final preferredOutputDeviceId =
        YappaAudioPreferences.preferredOutputDeviceId;
    if (preferredOutputDeviceId == null ||
        preferredOutputDeviceId.trim().isEmpty) {
      return;
    }

    try {
      livekit.MediaDevice? selectedDevice;

      final outputs = await livekit.Hardware.instance.audioOutputs();
      for (final device in outputs) {
        if (device.deviceId == preferredOutputDeviceId) {
          selectedDevice = device;
          break;
        }
      }

      if (selectedDevice == null) {
        // The saved speaker or headset is not plugged in (or Windows gave it
        // a new id). Pointing calls at it anyway left them silent while
        // everything else still played, so stay on the system default.
        ErrorLog.record(
          'Saved audio output $preferredOutputDeviceId not found among '
          '${outputs.length} outputs; using the system default.',
          null,
          context: 'call audio output',
        );
        return;
      }
      await room.setAudioOutputDevice(selectedDevice);
    } catch (_) {}
  }

  Future<void> _teardownRoom() async {
    final inFlight = _teardownFuture;
    if (inFlight != null) {
      await inFlight;
      return;
    }

    final future = () async {
      final room = _room;
      _room = null;
      _e2eeKeyProvider = null;
      _gate.reset();
      _undecryptableParticipantIds.clear();
      _pendingLocalE2eeReady = null;
      _singSendDelays.clear();
      _peerGainNow.clear();
      _peerGainTimer?.cancel();
      _peerGainTimer = null;
      _singReceiveStats.clear();

      _roomEventsListener?.dispose();
      _roomEventsListener = null;

      if (room == null) {
        await _clearManualScreenShareTrack();
        return;
      }

      room.removeListener(_handleRoomChanged);

      // A stuck native teardown must not keep this device in the call or
      // block the next join.
      try {
        await room.disconnect().timeout(const Duration(seconds: 5));
      } catch (_) {}

      try {
        await room.dispose().timeout(const Duration(seconds: 5));
      } catch (_) {}

      await _clearManualScreenShareTrack();
    }();

    _teardownFuture = future;
    try {
      await future;
    } finally {
      _teardownFuture = null;
    }
  }

  void _updateSnapshot(VoiceTransportSnapshot next) {
    _snapshot = next;
    notifyListeners();
  }

  @override
  void dispose() {
    _peerGainTimer?.cancel();
    unawaited(leaveVoiceChannel());
    super.dispose();
  }
}
