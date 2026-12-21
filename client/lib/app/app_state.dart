import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:livekit_client/livekit_client.dart' as livekit;
import 'package:shared_preferences/shared_preferences.dart';

import '../data/call_connection_stats.dart';
import '../data/api_client.dart';
import '../data/attachment_links.dart';
import '../data/audio_preferences.dart';
import '../data/stored_avatar_cache.dart';
import '../data/coalescing_runner.dart';
import '../data/decrypted_attachment_cache.dart';
import '../data/error_log.dart';
import '../data/mic_send_plan.dart';
import '../data/noise_suppression_controller.dart';
import '../data/agents_controller.dart';
import '../data/dj_controller.dart';
import '../data/tts_controller.dart';
import '../data/watch_controller.dart';
import '../data/encrypted_attachment_failure.dart';
import '../data/history_recovery_identity.dart';
import '../data/history_recovery_channel_controller.dart';
import '../data/history_recovery_key_service.dart';
import '../data/history_recovery_outbox.dart';
import '../data/mic_input_service.dart';
import '../data/media_device_identity_service.dart';
import '../data/media_e2ee_coordinator.dart';
import '../data/mls_attachment_coordinator.dart';
import '../data/mls_channel_runtime.dart';
import '../data/mls_delivery_models.dart';
import '../data/mls_send_coordinator.dart';
import '../data/presence_notifications_controller.dart';
import '../data/realtime_client.dart';
import '../data/secret_storage.dart';
import '../data/sing_along.dart';
import '../data/voice_transport_service.dart';
import '../data/yuid_identity_service.dart';
import '../data/video_preferences.dart';
import '../models/backend_update_model.dart';
import '../models/ban_model.dart';
import '../models/calendar_model.dart';
import '../models/file_library_model.dart';
import '../models/channel_layout_model.dart';
import '../models/channel_model.dart';
import '../models/voice_channel_settings.dart';
import '../models/member_model.dart';
import '../models/link_preview_model.dart';
import '../models/message_model.dart';
import '../models/server_model.dart';
import '../models/server_permissions.dart';
import '../models/voice_models.dart';
import '../features/chat/history_recovery_notice.dart';
import '../features/chat/slash_commands.dart';
import '../data/window_chrome.dart';
import '../shared/network_asset_scope.dart';
import '../shared/window_activity.dart';

class AppState extends ChangeNotifier {
  static const _serversKey = 'yappa_servers';
  static const _channelsKey = 'yappa_channels';
  static const _membersKey = 'yappa_members';
  static const _messagesKey = 'yappa_messages';
  static const _messageForwardCursorsKey = 'yappa_message_forward_cursors_v1';
  static const _messageBackwardCursorsKey = 'yappa_message_backward_cursors_v1';
  static const _messageNewerCursorsKey = 'yappa_message_newer_cursors_v1';
  static const _tokensKey = 'yappa_tokens';
  static const _secureTokensKey = 'yappa.session_tokens.v1';
  static const _rememberedUsersKey = 'yappa_authenticated_users';
  static const _activeServerIdKey = 'yappa_active_server_id';
  static const _currentUsernameKey = 'yappa_current_username';
  static const _selectedServerIdKey = 'yappa_selected_server_id';
  static const _selectedChannelIdKey = 'yappa_selected_channel_id';
  static const _selectedAppKey = 'yappa_selected_app';
  static const _localProfilesKey = 'yappa_local_profiles';
  static const _globalYuidKey = 'yappa_global_yuid';
  static const _voiceMemberVolumesKey = 'yappa_voice_member_volumes';
  static const _channelLayoutsKey = 'yappa_channel_layouts';
  static const int _persistedMessagesPerChannel = 200;
  // The message viewport measures this bounded page exactly so mixed-height
  // previews do not make the scrollbar resize while it is being used.
  static const int _activeMessagesPerChannel = 200;

  final ApiClient _api = ApiClient();

  /// The selected server's DJ room and this device's player for it.
  late final DjController dj = DjController(api: _api)
    ..addListener(_handleDjChanged);
  bool _djVisible = false;

  /// Keeps DJ music and voice together while in a call (sing_along.dart).
  late final SingAlongCoordinator _singAlong = SingAlongCoordinator(
    voice: _voiceTransport,
    apply: dj.setVoiceSync,
    // Always on and never hand-tuned: the owner wants the timing worked out
    // from the call's own measurements, with no switch or slider.
    fineTuneMs: () => 0,
    followSinger: () => true,
    duck: (level) => dj.setDuck('voice', level),
    duckLevel: () =>
        YappaAudioPreferences.duckForVoice ||
            YappaAudioPreferences.duckForOwnVoice
        ? YappaAudioPreferences.duckLevel
        : null,
    duckForOthers: () => YappaAudioPreferences.duckForVoice,
    duckForOwnVoice: () => YappaAudioPreferences.duckForOwnVoice,
    localTalking: () => _micInput.voiceDetected && !selectedMicMuted,
    localSinging: YappaNoiseSuppressionController.setSinging,
  );

  /// Who the DJ music is lined up to right now (this account's own id when
  /// it is the one singing), or null.
  String? get singAlongSingerId => _singAlong.singerId;

  void _syncSingAlong() =>
      _singAlong.setActive(_voiceTransport.joined && dj.audible);

  /// The selected server's text to speech and this device's speech player.
  late final TtsController tts = TtsController(
    api: _api,
    currentVoiceChannelId: () => currentVoiceChannelIdForSelectedServer,
    onPlayingChanged: (playing) => dj.setSpeechPlaying('tts', playing),
    // A person's volume (right-click them in a call) applies to their TTS.
    personVolume: voiceMemberVolumeFor,
  )..addListener(_handleTtsChanged);
  bool _voicesVisible = false;

  /// The selected server's Agents area: invited AI agents and their rooms.
  late final AgentsController agents = AgentsController(api: _api)
    ..addListener(_handleAgentsChanged);
  bool _agentsVisible = false;

  /// Member status, automatic Away and desktop notifications for every
  /// signed-in server (presence_notifications_controller.dart).
  late final PresenceNotificationsController presenceNotifications =
      PresenceNotificationsController(api: _api)..addListener(notifyListeners);
  bool _backgroundSyncScheduled = false;

  void _scheduleBackgroundConnectionSync() {
    if (_backgroundSyncScheduled) return;
    _backgroundSyncScheduled = true;
    scheduleMicrotask(() {
      _backgroundSyncScheduled = false;
      presenceNotifications.syncBackgroundConnections();
    });
  }

  void _attachPresenceNotifications() {
    presenceNotifications.attachHost(
      PresenceNotificationsHost(
        signedInServers: () => [
          for (final server in _servers)
            if (_tokensByServerId[server.id] case final token?)
              (server: server, token: token),
        ],
        activeServerId: () => _activeServerId,
        myUserId: (serverId) => _userIdByServerId[serverId],
        channelInView: (serverId, channelId) =>
            _selectedApp == null &&
            _activeServerId == serverId &&
            selectedServerId == serverId &&
            selectedChannelId == channelId &&
            (WindowChrome.state.value?.active ?? WindowActivity.inFront.value),
        channel: (serverId, channelId) {
          final channel = _channelById(channelId);
          return channel?.serverId == serverId ? channel : null;
        },
        useLanRoute: (server) => _api.hasLanRoute(server.address),
        openChannel: (serverId, channelId) =>
            unawaited(_openChannelFromNotification(serverId, channelId)),
      ),
    );
    unawaited(presenceNotifications.load());
  }

  Future<void> _openChannelFromNotification(
    String serverId,
    String channelId,
  ) async {
    unawaited(WindowChrome.activate());
    try {
      if (selectedServerId != serverId) {
        await selectServer(serverId);
      }
      await selectChannel(channelId);
    } catch (_) {}
  }

  /// The selected server's Watch room: YouTube videos watched in sync.
  late final WatchController watch = WatchController(api: _api)
    ..addListener(_handleWatchChanged);
  bool _watchVisible = false;
  bool _watchAudible = false;
  bool _watchJoined = false;
  bool _djListening = true;

  // The sidebar only needs rebuilding when the Watch app appears or
  // disappears; the Watch view and its sidebar row listen to [watch]
  // themselves. The DJ's music makes way while a video plays here.
  void _handleWatchChanged() {
    // Only one of the two plays here: tuning in to Watch turns the DJ's
    // music off, and turning the music on leaves Watch.
    final joined = watch.joined;
    if (joined != _watchJoined) {
      _watchJoined = joined;
      if (joined && dj.listeningEnabled) {
        unawaited(dj.setListeningEnabled(false));
      }
    }
    final audible = watch.audible;
    if (audible != _watchAudible) {
      _watchAudible = audible;
      dj.setDuck('watch', audible ? 0 : null);
    }
    final visible = watch.info.canView;
    if (visible == _watchVisible) return;
    _watchVisible = visible;
    notifyListeners();
  }

  // The sidebar only needs rebuilding when the Agents app appears or
  // disappears; the Agents view listens to [agents] itself.
  void _handleAgentsChanged() {
    final visible = agents.overview.canView && agents.overview.enabled;
    if (visible == _agentsVisible) return;
    _agentsVisible = visible;
    notifyListeners();
  }

  // The sidebar only needs rebuilding when the Voices app appears or
  // disappears; the TTS widgets listen to [tts] themselves.
  void _handleTtsChanged() {
    final visible = tts.info.custom.active;
    if (visible == _voicesVisible) return;
    _voicesVisible = visible;
    notifyListeners();
  }

  final SecretStorage _secretStorage;
  late final YuidIdentityService _yuidIdentity = YuidIdentityService(
    secretStorage: _secretStorage,
  );
  late final MediaDeviceIdentityService _mediaDeviceIdentity =
      MediaDeviceIdentityService(secretStorage: _secretStorage);
  late final HistoryRecoveryIdentityService _historyRecoveryIdentity =
      HistoryRecoveryIdentityService(secretStorage: _secretStorage);
  final MicInputService _micInput = MicInputService();
  final VoiceTransportService _voiceTransport = VoiceTransportService();
  late final MediaE2eeCoordinator _mediaE2ee;

  final Map<String, Future<LinkPreview?>> _linkPreviewCache = {};
  final AttachmentBytesCache _attachmentBytes = AttachmentBytesCache();
  final Map<String, Future<bool>> _attachmentRenewalByChannel = {};
  final Map<String, DateTime> _attachmentRenewedAtByChannel = {};
  final Set<String> _refreshedMessageChannelIds = {};
  final Map<String, String> _olderMessageCursorByChannel = {};
  final Map<String, String> _forwardMessageCursorByChannel = {};
  final Map<String, String> _newerMessageCursorByChannel = {};
  final Map<String, bool> _hasOlderMessagesByChannel = {};
  final Set<String> _loadingNewerMessageChannelIds = {};
  final Set<String> _loadingOlderMessageChannelIds = {};
  final Set<String> _rotatedSessionServerIds = {};
  final Set<String> _registeredMediaDeviceServerIds = {};
  final Set<String> _registeredHistoryRecoveryServerIds = {};
  final Map<String, MlsServerRuntime> _mlsRuntimesByServerId = {};
  final Map<String, Future<MlsServerRuntime>> _mlsRuntimeFuturesByServerId = {};
  final Map<String, MlsChannelRuntime> _mlsChannelsByChannelId = {};
  final Map<String, MlsChannelStartup> _mlsStartupByChannelId = {};
  final CoalescingRunner<String> _mlsChannelSync = CoalescingRunner();
  final Set<String> _prewarmingServerIds = {};

  /// Messages this device wrote that the server has not confirmed yet. They
  /// are shown straight away and never persisted with the channel history.
  final Map<String, List<_OutgoingMessage>> _outgoingByChannelId = {};

  /// One send at a time per server, in the order they were written.
  final Map<String, Future<void>> _sendQueueByServerId = {};
  int _localMessageCounter = 0;
  final Map<String, HistoryRecoveryChannelController>
  _historyRecoveryByChannelId = {};

  final List<ChatServer> _servers;
  final List<ChatChannel> _channels;
  final Map<String, List<Member>> _membersByServer;
  final Map<String, List<ChatMessage>> _messagesByChannel;
  final Map<String, String> _tokensByServerId;
  final Map<String, String> _rememberedUsersByServer;
  final Map<String, ServerPermissions> _permissionsByServerId;
  final Map<String, ServerSettings> _serverSettingsByServerId;
  final Map<String, String> _userIdByServerId;
  final Map<String, List<VoiceDeckState>> _voiceDeckStatesByServerId;
  final Map<String, VoicePresenceState> _localVoiceStateByServerId;
  final Map<String, bool> _audioMuteAutoMutedMicByServerId = {};
  final Map<String, String> _localDisplayNamesByAccount = {};
  final Map<String, String> _localAvatarSourcesByAccount = {};
  final StoredAvatarCache _storedAvatars = StoredAvatarCache();
  final Map<String, Map<String, double>> _voiceMemberVolumesByServerId = {};
  final Map<String, ({bool micMuted, bool audioMuted})>
  _voiceChoicesBeforeModerationByServerId = {};
  String? _voiceModerationNotice;
  Timer? _voiceMemberVolumePersistTimer;

  /// Categories and app placement per server. A server missing here, or
  /// mapped to null, has no categories (an older backend).
  final Map<String, ChannelLayout?> _channelLayoutByServerId = {};

  /// The server app open in the main area instead of a channel, as
  /// (serverId, appId). Selecting a channel closes it.
  ({String serverId, String appId})? _selectedApp;

  RealtimeClient? _realtime;
  Timer? _voiceActivityReleaseTimer;
  final bool _voiceActivityEnabled = true;
  bool _voiceActivityPttOverride = false;
  MicSendPlan? _lastAppliedMicSendPlan;
  bool _voiceTransportMuteSyncRunning = false;
  bool _voiceTransportMuteSyncQueued = false;
  int _voiceJoinGeneration = 0;
  Future<void> _voiceAbortFuture = Future<void>.value();
  _VoiceRejoinIntent? _voiceRejoinIntent;
  bool _voiceRejoinRunning = false;
  ServerCalendar _calendar = ServerCalendar.unavailable;
  String? _calendarServerId;
  int _calendarRevision = 0;
  ServerFileLibrary _fileLibrary = ServerFileLibrary.unavailable;
  String? _fileLibraryServerId;
  int _filesRevision = 0;
  final Set<String> _voiceOfferInFlightPeerIds = {};

  static const Duration _voiceActivityReleaseDelay = Duration(
    milliseconds: 420,
  );

  String? _currentUsername;
  String? _activeServerId;
  String? _selectedServerId;
  String? _unreachableServerId;
  DateTime? _lastSessionCheckAt;
  Timer? _sessionRetryTimer;
  int _sessionRetryCount = 0;
  String? _lastRecordedRestoreError;
  String? _mediaE2eeFailureReason;
  Timer? _remoteDecryptRetryTimer;
  int _remoteDecryptRetryCount = 0;
  static const int _maxRemoteDecryptRetries = 30;
  String? _selectedChannelId;
  String? _lastError;
  bool _isBusy = false;
  String? _globalYuid;
  bool _screenShareSelectionPending = false;
  bool _screenShareToggleInProgress = false;
  bool _screenShareTransportSyncInFlight = false;

  AppState._({
    required List<ChatServer> servers,
    required List<ChatChannel> channels,
    required Map<String, List<Member>> membersByServer,
    required Map<String, List<ChatMessage>> messagesByChannel,
    required Map<String, String> tokensByServerId,
    required Map<String, String> rememberedUsersByServer,
    required Map<String, ServerPermissions> permissionsByServerId,
    required Map<String, ServerSettings> serverSettingsByServerId,
    required Map<String, String> userIdByServerId,
    required Map<String, List<VoiceDeckState>> voiceDeckStatesByServerId,
    required Map<String, VoicePresenceState> localVoiceStateByServerId,
    required SecretStorage secretStorage,
    String? activeServerId,
    String? currentUsername,
    String? selectedServerId,
    String? selectedChannelId,
  }) : _servers = servers,
       _channels = channels,
       _membersByServer = membersByServer,
       _messagesByChannel = messagesByChannel,
       _tokensByServerId = tokensByServerId,
       _rememberedUsersByServer = rememberedUsersByServer,
       _permissionsByServerId = permissionsByServerId,
       _serverSettingsByServerId = serverSettingsByServerId,
       _userIdByServerId = userIdByServerId,
       _voiceDeckStatesByServerId = voiceDeckStatesByServerId,
       _localVoiceStateByServerId = localVoiceStateByServerId,
       _secretStorage = secretStorage,
       _activeServerId = activeServerId,
       _currentUsername = currentUsername,
       _selectedServerId = selectedServerId,
       _selectedChannelId = selectedChannelId {
    _micInput.addListener(_handleMicInputChanged);
    _micInput.meter.addListener(_syncVoiceActivityFromMic);
    _voiceTransport.addListener(_handleVoiceTransportChanged);
    _voiceTransport.onLocalIceCandidate = _handleLocalVoiceIceCandidate;
    _mediaE2ee = MediaE2eeCoordinator(
      deviceIdentity: _mediaDeviceIdentity,
      yuidIdentity: _yuidIdentity,
      sendEnvelope: (envelope) async {
        final realtime = _realtime;
        if (realtime == null) {
          throw StateError('Realtime connection is not active.');
        }
        await realtime.sendMediaKeyEnvelope(envelope);
      },
      onKeyChanged: (key, participantDeviceIds) {
        return _voiceTransport.updateMediaEncryptionKey(
          key: key.bytes,
          keyIndex: key.keyIndex,
          participantIds: participantDeviceIds,
        );
      },
      onKeyUnavailable: (keyIndex, participantDeviceIds) {
        return _voiceTransport.suspendMediaForKeyRotation(
          keyIndex: keyIndex,
          participantIds: participantDeviceIds,
        );
      },
      onError: (error) {
        unawaited(_voiceTransport.failMediaEncryption(error));
        final reason = error
            .toString()
            .replaceFirst('FormatException: ', '')
            .replaceFirst('Bad state: ', '');
        _mediaE2eeFailureReason = reason;
        _lastError = 'End-to-end media encryption failed: $reason';
        notifyListeners();
      },
      onStatusChanged: (status) {
        if (status != MediaE2eeStatus.failed) {
          // A new attempt or a new key: earlier decrypt retries no longer
          // apply, and neither does the last failure's reason.
          _remoteDecryptRetryTimer?.cancel();
          _remoteDecryptRetryCount = 0;
          if (status != MediaE2eeStatus.idle) _mediaE2eeFailureReason = null;
        }
        notifyListeners();
      },
      freshKeyForEveryJoin: (channelId) =>
          _channelById(channelId)?.enhancedEncryption ?? false,
    );
    _voiceTransport.onRemoteDecryptionFailure = _handleRemoteDecryptionFailure;
    _voiceTransport.onPublicationAllowedAgain = () =>
        _scheduleTransportMuteSync(force: true);
  }

  /// Another participant's media stopped decrypting, usually because a key
  /// change reached the two devices at slightly different moments. Install
  /// the room key for everyone again, with growing gaps, for as long as
  /// someone still cannot be decrypted: the native cryptor reports a state
  /// only when it changes, so a failed attempt brings no new event.
  void _handleRemoteDecryptionFailure(String participantId) {
    if (_remoteDecryptRetryTimer?.isActive == true) return;
    final delay = Duration(
      milliseconds:
          400 *
          (1 << (_remoteDecryptRetryCount < 5 ? _remoteDecryptRetryCount : 5)),
    );
    _remoteDecryptRetryCount += 1;
    _remoteDecryptRetryTimer = Timer(delay, () {
      if (_voiceTransport.undecryptableParticipantIds.isEmpty) return;
      _mediaE2ee.reinstallCurrentKey();
      if (_remoteDecryptRetryCount >= _maxRemoteDecryptRetries) return;
      _handleRemoteDecryptionFailure(participantId);
    });
  }

  factory AppState.empty({
    SecretStorage secretStorage = const OsSecretStorage(),
  }) {
    return AppState._(
      servers: [],
      channels: [],
      membersByServer: {},
      messagesByChannel: {},
      tokensByServerId: {},
      rememberedUsersByServer: {},
      permissionsByServerId: {},
      serverSettingsByServerId: {},
      userIdByServerId: {},
      voiceDeckStatesByServerId: {},
      localVoiceStateByServerId: {},
      secretStorage: secretStorage,
    );
  }

  static Future<AppState> load() async {
    final prefs = await SharedPreferences.getInstance();
    await YappaAudioPreferences.load();
    await YappaVideoPreferences.load();

    final state = AppState.empty();
    state._attachPresenceNotifications();
    state._restoreFromPrefs(prefs);
    await state._restoreSecrets(prefs);
    final identity = await state._yuidIdentity.getOrCreateIdentity();
    await state._mediaDeviceIdentity.getOrCreateIdentity();
    state._globalYuid = identity.yuid;
    // Persist load-time schema/address normalization before any connection
    // attempt so retired transport names are not retained or retried.
    await state._persist();

    final activeServerId = state._activeServerId;
    if (activeServerId != null &&
        state._tokensByServerId.containsKey(activeServerId)) {
      try {
        await state._restoreSession(
          activeServerId,
          reconnectRealtime: true,
          notify: false,
        );
      } catch (error) {
        state._handleSessionRestoreFailure(activeServerId, error);
        await state._persist();
      }
    }

    return state;
  }

  bool get hasActiveSession =>
      _activeServerId != null &&
      _currentUsername != null &&
      _serverById(_activeServerId!) != null;

  /// Why call encryption last failed on this device, for the person to read
  /// or pass on. Null while it is working.
  String? get mediaE2eeFailureReason =>
      mediaE2eeStatus == MediaE2eeStatus.failed
      ? (_mediaE2eeFailureReason ?? _voiceTransport.error)
      : null;

  MediaE2eeStatus get mediaE2eeStatus {
    final coordinated = _mediaE2ee.status;
    if (coordinated == MediaE2eeStatus.failed ||
        coordinated == MediaE2eeStatus.idle) {
      return coordinated;
    }
    if (_voiceTransport.e2eeFailed) {
      return MediaE2eeStatus.failed;
    }
    return coordinated == MediaE2eeStatus.encrypted &&
            _voiceTransport.localE2eeReady
        ? MediaE2eeStatus.encrypted
        : MediaE2eeStatus.establishing;
  }

  bool get isBusy => _isBusy;
  String? get lastError => _lastError;

  /// Downloads a picture. A profile picture stored on a server arrives as a
  /// path on that server (`/uploads/<server>/avatars/<name>`): it is fetched
  /// from the server it belongs to, and only once, because the name never
  /// points at a different picture.
  Future<Uint8List> downloadNetworkAsset(String url) {
    final resolved = resolveServerAssetUrl(url);
    if (AttachmentLinks.attachmentIdOf(resolved) != null) {
      return _downloadChatAttachment(resolved);
    }
    return _storedAvatars.load(
      resolved,
      () => _api.downloadNetworkAsset(resolved),
    );
  }

  /// Downloads a picture or file from a plain chat. Its link is signed and
  /// expires (see [AttachmentLinks]); when the server turns it away, the
  /// channel's links are renewed and the fresh one is tried once.
  Future<Uint8List> _downloadChatAttachment(String url) async {
    final uri = Uri.parse(url);
    final attachmentId = AttachmentLinks.attachmentIdOf(url)!;
    final key = '${uri.origin}#$attachmentId';
    final kept = _attachmentBytes.get(key);
    if (kept != null) return kept;

    Future<Uint8List> fetch(String link) async {
      final bytes = await _api.downloadNetworkAsset(link);
      _attachmentBytes.put(key, bytes);
      return bytes;
    }

    try {
      return await fetch(url);
    } on ApiException catch (error) {
      if (error.statusCode != 403) rethrow;
      final channelId = _channelIdHoldingAttachment(uri.origin, attachmentId);
      if (channelId == null) rethrow;
      var current = _currentAttachmentUrl(channelId, attachmentId);
      if (current == null || current == url) {
        await _renewAttachmentLinks(channelId);
        current = _currentAttachmentUrl(channelId, attachmentId);
      }
      if (current == null || current == url) rethrow;
      return fetch(current);
    }
  }

  String? _channelIdHoldingAttachment(String origin, String attachmentId) {
    for (final entry in _messagesByChannel.entries) {
      for (final message in entry.value) {
        for (final attachment in message.attachments) {
          if (AttachmentLinks.attachmentIdOf(attachment.url) == attachmentId &&
              Uri.tryParse(attachment.url)?.origin == origin) {
            return entry.key;
          }
        }
      }
    }
    return null;
  }

  String? _currentAttachmentUrl(String channelId, String attachmentId) {
    for (final message in _messagesByChannel[channelId] ?? const []) {
      for (final attachment in message.attachments) {
        if (AttachmentLinks.attachmentIdOf(attachment.url) == attachmentId) {
          return attachment.url;
        }
      }
    }
    return null;
  }

  /// Renews links that have expired or are about to, without waiting.
  void _renewAttachmentLinksIfExpiring(String channelId) {
    final messages = _messagesByChannel[channelId];
    if (messages == null || !AttachmentLinks.anyExpiring(messages)) return;
    unawaited(_renewAttachmentLinks(channelId));
  }

  /// Fetches fresh signed links for every attachment kept for [channelId].
  /// One renewal runs per channel at a time, and not again within 20
  /// seconds, so a picture the server refuses for another reason cannot
  /// loop. Returns whether any link changed.
  Future<bool> _renewAttachmentLinks(String channelId) {
    final running = _attachmentRenewalByChannel[channelId];
    if (running != null) return running;
    final last = _attachmentRenewedAtByChannel[channelId];
    if (last != null &&
        DateTime.now().difference(last) < const Duration(seconds: 20)) {
      return Future.value(false);
    }
    final future = _runAttachmentLinkRenewal(channelId)
        .catchError((Object _) => false)
        .whenComplete(() {
          _attachmentRenewalByChannel.remove(channelId);
          _attachmentRenewedAtByChannel[channelId] = DateTime.now();
        });
    _attachmentRenewalByChannel[channelId] = future;
    return future;
  }

  Future<bool> _runAttachmentLinkRenewal(String channelId) async {
    final channel = _channelById(channelId);
    if (channel == null || !channel.allowsPlaintextMessaging) return false;
    final server = _serverById(channel.serverId);
    final token = _tokensByServerId[channel.serverId];
    final cached = _messagesByChannel[channelId];
    if (server == null || token == null || cached == null) return false;
    final fresh = await fetchFreshAttachments(
      cached: List<ChatMessage>.from(cached),
      fetchPage: ({String? cursor, required int limit}) => _api.fetchMessages(
        baseUrl: server.address,
        token: token,
        channelId: channelId,
        cursor: cursor,
        limit: limit,
      ),
      createCursor: ({required String messageId, required String direction}) =>
          _api.createMessageHistoryCursor(
            baseUrl: server.address,
            token: token,
            channelId: channelId,
            messageId: messageId,
            direction: direction,
          ),
    );
    if (fresh.isEmpty) return false;
    final live = _messagesByChannel[channelId];
    if (live == null) return false;
    var changed = false;
    for (var i = 0; i < live.length; i++) {
      final attachments = fresh[live[i].id];
      if (attachments == null) continue;
      live[i] = live[i].copyWith(attachments: attachments);
      changed = true;
    }
    if (changed) {
      notifyListeners();
      unawaited(_persist());
    }
    return changed;
  }

  /// Turns a server-relative asset path into a full address.
  String resolveServerAssetUrl(String url) {
    final trimmed = url.trim();
    if (!trimmed.startsWith('/')) return trimmed;
    final owner =
        _serverById(StoredAvatarCache.storedServerId(trimmed)) ??
        _serverById(selectedServerId);
    final address = owner?.address ?? '';
    if (address.isEmpty) return trimmed;
    return '${_api.normalizeBaseUrl(address)}$trimmed';
  }

  bool get isSelectedServerUnreachable =>
      selectedServerId.isNotEmpty && _unreachableServerId == selectedServerId;
  String get currentUsername => _currentUsername ?? 'Offline';

  String get currentDisplayName {
    final member = currentUserMemberForSelectedServer;
    if (member != null && member.name.trim().isNotEmpty) {
      return member.name;
    }
    return _currentUsername ?? 'Offline';
  }

  String get currentYuid => _globalYuid ?? 'YUID unavailable';

  MicInputSnapshot get micInputSnapshot => _micInput.snapshot;
  bool get micPermissionGranted => _micInput.hasPermission;
  bool get micCaptureActive => _micInput.isCapturing;

  /// Fires for every microphone reading, many times a second while the
  /// microphone is on. [micInputLevel], [micInputPeak] and
  /// [micInputThreshold] change without this app state notifying, so that a
  /// call does not rebuild the whole window for each reading; a level meter
  /// listens here instead.
  Listenable get micInputMeter => _micInput.meter;
  double get micInputLevel => _micInput.level;
  double get micInputPeak => _micInput.peak;
  double get micInputThreshold => _micInput.threshold;
  bool get micVoiceDetected => _micInput.voiceDetected;
  String? get micInputError => _micInput.error;

  VoiceTransportSnapshot get voiceTransportSnapshot => _voiceTransport.snapshot;
  bool get voiceTransportInitialized => _voiceTransport.snapshot.initialized;
  bool get voiceTransportJoined => _voiceTransport.snapshot.joined;
  bool get voiceTransportJoining => _voiceTransport.snapshot.joining;
  bool get voiceTransportMicrophoneReady =>
      _voiceTransport.snapshot.microphoneReady;
  bool get voiceTransportRemoteAudioAttached =>
      _voiceTransport.snapshot.remoteAudioAttached;
  String? get voiceTransportError => _voiceTransport.snapshot.error;
  Map<String, VoiceTransportPeerState> get voiceTransportPeers =>
      _voiceTransport.snapshot.peers;

  livekit.VideoTrack? get localCameraTrack => _voiceTransport.localCameraTrack;
  livekit.VideoTrack? get localScreenShareTrack {
    if (_screenShareSelectionPending ||
        !selectedLocalVoiceState.screenShareEnabled) {
      return null;
    }
    return _voiceTransport.localScreenShareTrack;
  }

  Map<String, livekit.VideoTrack> get remoteCameraTracks =>
      _voiceTransport.remoteCameraTracks;
  Map<String, livekit.VideoTrack> get remoteScreenShareTracks =>
      _voiceTransport.remoteScreenShareTracks;

  bool get voiceActivityEnabled => _voiceActivityEnabled;
  YappaVoiceInputMode get voiceInputMode =>
      YappaAudioPreferences.voiceInputMode;
  String? get preferredOutputDeviceId =>
      YappaAudioPreferences.preferredOutputDeviceId;

  ServerPermissions permissionsForServer(String serverId) =>
      _permissionsByServerId[serverId] ?? const ServerPermissions();

  bool get canManageSelectedServer =>
      permissionsForServer(selectedServerId).canOpenAdminPanel;

  bool get isSelectedServerOwner =>
      permissionsForServer(selectedServerId).isOwner;

  /// What this account may do on the selected server.
  ServerPermissions get selectedServerPermissions =>
      permissionsForServer(selectedServerId);

  /// The selected server's calendar as this account may see it.
  ServerCalendar get selectedServerCalendar =>
      _calendarServerId != null && _calendarServerId == selectedServerId
      ? _calendar
      : ServerCalendar.unavailable;

  /// The selected server's shared files as this account may see them.
  ServerFileLibrary get selectedServerFileLibrary =>
      _fileLibraryServerId != null && _fileLibraryServerId == selectedServerId
      ? _fileLibrary
      : ServerFileLibrary.unavailable;

  /// Changes whenever the server reports a shared file change, so an open
  /// file browser knows to reload its folder.
  int get filesRevision => _filesRevision;

  ({ChatServer server, String token}) _selectedFilesContext() {
    final server = _serverById(selectedServerId);
    final token = _tokensByServerId[selectedServerId];
    if (server == null || token == null) {
      throw Exception('Sign in to this server to use its shared files.');
    }
    return (server: server, token: token);
  }

  Never _rethrowFilesError(Object error) {
    if (error is ApiException) {
      if (error.statusCode == 404 && error.code == null) {
        throw Exception(
          'This server needs a Yappa backend update before it can share files.',
        );
      }
      throw Exception(error.message);
    }
    throw Exception('Could not reach this server\'s shared files.');
  }

  /// Reloads what this account may do with the selected server's shared
  /// files. Servers without shared files report them as unavailable.
  Future<void> refreshSelectedServerFileLibrary() async {
    final serverId = selectedServerId;
    final server = _serverById(serverId);
    final token = _tokensByServerId[serverId];
    if (server == null || token == null) return;
    ServerFileLibrary next;
    try {
      next = await _api.fetchFileLibrary(baseUrl: server.address, token: token);
    } catch (_) {
      if (_fileLibraryServerId == serverId) return;
      next = ServerFileLibrary.unavailable;
    }
    _fileLibrary = next;
    _fileLibraryServerId = serverId;
    notifyListeners();
  }

  Future<ServerFileLibrary> updateSelectedFileLibrarySettings(
    Map<String, dynamic> patch,
  ) async {
    final context = _selectedFilesContext();
    try {
      final updated = await _api.updateFileLibrarySettings(
        baseUrl: context.server.address,
        token: context.token,
        patch: patch,
      );
      _fileLibrary = updated;
      _fileLibraryServerId = context.server.id;
      notifyListeners();
      return updated;
    } catch (error) {
      _rethrowFilesError(error);
    }
  }

  Future<SharedFolderListing> fetchSelectedSharedFolder(
    String? folderId,
  ) async {
    final context = _selectedFilesContext();
    try {
      return await _api.fetchSharedFolder(
        baseUrl: context.server.address,
        token: context.token,
        folderId: folderId,
      );
    } catch (error) {
      _rethrowFilesError(error);
    }
  }

  /// Runs a shared file change, then marks the file area changed so open
  /// views and the space shown in them refresh.
  Future<T> _changeSharedFiles<T>(
    Future<T> Function(({ChatServer server, String token}) context) action,
  ) async {
    final context = _selectedFilesContext();
    try {
      final result = await action(context);
      _filesRevision += 1;
      notifyListeners();
      unawaited(refreshSelectedServerFileLibrary());
      return result;
    } catch (error) {
      _rethrowFilesError(error);
    }
  }

  Future<void> createSelectedSharedFolder(String name, {String? parentId}) =>
      _changeSharedFiles(
        (context) => _api.createSharedFolder(
          baseUrl: context.server.address,
          token: context.token,
          name: name,
          parentId: parentId,
        ),
      );

  Future<void> renameSelectedSharedFolder(String folderId, String name) =>
      _changeSharedFiles(
        (context) => _api.updateSharedFolder(
          baseUrl: context.server.address,
          token: context.token,
          folderId: folderId,
          name: name,
        ),
      );

  Future<void> moveSelectedSharedFolder(String folderId, String? parentId) =>
      _changeSharedFiles(
        (context) => _api.updateSharedFolder(
          baseUrl: context.server.address,
          token: context.token,
          folderId: folderId,
          move: true,
          parentId: parentId,
        ),
      );

  Future<void> deleteSelectedSharedFolder(String folderId) =>
      _changeSharedFiles(
        (context) => _api.deleteSharedFolder(
          baseUrl: context.server.address,
          token: context.token,
          folderId: folderId,
        ),
      );

  Future<void> renameSelectedSharedFile(String fileId, String name) =>
      _changeSharedFiles(
        (context) => _api.updateSharedFile(
          baseUrl: context.server.address,
          token: context.token,
          fileId: fileId,
          name: name,
        ),
      );

  Future<void> moveSelectedSharedFile(String fileId, String? folderId) =>
      _changeSharedFiles(
        (context) => _api.updateSharedFile(
          baseUrl: context.server.address,
          token: context.token,
          fileId: fileId,
          move: true,
          folderId: folderId,
        ),
      );

  Future<void> deleteSelectedSharedFile(String fileId) => _changeSharedFiles(
    (context) => _api.deleteSharedFile(
      baseUrl: context.server.address,
      token: context.token,
      fileId: fileId,
    ),
  );

  Future<SharedFile> uploadSelectedSharedFile(
    File file, {
    String? folderId,
    void Function(int sent, int total)? onProgress,
  }) => _changeSharedFiles(
    (context) => _api.uploadSharedFile(
      baseUrl: context.server.address,
      token: context.token,
      file: file,
      folderId: folderId,
      onProgress: onProgress,
    ),
  );

  Future<void> downloadSelectedSharedFile(
    String fileId,
    File destination, {
    void Function(int received, int? total)? onProgress,
  }) async {
    final context = _selectedFilesContext();
    try {
      await _api.downloadSharedFile(
        baseUrl: context.server.address,
        token: context.token,
        fileId: fileId,
        destination: destination,
        onProgress: onProgress,
      );
    } catch (error) {
      _rethrowFilesError(error);
    }
  }

  /// Changes whenever the server reports a calendar change, so open calendar
  /// views know to reload their events.
  int get calendarRevision => _calendarRevision;

  ({ChatServer server, String token}) _selectedCalendarContext() {
    final server = _serverById(selectedServerId);
    final token = _tokensByServerId[selectedServerId];
    if (server == null || token == null) {
      throw Exception('Sign in to this server to use its calendar.');
    }
    return (server: server, token: token);
  }

  Never _rethrowCalendarError(Object error) {
    if (error is ApiException) {
      if (error.statusCode == 404 && error.code == null) {
        throw Exception(
          'This server needs a Yappa backend update before it can use the calendar.',
        );
      }
      throw Exception(error.message);
    }
    throw Exception('Could not reach this server\'s calendar.');
  }

  /// Runs `/clear` in the selected channel and reports how many messages
  /// went, and whether more matching messages are left.
  Future<({int deleted, bool more})> clearSelectedChannelMessages(
    ClearCommand command,
  ) async {
    final server = _serverById(selectedServerId);
    final token = _tokensByServerId[selectedServerId];
    final channelId = _selectedChannelId;
    if (server == null || token == null || channelId == null) {
      throw Exception('Open a text channel first.');
    }
    try {
      final result = await _api.clearChannelMessages(
        baseUrl: server.address,
        token: token,
        channelId: channelId,
        selection: command.toRequest(DateTime.now()),
      );
      return result;
    } on ApiException catch (error) {
      if (error.statusCode == 404 && error.code == null) {
        throw Exception(
          'This server needs a Yappa backend update before /clear works.',
        );
      }
      throw Exception(error.message);
    }
  }

  void _applyClearedMessages(
    String serverId,
    String channelId,
    List<String>? messageIds,
  ) {
    if (messageIds != null) {
      final removed = messageIds.toSet();
      _messagesByChannel[channelId]?.removeWhere(
        (message) => removed.contains(message.id),
      );
      notifyListeners();
      unawaited(_persist());
      return;
    }

    // Too many to list: forget the cached history and load it again.
    _messagesByChannel.remove(channelId);
    _olderMessageCursorByChannel.remove(channelId);
    _forwardMessageCursorByChannel.remove(channelId);
    _newerMessageCursorByChannel.remove(channelId);
    _hasOlderMessagesByChannel.remove(channelId);
    _refreshedMessageChannelIds.remove(channelId);
    notifyListeners();
    final server = _serverById(serverId);
    final token = _tokensByServerId[serverId];
    final channel = _channelById(channelId);
    if (server == null ||
        token == null ||
        channel == null ||
        !channel.allowsPlaintextMessaging) {
      return;
    }
    unawaited(
      _refreshPlaintextMessageHistory(
            server: server,
            token: token,
            channel: channel,
          )
          .then((_) {
            _refreshedMessageChannelIds.add(channelId);
            notifyListeners();
          })
          .catchError((_) {}),
    );
  }

  // The server makes the real decision; this only stops plain members early.
  ({ChatServer server, String token}) _moderationContext() {
    final server = _serverById(selectedServerId);
    final token = _tokensByServerId[selectedServerId];
    if (server == null || token == null || !canManageSelectedServer) {
      throw Exception('Your role on this server does not allow that.');
    }
    return (server: server, token: token);
  }

  /// Gives [member] the `admin` or `member` role on the selected server.
  /// Only the owner may do this.
  Future<void> setMemberRoleOnSelectedServer(Member member, String role) async {
    final server = _serverById(selectedServerId);
    final token = _tokensByServerId[selectedServerId];
    if (server == null || token == null || !isSelectedServerOwner) {
      throw Exception('Only the server owner can change roles.');
    }
    try {
      await _api.setMemberRole(
        baseUrl: server.address,
        token: token,
        userId: member.id,
        role: role,
      );
    } on ApiException catch (error) {
      if (error.statusCode == 404 && error.code == null) {
        throw Exception(
          'Update the server from Server Updates before changing roles.',
        );
      }
      throw Exception(error.message);
    }
    final members = _membersByServer[server.id];
    if (members != null) {
      _membersByServer[server.id] = [
        for (final item in members)
          item.id == member.id ? item.copyWith(role: role) : item,
      ];
      notifyListeners();
    }
  }

  /// Signs every device of [member] out of the selected server.
  Future<void> kickMemberOnSelectedServer(Member member) async {
    final context = _moderationContext();
    try {
      await _api.kickMember(
        baseUrl: context.server.address,
        token: context.token,
        userId: member.id,
      );
    } on ApiException catch (error) {
      if (error.statusCode == 404 && error.code == null) {
        throw Exception(
          'This server needs a Yappa backend update before members can be kicked.',
        );
      }
      throw Exception(error.message);
    }
  }

  /// Bans [member] from the selected server and signs them out.
  Future<void> banMemberOnSelectedServer(
    Member member, {
    String reason = '',
  }) async {
    final context = _moderationContext();
    try {
      await _api.banMember(
        baseUrl: context.server.address,
        token: context.token,
        userId: member.id,
        reason: reason,
      );
    } on ApiException catch (error) {
      throw Exception(error.message);
    }
  }

  Future<List<ServerBan>> fetchSelectedServerBans() async {
    final context = _moderationContext();
    try {
      return await _api.fetchBans(
        baseUrl: context.server.address,
        token: context.token,
      );
    } on ApiException catch (error) {
      throw Exception(error.message);
    }
  }

  /// Lifts a ban on the selected server and returns the bans that remain.
  Future<List<ServerBan>> unbanOnSelectedServer(String banId) async {
    final context = _moderationContext();
    try {
      return await _api.revokeBan(
        baseUrl: context.server.address,
        token: context.token,
        banId: banId,
      );
    } on ApiException catch (error) {
      throw Exception(error.message);
    }
  }

  /// Reloads what this account may do with the selected server's calendar.
  /// Servers without calendar support simply report it as unavailable.
  Future<void> refreshSelectedServerCalendar() async {
    final serverId = selectedServerId;
    final server = _serverById(serverId);
    final token = _tokensByServerId[serverId];
    if (server == null || token == null) return;
    ServerCalendar next;
    try {
      next = await _api.fetchCalendar(baseUrl: server.address, token: token);
    } catch (_) {
      if (_calendarServerId == serverId) return;
      next = ServerCalendar.unavailable;
    }
    _calendar = next;
    _calendarServerId = serverId;
    notifyListeners();
  }

  Future<ServerCalendar> updateSelectedCalendarSettings(
    Map<String, dynamic> patch,
  ) async {
    final context = _selectedCalendarContext();
    try {
      final updated = await _api.updateCalendarSettings(
        baseUrl: context.server.address,
        token: context.token,
        patch: patch,
      );
      _calendar = updated;
      _calendarServerId = context.server.id;
      notifyListeners();
      return updated;
    } catch (error) {
      _rethrowCalendarError(error);
    }
  }

  Future<List<String>> fetchSelectedCalendarTimezones() async {
    final context = _selectedCalendarContext();
    try {
      return await _api.fetchCalendarTimezones(
        baseUrl: context.server.address,
        token: context.token,
      );
    } catch (error) {
      _rethrowCalendarError(error);
    }
  }

  Future<List<CalendarEvent>> fetchSelectedCalendarEvents({
    required CalendarDay from,
    required CalendarDay to,
  }) async {
    final context = _selectedCalendarContext();
    try {
      return await _api.fetchCalendarEvents(
        baseUrl: context.server.address,
        token: context.token,
        from: from,
        to: to,
      );
    } catch (error) {
      _rethrowCalendarError(error);
    }
  }

  Future<CalendarEvent> saveSelectedCalendarEvent({
    required Map<String, dynamic> event,
    String? eventId,
  }) async {
    final context = _selectedCalendarContext();
    try {
      final saved = await _api.saveCalendarEvent(
        baseUrl: context.server.address,
        token: context.token,
        event: event,
        eventId: eventId,
      );
      _calendarRevision += 1;
      notifyListeners();
      return saved;
    } catch (error) {
      _rethrowCalendarError(error);
    }
  }

  /// Uploads a file for an event that is being written.
  Future<CalendarAttachment> uploadSelectedCalendarAttachment(File file) async {
    final context = _selectedCalendarContext();
    try {
      return await _api.uploadCalendarAttachment(
        baseUrl: context.server.address,
        token: context.token,
        file: file,
      );
    } catch (error) {
      _rethrowCalendarError(error);
    }
  }

  Future<void> deleteSelectedCalendarEvent(String eventId) async {
    final context = _selectedCalendarContext();
    try {
      await _api.deleteCalendarEvent(
        baseUrl: context.server.address,
        token: context.token,
        eventId: eventId,
      );
      _calendarRevision += 1;
      notifyListeners();
    } catch (error) {
      _rethrowCalendarError(error);
    }
  }

  ServerSettings? get selectedServerSettings =>
      _serverSettingsByServerId[selectedServerId];

  bool get isOnHome => selectedServerId.isEmpty;

  List<ChatServer> get servers => List.unmodifiable(_servers);

  String get selectedServerId {
    if (_selectedServerId != null &&
        _servers.any((server) => server.id == _selectedServerId)) {
      return _selectedServerId!;
    }
    return '';
  }

  String get selectedChannelId {
    final selected = _selectedChannelId;
    if (selected != null &&
        channelsForSelectedServer.any((channel) => channel.id == selected)) {
      return selected;
    }

    if (channelsForSelectedServer.isNotEmpty) {
      return channelsForSelectedServer.first.id;
    }

    return '';
  }

  ChatServer get selectedServer {
    return _serverById(selectedServerId) ??
        const ChatServer(
          id: 'no_server',
          name: 'No Server Selected',
          shortName: '--',
          tagline: 'Pick a node from the portal',
          description: 'Pick a node from the portal',
          address: '',
        );
  }

  /// The selected server's categories and app placement, or null when its
  /// backend predates categories.
  ChannelLayout? get channelLayoutForSelectedServer =>
      _channelLayoutByServerId[selectedServerId];

  /// The apps this account can open on the selected server.
  Set<String> get visibleAppsForSelectedServer => {
    if (selectedServerCalendar.canView) ServerAppIds.calendar,
    if (selectedServerFileLibrary.canView) ServerAppIds.files,
    if (dj.info.canView) ServerAppIds.dj,
    if (tts.info.custom.active) ServerAppIds.voices,
    // Whoever manages agents can still open the area while it is off, but
    // an app that is off has no tab for anyone. It is turned back on in
    // Server Admin.
    if (agents.overview.canView && agents.overview.enabled) ServerAppIds.agents,
    if (watch.info.canView) ServerAppIds.watch,
  };

  // The sidebar only needs rebuilding when the DJ app appears or disappears;
  // the DJ widgets listen to [dj] themselves.
  void _handleDjChanged() {
    _syncSingAlong();
    final listening = dj.listeningEnabled;
    if (listening != _djListening) {
      _djListening = listening;
      if (listening && watch.joined) watch.leave();
    }
    final visible = dj.info.canView;
    if (visible == _djVisible) return;
    _djVisible = visible;
    notifyListeners();
  }

  /// The channel sidebar of the selected server: categories, channels and
  /// apps in order.
  SidebarLayout get sidebarLayoutForSelectedServer => SidebarLayout.build(
    channels: channelsForSelectedServer,
    layout: channelLayoutForSelectedServer,
    visibleApps: visibleAppsForSelectedServer,
  );

  /// The app shown in the main area, or null when a channel is shown.
  String? get selectedAppId {
    final selected = _selectedApp;
    if (selected == null || selected.serverId != selectedServerId) return null;
    return visibleAppsForSelectedServer.contains(selected.appId)
        ? selected.appId
        : null;
  }

  void selectApp(String appId) {
    if (selectedServerId.isEmpty) return;
    _selectedApp = (serverId: selectedServerId, appId: appId);
    notifyListeners();
    unawaited(_persistSelectedApp());
  }

  // Remembers the open app tab on its own, so that Yappa comes back on it
  // after a restart without rewriting everything else it stores.
  Future<void> _persistSelectedApp() async {
    final selected = _selectedApp;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (selected == null) {
        await prefs.remove(_selectedAppKey);
      } else {
        await prefs.setString(
          _selectedAppKey,
          jsonEncode({'serverId': selected.serverId, 'appId': selected.appId}),
        );
      }
    } catch (_) {}
  }

  void _restoreSelectedApp(String? raw) {
    if (raw == null || raw.isEmpty) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      final serverId = decoded['serverId'];
      final appId = decoded['appId'];
      if (serverId is String &&
          serverId.isNotEmpty &&
          appId is String &&
          appId.isNotEmpty) {
        _selectedApp = (serverId: serverId, appId: appId);
      }
    } catch (_) {}
  }

  List<ChatChannel> get channelsForSelectedServer {
    if (selectedServerId.isEmpty) {
      return const [];
    }

    final filtered =
        _channels
            .where((channel) => channel.serverId == selectedServerId)
            .toList()
          ..sort((a, b) {
            final comparePosition = a.position.compareTo(b.position);
            if (comparePosition != 0) return comparePosition;
            return a.name.compareTo(b.name);
          });

    return filtered;
  }

  ChatChannel get selectedChannel {
    final channels = channelsForSelectedServer;
    if (channels.isNotEmpty) {
      return channels.firstWhere(
        (channel) => channel.id == selectedChannelId,
        orElse: () => channels.first,
      );
    }

    return const ChatChannel(
      id: 'no_channel',
      serverId: 'no_server',
      name: 'general',
      type: ChannelType.text,
    );
  }

  List<ChatMessage> get selectedMessages {
    final confirmed =
        _messagesByChannel[selectedChannelId] ?? const <ChatMessage>[];
    final outgoing = _outgoingByChannelId[selectedChannelId];
    if (outgoing == null || outgoing.isEmpty) {
      return List.unmodifiable(confirmed);
    }
    final confirmedIds = {for (final message in confirmed) message.id};
    return List.unmodifiable([
      ...confirmed,
      for (final item in outgoing)
        if (!confirmedIds.contains(item.id)) _outgoingAsMessage(item),
    ]);
  }

  ChatMessage _outgoingAsMessage(_OutgoingMessage item) {
    final userId = _userIdByServerId[item.serverId] ?? '';
    Member? member;
    for (final candidate
        in _membersByServer[item.serverId] ?? const <Member>[]) {
      if (candidate.id == userId) {
        member = candidate;
        break;
      }
    }
    return ChatMessage(
      id: item.id,
      channelId: item.channelId,
      author: member?.username ?? _currentUsername ?? '',
      authorId: userId,
      authorRole: _permissionsByServerId[item.serverId]?.isOwner == true
          ? 'owner'
          : 'member',
      content: item.content,
      sentAt: item.createdAt,
      updatedAt: null,
      deliveryState: item.delivered
          ? MessageDeliveryState.sent
          : item.failed
          ? MessageDeliveryState.failed
          : MessageDeliveryState.sending,
      canDiscard: item.failed && !item.staged,
    );
  }

  bool get selectedChannelHasOlderMessages =>
      _hasOlderMessagesByChannel[selectedChannelId] == true;

  bool get selectedChannelLoadingOlderMessages =>
      _loadingOlderMessageChannelIds.contains(selectedChannelId);

  bool get selectedChannelHasNewerMessages =>
      _newerMessageCursorByChannel.containsKey(selectedChannelId);

  bool get selectedChannelLoadingNewerMessages =>
      _loadingNewerMessageChannelIds.contains(selectedChannelId);

  List<Member> get selectedMembers =>
      List.unmodifiable(_membersByServer[selectedServerId] ?? const <Member>[]);

  List<VoiceDeckState> get selectedVoiceDeckStates {
    final serverId = selectedServerId;
    if (serverId.isEmpty) {
      return const [];
    }

    final stored = List<VoiceDeckState>.from(
      _voiceDeckStatesByServerId[serverId] ?? const <VoiceDeckState>[],
    );

    final knownIds = stored.map((item) => item.channelId).toSet();

    for (final channel in channelsForSelectedServer.where(
      (channel) => channel.type == ChannelType.voice,
    )) {
      if (!knownIds.contains(channel.id)) {
        stored.add(
          VoiceDeckState(
            channelId: channel.id,
            channelName: channel.name,
            occupancy: 0,
            activeSince: null,
          ),
        );
      }
    }

    stored.sort((a, b) {
      final left = _channelById(a.channelId);
      final right = _channelById(b.channelId);
      final leftPosition = left?.position ?? 999999;
      final rightPosition = right?.position ?? 999999;
      final comparePosition = leftPosition.compareTo(rightPosition);
      if (comparePosition != 0) return comparePosition;
      return a.channelName.compareTo(b.channelName);
    });

    return List.unmodifiable(stored);
  }

  VoiceDeckState? voiceDeckStateForChannel(String channelId) {
    for (final state in selectedVoiceDeckStates) {
      if (state.channelId == channelId) {
        return state;
      }
    }
    return null;
  }

  String? get currentUserIdForSelectedServer =>
      _userIdByServerId[selectedServerId];

  Member? get currentUserMemberForSelectedServer {
    final members = _membersByServer[selectedServerId] ?? const <Member>[];
    final userId = _userIdByServerId[selectedServerId];

    if (userId != null) {
      for (final member in members) {
        if (member.id == userId) {
          return member;
        }
      }
    }

    final username = _currentUsername;
    if (username != null) {
      for (final member in members) {
        if (member.username == username || member.name == username) {
          return member;
        }
      }
    }

    return null;
  }

  /// The call's connection readout (see `VoiceTransportService.sampleConnection`).
  Future<List<CallConnectionLine>> sampleCallConnection() =>
      _voiceTransport.sampleConnection();

  double voiceMemberVolumeFor(String userId) {
    final stored = _voiceMemberVolumesByServerId[selectedServerId]?[userId];
    if (stored == null) {
      return 1.0;
    }
    return stored.clamp(0.0, 1.5).toDouble();
  }

  /// Sets how loud [userId] is for this person only. Applied at once and
  /// saved a moment later, so dragging a slider does not save on every step.
  Future<void> setVoiceMemberVolume({
    required String userId,
    required double volume,
  }) async {
    final serverId = selectedServerId;
    if (serverId.isEmpty) {
      return;
    }

    final safeVolume = volume.clamp(0.0, 1.5).toDouble();
    final volumes = _voiceMemberVolumesByServerId.putIfAbsent(
      serverId,
      () => <String, double>{},
    );

    if ((safeVolume - 1.0).abs() < 0.001) {
      volumes.remove(userId);
      if (volumes.isEmpty) {
        _voiceMemberVolumesByServerId.remove(serverId);
      }
    } else {
      volumes[userId] = safeVolume;
    }

    try {
      await _voiceTransport.setPeerVolume(userId, safeVolume);
    } catch (_) {}

    notifyListeners();
    _voiceMemberVolumePersistTimer?.cancel();
    _voiceMemberVolumePersistTimer = Timer(
      const Duration(milliseconds: 400),
      () => unawaited(_persist()),
    );
  }

  static int _roleRank(String role) => switch (role) {
    'owner' => 100,
    'admin' => 50,
    _ => 0,
  };

  /// Whether this account may disconnect, server mute or server deafen
  /// [member]: it needs the voice moderation permission and a higher role.
  bool canModerateVoiceMember(Member member) {
    final permissions = selectedServerPermissions;
    if (!permissions.canModerateVoice) return false;
    if (member.id == currentUserIdForSelectedServer) return false;
    return _roleRank(permissions.role) > _roleRank(member.role);
  }

  /// Voice moderation on the selected server. [action] is `disconnect`,
  /// `mute` or `deafen`; [enabled] turns a server mute or deafen on or off.
  Future<void> moderateVoiceMemberOnSelectedServer(
    Member member, {
    required String action,
    bool? enabled,
  }) async {
    final server = _serverById(selectedServerId);
    final token = _tokensByServerId[selectedServerId];
    if (server == null || token == null || !canModerateVoiceMember(member)) {
      throw Exception('Your role on this server does not allow that.');
    }
    try {
      await _api.moderateVoiceMember(
        baseUrl: server.address,
        token: token,
        userId: member.id,
        action: action,
        enabled: enabled,
      );
    } on ApiException catch (error) {
      throw Exception(error.message);
    }
  }

  /// Something a voice moderator did to this account, for the app to show
  /// once. Reading it clears it.
  String? takeVoiceModerationNotice() {
    final notice = _voiceModerationNotice;
    _voiceModerationNotice = null;
    return notice;
  }

  void _setVoiceModerationNotice(String message) {
    if (message.trim().isEmpty) return;
    _voiceModerationNotice = message.trim();
    notifyListeners();
  }

  /// Follows server mute and server deafen from the member list: silences
  /// server-muted people here, and applies this account's own flags.
  void _syncVoiceModerationFromPresence(String serverId) {
    if (serverId != selectedServerId) return;
    final myId = currentUserIdForSelectedServer;
    final members = _membersByServer[serverId] ?? const <Member>[];
    unawaited(
      _voiceTransport
          .setSilencedPeers({
            for (final member in members)
              if (member.voiceState.serverMuted && member.id != myId) member.id,
          })
          .catchError((Object _) {}),
    );

    final mine = currentUserMemberForSelectedServer?.voiceState;
    if (mine == null) return;
    final local = selectedLocalVoiceState;
    if (local.serverMuted == mine.serverMuted &&
        local.serverDeafened == mine.serverDeafened) {
      return;
    }

    final wasModerated = local.serverMuted || local.serverDeafened;
    final isModerated = mine.serverMuted || mine.serverDeafened;
    // The mute choices this person had made themselves, to return to as the
    // flags are lifted.
    final own = wasModerated
        ? (_voiceChoicesBeforeModerationByServerId[serverId] ??
              (micMuted: local.micMuted, audioMuted: local.audioMuted))
        : (micMuted: local.micMuted, audioMuted: local.audioMuted);
    if (isModerated) {
      _voiceChoicesBeforeModerationByServerId[serverId] = own;
    } else {
      _voiceChoicesBeforeModerationByServerId.remove(serverId);
    }

    _localVoiceStateByServerId[serverId] = local.copyWith(
      serverMuted: mine.serverMuted,
      serverDeafened: mine.serverDeafened,
      micMuted: isModerated ? true : own.micMuted,
      audioMuted: mine.serverDeafened ? true : own.audioMuted,
      speaking: isModerated ? false : local.speaking,
    );
    _applyLocalVoiceMuteToTransport(serverId);

    // The server holds the same flags, so what it answers is what applies.
    final realtime = _realtime;
    if (realtime == null) return;
    unawaited(
      realtime
          .updateVoiceState(micMuted: own.micMuted, audioMuted: own.audioMuted)
          .then((next) {
            if (_realtime != realtime) return;
            _localVoiceStateByServerId[serverId] = next;
            _applyLocalVoiceMuteToTransport(serverId);
          })
          .catchError((Object _) {}),
    );
  }

  void _applyLocalVoiceMuteToTransport(String serverId) {
    final state =
        _localVoiceStateByServerId[serverId] ??
        const VoicePresenceState.defaults();
    _scheduleTransportMuteSync(force: true);
    unawaited(
      _voiceTransport
          .setOutputMuted(state.audioMuted)
          .catchError((Object _) {}),
    );
    notifyListeners();
  }

  void _handleVoiceModeration(String serverId, Map<String, dynamic> event) {
    final message = (event['message'] ?? '').toString();
    if (event['action'] == 'disconnect' &&
        serverId == selectedServerId &&
        (isInVoiceDeckOnSelectedServer || _voiceTransport.joined)) {
      _voiceRejoinIntent = null;
      unawaited(leaveVoiceDeck().catchError((Object _) {}));
    }
    _setVoiceModerationNotice(message);
  }

  List<Member> _applyLocalProfilesToMembers(
    String serverId,
    List<Member> members,
  ) {
    return List<Member>.unmodifiable(members);
  }

  String? get currentVoiceChannelIdForSelectedServer =>
      currentUserMemberForSelectedServer?.voiceChannelId;

  DateTime? get currentVoiceJoinedAtForSelectedServer =>
      currentUserMemberForSelectedServer?.voiceJoinedAt;

  bool get isInVoiceDeckOnSelectedServer =>
      currentVoiceChannelIdForSelectedServer != null;

  bool isCurrentUserInVoiceDeck(String channelId) =>
      currentVoiceChannelIdForSelectedServer == channelId;

  List<Member> membersForVoiceDeck(String channelId) {
    final members =
        (_membersByServer[selectedServerId] ?? const <Member>[])
            .where((member) => member.voiceChannelId == channelId)
            .toList()
          ..sort(
            (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
          );
    return List.unmodifiable(members);
  }

  VoicePresenceState get selectedLocalVoiceState =>
      _localVoiceStateByServerId[selectedServerId] ??
      const VoicePresenceState.defaults();

  bool get selectedMicMuted => selectedLocalVoiceState.micMuted;
  bool get selectedAudioMuted => selectedLocalVoiceState.audioMuted;
  bool get selectedCameraEnabled =>
      selectedLocalVoiceState.cameraEnabled || localCameraTrack != null;
  bool get selectedScreenShareEnabled =>
      !_screenShareSelectionPending &&
      selectedLocalVoiceState.screenShareEnabled &&
      _voiceTransport.localScreenShareTrack != null;

  bool get screenShareSelectionPending => _screenShareSelectionPending;
  bool get selectedSpeaking => selectedLocalVoiceState.speaking;

  String? rememberedUsernameForServer(String serverId) =>
      _rememberedUsersByServer[serverId];

  bool hasRememberedSession(String serverId) =>
      _tokensByServerId.containsKey(serverId);

  Future<void> goHome() async {
    _selectedServerId = null;
    _selectedChannelId = null;
    notifyListeners();
    await _persist();
  }

  Future<void> openServer(String serverId) async {
    await selectServer(serverId);
  }

  Future<void> resumeSavedSession(String serverId) async {
    if (!_tokensByServerId.containsKey(serverId)) {
      return;
    }

    try {
      await _restoreSession(serverId, reconnectRealtime: true);
    } catch (error) {
      _handleSessionRestoreFailure(serverId, error);
      notifyListeners();
      await _persist();
    }
  }

  Future<void> retrySelectedServerConnection() async {
    final serverId = selectedServerId;
    if (serverId.isEmpty || !_tokensByServerId.containsKey(serverId)) {
      return;
    }

    _setBusy(true);
    try {
      await _restoreSession(serverId, reconnectRealtime: true);
    } catch (error) {
      _handleSessionRestoreFailure(serverId, error);
      notifyListeners();
      await _persist();
    } finally {
      _setBusy(false);
    }
  }

  Future<String?> authenticate({
    required String serverId,
    required String username,
    required String password,
  }) async {
    var server = _serverById(serverId);
    if (server == null) {
      return 'Select a server node first.';
    }

    final cleanedUsername = username.trim();
    final cleanedPassword = password.trim();

    if (cleanedUsername.isEmpty) {
      return 'Enter a username for this server.';
    }

    if (cleanedPassword.length < 6) {
      return 'Use a password with at least 6 characters.';
    }

    _setBusy(true);

    try {
      server = await _resolveVerifiedServerRoute(server);
      final identity = await _api.verifyServerIdentity(
        baseUrl: server.address,
        expectedServerId: server.id,
        expectedPublicKey: server.identityPublicKey,
      );
      if (server.identityPublicKey.isEmpty) {
        _upsertServer(server.copyWith(identityPublicKey: identity.publicKey));
        await _persist();
      }
      final challenge = await _api.fetchYuidChallenge(baseUrl: server.address);
      if (challenge.serverId != server.id) {
        throw ApiException(
          'The authentication challenge came from a different Yappa server.',
          code: 'server_identity_changed',
        );
      }
      final proof = await _yuidIdentity.buildAuthProof(
        serverId: challenge.serverId,
        username: cleanedUsername,
        nonce: challenge.nonce,
      );
      final mediaDevice = await _mediaDeviceIdentity.getOrCreateIdentity();
      final mediaDeviceSignature = await _yuidIdentity
          .signMediaDeviceAuthorization(
            serverId: challenge.serverId,
            username: cleanedUsername,
            nonce: challenge.nonce,
            deviceId: mediaDevice.deviceId,
            mediaPublicKey: mediaDevice.publicKeyBase64Url,
          );
      _globalYuid = proof.yuid;

      final auth = await _api.authenticate(
        baseUrl: server.address,
        username: cleanedUsername,
        password: cleanedPassword,
        yuid: proof.yuid,
        yuidPublicKey: proof.publicKeyBase64Url,
        yuidSignature: proof.signatureBase64Url,
        yuidNonce: challenge.nonce,
        mediaDeviceId: mediaDevice.deviceId,
        mediaPublicKey: mediaDevice.publicKeyBase64Url,
        mediaDeviceSignature: mediaDeviceSignature,
      );
      if (auth.server.id != server.id) {
        throw ApiException(
          'The sign-in response came from a different Yappa server.',
          code: 'server_identity_changed',
        );
      }

      _upsertServer(
        auth.server.copyWith(identityPublicKey: identity.publicKey),
      );
      _replaceChannelsForServer(auth.server.id, auth.channels);
      _permissionsByServerId[auth.server.id] = auth.permissions;
      _userIdByServerId[auth.server.id] = auth.user.id;
      _localVoiceStateByServerId[auth.server.id] = auth.user.voiceState;

      if (auth.permissions.canManageServer) {
        try {
          _serverSettingsByServerId[auth.server.id] = await _api
              .fetchServerSettings(
                baseUrl: auth.server.address,
                token: auth.token,
              );
        } catch (_) {}
      } else {
        _serverSettingsByServerId.remove(auth.server.id);
      }

      _tokensByServerId[auth.server.id] = auth.token;
      _registeredMediaDeviceServerIds.add(auth.server.id);
      _rememberedUsersByServer[auth.server.id] = auth.user.username;
      await _registerHistoryRecoveryKeyForSession(
        server: auth.server,
        token: auth.token,
      );

      _activateSession(
        serverId: auth.server.id,
        username: auth.user.username,
        notify: false,
      );

      await _loadMembers(serverId: auth.server.id, token: auth.token);
      await _loadInitialMessagesForServer(auth.server.id, auth.token);
      unawaited(_prewarmEncryptedChannels(auth.server.id, auth.token));
      _connectRealtime(auth.server.id, auth.token);

      _lastError = null;
      notifyListeners();
      await _persist();
      return null;
    } on ApiException catch (error) {
      _lastError = error.message;
      notifyListeners();
      return error.message;
    } catch (_) {
      const message = 'Could not sign in to that node.';
      _lastError = message;
      notifyListeners();
      return message;
    } finally {
      _setBusy(false);
    }
  }

  Future<void> selectServer(String serverId) async {
    _selectedServerId = serverId;
    _selectedChannelId = _firstChannelIdForServer(serverId);

    final token = _tokensByServerId[serverId];
    if (token == null) {
      _disconnectRealtime();
      _activeServerId = null;
      _currentUsername = null;
      notifyListeners();
      await _persist();
      return;
    }

    try {
      await _restoreSession(serverId, reconnectRealtime: true);
    } catch (error) {
      _handleSessionRestoreFailure(serverId, error);
      notifyListeners();
      await _persist();
    }
  }

  Future<void> selectChannel(String channelId) async {
    if (_selectedApp != null) {
      _selectedApp = null;
      unawaited(_persistSelectedApp());
      if (channelId == selectedChannelId) {
        notifyListeners();
        _retryEncryptedChannelIfNotReady(channelId);
        return;
      }
    }
    if (channelId == selectedChannelId) {
      _retryEncryptedChannelIfNotReady(channelId);
      return;
    }

    // Show the channel straight away. Its history loads behind it: an
    // encrypted feed (every voice deck chat is one) needs several server
    // round trips to synchronize, and waiting for them here made the click
    // feel stuck.
    _selectedChannelId = channelId;
    notifyListeners();
    unawaited(_persist());

    if (_refreshedMessageChannelIds.contains(channelId)) {
      _renewAttachmentLinksIfExpiring(channelId);
      return;
    }
    final server = _serverById(selectedServerId);
    final token = _tokensByServerId[selectedServerId];
    final channel = _channelById(channelId);
    if (server == null ||
        token == null ||
        channel == null ||
        !channel.hasTextFeed) {
      return;
    }
    try {
      if (channel.encryptionMode == ChannelEncryptionMode.e2ee &&
          channel.encryptionVersion == 1) {
        await _synchronizeEncryptedChannel(
          server: server,
          token: token,
          channel: channel,
        );
      } else if (channel.allowsPlaintextMessaging) {
        await _refreshPlaintextMessageHistory(
          server: server,
          token: token,
          channel: channel,
        );
        _refreshedMessageChannelIds.add(channel.id);
        notifyListeners();
      }
    } catch (_) {
      // Keep the cached feed available during a temporary outage.
    }
  }

  /// Clicking an already selected encrypted feed that never finished
  /// preparing (for example after a failed attempt while the server was
  /// restarting) tries again instead of leaving it waiting forever.
  void _retryEncryptedChannelIfNotReady(String channelId) {
    final channel = _channelById(channelId);
    final server = _serverById(selectedServerId);
    final token = _tokensByServerId[selectedServerId];
    if (channel == null ||
        server == null ||
        token == null ||
        !channel.hasTextFeed ||
        channel.encryptionMode != ChannelEncryptionMode.e2ee ||
        channel.encryptionVersion != 1 ||
        _mlsStartupByChannelId[channelId]?.readiness ==
            MlsChannelReadiness.ready) {
      return;
    }
    unawaited(
      _synchronizeEncryptedChannel(
        server: server,
        token: token,
        channel: channel,
      ).catchError((_) {}),
    );
  }

  Future<void> joinVoiceDeck(
    String channelId, {
    bool resumingAfterReconnect = false,
  }) async {
    if (!resumingAfterReconnect) {
      // A deliberate join replaces any pending automatic rejoin.
      _voiceRejoinIntent = null;
    }
    if (!hasActiveSession) {
      throw Exception('No active session.');
    }

    final channel = _channelById(channelId);
    if (channel == null || channel.type != ChannelType.voice) {
      throw Exception('That voice deck does not exist.');
    }

    final realtime = _realtime;
    if (realtime == null) {
      throw Exception('Realtime connection is not active.');
    }

    final serverId = selectedServerId;
    final joinGeneration = ++_voiceJoinGeneration;
    _setBusy(true);

    try {
      await _voiceAbortFuture;
      _ensureVoiceJoinCurrent(
        joinGeneration,
        serverId: serverId,
        channelId: channelId,
        realtime: realtime,
      );
      await _mediaE2ee.begin(serverId: serverId, channelId: channelId);
      _ensureVoiceJoinCurrent(
        joinGeneration,
        serverId: serverId,
        channelId: channelId,
        realtime: realtime,
      );
      final result = await realtime.joinVoiceDeck(channelId);
      _ensureVoiceJoinCurrent(
        joinGeneration,
        serverId: serverId,
        channelId: channelId,
        realtime: realtime,
      );
      _applyLocalVoicePresence(
        serverId: serverId,
        voiceChannelId: result.channelId,
        voiceJoinedAt: result.joinedAt,
      );
      final encryptionKey = await _mediaE2ee.waitForKey();
      _ensureVoiceJoinCurrent(
        joinGeneration,
        serverId: serverId,
        channelId: channelId,
        realtime: realtime,
      );
      await startMicInputCapture();
      _ensureVoiceJoinCurrent(
        joinGeneration,
        serverId: serverId,
        channelId: channelId,
        realtime: realtime,
      );
      try {
        await _startVoiceTransportForCurrentDeck(
          serverId: serverId,
          channelId: result.channelId,
          encryptionKey: encryptionKey,
        );
      } catch (error, stack) {
        ErrorLog.record(error, stack, context: 'voice join, first try');
        if (!voiceJoinErrorIsTransient(error)) rethrow;
        // The voice server did not answer (often a LiveKit restart or a
        // network blink): wait a moment and try once more with a fresh
        // token, so a single hiccup does not cost the person the call.
        await Future<void>.delayed(const Duration(seconds: 2));
        _ensureVoiceJoinCurrent(
          joinGeneration,
          serverId: serverId,
          channelId: channelId,
          realtime: realtime,
        );
        await _startVoiceTransportForCurrentDeck(
          serverId: serverId,
          channelId: result.channelId,
          encryptionKey: _mediaE2ee.sessionKey ?? encryptionKey,
        );
      }
      _ensureVoiceJoinCurrent(
        joinGeneration,
        serverId: serverId,
        channelId: channelId,
        realtime: realtime,
      );
      // The room may have changed keys while the media connection was being
      // set up; make sure the newest one is the one installed.
      _mediaE2ee.reinstallCurrentKey();
      _lastError = null;
      notifyListeners();
    } catch (error, stack) {
      if (joinGeneration != _voiceJoinGeneration) {
        return;
      }
      _mediaE2ee.end();
      try {
        await realtime.leaveVoiceDeck();
      } catch (_) {}
      _applyLocalVoicePresence(
        serverId: serverId,
        voiceChannelId: null,
        voiceJoinedAt: null,
      );
      await _stopVoiceTransport();
      await stopMicInputCapture();
      ErrorLog.record(error, stack, context: 'voice join failed');
      _lastError = describeVoiceJoinError(error);
      notifyListeners();
      rethrow;
    } finally {
      if (joinGeneration == _voiceJoinGeneration) {
        _setBusy(false);
      }
    }
  }

  Future<void> leaveVoiceDeck() async {
    _voiceRejoinIntent = null;
    _voiceJoinGeneration += 1;
    if (!hasActiveSession) {
      throw Exception('No active session.');
    }

    final realtime = _realtime;
    if (realtime == null) {
      throw Exception('Realtime connection is not active.');
    }

    _setBusy(true);

    try {
      _mediaE2ee.end();
      // Tell the server straight away, alongside stopping local media, so a
      // slow capture shutdown cannot leave this device shown in the call.
      Object? leaveError;
      await Future.wait<void>([
        realtime
            .leaveVoiceDeck()
            .timeout(const Duration(seconds: 6))
            .catchError((Object error) {
              leaveError = error;
            }),
        _stopVoiceTransport().catchError((Object _) {}),
      ]);
      try {
        await stopMicInputCapture();
      } catch (_) {}
      _applyLocalVoicePresence(
        serverId: selectedServerId,
        voiceChannelId: null,
        voiceJoinedAt: null,
      );
      _localVoiceStateByServerId[selectedServerId] = selectedLocalVoiceState
          .copyWith(
            cameraEnabled: false,
            screenShareEnabled: false,
            speaking: false,
          );
      _voiceActivityReleaseTimer?.cancel();
      _voiceActivityPttOverride = false;
      _voiceOfferInFlightPeerIds.clear();
      final failedLeave = leaveError;
      if (failedLeave != null) throw failedLeave;
      _lastError = null;
      notifyListeners();
    } catch (error) {
      _lastError = error.toString().replaceFirst('Exception: ', '');
      notifyListeners();
      rethrow;
    } finally {
      _setBusy(false);
    }
  }

  /// Leaves and rejoins the current voice deck, which sets call encryption
  /// up from scratch.
  Future<void> rejoinCurrentVoiceDeck() async {
    final channelId = currentVoiceChannelIdForSelectedServer;
    if (channelId == null || channelId.isEmpty) return;
    await leaveVoiceDeck();
    await joinVoiceDeck(channelId);
  }

  /// Finish native media capture before Flutter destroys its Linux GL view.
  Future<void> prepareForAppExit() async {
    _voiceRejoinIntent = null;
    _voiceJoinGeneration += 1;
    _mediaE2ee.end();
    try {
      await _voiceTransport.leaveVoiceChannel();
    } catch (_) {}
    try {
      await stopMicInputCapture();
    } catch (_) {}
    final realtime = _realtime;
    if (realtime != null && isInVoiceDeckOnSelectedServer) {
      try {
        await realtime.leaveVoiceDeck().timeout(const Duration(seconds: 2));
      } catch (_) {}
    }
  }

  void _ensureVoiceJoinCurrent(
    int generation, {
    required String serverId,
    required String channelId,
    required RealtimeClient realtime,
  }) {
    final roomState = _mediaE2ee.roomState;
    if (generation != _voiceJoinGeneration ||
        _realtime != realtime ||
        selectedServerId != serverId ||
        (roomState != null && roomState.channelId != channelId)) {
      throw StateError('Voice join was superseded.');
    }
  }

  Future<VoicePresenceState> updateSelectedVoiceState({
    bool? micMuted,
    bool? audioMuted,
    bool? cameraEnabled,
    bool? screenShareEnabled,
    bool? speaking,
  }) async {
    if (!hasActiveSession) {
      throw Exception('No active session.');
    }

    final realtime = _realtime;
    if (realtime == null) {
      throw Exception('Realtime connection is not active.');
    }

    final serverId = selectedServerId;
    final current = selectedLocalVoiceState;
    if (current.serverDeafened && (audioMuted == false || micMuted == false)) {
      _setVoiceModerationNotice(
        'You are server deafened. Only an admin can undo that.',
      );
      return current;
    }
    if (current.serverMuted && micMuted == false) {
      _setVoiceModerationNotice(
        'You are server muted. Only an admin can undo that.',
      );
      return current;
    }
    if (current.serverMuted && audioMuted != null) {
      // Deafening or undeafening yourself is still your own choice.
      final own = _voiceChoicesBeforeModerationByServerId[serverId];
      if (own != null) {
        _voiceChoicesBeforeModerationByServerId[serverId] = (
          micMuted: own.micMuted,
          audioMuted: audioMuted,
        );
      }
    }
    var resolvedMicMuted = micMuted ?? current.micMuted;
    var resolvedAudioMuted = audioMuted ?? current.audioMuted;

    if (audioMuted != null) {
      if (audioMuted) {
        final autoMutedMic = !current.micMuted;
        _audioMuteAutoMutedMicByServerId[serverId] = autoMutedMic;
        resolvedMicMuted = true;
      } else {
        final shouldRestoreMic =
            _audioMuteAutoMutedMicByServerId.remove(serverId) == true;
        if (micMuted == null && shouldRestoreMic) {
          resolvedMicMuted = false;
        }
      }
    }

    if (micMuted != null && !micMuted && resolvedAudioMuted) {
      resolvedAudioMuted = false;
      _audioMuteAutoMutedMicByServerId.remove(serverId);
    }

    final next = await realtime.updateVoiceState(
      micMuted: resolvedMicMuted,
      audioMuted: resolvedAudioMuted,
      cameraEnabled: cameraEnabled,
      screenShareEnabled: screenShareEnabled,
      speaking: speaking,
    );

    _localVoiceStateByServerId[serverId] = next;

    if (micMuted != null || audioMuted != null || speaking != null) {
      _scheduleTransportMuteSync(force: true);
    }

    try {
      await _voiceTransport.setOutputMuted(next.audioMuted);
    } catch (_) {}

    notifyListeners();
    return next;
  }

  Future<VoicePresenceState> setSelectedCameraEnabled(bool enabled) async {
    if (!hasActiveSession) {
      throw Exception('No active session.');
    }

    final realtime = _realtime;
    if (realtime == null) {
      throw Exception('Realtime connection is not active.');
    }

    await _voiceTransport.setCameraEnabled(enabled);

    try {
      final next = await realtime.updateVoiceState(cameraEnabled: enabled);
      _localVoiceStateByServerId[selectedServerId] = next;
      notifyListeners();
      return next;
    } catch (error) {
      try {
        await _voiceTransport.setCameraEnabled(!enabled);
      } catch (_) {}
      rethrow;
    }
  }

  Future<VoicePresenceState?> setSelectedScreenShareEnabled(
    bool enabled, {
    VoiceScreenShareTarget preferredTarget = VoiceScreenShareTarget.any,
    String? preferredSourceId,
  }) async {
    if (!hasActiveSession) {
      throw Exception('No active session.');
    }

    final realtime = _realtime;
    if (realtime == null) {
      throw Exception('Realtime connection is not active.');
    }

    if (enabled) {
      final blockMessage = YappaVideoPreferences.linuxScreenShareBlockMessage();
      if (blockMessage != null) {
        throw Exception(blockMessage);
      }

      if (!_screenShareSelectionPending) {
        _screenShareSelectionPending = true;
        notifyListeners();
      }
    }

    _screenShareToggleInProgress = true;

    try {
      final started = await _voiceTransport.setScreenShareEnabled(
        enabled,
        preferredTarget: preferredTarget,
        preferredSourceId: preferredSourceId,
      );

      if (!started) {
        if (_screenShareSelectionPending) {
          _screenShareSelectionPending = false;
          notifyListeners();
        }
        return null;
      }

      final next = await realtime.updateVoiceState(screenShareEnabled: enabled);
      _localVoiceStateByServerId[selectedServerId] = next;

      if (_screenShareSelectionPending) {
        _screenShareSelectionPending = false;
      }

      notifyListeners();
      return next;
    } catch (error) {
      if (_screenShareSelectionPending) {
        _screenShareSelectionPending = false;
        notifyListeners();
      }

      if (enabled) {
        try {
          await _voiceTransport.setScreenShareEnabled(
            false,
            preferredTarget: preferredTarget,
          );
        } catch (_) {}
      }
      rethrow;
    } finally {
      _screenShareToggleInProgress = false;
    }
  }

  Future<VoicePresenceState> updateSelectedSpeaking(bool speaking) async {
    if (!hasActiveSession) {
      throw Exception('No active session.');
    }

    final realtime = _realtime;
    if (realtime == null) {
      throw Exception('Realtime connection is not active.');
    }

    _voiceActivityPttOverride = speaking;
    if (speaking) {
      _voiceActivityReleaseTimer?.cancel();
    }
    _scheduleTransportMuteSync(force: true);

    final next = await realtime.setSpeaking(speaking);
    _localVoiceStateByServerId[selectedServerId] = next;
    notifyListeners();
    return next;
  }

  Future<bool> ensureMicInputPermission() async {
    final granted = await _micInput.ensurePermission();
    notifyListeners();
    return granted;
  }

  Future<void> startMicInputCapture() async {
    await _micInput.startCapture();
    notifyListeners();
  }

  Future<void> stopMicInputCapture() async {
    await _micInput.stopCapture();
    notifyListeners();
  }

  Future<void> refreshVoiceAudioPreferences() async {
    await _voiceTransport.refreshAudioPreferences();
    _scheduleTransportMuteSync(force: true);
    notifyListeners();
  }

  Future<ChatAttachment> uploadAttachmentFile(File file) async {
    if (!hasActiveSession) {
      throw Exception('No active session.');
    }

    final server = _serverById(selectedServerId);
    final token = _tokensByServerId[selectedServerId];
    final channel = _channelById(selectedChannelId);

    if (server == null || token == null || channel == null) {
      throw Exception('No active text channel selected.');
    }

    if (!channel.hasTextFeed) {
      throw Exception('Files can only be uploaded in text channels.');
    }
    if (!channel.allowsPlaintextMessaging) {
      throw StateError(
        'This channel requires end-to-end encrypted messaging. '
        'Plaintext attachments are disabled while encryption synchronizes.',
      );
    }

    _setBusy(true);

    try {
      final attachment = await _api.uploadAttachment(
        baseUrl: server.address,
        token: token,
        channelId: channel.id,
        file: file,
      );

      _lastError = null;
      return attachment;
    } on ApiException catch (error) {
      _lastError = error.message;
      notifyListeners();
      throw Exception(error.message);
    } catch (error) {
      _lastError = error.toString();
      notifyListeners();
      rethrow;
    } finally {
      _setBusy(false);
    }
  }

  Future<void> sendEncryptedAttachmentFiles(
    List<File> files, {
    String content = '',
  }) async {
    if (!hasActiveSession) {
      throw Exception('No active session.');
    }
    final channel = _channelById(selectedChannelId);
    if (channel == null ||
        !channel.hasTextFeed ||
        channel.encryptionMode != ChannelEncryptionMode.e2ee ||
        channel.encryptionVersion != 1) {
      throw StateError('No ready encrypted text channel is selected.');
    }
    if (files.isEmpty || files.length > 10 || content.length > 4000) {
      throw const FormatException('Invalid encrypted attachment message.');
    }
    final encrypted = _requireReadyEncryptedChannel(channel.id);
    _setBusy(true);
    try {
      await _inSendQueue(channel.serverId, () async {
        // A text message that never got through is delivered first, or its
        // unfinished send would refuse this one.
        try {
          await encrypted.resumeUnsent();
        } catch (_) {}
        return encrypted.attachments.sendFiles(
          files: [
            for (final file in files)
              MlsAttachmentInput(
                plaintextPath: file.path,
                name: file.uri.pathSegments.isEmpty
                    ? 'attachment'
                    : file.uri.pathSegments.last,
                mimeType: _attachmentMimeType(
                  file.uri.pathSegments.isEmpty
                      ? 'attachment'
                      : file.uri.pathSegments.last,
                ),
              ),
          ],
          content: content,
        );
      });
      _messagesByChannel[channel.id] = await encrypted.projectedMessages();
      _pruneOutgoing(channel.id);
      _lastError = null;
      notifyListeners();
      await _persist();
    } catch (error) {
      final message = encryptedAttachmentFailureMessage(
        error,
        operation: EncryptedAttachmentOperation.send,
      );
      _lastError = message;
      notifyListeners();
      throw EncryptedAttachmentOperationException(message);
    } finally {
      _setBusy(false);
    }
  }

  Future<void> downloadEncryptedAttachment({
    required ChatAttachment attachment,
    required String outputPath,
  }) async {
    final channel = _channelById(attachment.channelId);
    if (channel == null ||
        channel.encryptionMode != ChannelEncryptionMode.e2ee ||
        channel.encryptionVersion != 1 ||
        attachment.url.isNotEmpty) {
      throw StateError('This is not an encrypted attachment.');
    }
    final encrypted = _requireReadyEncryptedChannel(channel.id);
    final matches = encrypted.events
        .where(
          (event) =>
              event.eventId == attachment.messageId &&
              event.kind == EncryptedApplicationEventKind.attachment,
        )
        .toList(growable: false);
    if (matches.length != 1) {
      throw const FormatException(
        'The authenticated encrypted attachment event is unavailable.',
      );
    }
    await encrypted.attachments.downloadFile(
      event: matches.single,
      attachmentId: attachment.id,
      plaintextPath: outputPath,
    );
  }

  Future<LinkPreview?> fetchLinkPreviewForSelectedServer(String url) async {
    final server = _serverById(selectedServerId);
    final token = _tokensByServerId[selectedServerId];
    final channel = _channelById(selectedChannelId);

    if (server == null ||
        token == null ||
        channel == null ||
        !channel.allowsPlaintextMessaging) {
      return null;
    }

    final normalizedUrl = url.trim();
    if (normalizedUrl.isEmpty) {
      return null;
    }

    final cacheKey = '${server.id}::$normalizedUrl';
    final existing = _linkPreviewCache[cacheKey];
    if (existing != null) {
      return existing;
    }
    final request = () async {
      try {
        return await _api.fetchLinkPreview(
          baseUrl: server.address,
          token: token,
          channelId: channel.id,
          url: normalizedUrl,
        );
      } catch (_) {
        return null;
      }
    }();
    _linkPreviewCache[cacheKey] = request;
    final preview = await request;
    if (preview == null && identical(_linkPreviewCache[cacheKey], request)) {
      _linkPreviewCache.remove(cacheKey);
    }
    return preview;
  }

  /// Shows the message at once, then delivers it in the background. A
  /// failure is reported on the message itself (see [retryUnsentMessage]),
  /// not thrown.
  Future<void> sendMessage(
    String content, {
    List<String> attachmentIds = const [],
  }) async {
    final text = content.trim();
    if ((text.isEmpty && attachmentIds.isEmpty) || !hasActiveSession) {
      return;
    }

    final server = _serverById(selectedServerId);
    final token = _tokensByServerId[selectedServerId];
    final channel = _channelById(selectedChannelId);

    if (server == null || token == null || channel == null) {
      return;
    }

    if (!channel.hasTextFeed) {
      return;
    }
    final encrypted =
        channel.encryptionMode == ChannelEncryptionMode.e2ee &&
        channel.encryptionVersion == 1;
    if (encrypted && attachmentIds.isNotEmpty) {
      throw StateError(
        'Legacy attachment ids cannot enter an encrypted message.',
      );
    }
    if (!encrypted && !channel.allowsPlaintextMessaging) {
      final error = StateError(
        'This channel requires end-to-end encrypted messaging. '
        'Plaintext was not sent while encryption synchronizes.',
      );
      _lastError = error.message;
      notifyListeners();
      throw error;
    }

    final outgoing = _OutgoingMessage(
      id: encrypted
          ? MlsSendCoordinator.newEventId()
          : 'local_${_localMessageCounter += 1}',
      operationId: encrypted ? MlsSendCoordinator.newOperationId() : null,
      serverId: server.id,
      channelId: channel.id,
      content: text,
      attachmentIds: List.unmodifiable(attachmentIds),
      createdAt: DateTime.now(),
    );
    _outgoingByChannelId.putIfAbsent(channel.id, () => []).add(outgoing);
    notifyListeners();
    await _inSendQueue(server.id, () => _deliverOutgoing(outgoing));
  }

  /// Tries a message marked "Not sent" again.
  Future<void> retryUnsentMessage(ChatMessage message) async {
    final outgoing = _outgoingFor(message);
    if (outgoing == null || !outgoing.failed) return;
    outgoing.failed = false;
    notifyListeners();
    await _inSendQueue(outgoing.serverId, () => _deliverOutgoing(outgoing));
  }

  /// Throws away a message that failed before anything left this device.
  void discardUnsentMessage(ChatMessage message) {
    final outgoing = _outgoingFor(message);
    if (outgoing == null || !outgoing.failed || outgoing.staged) return;
    _outgoingByChannelId[outgoing.channelId]?.remove(outgoing);
    notifyListeners();
  }

  _OutgoingMessage? _outgoingFor(ChatMessage message) {
    for (final item
        in _outgoingByChannelId[message.channelId] ??
            const <_OutgoingMessage>[]) {
      if (item.id == message.id) return item;
    }
    return null;
  }

  Future<T> _inSendQueue<T>(String serverId, Future<T> Function() work) {
    final result = Completer<T>();
    final previous = _sendQueueByServerId[serverId] ?? Future<void>.value();
    _sendQueueByServerId[serverId] = previous.then((_) async {
      try {
        result.complete(await work());
      } catch (error, stackTrace) {
        result.completeError(error, stackTrace);
      }
    });
    return result.future;
  }

  /// Never throws: the outcome lands on the message.
  Future<void> _deliverOutgoing(_OutgoingMessage outgoing) async {
    final tracked = _outgoingByChannelId[outgoing.channelId];
    if (tracked == null || !tracked.contains(outgoing) || outgoing.delivered) {
      return;
    }
    final server = _serverById(outgoing.serverId);
    final token = _tokensByServerId[outgoing.serverId];
    final channel = _channelById(outgoing.channelId);
    MlsChannelRuntime? runtime;
    try {
      if (server == null || token == null || channel == null) {
        throw StateError('This channel is no longer available.');
      }
      final operationId = outgoing.operationId;
      if (operationId != null) {
        runtime = _requireReadyEncryptedChannel(channel.id);
        await _sendEncryptedText(runtime, outgoing, operationId);
        outgoing.delivered = true;
        _lastError = null;
        notifyListeners();
        _speakSentMessage(channel, outgoing.content);
        // The next message need not wait for this. Until it lands the
        // message is drawn from [outgoing]; if it fails, the next sync
        // replaces it.
        unawaited(
          _receiveEncryptedProjection(channel, runtime).catchError((_) {}),
        );
        return;
      }
      final message = await _api.sendMessage(
        baseUrl: server.address,
        token: token,
        channelId: channel.id,
        content: outgoing.content,
        attachmentIds: outgoing.attachmentIds,
      );
      tracked.remove(outgoing);
      _upsertMessage(message);
      _lastError = null;
      notifyListeners();
      _speakSentMessage(
        channel,
        outgoing.content,
        hasImage: outgoing.attachmentIds.isNotEmpty,
      );
      await _persist();
    } catch (error) {
      if (outgoing.delivered) {
        notifyListeners();
        return;
      }
      final operationId = outgoing.operationId;
      if (operationId != null) {
        // Once its ciphertext exists the server may already hold it, so it
        // can only be retried, not thrown away.
        try {
          outgoing.staged =
              runtime != null &&
              await runtime.sender.hasPendingOperation(operationId);
        } catch (_) {
          outgoing.staged = runtime != null;
        }
      }
      outgoing.failed = true;
      _lastError = error.toString();
      notifyListeners();
    }
  }

  Future<void> _sendEncryptedText(
    MlsChannelRuntime runtime,
    _OutgoingMessage outgoing,
    String operationId,
  ) async {
    for (var attempt = 0; ; attempt += 1) {
      try {
        await runtime.send(
          kind: EncryptedApplicationEventKind.message,
          body: {'content': outgoing.content},
          eventId: outgoing.id,
          operationId: operationId,
          createdAt: outgoing.createdAt,
        );
        return;
      } on ApiException catch (error) {
        // The group moved on (someone joined or left) while this was being
        // written: catch up, then encrypt it again for the new epoch.
        if (error.code != 'mls_epoch_conflict' || attempt > 0) rethrow;
        await runtime.receiveNew();
      } on IOException {
        // A kept-open connection the network dropped in the meantime. The
        // operation id makes sending it twice harmless, so try once more
        // on a fresh connection before calling it failed.
        if (attempt > 0) rethrow;
      } on http.ClientException {
        if (attempt > 0) rethrow;
      }
    }
  }

  /// Drops unsent entries the confirmed history now contains.
  void _pruneOutgoing(String channelId) {
    final outgoing = _outgoingByChannelId[channelId];
    if (outgoing == null || outgoing.isEmpty) return;
    final confirmedIds = {
      for (final message
          in _messagesByChannel[channelId] ?? const <ChatMessage>[])
        message.id,
    };
    outgoing.removeWhere((item) => confirmedIds.contains(item.id));
  }

  /// Messages that failed while the server was unreachable go out again.
  void _retryFailedOutgoing(String serverId) {
    for (final list in _outgoingByChannelId.values) {
      for (final item in List.of(list)) {
        if (item.serverId != serverId || !item.failed) continue;
        item.failed = false;
        unawaited(_inSendQueue(serverId, () => _deliverOutgoing(item)));
      }
    }
    notifyListeners();
  }

  /// Brings back, as "Not sent", messages whose send was cut off by the app
  /// closing, so they are visible instead of silently going out later.
  Future<void> _restoreUnsentMessages(
    ChatChannel channel,
    MlsChannelRuntime runtime,
  ) async {
    final unsent = await runtime.sender.unsentTextMessages();
    if (unsent.isEmpty) return;
    final list = _outgoingByChannelId.putIfAbsent(channel.id, () => []);
    for (final item in unsent) {
      if (list.any((existing) => existing.id == item.eventId)) continue;
      list.add(
        _OutgoingMessage(
            id: item.eventId,
            operationId: item.operationId,
            serverId: channel.serverId,
            channelId: channel.id,
            content: item.content,
            attachmentIds: const [],
            createdAt: item.createdAt,
          )
          ..failed = true
          ..staged = true,
      );
    }
  }

  /// Has a message this person just sent in their voice channel's chat read
  /// aloud to the call, when TTS is on for them.
  void _speakSentMessage(
    ChatChannel channel,
    String text, {
    bool hasImage = false,
  }) {
    if (channel.type != ChannelType.voice || channel.enhancedEncryption) return;
    unawaited(tts.speak(text, channelId: channel.id, hasImage: hasImage));
  }

  Future<void> editMessage(ChatMessage target, String content) async {
    final text = content.trim();
    if (!hasActiveSession) {
      return;
    }

    final server = _serverById(selectedServerId);
    final token = _tokensByServerId[selectedServerId];
    final channel = _channelById(target.channelId);

    if (server == null || token == null || channel == null) {
      return;
    }

    if (!channel.hasTextFeed) {
      return;
    }

    try {
      if (channel.encryptionMode == ChannelEncryptionMode.e2ee &&
          channel.encryptionVersion == 1) {
        final encrypted = _requireReadyEncryptedChannel(channel.id);
        await encrypted.send(
          kind: EncryptedApplicationEventKind.edit,
          targetEventId: target.id,
          body: {'content': text},
        );
        _messagesByChannel[channel.id] = await encrypted.projectedMessages();
        _lastError = null;
        notifyListeners();
        await _persist();
        return;
      }
      final message = await _api.updateMessage(
        baseUrl: server.address,
        token: token,
        channelId: channel.id,
        messageId: target.id,
        content: text,
      );

      _upsertMessage(message);
      _lastError = null;
      notifyListeners();
      await _persist();
    } catch (error) {
      _lastError = error.toString();
      notifyListeners();
      rethrow;
    }
  }

  Future<void> deleteMessage(ChatMessage target) async {
    if (!hasActiveSession) {
      return;
    }

    final server = _serverById(selectedServerId);
    final token = _tokensByServerId[selectedServerId];
    final channel = _channelById(target.channelId);

    if (server == null || token == null || channel == null) {
      return;
    }

    if (!channel.hasTextFeed) {
      return;
    }

    try {
      if (channel.encryptionMode == ChannelEncryptionMode.e2ee &&
          channel.encryptionVersion == 1) {
        final encrypted = _requireReadyEncryptedChannel(channel.id);
        await encrypted.send(
          kind: EncryptedApplicationEventKind.delete,
          targetEventId: target.id,
          body: const {},
        );
        _messagesByChannel[channel.id] = await encrypted.projectedMessages();
        _lastError = null;
        notifyListeners();
        await _persist();
        return;
      }
      await _api.deleteMessage(
        baseUrl: server.address,
        token: token,
        channelId: channel.id,
        messageId: target.id,
      );

      _removeMessage(channel.id, target.id);
      _lastError = null;
      notifyListeners();
      await _persist();
    } catch (error) {
      _lastError = error.toString();
      notifyListeners();
      rethrow;
    }
  }

  Future<ServerSettings?> ensureSelectedServerSettingsLoaded() async {
    if (!canManageSelectedServer) {
      return null;
    }

    final cached = _serverSettingsByServerId[selectedServerId];
    if (cached != null) {
      return cached;
    }

    return refreshSelectedServerSettings();
  }

  Future<ServerSettings> refreshSelectedServerSettings() async {
    final server = _serverById(selectedServerId);
    final token = _tokensByServerId[selectedServerId];

    if (server == null || token == null) {
      throw Exception('No active owner session for this node.');
    }

    if (!canManageSelectedServer) {
      throw Exception('Only the node owner can open these controls.');
    }

    _setBusy(true);

    try {
      final settings = await _api.fetchServerSettings(
        baseUrl: server.address,
        token: token,
      );
      _serverSettingsByServerId[server.id] = settings;
      _lastError = null;
      notifyListeners();
      return settings;
    } on ApiException catch (error) {
      _lastError = error.message;
      notifyListeners();
      throw Exception(error.message);
    } finally {
      _setBusy(false);
    }
  }

  Future<T> _withSelectedOwnerServer<T>(
    Future<T> Function(String baseUrl, String token) action,
  ) async {
    final server = _serverById(selectedServerId);
    final token = _tokensByServerId[selectedServerId];
    if (server == null || token == null || !isSelectedServerOwner) {
      throw Exception('Only the server owner can update the server.');
    }
    try {
      return await action(server.address, token);
    } on ApiException catch (error) {
      if (error.statusCode == 404) {
        throw ApiException(
          'This server needs a newer Yappa backend before it can be updated from here. Update it once on the server itself.',
          statusCode: 404,
          code: 'server_update_required',
        );
      }
      rethrow;
    }
  }

  Future<BackendUpdateStatus> fetchSelectedBackendUpdate({
    bool refresh = false,
  }) {
    return _withSelectedOwnerServer(
      (baseUrl, token) => _api.fetchBackendUpdate(
        baseUrl: baseUrl,
        token: token,
        refresh: refresh,
      ),
    );
  }

  Future<BackendUpdateStatus> requestSelectedBackendUpdate() {
    return _withSelectedOwnerServer(
      (baseUrl, token) =>
          _api.requestBackendUpdate(baseUrl: baseUrl, token: token),
    );
  }

  Future<BackendUpdateStatus> setSelectedBackendAutoUpdate(bool enabled) {
    return _withSelectedOwnerServer(
      (baseUrl, token) => _api.setBackendAutoUpdate(
        baseUrl: baseUrl,
        token: token,
        enabled: enabled,
      ),
    );
  }

  Future<ServerStorageStatus> fetchSelectedServerStorage() async {
    final server = _serverById(selectedServerId);
    final token = _tokensByServerId[selectedServerId];
    if (server == null ||
        token == null ||
        !selectedServerPermissions.canManageServer) {
      throw Exception('Your role on this server cannot inspect storage.');
    }
    try {
      return await _api.fetchServerStorage(
        baseUrl: server.address,
        token: token,
      );
    } on ApiException catch (error) {
      if (error.statusCode == 404) {
        throw ApiException(
          'This server needs the current Yappa backend before storage usage can be shown.',
          statusCode: 404,
          code: 'server_update_required',
        );
      }
      throw Exception(error.message);
    } catch (_) {
      throw Exception('Could not reach this server to check storage usage.');
    }
  }

  Future<ChatServer> updateSelectedServerProfile({
    required String name,
    required String description,
    String? accentColor,
    String? iconUrl,
    String? bannerUrl,
    String? brandFont,
    bool setBrandFont = false,
  }) async {
    final server = _serverById(selectedServerId);
    final token = _tokensByServerId[selectedServerId];

    if (server == null || token == null) {
      throw Exception('No active owner session for this node.');
    }

    if (!canManageSelectedServer) {
      throw Exception('Only the node owner can change server details.');
    }

    _setBusy(true);

    try {
      final branding = <String, dynamic>{
        'iconUrl': iconUrl,
        'bannerUrl': bannerUrl,
      };

      if (accentColor != null) {
        branding['accentColor'] = accentColor;
      }

      // Only sent when asked, so saving other branding never clears it.
      if (setBrandFont) {
        branding['font'] = brandFont;
      }

      final updatedServer = await _api.updateServerProfile(
        baseUrl: server.address,
        token: token,
        patch: {'name': name, 'description': description, 'branding': branding},
      );

      _upsertServer(updatedServer);
      _lastError = null;
      notifyListeners();
      await _persist();
      return updatedServer;
    } on ApiException catch (error) {
      _lastError = error.message;
      notifyListeners();
      throw Exception(error.message);
    } finally {
      _setBusy(false);
    }
  }

  Future<ChatServer> uploadSelectedServerBrandingAsset({
    required String slot,
    required File file,
  }) async {
    final server = _serverById(selectedServerId);
    final token = _tokensByServerId[selectedServerId];

    if (server == null || token == null) {
      throw Exception('No active owner session for this node.');
    }

    if (!canManageSelectedServer) {
      throw Exception('Only the node owner can upload branding assets.');
    }

    _setBusy(true);

    try {
      final result = await _api.uploadServerBrandingAsset(
        baseUrl: server.address,
        token: token,
        slot: slot,
        file: file,
      );

      _upsertServer(result.server);
      _lastError = null;
      notifyListeners();
      await _persist();
      return result.server;
    } on ApiException catch (error) {
      _lastError = error.message;
      notifyListeners();
      throw Exception(error.message);
    } finally {
      _setBusy(false);
    }
  }

  Future<ServerSettings> updateSelectedServerSettings({
    required Map<String, dynamic> patch,
  }) async {
    final server = _serverById(selectedServerId);
    final token = _tokensByServerId[selectedServerId];

    if (server == null || token == null) {
      throw Exception('No active owner session for this node.');
    }

    if (!canManageSelectedServer) {
      throw Exception('Only the node owner can change media settings.');
    }

    _setBusy(true);

    try {
      final settings = await _api.updateServerSettings(
        baseUrl: server.address,
        token: token,
        patch: patch,
      );
      _serverSettingsByServerId[server.id] = settings;
      final minLength = settings.displayNameMinLength;
      if (minLength != null) {
        _upsertServer(server.copyWith(displayNameMinLength: minLength));
      }
      _lastError = null;
      notifyListeners();
      return settings;
    } on ApiException catch (error) {
      _lastError = error.message;
      notifyListeners();
      throw Exception(error.message);
    } finally {
      _setBusy(false);
    }
  }

  Future<List<ChatChannel>> createChannelOnSelectedServer({
    required String name,
    required ChannelType type,
    bool placeInCategory = false,
    String? categoryId,
  }) async {
    final server = _serverById(selectedServerId);
    final token = _tokensByServerId[selectedServerId];

    if (server == null || token == null) {
      throw Exception('No active owner session for this node.');
    }

    if (!canManageSelectedServer) {
      throw Exception('Only the node owner can create channels.');
    }

    _setBusy(true);

    try {
      final result = await _api.createChannel(
        baseUrl: server.address,
        token: token,
        name: name,
        type: type.name,
        placeInCategory: placeInCategory,
        categoryId: categoryId,
      );

      _replaceChannelsForServer(server.id, result.channels);
      if (result.layout != null) {
        _channelLayoutByServerId[server.id] = result.layout;
      }
      _selectedChannelId = result.channel.id;
      _selectedApp = null;
      unawaited(_persistSelectedApp());
      if (result.channel.encryptionMode == ChannelEncryptionMode.e2ee &&
          result.channel.encryptionVersion == 1) {
        await _synchronizeEncryptedChannel(
          server: server,
          token: token,
          channel: result.channel,
        );
        _refreshedMessageChannelIds.add(result.channel.id);
      }
      _lastError = null;
      notifyListeners();
      await _persist();
      return result.channels;
    } on ApiException catch (error) {
      _lastError = error.message;
      notifyListeners();
      throw Exception(error.message);
    } finally {
      _setBusy(false);
    }
  }

  Future<void> updateChannelOnSelectedServer({
    required String channelId,
    required String name,
    String? glyph,
    bool? enhancedEncryption,
    VoiceChannelSettings? voiceSettings,
  }) async {
    final server = _serverById(selectedServerId);
    final token = _tokensByServerId[selectedServerId];

    if (server == null || token == null) {
      throw Exception('No active owner session for this node.');
    }

    if (!canManageSelectedServer) {
      throw Exception('Only the node owner can edit channels.');
    }

    _setBusy(true);

    try {
      final result = await _api.updateChannel(
        baseUrl: server.address,
        token: token,
        channelId: channelId,
        name: name,
        glyph: glyph,
        enhancedEncryption: enhancedEncryption,
        voiceSettings: voiceSettings,
      );

      if (enhancedEncryption != null &&
          result.channel.enhancedEncryption != enhancedEncryption) {
        throw ApiException(
          'This server needs updating before it can change enhanced encryption.',
        );
      }
      _replaceChannelsForServer(server.id, result.channels);
      _lastError = null;
      notifyListeners();
      await _persist();
    } on ApiException catch (error) {
      _lastError = error.message;
      notifyListeners();
      throw Exception(error.message);
    } finally {
      _setBusy(false);
    }
  }

  Future<void> deleteChannelOnSelectedServer(String channelId) async {
    final server = _serverById(selectedServerId);
    final token = _tokensByServerId[selectedServerId];

    if (server == null || token == null) {
      throw Exception('No active owner session for this node.');
    }

    if (!canManageSelectedServer) {
      throw Exception('Only the node owner can delete channels.');
    }

    _setBusy(true);

    try {
      final channels = await _api.deleteChannel(
        baseUrl: server.address,
        token: token,
        channelId: channelId,
      );

      _messagesByChannel.remove(channelId);
      _olderMessageCursorByChannel.remove(channelId);
      _forwardMessageCursorByChannel.remove(channelId);
      _newerMessageCursorByChannel.remove(channelId);
      _hasOlderMessagesByChannel.remove(channelId);
      _refreshedMessageChannelIds.remove(channelId);
      // Drop any encrypted-messaging state held for the deleted channel.
      _mlsChannelsByChannelId.remove(channelId);
      _mlsStartupByChannelId.remove(channelId);
      final recovery = _historyRecoveryByChannelId.remove(channelId);
      if (recovery != null) {
        unawaited(recovery.close().catchError((_) {}));
      }
      _replaceChannelsForServer(server.id, channels);
      if (_selectedChannelId == channelId) {
        _selectedChannelId = _firstChannelIdForServer(server.id);
      }
      _lastError = null;
      notifyListeners();
      await _persist();
    } on ApiException catch (error) {
      _lastError = error.message;
      notifyListeners();
      throw Exception(error.message);
    } finally {
      _setBusy(false);
    }
  }

  Future<void> _changeChannelLayout(
    String action,
    Future<ChannelLayoutResult> Function(ChatServer server, String token) send,
  ) async {
    final server = _serverById(selectedServerId);
    final token = _tokensByServerId[selectedServerId];
    if (server == null || token == null) {
      throw Exception('No active owner session for this node.');
    }
    if (!canManageSelectedServer) {
      throw Exception('Only the node owner can $action.');
    }
    try {
      final result = await send(server, token);
      _replaceChannelsForServer(server.id, result.channels);
      _channelLayoutByServerId[server.id] = result.layout;
      _lastError = null;
      notifyListeners();
      await _persist();
    } on ApiException catch (error) {
      if (error.statusCode == 404 && error.code == null) {
        throw Exception(
          'This server needs a Yappa backend update before it can use categories.',
        );
      }
      throw Exception(error.message);
    }
  }

  Future<void> createCategoryOnSelectedServer(String name) =>
      _changeChannelLayout(
        'create categories',
        (server, token) => _api.createCategory(
          baseUrl: server.address,
          token: token,
          name: name,
        ),
      );

  Future<void> renameCategoryOnSelectedServer({
    required String categoryId,
    required String name,
  }) => _changeChannelLayout(
    'rename categories',
    (server, token) => _api.renameCategory(
      baseUrl: server.address,
      token: token,
      categoryId: categoryId,
      name: name,
    ),
  );

  Future<void> deleteCategoryOnSelectedServer(String categoryId) =>
      _changeChannelLayout(
        'delete categories',
        (server, token) => _api.deleteCategory(
          baseUrl: server.address,
          token: token,
          categoryId: categoryId,
        ),
      );

  /// Saves a new order of categories, channels and apps. The move shows at
  /// once and is undone if the server refuses it.
  Future<void> saveSidebarLayoutOnSelectedServer(SidebarLayout layout) async {
    final serverId = selectedServerId;
    final previousChannels = _channelsForServer(serverId);
    final previousLayout = _channelLayoutByServerId[serverId];
    final optimistic = layout.applyTo(previousChannels);
    _replaceChannelsForServer(serverId, optimistic.channels);
    _channelLayoutByServerId[serverId] = optimistic.layout;
    notifyListeners();
    try {
      await _changeChannelLayout(
        'rearrange channels',
        (server, token) => _api.saveChannelLayout(
          baseUrl: server.address,
          token: token,
          layout: layout.toRequestBody(),
        ),
      );
    } catch (_) {
      if (_serverById(serverId) != null &&
          identical(_channelLayoutByServerId[serverId], optimistic.layout)) {
        _replaceChannelsForServer(serverId, previousChannels);
        _channelLayoutByServerId[serverId] = previousLayout;
        notifyListeners();
      }
      rethrow;
    }
  }

  Future<void> forgetCurrentServerSession() async {
    final serverId =
        _activeServerId ??
        (_selectedServerId != null && _selectedServerId!.isNotEmpty
            ? _selectedServerId
            : null);

    if (serverId == null) {
      return;
    }

    final server = _serverById(serverId);
    final token = _tokensByServerId[serverId];

    if (server != null && token != null) {
      try {
        await _api.logout(baseUrl: server.address, token: token);
      } catch (_) {}
    }
    // Decrypted previews live in memory only; a sign-out drops them.
    DecryptedAttachmentCache.instance.clear();

    _tokensByServerId.remove(serverId);
    _rememberedUsersByServer.remove(serverId);
    _permissionsByServerId.remove(serverId);
    _serverSettingsByServerId.remove(serverId);
    _userIdByServerId.remove(serverId);
    _voiceDeckStatesByServerId.remove(serverId);
    _localVoiceStateByServerId.remove(serverId);
    await _closeMlsRuntime(serverId);

    if (_activeServerId == serverId) {
      _disconnectRealtime();
      _voiceOfferInFlightPeerIds.clear();
      _activeServerId = null;
      _currentUsername = null;
    }

    notifyListeners();
    await _persist();
  }

  Future<void> addServerNode({required String address, String? name}) async {
    _setBusy(true);

    try {
      NodeHandshakeResult result;
      ChatServer server;
      try {
        result = await _api.handshake(address);
        server = result.server.copyWith(
          publicAddress: _api.isPrivateOrDevelopmentAddress(address)
              ? ''
              : result.server.address,
        );
      } catch (publicError) {
        final expectedAdvertisedAddress = _api.advertisedHostForAddress(
          address,
        );
        if (_api.isPrivateOrDevelopmentAddress(address) ||
            expectedAdvertisedAddress.isEmpty) {
          rethrow;
        }
        final discovered = await _api.discoverLanServer(
          expectedAdvertisedAddress: expectedAdvertisedAddress,
        );
        if (discovered == null) rethrow;
        final publicBaseUrl = _api.normalizeBaseUrl(address);
        _api.setLanRoute(
          publicBaseUrl: publicBaseUrl,
          lanHost: discovered.host,
          lanTlsPort: discovered.tlsPort,
        );
        result = await _api.handshake(publicBaseUrl);
        if (result.server.id != discovered.serverId ||
            result.server.identityPublicKey != discovered.publicKey) {
          throw ApiException(
            'The discovered server did not keep the same identity.',
            code: 'server_identity_changed',
          );
        }
        server = result.server.copyWith(
          address: publicBaseUrl,
          publicAddress: publicBaseUrl,
          lanAddress: discovered.host,
          lanTlsPort: discovered.tlsPort,
          identityPublicKey: discovered.publicKey,
        );
      }

      _upsertServer(server);
      _replaceChannelsForServer(server.id, result.channels);
      _localVoiceStateByServerId.putIfAbsent(
        server.id,
        () => const VoicePresenceState.defaults(),
      );

      _selectedServerId = server.id;
      _selectedChannelId = _firstChannelIdForServer(server.id);

      final token = _tokensByServerId[server.id];
      if (token != null) {
        await _restoreSession(server.id, reconnectRealtime: true);
      } else {
        _disconnectRealtime();
        _activeServerId = null;
        _currentUsername = null;
      }

      _lastError = null;
      notifyListeners();
      await _persist();
    } on ApiException catch (error) {
      throw Exception(error.message);
    } finally {
      _setBusy(false);
    }
  }

  Future<void> removeServerNode(String serverId) async {
    final server = _serverById(serverId);
    final token = _tokensByServerId[serverId];

    if (server != null && token != null) {
      try {
        await _api.logout(baseUrl: server.address, token: token);
      } catch (_) {}
    }
    // Decrypted previews live in memory only; a sign-out drops them.
    DecryptedAttachmentCache.instance.clear();

    final removedChannelIds = _channels
        .where((channel) => channel.serverId == serverId)
        .map((channel) => channel.id)
        .toList();

    _servers.removeWhere((server) => server.id == serverId);
    _channels.removeWhere((channel) => channel.serverId == serverId);

    for (final channelId in removedChannelIds) {
      _messagesByChannel.remove(channelId);
      _olderMessageCursorByChannel.remove(channelId);
      _forwardMessageCursorByChannel.remove(channelId);
      _newerMessageCursorByChannel.remove(channelId);
      _hasOlderMessagesByChannel.remove(channelId);
      _refreshedMessageChannelIds.remove(channelId);
    }

    _membersByServer.remove(serverId);
    _channelLayoutByServerId.remove(serverId);
    _tokensByServerId.remove(serverId);
    _rememberedUsersByServer.remove(serverId);
    _permissionsByServerId.remove(serverId);
    _serverSettingsByServerId.remove(serverId);
    _userIdByServerId.remove(serverId);
    _voiceDeckStatesByServerId.remove(serverId);
    _localVoiceStateByServerId.remove(serverId);
    await _closeMlsRuntime(serverId);

    if (_activeServerId == serverId) {
      _disconnectRealtime();
      _voiceOfferInFlightPeerIds.clear();
      _activeServerId = null;
      _currentUsername = null;
    }

    if (_selectedServerId == serverId) {
      _selectedServerId = null;
      _selectedChannelId = null;
    } else if (_selectedChannelId != null &&
        removedChannelIds.contains(_selectedChannelId)) {
      _selectedChannelId = _selectedServerId == null
          ? null
          : _firstChannelIdForServer(_selectedServerId!);
    }

    notifyListeners();
    await _persist();
  }

  @override
  void dispose() {
    presenceNotifications.removeListener(notifyListeners);
    presenceNotifications.dispose();
    _voiceMemberVolumePersistTimer?.cancel();
    _voiceActivityReleaseTimer?.cancel();
    // Also tells a retry that is waiting on the server to leave it be.
    _unreachableServerId = null;
    _stopSessionRetry();
    _disconnectRealtime();
    _micInput.removeListener(_handleMicInputChanged);
    _micInput.meter.removeListener(_syncVoiceActivityFromMic);
    _voiceTransport.removeListener(_handleVoiceTransportChanged);
    _micInput.dispose();
    _voiceTransport.dispose();
    _singAlong.dispose();
    dj.removeListener(_handleDjChanged);
    dj.dispose();
    tts.dispose();
    agents.removeListener(_handleAgentsChanged);
    agents.dispose();
    watch.removeListener(_handleWatchChanged);
    watch.dispose();
    for (final runtime in _mlsRuntimesByServerId.values) {
      unawaited(runtime.close());
    }
    for (final opening in _mlsRuntimeFuturesByServerId.values) {
      unawaited(opening.then((runtime) => runtime.close()).catchError((_) {}));
    }
    _mlsRuntimesByServerId.clear();
    _mlsRuntimeFuturesByServerId.clear();
    _mlsChannelsByChannelId.clear();
    _mlsStartupByChannelId.clear();
    super.dispose();
  }

  Future<void> _restoreSession(
    String serverId, {
    required bool reconnectRealtime,
    bool notify = true,
    bool Function()? stillWanted,
  }) async {
    var server = _serverById(serverId);
    var token = _tokensByServerId[serverId];

    if (server == null || token == null) {
      throw Exception('Missing saved session.');
    }

    server = await _resolveVerifiedServerRoute(server);
    final identity = await _api.verifyServerIdentity(
      baseUrl: server.address,
      expectedServerId: server.id,
      expectedPublicKey: server.identityPublicKey,
    );
    if (server.identityPublicKey.isEmpty) {
      _upsertServer(server.copyWith(identityPublicKey: identity.publicKey));
      await _persist();
    }

    if (!_registeredMediaDeviceServerIds.contains(serverId)) {
      await _registerMediaDeviceForSession(
        server: server,
        token: token,
        username: _rememberedUsersByServer[serverId] ?? '',
      );
      _registeredMediaDeviceServerIds.add(serverId);
    }

    if (!_rotatedSessionServerIds.contains(serverId)) {
      final rotatedToken = await _api.rotateSession(
        baseUrl: server.address,
        token: token,
      );
      if (rotatedToken.isEmpty) {
        throw Exception('The server returned an invalid rotated session.');
      }
      token = rotatedToken;
      _tokensByServerId[serverId] = rotatedToken;
      await _persist();
      _rotatedSessionServerIds.add(serverId);
    }

    final me = await _api.fetchMe(baseUrl: server.address, token: token);
    if (me.server.id != server.id) {
      throw ApiException(
        'The session response came from a different Yappa server.',
        code: 'server_identity_changed',
      );
    }
    if (stillWanted != null && !stillWanted()) return;

    _upsertServer(me.server.copyWith(identityPublicKey: identity.publicKey));
    _replaceChannelsForServer(me.server.id, me.channels);
    _rememberedUsersByServer[me.server.id] = me.user.username;
    _permissionsByServerId[me.server.id] = me.permissions;
    _userIdByServerId[me.server.id] = me.user.id;
    _localVoiceStateByServerId[me.server.id] = me.user.voiceState;
    await _registerHistoryRecoveryKeyForSession(
      server: me.server,
      token: token,
    );

    if (me.permissions.canManageServer) {
      try {
        _serverSettingsByServerId[me.server.id] = await _api
            .fetchServerSettings(baseUrl: me.server.address, token: token);
      } catch (_) {}
    } else {
      _serverSettingsByServerId.remove(me.server.id);
    }

    _activateSession(
      serverId: me.server.id,
      username: me.user.username,
      notify: false,
    );

    await _loadMembers(serverId: me.server.id, token: token);
    await _loadInitialMessagesForServer(me.server.id, token);
    unawaited(_prewarmEncryptedChannels(me.server.id, token));

    if (reconnectRealtime) {
      _connectRealtime(me.server.id, token);
    }

    _lastError = null;
    _unreachableServerId = null;
    _stopSessionRetry();

    if (notify) {
      notifyListeners();
    }

    await _persist();
  }

  Future<void> _registerMediaDeviceForSession({
    required ChatServer server,
    required String token,
    required String username,
  }) async {
    if (username.trim().isEmpty) {
      throw ApiException(
        'The saved session is missing its account identity.',
        code: 'missing_saved_username',
      );
    }
    final challenge = await _api.fetchYuidChallenge(baseUrl: server.address);
    if (challenge.serverId != server.id) {
      throw ApiException(
        'The media device challenge came from a different Yappa server.',
        code: 'server_identity_changed',
      );
    }
    final yuidProof = await _yuidIdentity.buildAuthProof(
      serverId: challenge.serverId,
      username: username,
      nonce: challenge.nonce,
    );
    final mediaDevice = await _mediaDeviceIdentity.getOrCreateIdentity();
    final mediaSignature = await _yuidIdentity.signMediaDeviceAuthorization(
      serverId: challenge.serverId,
      username: username,
      nonce: challenge.nonce,
      deviceId: mediaDevice.deviceId,
      mediaPublicKey: mediaDevice.publicKeyBase64Url,
    );
    await _api.registerMediaDevice(
      baseUrl: server.address,
      token: token,
      yuidPublicKey: yuidProof.publicKeyBase64Url,
      yuidSignature: yuidProof.signatureBase64Url,
      yuidNonce: challenge.nonce,
      mediaDeviceId: mediaDevice.deviceId,
      mediaPublicKey: mediaDevice.publicKeyBase64Url,
      mediaDeviceSignature: mediaSignature,
    );
  }

  Future<void> _registerHistoryRecoveryKeyForSession({
    required ChatServer server,
    required String token,
  }) async {
    if (_registeredHistoryRecoveryServerIds.contains(server.id) ||
        !_channelsForServer(server.id).any(
          (channel) =>
              channel.hasTextFeed &&
              channel.encryptionMode == ChannelEncryptionMode.e2ee &&
              channel.encryptionVersion == 1,
        )) {
      return;
    }
    final mediaDevice = await _mediaDeviceIdentity.getOrCreateIdentity();
    await HistoryRecoveryKeyService(
      api: _api,
      recoveryIdentity: _historyRecoveryIdentity,
      yuidIdentity: _yuidIdentity,
      baseUrl: server.address,
      token: token,
      serverId: server.id,
      deviceId: mediaDevice.deviceId,
    ).registerAndVerify();
    _registeredHistoryRecoveryServerIds.add(server.id);
  }

  Future<ChatServer> _resolveVerifiedServerRoute(ChatServer server) async {
    final candidates = <String>[];
    for (final value in [server.publicAddress, server.address]) {
      final candidate = value.trim();
      if (candidate.isNotEmpty && !candidates.contains(candidate)) {
        candidates.add(candidate);
      }
    }

    Object? lastError;
    for (final candidate in candidates) {
      try {
        final normalizedCandidate = _api.normalizeBaseUrl(candidate);
        // Probe the address itself without dropping the LAN route first:
        // requests made meanwhile (a kick, joining a call) keep working, and
        // a failed probe can't leave them dialing an address that refuses.
        final identity = await _api.verifyServerIdentity(
          baseUrl: normalizedCandidate,
          expectedServerId: server.id,
          expectedPublicKey: server.identityPublicKey,
          direct: true,
        );
        _api.clearLanRoute(normalizedCandidate);
        final updated = server.copyWith(
          address: normalizedCandidate,
          publicAddress: server.publicAddress.trim().isEmpty
              ? server.publicAddress
              : normalizedCandidate,
          identityPublicKey: identity.publicKey,
        );
        _upsertServer(updated);
        await _persist();
        return updated;
      } catch (error) {
        lastError = error;
      }
    }

    final secureBaseUrl = server.publicAddress.trim().isNotEmpty
        ? server.publicAddress
        : server.address;
    if (server.lanAddress.trim().isNotEmpty &&
        server.lanTlsPort != null &&
        Uri.tryParse(secureBaseUrl)?.scheme == 'https') {
      try {
        _api.setLanRoute(
          publicBaseUrl: secureBaseUrl,
          lanHost: server.lanAddress,
          lanTlsPort: server.lanTlsPort!,
        );
        final identity = await _api.verifyServerIdentity(
          baseUrl: secureBaseUrl,
          expectedServerId: server.id,
          expectedPublicKey: server.identityPublicKey,
        );
        final updated = server.copyWith(
          address: secureBaseUrl,
          identityPublicKey: identity.publicKey,
        );
        _upsertServer(updated);
        await _persist();
        return updated;
      } catch (error) {
        // Keep the saved LAN route. The realtime socket keeps reconnecting
        // over it on its own, so when the server was only restarting, HTTP
        // requests must keep using it too or every request dials the public
        // address (which home routers often refuse from inside) until Yappa
        // is restarted. Discovery below replaces it if the server moved.
        lastError = error;
      }
    }

    final discovered = await _api.discoverLanServer(
      expectedServerId: server.id,
      expectedPublicKey: server.identityPublicKey,
      expectedAdvertisedAddress: server.publicAddress.trim().isEmpty
          ? ''
          : _api.advertisedHostForAddress(server.publicAddress),
    );
    if (discovered != null) {
      final discoveredSecureBaseUrl = _api.secureBaseUrlForDiscoveredRoute(
        savedBaseUrl: secureBaseUrl,
        advertisedAddress: discovered.advertisedAddress,
      );
      _api.setLanRoute(
        publicBaseUrl: discoveredSecureBaseUrl,
        lanHost: discovered.host,
        lanTlsPort: discovered.tlsPort,
      );
      final identity = await _api.verifyServerIdentity(
        baseUrl: discoveredSecureBaseUrl,
        expectedServerId: server.id,
        expectedPublicKey: server.identityPublicKey,
      );
      final updated = server.copyWith(
        address: discoveredSecureBaseUrl,
        publicAddress: discoveredSecureBaseUrl,
        lanAddress: discovered.host,
        lanTlsPort: discovered.tlsPort,
        identityPublicKey: identity.publicKey,
      );
      _upsertServer(updated);
      await _persist();
      return updated;
    }

    if (lastError != null) throw lastError;
    throw ApiException(
      'No verified route to this Yappa server is available.',
      code: 'server_unreachable',
    );
  }

  Future<List<DeviceSession>> fetchCurrentDeviceSessions() async {
    final server = selectedServer;
    final token = _tokensByServerId[server.id];
    if (server.id.isEmpty || token == null) {
      throw Exception('No active session.');
    }
    return _api.fetchSessions(baseUrl: server.address, token: token);
  }

  Future<void> revokeDeviceSession(DeviceSession session) async {
    final server = selectedServer;
    final token = _tokensByServerId[server.id];
    if (server.id.isEmpty || token == null) {
      throw Exception('No active session.');
    }

    final revokedCurrent = await _api.revokeSession(
      baseUrl: server.address,
      token: token,
      sessionId: session.id,
    );
    if (revokedCurrent) {
      _handleSessionRestoreFailure(
        server.id,
        ApiException(
          'This device session was revoked.',
          statusCode: 401,
          code: 'session_revoked',
        ),
      );
      await _persist();
      notifyListeners();
    }
  }

  void _handleSessionRestoreFailure(String serverId, Object error) {
    _sessionRetryTimer?.cancel();
    // The banner can't tell a timeout from a refused connection or a bad
    // certificate, so keep the real reason. Repeats are written once.
    final description = '$serverId: $error';
    if (description != _lastRecordedRestoreError) {
      _lastRecordedRestoreError = description;
      ErrorLog.record(error, null, context: 'server connection failed');
    }
    final identityRejected =
        error is ApiException &&
        (error.code == 'server_identity_changed' ||
            error.code == 'server_identity_invalid');
    if (identityRejected) {
      _disconnectRealtime();
      _activeServerId = null;
      _currentUsername = null;
      _unreachableServerId = serverId;
      _lastError = error.message;
      return;
    }

    final sessionRejected =
        error is ApiException &&
        (error.statusCode == 401 || error.statusCode == 403);

    if (sessionRejected) {
      _tokensByServerId.remove(serverId);
      _rememberedUsersByServer.remove(serverId);
      _permissionsByServerId.remove(serverId);
      _serverSettingsByServerId.remove(serverId);
      _userIdByServerId.remove(serverId);
      _voiceDeckStatesByServerId.remove(serverId);
      _localVoiceStateByServerId.remove(serverId);
      _unreachableServerId = null;

      if (_activeServerId == serverId) {
        _disconnectRealtime();
        _activeServerId = null;
        _currentUsername = null;
      }
      _lastError = error.message;
      return;
    }

    final rememberedUsername = _rememberedUsersByServer[serverId];
    if (rememberedUsername != null && _serverById(serverId) != null) {
      _activateSession(
        serverId: serverId,
        username: rememberedUsername,
        notify: false,
      );
    }
    _unreachableServerId = serverId;
    _lastError =
        'This server is unreachable right now. Yappa will keep trying, or you can retry now.';
    _scheduleSessionRetry(serverId);
  }

  static const List<int> _sessionRetryDelaysSeconds = [2, 5, 10, 20, 30];

  /// Tries a failed session check again by itself. The realtime socket only
  /// reconnects on its own once it has been opened, which happens after the
  /// check passes, so without this a server that was down for a moment while
  /// Yappa started stayed "unreachable" until someone pressed Retry.
  void _scheduleSessionRetry(String serverId) {
    _sessionRetryTimer?.cancel();
    final step = _sessionRetryCount.clamp(
      0,
      _sessionRetryDelaysSeconds.length - 1,
    );
    _sessionRetryCount += 1;
    _sessionRetryTimer = Timer(
      Duration(seconds: _sessionRetryDelaysSeconds[step]),
      () => unawaited(_retrySession(serverId)),
    );
  }

  void _stopSessionRetry() {
    _sessionRetryTimer?.cancel();
    _sessionRetryCount = 0;
    _lastRecordedRestoreError = null;
  }

  Future<void> _retrySession(String serverId) async {
    bool stillWanted() =>
        _unreachableServerId == serverId &&
        selectedServerId == serverId &&
        _tokensByServerId.containsKey(serverId);
    if (!stillWanted()) {
      _stopSessionRetry();
      return;
    }
    if (_isBusy) {
      // A manual retry or a sign-in is already talking to the server.
      _scheduleSessionRetry(serverId);
      return;
    }
    try {
      await _restoreSession(
        serverId,
        reconnectRealtime: true,
        stillWanted: stillWanted,
      );
    } catch (error) {
      if (!stillWanted()) return;
      _handleSessionRestoreFailure(serverId, error);
      notifyListeners();
      await _persist();
    }
  }

  Future<String?> updateCurrentUserProfile({
    required String displayName,
    String? avatarSource,
    bool updateAvatar = false,
  }) async {
    final serverId = selectedServerId;
    final server = _serverById(serverId);
    final token = _tokensByServerId[serverId];
    final username = _currentUsername;
    if (serverId.isEmpty ||
        server == null ||
        token == null ||
        username == null) {
      return 'Sign in before editing your profile.';
    }

    final cleaned = displayName.trim();
    if (!server.acceptsDisplayName(cleaned)) {
      return 'Display name must be ${server.displayNameLengthLabel}.';
    }

    try {
      final updatedUser = await _api.updateCurrentUserSettings(
        baseUrl: server.address,
        token: token,
        displayName: cleaned,
        avatarUrl: updateAvatar
            ? (avatarSource == null || avatarSource.trim().isEmpty
                  ? null
                  : avatarSource)
            : ApiClient.avatarUnspecified,
      );

      final members = List<Member>.from(
        _membersByServer[serverId] ?? const <Member>[],
      );
      final userId = _userIdByServerId[serverId];
      final requestedAvatar = updateAvatar
          ? (avatarSource == null || avatarSource.trim().isEmpty
                ? null
                : avatarSource)
          : null;
      var replaced = false;
      for (var i = 0; i < members.length; i++) {
        final member = members[i];
        if ((userId != null && member.id == userId) ||
            member.username == username) {
          members[i] = _mergeProfileUpdate(
            member,
            updatedUser,
            requestedDisplayName: cleaned,
            requestedAvatar: requestedAvatar,
            avatarWasUpdated: updateAvatar,
          );
          replaced = true;
        }
      }
      if (!replaced) {
        members.add(updatedUser);
      }
      _membersByServer[serverId] = members;
      notifyListeners();
      await _persist();
      return null;
    } on ApiException catch (error) {
      return error.message;
    } catch (_) {
      return 'Could not update your profile right now.';
    }
  }

  /// Sets the current user's profile picture from the picked file's [bytes],
  /// or removes it when [bytes] is null.
  Future<String?> updateCurrentUserAvatar({
    Uint8List? bytes,
    String fileName = 'avatar',
  }) async {
    final serverId = selectedServerId;
    final server = _serverById(serverId);
    final token = _tokensByServerId[serverId];
    final username = _currentUsername;
    if (serverId.isEmpty ||
        server == null ||
        token == null ||
        username == null) {
      return 'Sign in before editing your profile.';
    }

    try {
      final Member updatedUser;
      if (bytes == null) {
        updatedUser = await _api.updateCurrentUserSettings(
          baseUrl: server.address,
          token: token,
          avatarUrl: null,
        );
      } else {
        updatedUser = await _api.uploadCurrentUserAvatar(
          baseUrl: server.address,
          token: token,
          bytes: bytes,
          fileName: fileName,
        );
      }

      final members = List<Member>.from(
        _membersByServer[serverId] ?? const <Member>[],
      );
      final userId = _userIdByServerId[serverId];
      var replaced = false;
      for (var i = 0; i < members.length; i++) {
        final member = members[i];
        if ((userId != null && member.id == userId) ||
            member.username == username) {
          members[i] = _mergeProfileUpdate(
            member,
            updatedUser,
            requestedAvatar: updatedUser.avatarUrl,
            avatarWasUpdated: true,
          );
          replaced = true;
        }
      }
      if (!replaced) {
        members.add(updatedUser);
      }
      _membersByServer[serverId] = members;
      notifyListeners();
      await _persist();
      return null;
    } on ApiException catch (error) {
      if (error.statusCode == 404 && error.code != 'user_not_found') {
        return 'This server needs updating before it can take profile '
            'pictures. Ask its owner to update it in Server Admin.';
      }
      return error.message;
    } catch (_) {
      return 'Could not update your profile picture right now.';
    }
  }

  /// Saves the bundled fonts used for the current user's name and messages
  /// on the selected server. Null means "use each reader's own font".
  Future<String?> updateCurrentUserFonts({
    required String? nameFont,
    required String? messageFont,
  }) async {
    final serverId = selectedServerId;
    final server = _serverById(serverId);
    final token = _tokensByServerId[serverId];
    final username = _currentUsername;
    if (serverId.isEmpty ||
        server == null ||
        token == null ||
        username == null) {
      return 'Sign in before editing your profile.';
    }

    try {
      final updatedUser = await _api.updateCurrentUserSettings(
        baseUrl: server.address,
        token: token,
        nameFont: nameFont,
        messageFont: messageFont,
      );
      final members = List<Member>.from(
        _membersByServer[serverId] ?? const <Member>[],
      );
      final userId = _userIdByServerId[serverId];
      var replaced = false;
      for (var i = 0; i < members.length; i++) {
        final member = members[i];
        if ((userId != null && member.id == userId) ||
            member.username == username) {
          members[i] = member.copyWith(
            nameFont: updatedUser.nameFont,
            messageFont: updatedUser.messageFont,
            clearNameFont: updatedUser.nameFont == null,
            clearMessageFont: updatedUser.messageFont == null,
          );
          replaced = true;
        }
      }
      if (!replaced) members.add(updatedUser);
      _membersByServer[serverId] = members;
      notifyListeners();
      await _persist();
      return null;
    } on ApiException catch (error) {
      // An older backend ignores the font fields and reports an empty patch,
      // and rejects font ids it does not know yet.
      if (error.code == 'missing_profile_patch' ||
          error.code == 'invalid_name_font' ||
          error.code == 'invalid_message_font') {
        return 'This server needs a newer Yappa backend for profile fonts.';
      }
      return error.message;
    } catch (_) {
      return 'Could not update your fonts right now.';
    }
  }

  Member _mergeProfileUpdate(
    Member existing,
    Member response, {
    String? requestedDisplayName,
    String? requestedAvatar,
    bool avatarWasUpdated = false,
  }) {
    final responseName = response.name.trim();
    return existing.copyWith(
      name:
          requestedDisplayName ??
          (responseName.isEmpty ? existing.name : responseName),
      avatarUrl: avatarWasUpdated
          ? requestedAvatar
          : (response.avatarUrl ?? existing.avatarUrl),
      clearAvatarUrl: avatarWasUpdated && requestedAvatar == null,
      role: response.role.trim().isEmpty ? existing.role : response.role,
    );
  }

  Future<void> _loadMembers({
    required String serverId,
    required String token,
  }) async {
    final server = _serverById(serverId);
    if (server == null) return;

    final members = await _api.fetchMembers(
      baseUrl: server.address,
      token: token,
    );

    _membersByServer[serverId] = _applyLocalProfilesToMembers(
      serverId,
      members,
    );
  }

  Future<void> _loadInitialMessagesForServer(
    String serverId,
    String token,
  ) async {
    final server = _serverById(serverId);
    if (server == null) return;

    final channels = _channelsForServer(
      serverId,
    ).where((channel) => channel.type == ChannelType.text).toList();

    if (channels.isEmpty) {
      return;
    }

    final targetChannelId =
        (_selectedServerId == serverId &&
            _selectedChannelId != null &&
            _selectedChannelId!.isNotEmpty)
        ? _selectedChannelId!
        : channels.first.id;

    final targetChannel = _channelById(targetChannelId);
    if (targetChannel == null || !targetChannel.hasTextFeed) {
      return;
    }

    if (targetChannel.encryptionMode == ChannelEncryptionMode.e2ee &&
        targetChannel.encryptionVersion == 1) {
      await _synchronizeEncryptedChannel(
        server: server,
        token: token,
        channel: targetChannel,
      );
      return;
    }
    if (!targetChannel.allowsPlaintextMessaging) return;
    await _refreshPlaintextMessageHistory(
      server: server,
      token: token,
      channel: targetChannel,
    );

    _refreshedMessageChannelIds.add(targetChannel.id);
  }

  Future<void> _refreshPlaintextMessageHistory({
    required ChatServer server,
    required String token,
    required ChatChannel channel,
  }) async {
    await _catchUpPlaintextMessageHistory(
      server: server,
      token: token,
      channel: channel,
    );
    // Catching up only fetches what is new, so messages kept from earlier
    // still carry their old, possibly expired attachment links.
    _renewAttachmentLinksIfExpiring(channel.id);
  }

  Future<void> _catchUpPlaintextMessageHistory({
    required ChatServer server,
    required String token,
    required ChatChannel channel,
  }) async {
    final cached = List<ChatMessage>.from(
      _messagesByChannel[channel.id] ?? const <ChatMessage>[],
    );
    final savedForwardCursor = _forwardMessageCursorByChannel[channel.id];
    if (cached.isEmpty || savedForwardCursor == null) {
      final page = await _api.fetchMessages(
        baseUrl: server.address,
        token: token,
        channelId: channel.id,
      );
      _replaceMessageHistoryPage(channel.id, page);
      return;
    }

    try {
      var active = cached;
      final viewingOlderWindow = _newerMessageCursorByChannel.containsKey(
        channel.id,
      );
      final originallyCachedIds = cached.map((message) => message.id).toSet();
      var cursor = savedForwardCursor;
      final seenCursors = <String>{};
      while (true) {
        if (!seenCursors.add(cursor)) {
          throw ApiException(
            'The server repeated a message history cursor.',
            code: 'invalid_history_response',
          );
        }
        final page = await _api.fetchMessages(
          baseUrl: server.address,
          token: token,
          channelId: channel.id,
          cursor: cursor,
          limit: 100,
        );
        if (page.direction != 'after') {
          throw ApiException(
            'The server returned the wrong message history direction.',
            code: 'invalid_history_response',
          );
        }
        if (page.messages.isNotEmpty && !viewingOlderWindow) {
          final byId = <String, ChatMessage>{
            for (final message in active) message.id: message,
            for (final message in page.messages) message.id: message,
          };
          active = byId.values.toList()
            ..sort((left, right) => left.sentAt.compareTo(right.sentAt));
          if (active.length > _activeMessagesPerChannel) {
            active = active.sublist(active.length - _activeMessagesPerChannel);
            _hasOlderMessagesByChannel[channel.id] = true;
            _olderMessageCursorByChannel[channel.id] = page.backwardCursor!;
          }
        }
        if (page.messages.isNotEmpty) {
          _forwardMessageCursorByChannel[channel.id] = page.forwardCursor!;
        }
        if (!page.hasMore) {
          break;
        }
        cursor = page.nextCursor!;
      }
      if (!viewingOlderWindow) {
        final live = List<ChatMessage>.from(
          _messagesByChannel[channel.id] ?? const <ChatMessage>[],
        );
        final liveIds = live.map((message) => message.id).toSet();
        active.removeWhere(
          (message) =>
              originallyCachedIds.contains(message.id) &&
              !liveIds.contains(message.id),
        );
        final merged =
            <String, ChatMessage>{
                for (final message in active) message.id: message,
                for (final message in live) message.id: message,
              }.values.toList()
              ..sort((left, right) => left.sentAt.compareTo(right.sentAt));
        _messagesByChannel[channel.id] =
            merged.length > _activeMessagesPerChannel
            ? merged.sublist(merged.length - _activeMessagesPerChannel)
            : merged;
      }
    } on ApiException catch (error) {
      if (error.code != 'invalid_history_cursor') rethrow;
      _forwardMessageCursorByChannel.remove(channel.id);
      _olderMessageCursorByChannel.remove(channel.id);
      _newerMessageCursorByChannel.remove(channel.id);
      _hasOlderMessagesByChannel.remove(channel.id);
      final page = await _api.fetchMessages(
        baseUrl: server.address,
        token: token,
        channelId: channel.id,
      );
      _replaceMessageHistoryPage(channel.id, page);
    }
  }

  Future<void> loadOlderSelectedMessages() async {
    final channel = selectedChannel;
    final server = _serverById(selectedServerId);
    final token = _tokensByServerId[selectedServerId];
    final cursor = _olderMessageCursorByChannel[channel.id];
    final current = _messagesByChannel[channel.id] ?? const <ChatMessage>[];
    if (server == null ||
        token == null ||
        !channel.hasTextFeed ||
        !channel.allowsPlaintextMessaging ||
        _hasOlderMessagesByChannel[channel.id] != true ||
        cursor == null ||
        _loadingOlderMessageChannelIds.contains(channel.id)) {
      return;
    }

    _loadingOlderMessageChannelIds.add(channel.id);
    notifyListeners();
    try {
      final remaining = _activeMessagesPerChannel - current.length;
      final page = await _api.fetchMessages(
        baseUrl: server.address,
        token: token,
        channelId: channel.id,
        cursor: cursor,
        limit: remaining > 0 ? remaining.clamp(1, 100) : 100,
      );
      if (page.direction != 'before') {
        throw ApiException(
          'The server returned the wrong message history direction.',
          code: 'invalid_history_response',
        );
      }
      final byId = <String, ChatMessage>{
        for (final message in page.messages) message.id: message,
        for (final message in current) message.id: message,
      };
      final merged = byId.values.toList()
        ..sort((left, right) => left.sentAt.compareTo(right.sentAt));
      if (merged.length > _activeMessagesPerChannel) {
        merged.removeRange(_activeMessagesPerChannel, merged.length);
        _newerMessageCursorByChannel[channel.id] = await _api
            .createMessageHistoryCursor(
              baseUrl: server.address,
              token: token,
              channelId: channel.id,
              messageId: merged.last.id,
              direction: 'after',
            );
      }
      _messagesByChannel[channel.id] = merged;
      _hasOlderMessagesByChannel[channel.id] = page.hasMore;
      if (page.nextCursor == null) {
        _olderMessageCursorByChannel.remove(channel.id);
      } else {
        _olderMessageCursorByChannel[channel.id] = page.nextCursor!;
      }
      await _persist();
    } finally {
      _loadingOlderMessageChannelIds.remove(channel.id);
      notifyListeners();
    }
  }

  Future<void> loadNewerSelectedMessages() async {
    final channel = selectedChannel;
    final server = _serverById(selectedServerId);
    final token = _tokensByServerId[selectedServerId];
    final cursor = _newerMessageCursorByChannel[channel.id];
    final current = _messagesByChannel[channel.id] ?? const <ChatMessage>[];
    if (server == null ||
        token == null ||
        !channel.hasTextFeed ||
        !channel.allowsPlaintextMessaging ||
        cursor == null ||
        _loadingNewerMessageChannelIds.contains(channel.id)) {
      return;
    }

    _loadingNewerMessageChannelIds.add(channel.id);
    notifyListeners();
    try {
      final page = await _api.fetchMessages(
        baseUrl: server.address,
        token: token,
        channelId: channel.id,
        cursor: cursor,
        limit: 100,
      );
      if (page.direction != 'after') {
        throw ApiException(
          'The server returned the wrong message history direction.',
          code: 'invalid_history_response',
        );
      }
      final byId = <String, ChatMessage>{
        for (final message in current) message.id: message,
        for (final message in page.messages) message.id: message,
      };
      final merged = byId.values.toList()
        ..sort((left, right) => left.sentAt.compareTo(right.sentAt));
      if (merged.length > _activeMessagesPerChannel) {
        merged.removeRange(0, merged.length - _activeMessagesPerChannel);
        _hasOlderMessagesByChannel[channel.id] = true;
        _olderMessageCursorByChannel[channel.id] = await _api
            .createMessageHistoryCursor(
              baseUrl: server.address,
              token: token,
              channelId: channel.id,
              messageId: merged.first.id,
              direction: 'before',
            );
      }
      _messagesByChannel[channel.id] = merged;
      if (page.hasMore) {
        _newerMessageCursorByChannel[channel.id] = page.nextCursor!;
      } else {
        _newerMessageCursorByChannel.remove(channel.id);
        if (page.forwardCursor != null) {
          _forwardMessageCursorByChannel[channel.id] = page.forwardCursor!;
        }
      }
      await _persist();
    } finally {
      _loadingNewerMessageChannelIds.remove(channel.id);
      notifyListeners();
    }
  }

  Future<void> toggleEncryptedReaction({
    required ChatMessage target,
    required String emoji,
  }) async {
    final channel = _channelById(target.channelId);
    final userId = currentUserIdForSelectedServer;
    if (channel == null ||
        userId == null ||
        channel.encryptionMode != ChannelEncryptionMode.e2ee ||
        channel.encryptionVersion != 1) {
      throw StateError('Reactions require a ready encrypted channel.');
    }
    final normalized = emoji.trim();
    if (normalized.isEmpty || normalized.length > 64) {
      throw const FormatException('Invalid reaction.');
    }
    final encrypted = _requireReadyEncryptedChannel(channel.id);
    final remove = target.reactions.any(
      (reaction) =>
          reaction.emoji == normalized && reaction.includesUser(userId),
    );
    try {
      await encrypted.send(
        kind: EncryptedApplicationEventKind.reaction,
        targetEventId: target.id,
        body: {'emoji': normalized, 'remove': remove},
      );
      _messagesByChannel[channel.id] = await encrypted.projectedMessages();
      _lastError = null;
      notifyListeners();
      await _persist();
    } catch (error) {
      _lastError = error.toString();
      notifyListeners();
      rethrow;
    }
  }

  MlsChannelStartup? encryptedChannelStartup(String channelId) =>
      _mlsStartupByChannelId[channelId];

  /// Null in a channel with enhanced encryption: its history stays on the
  /// devices that received it, so there is nothing to offer or accept.
  HistoryRecoveryUiState? encryptedHistoryRecoveryState(String channelId) =>
      _channelById(channelId)?.enhancedEncryption ?? false
      ? null
      : _historyRecoveryByChannelId[channelId]?.state;

  Future<void> performEncryptedHistoryRecoveryAction(
    String channelId,
    String? destinationDeviceId,
  ) async {
    final controller = _historyRecoveryByChannelId[channelId];
    final runtime = _mlsChannelsByChannelId[channelId];
    if (controller == null || runtime == null) {
      throw StateError('Encrypted-history recovery is not ready.');
    }
    if (_channelById(channelId)?.enhancedEncryption ?? false) {
      _lastError =
          'This channel uses enhanced encryption, so its history stays on the devices that received it.';
      notifyListeners();
      throw StateError('History transfer is off for this channel.');
    }
    try {
      final operation = controller.perform(destinationDeviceId);
      notifyListeners();
      await operation;
      _messagesByChannel[channelId] = await runtime.projectedMessages();
      _lastError = null;
      await _persist();
    } catch (_) {
      _lastError =
          'Encrypted history recovery failed. Existing history was preserved.';
      rethrow;
    } finally {
      notifyListeners();
    }
  }

  Future<void> cancelEncryptedHistoryRecovery(String channelId) async {
    final controller = _historyRecoveryByChannelId[channelId];
    if (controller == null) {
      throw StateError('Encrypted-history recovery is not ready.');
    }
    try {
      await controller.cancelPendingUpload();
      _lastError = null;
    } catch (_) {
      _lastError =
          'Yappa could not safely stop that transfer. Its protected retry was kept.';
      rethrow;
    } finally {
      notifyListeners();
    }
  }

  Future<void> _receiveEncryptedMessages(
    ChatChannel channel,
    MlsChannelRuntime runtime,
  ) async {
    if (!await runtime.receiveNew()) {
      throw StateError('The encrypted channel is not joined yet.');
    }
    await _receiveEncryptedProjection(channel, runtime);
  }

  Future<void> _receiveEncryptedProjection(
    ChatChannel channel,
    MlsChannelRuntime runtime,
  ) async {
    if (!identical(_mlsChannelsByChannelId[channel.id], runtime)) return;
    final messages = await runtime.projectedMessages();
    if (!identical(_mlsChannelsByChannelId[channel.id], runtime)) return;
    final known = {
      for (final message in _messagesByChannel[channel.id] ?? const [])
        message.id,
    };
    _messagesByChannel[channel.id] = messages;
    if (known.isNotEmpty) {
      for (final message in messages) {
        if (known.contains(message.id) || message.isUnsent) continue;
        presenceNotifications.handleIncomingMessage(
          serverId: channel.serverId,
          message: message,
          serverName: _serverById(channel.serverId)?.name,
          channelName: channel.name,
          encrypted: true,
        );
      }
    }
    _pruneOutgoing(channel.id);
    notifyListeners();
    await _persist();
  }

  MlsChannelRuntime _requireReadyEncryptedChannel(String channelId) {
    final runtime = _mlsChannelsByChannelId[channelId];
    final startup = _mlsStartupByChannelId[channelId];
    if (runtime == null || startup?.readiness != MlsChannelReadiness.ready) {
      throw StateError(
        'Encrypted messaging is not synchronized for this device.',
      );
    }
    return runtime;
  }

  /// Synchronizes one encrypted feed. Calls for the same channel never
  /// overlap: one that arrives while another is running waits for it and
  /// then runs once more, so nothing that arrived in between is missed.
  Future<void> _synchronizeEncryptedChannel({
    required ChatServer server,
    required String token,
    required ChatChannel channel,
  }) => _mlsChannelSync.run(
    channel.id,
    () => _runEncryptedChannelSynchronization(
      server: server,
      token: token,
      channel: channel,
    ),
    stillWanted: () =>
        _tokensByServerId[server.id] == token &&
        _channelById(channel.id) != null,
  );

  /// Prepares the server's other encrypted feeds in the background, one at
  /// a time, so opening a voice deck chat or another encrypted channel
  /// later shows its messages at once.
  ///
  /// This is one pass per connection, not recurring work: a feed that is
  /// already synchronized is skipped, only one pass runs per server, and a
  /// short pause between feeds keeps it from competing with the app.
  Future<void> _prewarmEncryptedChannels(String serverId, String token) async {
    if (!_prewarmingServerIds.add(serverId)) return;
    try {
      await _prewarmEncryptedChannelsOnce(serverId, token);
    } finally {
      _prewarmingServerIds.remove(serverId);
    }
  }

  Future<void> _prewarmEncryptedChannelsOnce(
    String serverId,
    String token,
  ) async {
    final channelIds = _channelsForServer(serverId)
        .where(
          (channel) =>
              channel.hasTextFeed &&
              channel.encryptionMode == ChannelEncryptionMode.e2ee &&
              channel.encryptionVersion == 1,
        )
        .map((channel) => channel.id)
        .toList(growable: false);
    for (final channelId in channelIds) {
      final server = _serverById(serverId);
      final channel = _channelById(channelId);
      if (server == null || _tokensByServerId[serverId] != token) return;
      if (channel == null ||
          _refreshedMessageChannelIds.contains(channelId) ||
          _mlsChannelSync.isRunning(channelId)) {
        continue;
      }
      try {
        await _synchronizeEncryptedChannel(
          server: server,
          token: token,
          channel: channel,
        );
      } catch (_) {
        // Opening the channel tries again.
      }
      await Future<void>.delayed(const Duration(milliseconds: 400));
    }
  }

  Future<void> _runEncryptedChannelSynchronization({
    required ChatServer server,
    required String token,
    required ChatChannel channel,
  }) async {
    if (channel.serverId != server.id ||
        !channel.hasTextFeed ||
        channel.encryptionMode != ChannelEncryptionMode.e2ee ||
        channel.encryptionVersion != 1) {
      throw StateError('Invalid encrypted channel lifecycle.');
    }
    final runtime = await _mlsRuntimeFor(server: server, token: token);
    final encrypted =
        _mlsChannelsByChannelId[channel.id] ??
        await runtime.openChannel(
          channelId: channel.id,
          currentUserIsOwner:
              _permissionsByServerId[server.id]?.isOwner == true,
          secretStorage: _secretStorage,
        );
    _mlsChannelsByChannelId[channel.id] = encrypted;
    final startup = await encrypted.synchronize();
    _mlsStartupByChannelId[channel.id] = startup;
    if (startup.readiness == MlsChannelReadiness.ready) {
      _messagesByChannel[channel.id] = await encrypted.projectedMessages();
      _pruneOutgoing(channel.id);
      try {
        await _restoreUnsentMessages(channel, encrypted);
      } catch (_) {}
      _refreshedMessageChannelIds.add(channel.id);
      // Show the messages now; the recovery check below is not needed first.
      notifyListeners();
      var recovery = _historyRecoveryByChannelId[channel.id];
      recovery ??= HistoryRecoveryChannelController(
        serverId: server.id,
        channelId: channel.id,
        baseUrl: server.address,
        token: token,
        localDeviceId: runtime.localDevice.deviceId,
        api: _api,
        eventStore: encrypted.eventStore,
        recoveryIdentity: _historyRecoveryIdentity,
        yuidIdentity: _yuidIdentity,
        outbox: await HistoryRecoveryOutbox.open(
          serverId: server.id,
          deviceId: runtime.localDevice.deviceId,
          channelId: channel.id,
          secretStorage: _secretStorage,
        ),
        historicalCredentials:
            runtime.keyPackages.fetchVerifiedHistoricalDirectory,
        verifiedRecoveryKeys: () => HistoryRecoveryKeyService(
          api: _api,
          recoveryIdentity: _historyRecoveryIdentity,
          yuidIdentity: _yuidIdentity,
          baseUrl: server.address,
          token: token,
          serverId: server.id,
          deviceId: runtime.localDevice.deviceId,
        ).registerAndVerify(),
      );
      _historyRecoveryByChannelId[channel.id] = recovery;
      try {
        await recovery.refresh();
      } catch (_) {
        recovery.state = const HistoryRecoveryUiState(
          phase: HistoryRecoveryUiPhase.failed,
          safeError:
              'Yappa could not check encrypted-history recovery. Your existing history is unchanged.',
        );
      }
    } else {
      _refreshedMessageChannelIds.remove(channel.id);
      await _historyRecoveryByChannelId.remove(channel.id)?.close();
    }
    notifyListeners();
  }

  Future<MlsServerRuntime> _mlsRuntimeFor({
    required ChatServer server,
    required String token,
  }) async {
    final current = _mlsRuntimesByServerId[server.id];
    if (current != null &&
        current.baseUrl == server.address &&
        current.token == token) {
      return current;
    }
    if (current != null) await _closeMlsRuntime(server.id);
    final pending = _mlsRuntimeFuturesByServerId[server.id];
    if (pending != null) return pending;
    final opening = MlsServerRuntime.open(
      api: _api,
      baseUrl: server.address,
      token: token,
      serverId: server.id,
      secretStorage: _secretStorage,
      mediaDeviceIdentity: _mediaDeviceIdentity,
      yuidIdentity: _yuidIdentity,
    );
    _mlsRuntimeFuturesByServerId[server.id] = opening;
    try {
      final runtime = await opening;
      _mlsRuntimesByServerId[server.id] = runtime;
      return runtime;
    } finally {
      _mlsRuntimeFuturesByServerId.remove(server.id);
    }
  }

  Future<void> _closeMlsRuntime(String serverId) async {
    final opening = _mlsRuntimeFuturesByServerId.remove(serverId);
    MlsServerRuntime? runtime = _mlsRuntimesByServerId.remove(serverId);
    if (runtime == null && opening != null) {
      try {
        runtime = await opening;
      } catch (_) {}
    }
    final recoveryControllers = _historyRecoveryByChannelId.entries
        .where((entry) => _channelById(entry.key)?.serverId == serverId)
        .map((entry) => entry.value)
        .toList(growable: false);
    for (final controller in recoveryControllers) {
      await controller.close();
    }
    if (runtime != null) await runtime.close();
    _mlsChannelsByChannelId.removeWhere(
      (_, channel) => channel.server.serverId == serverId,
    );
    _mlsStartupByChannelId.removeWhere(
      (channelId, _) => _channelById(channelId)?.serverId == serverId,
    );
    _historyRecoveryByChannelId.removeWhere(
      (channelId, _) => _channelById(channelId)?.serverId == serverId,
    );
  }

  void _connectRealtime(String serverId, String token) {
    final server = _serverById(serverId);
    if (server == null) {
      return;
    }

    // A manual "Retry connection" rebuilds the client for the same server and
    // must not forget the voice deck the outage interrupted.
    final pendingVoiceRejoin = _voiceRejoinIntent;
    _disconnectRealtime();
    if (pendingVoiceRejoin != null && pendingVoiceRejoin.serverId == serverId) {
      _voiceRejoinIntent = pendingVoiceRejoin;
    }

    _realtime = RealtimeClient(
      onHello: (server, channels, members, voice, meVoiceState) {
        _upsertServer(server);
        _replaceChannelsForServer(server.id, channels);
        _membersByServer[server.id] = _applyLocalProfilesToMembers(
          server.id,
          members,
        );
        _voiceDeckStatesByServerId[server.id] = voice;
        _localVoiceStateByServerId[server.id] = meVoiceState;

        if (_selectedServerId == server.id &&
            !_channelsForServer(
              server.id,
            ).any((channel) => channel.id == _selectedChannelId)) {
          _selectedChannelId = _firstChannelIdForServer(server.id);
        }

        notifyListeners();
        _persist();
      },
      onPresenceUpdate: (members, voice) {
        _membersByServer[serverId] = _applyLocalProfilesToMembers(
          serverId,
          members,
        );
        _voiceDeckStatesByServerId[serverId] = voice;
        _syncVoiceModerationFromPresence(serverId);
        notifyListeners();
        _persist();
      },
      onMessage: (message) {
        _upsertMessage(message);
        presenceNotifications.handleIncomingMessage(
          serverId: serverId,
          message: message,
          serverName: _serverById(serverId)?.name,
        );
        notifyListeners();
        _persist();
      },
      onMePreferences: (json) =>
          presenceNotifications.applyServerPreferences(serverId, json),
      onMessageUpdated: (message) {
        _upsertMessage(message);
        notifyListeners();
        _persist();
      },
      onMessageDeleted: (channelId, messageId) {
        _removeMessage(channelId, messageId);
        notifyListeners();
        _persist();
      },
      onServerUpdated: (server, channels, voice) {
        _upsertServer(server);
        _replaceChannelsForServer(server.id, channels);
        _voiceDeckStatesByServerId[server.id] = voice;

        if (_selectedServerId == server.id &&
            !_channelsForServer(
              server.id,
            ).any((channel) => channel.id == _selectedChannelId)) {
          _selectedChannelId = _firstChannelIdForServer(server.id);
        }

        notifyListeners();
        _persist();
      },
      onMediaRoomState: _mediaE2ee.handleRoomState,
      onMediaEnvelope: _mediaE2ee.handleEnvelope,
      onMlsDelivery: (message) {
        final channel = _channelById(message.channelId);
        final currentServer = _serverById(serverId);
        final currentToken = _tokensByServerId[serverId];
        if (channel == null ||
            currentServer == null ||
            currentToken == null ||
            channel.encryptionMode != ChannelEncryptionMode.e2ee ||
            channel.encryptionVersion != 1) {
          return;
        }
        Future<void> fullSync() => _synchronizeEncryptedChannel(
          server: currentServer,
          token: currentToken,
          channel: channel,
        );
        final runtime = _mlsChannelsByChannelId[channel.id];
        if (runtime != null &&
            message.messageClass == MlsDeliveryMessageClass.application &&
            _mlsStartupByChannelId[channel.id]?.readiness ==
                MlsChannelReadiness.ready) {
          // This device's own send finishes itself; it cannot decrypt its
          // own ciphertext coming back.
          if (message.uploaderDeviceId == runtime.server.localDevice.deviceId) {
            return;
          }
          // A chat message changes no membership, so skip the key package,
          // membership and history-recovery round trips of a full sync.
          unawaited(
            _receiveEncryptedMessages(
              channel,
              runtime,
            ).catchError((_) => fullSync()).catchError((_) {}),
          );
          return;
        }
        unawaited(fullSync().catchError((_) {}));
      },
      onHistoryRecoveryReady: (channelId, _) {
        final controller = _historyRecoveryByChannelId[channelId];
        if (controller == null) return;
        unawaited(
          controller
              .refresh()
              .then((_) => notifyListeners())
              .catchError((_) {}),
        );
      },
      onConnected: () {
        // Pictures that failed while the server was unreachable try again.
        NetworkAssetRetry.connectionRestored();
        _retryFailedOutgoing(serverId);
        if (_activeServerId != serverId) return;
        _unreachableServerId = null;
        _lastError = null;
        _stopSessionRetry();
        notifyListeners();
        _resumeVoiceDeckAfterReconnect(serverId);
        unawaited(refreshSelectedServerCalendar());
        unawaited(refreshSelectedServerFileLibrary());
        dj.handleConnected();
        tts.handleConnected();
        agents.handleConnected();
        watch.handleConnected();
      },
      onMessagesCleared: (channelId, messageIds) {
        _applyClearedMessages(serverId, channelId, messageIds);
      },
      onChannelLayout: (layout) {
        _channelLayoutByServerId[serverId] = layout;
      },
      onCalendarChanged: () {
        if (_activeServerId != serverId) return;
        _calendarRevision += 1;
        notifyListeners();
        unawaited(refreshSelectedServerCalendar());
      },
      onPermissionsChanged: (permissions) {
        _permissionsByServerId[serverId] = ServerPermissions.fromJson(
          permissions,
        );
        notifyListeners();
        unawaited(_persist());
        if (_activeServerId != serverId) return;
        // What the calendar, files and DJ areas allow follows the role.
        _calendarRevision += 1;
        _filesRevision += 1;
        unawaited(refreshSelectedServerCalendar());
        unawaited(refreshSelectedServerFileLibrary());
        dj.handleSettingsChanged();
        unawaited(agents.refresh());
        watch.handleSettingsChanged();
      },
      onFilesChanged: () {
        if (_activeServerId != serverId) return;
        _filesRevision += 1;
        notifyListeners();
        unawaited(refreshSelectedServerFileLibrary());
      },
      onAgentsEvent: (event) {
        if (_activeServerId != serverId) return;
        agents.handleEvent(event);
      },
      onWatchState: (state) {
        if (_activeServerId != serverId) return;
        watch.handleRealtimeState(state);
      },
      onWatchActivity: (activity) {
        if (_activeServerId != serverId) return;
        watch.handleActivity(activity);
      },
      onWatchChanged: () {
        if (_activeServerId != serverId) return;
        watch.handleSettingsChanged();
      },
      onDjState: (state) {
        if (_activeServerId != serverId) return;
        dj.handleRealtimeState(state);
      },
      onDjNotice: (message) {
        if (_activeServerId != serverId) return;
        dj.handleNotice(message);
      },
      onDjChanged: () {
        if (_activeServerId != serverId) return;
        dj.handleSettingsChanged();
      },
      onDjPlaylists: () {
        if (_activeServerId != serverId) return;
        dj.handlePlaylistsChanged();
      },
      onTtsSpeak: (clip) {
        if (_activeServerId != serverId) return;
        tts.handleSpeak(clip);
      },
      onTtsStop: (channelId) {
        if (_activeServerId != serverId) return;
        tts.handleStop(channelId);
      },
      onTtsChanged: () {
        if (_activeServerId != serverId) return;
        tts.handleChanged();
      },
      onTtsNotice: (message) {
        if (_activeServerId != serverId) return;
        tts.handleNotice(message);
      },
      onVoiceModeration: (event) {
        if (_activeServerId != serverId) return;
        _handleVoiceModeration(serverId, event);
      },
      onUnavailable: () => _handleRealtimeUnavailable(serverId),
      onSessionEnded: (reason, message) {
        if (!_tokensByServerId.containsKey(serverId)) return;
        _handleSessionRestoreFailure(
          serverId,
          ApiException(message, statusCode: 401, code: 'session_ended'),
        );
        notifyListeners();
        unawaited(_persist());
      },
      onSessionCheckNeeded: () {
        // The server ended or refused this connection itself. Ask it whether
        // the session is still good: that signs this device out when it is
        // not, and reconnects when it is.
        if (_activeServerId != serverId) return;
        final now = DateTime.now();
        final last = _lastSessionCheckAt;
        if (last != null &&
            now.difference(last) < const Duration(seconds: 10)) {
          return;
        }
        _lastSessionCheckAt = now;
        unawaited(resumeSavedSession(serverId));
      },
      onError: (_) {
        if (_activeServerId != serverId) return;
        _lastError =
            'Realtime updates are temporarily unavailable. Yappa will keep trying.';
        notifyListeners();
      },
    );

    final realtime = _realtime!;
    dj.attach(
      serverId: serverId,
      baseUrl: server.address,
      token: token,
      emitListen: realtime.setDjListening,
    );
    tts.attach(serverId: serverId, baseUrl: server.address, token: token);
    watch.attach(
      serverId: serverId,
      baseUrl: server.address,
      token: token,
      emitWatching: realtime.setWatchWatching,
    );
    agents.attach(
      serverId: serverId,
      baseUrl: server.address,
      token: token,
      lanTarget: () => _agentsLanTarget(serverId),
    );
    realtime.connect(
      server: server,
      token: token,
      useLanRoute: _api.hasLanRoute(server.address),
    );
    presenceNotifications.attachActiveRealtime(realtime);
  }

  /// "ip:port" when this client reaches [serverId] over the home network.
  String? _agentsLanTarget(String serverId) {
    for (final server in servers) {
      if (server.id != serverId) continue;
      final host = server.lanAddress.trim();
      final port = server.lanTlsPort;
      if (host.isEmpty || port == null || !_api.hasLanRoute(server.address)) {
        return null;
      }
      return '$host:$port';
    }
    return null;
  }

  void _disconnectRealtime() {
    _voiceRejoinIntent = null;
    _voiceJoinGeneration += 1;
    _mediaE2ee.end();
    _voiceAbortFuture = _voiceAbortFuture.catchError((_) {}).then((_) async {
      try {
        await _voiceTransport.failMediaEncryption(
          StateError('Realtime coordination disconnected.'),
        );
      } catch (_) {}
      try {
        await _voiceTransport.leaveVoiceChannel();
      } catch (_) {}
      try {
        await stopMicInputCapture();
      } catch (_) {}
    });
    _realtime?.dispose();
    _realtime = null;
    presenceNotifications.attachActiveRealtime(null);
    dj.detach();
    tts.detach();
    agents.detach();
    watch.detach();
  }

  void _handleRealtimeUnavailable(String serverId) {
    if (_activeServerId != serverId) return;
    _unreachableServerId = serverId;
    _rememberVoiceDeckForRejoin(serverId);
    _lastError = _voiceRejoinIntent != null
        ? 'Connection lost. Yappa will rejoin your voice deck when it reconnects, or you can retry now.'
        : 'This server is unreachable right now. Yappa will keep trying, or you can retry now.';
    _voiceJoinGeneration += 1;
    _mediaE2ee.end();
    _voiceAbortFuture = _voiceAbortFuture.catchError((_) {}).then((_) async {
      try {
        await _voiceTransport.failMediaEncryption(
          StateError('Realtime coordination disconnected.'),
        );
      } catch (_) {}
      try {
        await _voiceTransport.leaveVoiceChannel();
      } catch (_) {}
      try {
        await stopMicInputCapture();
      } catch (_) {}
    });
    notifyListeners();
  }

  /// Remembers the voice deck (and mute choices) an outage is about to end,
  /// so the same deck can be rejoined once realtime coordination returns.
  void _rememberVoiceDeckForRejoin(String serverId) {
    if (_voiceRejoinIntent != null) return;
    if (selectedServerId != serverId) return;
    final channelId = currentVoiceChannelIdForSelectedServer;
    if (channelId == null || channelId.isEmpty) return;
    final state =
        _localVoiceStateByServerId[serverId] ??
        const VoicePresenceState.defaults();
    _voiceRejoinIntent = _VoiceRejoinIntent(
      serverId: serverId,
      channelId: channelId,
      micMuted: state.micMuted,
      audioMuted: state.audioMuted,
    );
  }

  void _resumeVoiceDeckAfterReconnect(String serverId) {
    final intent = _voiceRejoinIntent;
    if (intent == null || _voiceRejoinRunning) return;
    if (intent.serverId != serverId) {
      _voiceRejoinIntent = null;
      return;
    }
    _voiceRejoinRunning = true;
    unawaited(
      _runVoiceRejoin(intent).catchError((_) {}).whenComplete(() {
        _voiceRejoinRunning = false;
      }),
    );
  }

  bool _voiceRejoinStillWanted(_VoiceRejoinIntent intent) =>
      identical(_voiceRejoinIntent, intent) &&
      _activeServerId == intent.serverId &&
      selectedServerId == intent.serverId;

  Future<void> _runVoiceRejoin(_VoiceRejoinIntent intent) async {
    const maxAttempts = 3;
    for (var attempt = 1; attempt <= maxAttempts; attempt += 1) {
      // Let the reconnect's server snapshot land before joining, and back off
      // between attempts.
      await Future<void>.delayed(Duration(milliseconds: 600 * attempt));
      if (!_voiceRejoinStillWanted(intent)) return;
      if (_realtime?.isConnected != true) {
        // Dropped again: keep the intent for the next reconnect.
        return;
      }
      final channel = _channelById(intent.channelId);
      if (channel == null || channel.type != ChannelType.voice) {
        _voiceRejoinIntent = null;
        return;
      }

      try {
        await joinVoiceDeck(intent.channelId, resumingAfterReconnect: true);
      } catch (_) {
        // joinVoiceDeck already cleaned up and recorded the error.
      }

      if (!_voiceRejoinStillWanted(intent)) return;
      if (_realtime?.isConnected != true) return;
      if (_voiceTransport.joined &&
          isCurrentUserInVoiceDeck(intent.channelId)) {
        await _restoreVoiceStateAfterRejoin(intent);
        return;
      }
    }

    if (identical(_voiceRejoinIntent, intent)) {
      _voiceRejoinIntent = null;
      _lastError =
          'Yappa reconnected but could not rejoin your voice deck. Join it again to continue.';
      _scheduleTransportMuteSync(force: true);
      notifyListeners();
    }
  }

  Future<void> _restoreVoiceStateAfterRejoin(_VoiceRejoinIntent intent) async {
    try {
      if (intent.audioMuted) {
        await updateSelectedVoiceState(audioMuted: true);
      } else if (intent.micMuted) {
        await updateSelectedVoiceState(micMuted: true);
      }
    } catch (_) {
      // Never reopen a microphone the user had muted just because the server
      // could not be told: keep the local state muted regardless.
      final current =
          _localVoiceStateByServerId[intent.serverId] ??
          const VoicePresenceState.defaults();
      _localVoiceStateByServerId[intent.serverId] = current.copyWith(
        micMuted: intent.micMuted || intent.audioMuted,
        audioMuted: intent.audioMuted,
      );
      try {
        await _voiceTransport.setOutputMuted(intent.audioMuted);
      } catch (_) {}
    } finally {
      if (identical(_voiceRejoinIntent, intent)) {
        _voiceRejoinIntent = null;
      }
      _lastError = null;
      _scheduleTransportMuteSync(force: true);
      notifyListeners();
    }
  }

  void _activateSession({
    required String serverId,
    required String username,
    bool notify = true,
  }) {
    _activeServerId = serverId;
    _currentUsername = username;
    _selectedServerId = serverId;

    if (_selectedChannelId == null ||
        !_channelsForServer(
          serverId,
        ).any((channel) => channel.id == _selectedChannelId)) {
      _selectedChannelId = _firstChannelIdForServer(serverId);
    }

    if (notify) {
      notifyListeners();
    }
  }

  void _applyLocalVoicePresence({
    required String serverId,
    required String? voiceChannelId,
    required DateTime? voiceJoinedAt,
  }) {
    // Leaving a call (or moving to another) ends what TTS was reading.
    if (voiceChannelId != currentVoiceChannelIdForSelectedServer) {
      unawaited(tts.stopPlayback());
    }
    final members = List<Member>.from(
      _membersByServer[serverId] ?? const <Member>[],
    );
    final currentUserId = _userIdByServerId[serverId];
    final currentUsername =
        _rememberedUsersByServer[serverId] ?? _currentUsername;

    int index = -1;
    if (currentUserId != null) {
      index = members.indexWhere((member) => member.id == currentUserId);
    }
    if (index == -1 && currentUsername != null) {
      index = members.indexWhere(
        (member) =>
            member.username == currentUsername ||
            member.name == currentUsername,
      );
    }

    String? previousVoiceChannelId;
    if (index != -1) {
      previousVoiceChannelId = members[index].voiceChannelId;
      members[index] = members[index].copyWith(
        status: voiceChannelId == null
            ? (members[index].isOnline ? 'online' : 'offline')
            : 'voice_connected',
        voiceChannelId: voiceChannelId,
        voiceJoinedAt: voiceJoinedAt,
        clearVoiceChannelId: voiceChannelId == null,
        clearVoiceJoinedAt: voiceJoinedAt == null,
      );
      _membersByServer[serverId] = _applyLocalProfilesToMembers(
        serverId,
        members,
      );
    }

    final states = List<VoiceDeckState>.from(
      _voiceDeckStatesByServerId[serverId] ?? const <VoiceDeckState>[],
    );

    if (previousVoiceChannelId != null &&
        previousVoiceChannelId != voiceChannelId) {
      final oldIndex = states.indexWhere(
        (state) => state.channelId == previousVoiceChannelId,
      );
      if (oldIndex != -1) {
        final oldState = states[oldIndex];
        final nextOccupancy = oldState.occupancy > 0
            ? oldState.occupancy - 1
            : 0;
        states[oldIndex] = VoiceDeckState(
          channelId: oldState.channelId,
          channelName: oldState.channelName,
          occupancy: nextOccupancy,
          activeSince: nextOccupancy == 0 ? null : oldState.activeSince,
        );
      }
    }

    if (voiceChannelId != null) {
      final newIndex = states.indexWhere(
        (state) => state.channelId == voiceChannelId,
      );
      if (newIndex != -1) {
        final current = states[newIndex];
        final nextOccupancy =
            current.channelId == previousVoiceChannelId &&
                previousVoiceChannelId != null
            ? current.occupancy
            : current.occupancy + 1;

        states[newIndex] = VoiceDeckState(
          channelId: current.channelId,
          channelName: current.channelName,
          occupancy: nextOccupancy,
          activeSince: current.activeSince ?? voiceJoinedAt,
        );
      } else {
        final channel = _channelById(voiceChannelId);
        states.add(
          VoiceDeckState(
            channelId: voiceChannelId,
            channelName: channel?.name ?? 'Voice Deck',
            occupancy: 1,
            activeSince: voiceJoinedAt,
          ),
        );
      }
    }

    _voiceDeckStatesByServerId[serverId] = states;
  }

  ChatChannel? get _currentVoiceDeck {
    final channelId = currentVoiceChannelIdForSelectedServer;
    if (channelId == null) return null;
    for (final channel in _channels) {
      if (channel.serverId == selectedServerId && channel.id == channelId) {
        return channel;
      }
    }
    return null;
  }

  /// Quality settings of the voice deck this member is in, or the defaults.
  VoiceChannelSettings get currentVoiceDeckSettings =>
      _currentVoiceDeck?.voiceSettings ?? VoiceChannelSettings.defaults;

  /// Name of the voice deck this member is in.
  String? get currentVoiceDeckName => _currentVoiceDeck?.name;

  VoiceChannelSettings _voiceSettingsForChannel(
    String serverId,
    String channelId,
  ) {
    for (final channel in _channels) {
      if (channel.serverId == serverId && channel.id == channelId) {
        return channel.voiceSettings;
      }
    }
    return VoiceChannelSettings.defaults;
  }

  Future<void> _startVoiceTransportForCurrentDeck({
    required String serverId,
    required String channelId,
    required MediaE2eeSessionKey encryptionKey,
  }) async {
    final userId = _userIdByServerId[serverId];
    final server = _serverById(serverId);
    final token = _tokensByServerId[serverId];

    if (userId == null ||
        userId.isEmpty ||
        server == null ||
        token == null ||
        encryptionKey.serverId != serverId ||
        encryptionKey.channelId != channelId) {
      throw StateError('Encrypted voice join context changed.');
    }

    final credentials = await _api.fetchVoiceConnection(
      baseUrl: server.address,
      token: token,
      channelId: channelId,
    );

    await _voiceTransport.joinVoiceChannel(
      localPeerId: userId,
      voiceChannelId: channelId,
      serverUrl: credentials.serverUrl,
      participantToken: credentials.participantToken,
      encryptionKey: encryptionKey.bytes,
      encryptionKeyIndex: encryptionKey.keyIndex,
      encryptionParticipantIds: _mediaE2ee.roomState!.devices
          .map((device) => device.id)
          .toList(growable: false),
      roomName: credentials.roomName,
      channelSettings: _voiceSettingsForChannel(serverId, channelId),
      lanHost: _api.hasLanRoute(server.address) ? server.lanAddress : null,
      lanTlsPort: _api.hasLanRoute(server.address) ? server.lanTlsPort : null,
    );

    await _applyStoredVoiceMemberVolumesToTransport();
    _scheduleTransportMuteSync(force: true);
  }

  Future<void> _applyStoredVoiceMemberVolumesToTransport() async {
    final volumes = _voiceMemberVolumesByServerId[selectedServerId];
    await _voiceTransport.replacePeerVolumes(
      volumes ?? const <String, double>{},
    );
  }

  Future<void> _stopVoiceTransport() async {
    await _voiceTransport.leaveVoiceChannel();
  }

  void _handleMicInputChanged() {
    _syncVoiceActivityFromMic();
    notifyListeners();
  }

  void _handleVoiceTransportChanged() {
    _syncSingAlong();
    _syncVoiceActivityFromMic();
    _syncScreenShareStateFromTransport();
    notifyListeners();
  }

  void _syncScreenShareStateFromTransport() {
    if (_screenShareSelectionPending ||
        _screenShareToggleInProgress ||
        _screenShareTransportSyncInFlight ||
        !hasActiveSession) {
      return;
    }

    final serverId = selectedServerId;
    if (serverId.isEmpty) {
      return;
    }

    final current = _localVoiceStateByServerId[serverId];
    if (current == null || !current.screenShareEnabled) {
      return;
    }

    if (_voiceTransport.localScreenShareTrack != null) {
      return;
    }

    debugPrint(
      '[YappaScreenShare] Clearing presence because the local transport '
      'no longer reports a screen track.',
    );
    _localVoiceStateByServerId[serverId] = current.copyWith(
      screenShareEnabled: false,
    );

    final realtime = _realtime;
    if (realtime == null) {
      return;
    }

    _screenShareTransportSyncInFlight = true;
    realtime
        .updateVoiceState(screenShareEnabled: false)
        .then((next) {
          _localVoiceStateByServerId[serverId] = next;
        })
        .catchError((_) {})
        .whenComplete(() {
          _screenShareTransportSyncInFlight = false;
          notifyListeners();
        });
  }

  Future<void> _handleLocalVoiceIceCandidate(
    String peerId,
    RTCIceCandidate candidate,
  ) async {
    final realtime = _realtime;
    final channelId = _voiceTransport.voiceChannelId;
    if (realtime == null || channelId == null) return;

    final raw = candidate.candidate;
    if (raw == null || raw.trim().isEmpty) return;

    try {
      await realtime.sendVoiceIceCandidate(
        toUserId: peerId,
        channelId: channelId,
        candidate: raw,
        sdpMid: candidate.sdpMid,
        sdpMLineIndex: candidate.sdpMLineIndex,
      );
    } catch (error) {
      _lastError = error.toString().replaceFirst('Exception: ', '');
      notifyListeners();
    }
  }

  void _syncVoiceActivityFromMic() {
    if (!_voiceActivityEnabled) return;
    if (!hasActiveSession) return;
    if (!isInVoiceDeckOnSelectedServer) return;

    final mode = YappaAudioPreferences.voiceInputMode;

    if (selectedMicMuted) {
      _scheduleVoiceActivityStop(immediate: true);
      return;
    }

    if (mode == YappaVoiceInputMode.pushToTalk) {
      if (_voiceActivityPttOverride) {
        _voiceActivityReleaseTimer?.cancel();
        _setSelectedSpeakingSilently(true);
      } else {
        _scheduleVoiceActivityStop(immediate: true);
      }
      return;
    }

    if (mode == YappaVoiceInputMode.alwaysOn) {
      _voiceActivityReleaseTimer?.cancel();
      _setSelectedSpeakingSilently(true);
      return;
    }

    if (_voiceActivityPttOverride) return;

    if (!_micInput.isCapturing) {
      _scheduleVoiceActivityStop();
      return;
    }

    // The microphone's voice gate has already decided whether this is
    // speech; here that only has to be held briefly so the ends of words
    // are not clipped.
    if (_micInput.voiceDetected) {
      _voiceActivityReleaseTimer?.cancel();
      if (!selectedSpeaking) _setSelectedSpeakingSilently(true);
      return;
    }
    if (selectedSpeaking) _scheduleVoiceActivityStop();
  }

  void _scheduleVoiceActivityStop({bool immediate = false}) {
    if (immediate) {
      _voiceActivityReleaseTimer?.cancel();
      _voiceActivityReleaseTimer = null;
      _setSelectedSpeakingSilently(false);
      return;
    }

    if (_voiceActivityReleaseTimer?.isActive == true) {
      return;
    }

    _voiceActivityReleaseTimer = Timer(_voiceActivityReleaseDelay, () {
      _voiceActivityReleaseTimer = null;
      _setSelectedSpeakingSilently(false);
    });
  }

  void _setSelectedSpeakingSilently(bool speaking) {
    if (!hasActiveSession) return;

    final serverId = selectedServerId;
    final current =
        _localVoiceStateByServerId[serverId] ??
        const VoicePresenceState.defaults();

    if (current.speaking == speaking) return;

    _localVoiceStateByServerId[serverId] = current.copyWith(speaking: speaking);
    _scheduleTransportMuteSync(force: true);
    notifyListeners();

    final realtime = _realtime;
    if (realtime == null) return;

    realtime
        .setSpeaking(speaking)
        .then((next) {
          _localVoiceStateByServerId[serverId] = next;
          notifyListeners();
        })
        .catchError((_) {});
  }

  /// True when the microphone may not send whatever the input mode says.
  bool _transportSendBlocked() {
    if (!_voiceTransport.joined) {
      return true;
    }

    // While an automatic rejoin is restoring a muted call, keep the microphone
    // closed until the remembered mute state has been reapplied.
    final rejoin = _voiceRejoinIntent;
    if (rejoin != null && (rejoin.micMuted || rejoin.audioMuted)) {
      return true;
    }

    if (!hasActiveSession || !isInVoiceDeckOnSelectedServer) {
      return true;
    }

    return selectedMicMuted;
  }

  MicSendPlan _desiredMicSendPlan() => planMicSend(
    blocked: _transportSendBlocked(),
    mode: YappaAudioPreferences.voiceInputMode,
    speaking: selectedSpeaking,
    pushToTalkHeld: _voiceActivityPttOverride,
    gateSupported: YappaNoiseSuppressionController.gateSupported,
  );

  void _scheduleTransportMuteSync({bool force = false}) {
    unawaited(_syncTransportMuteFromVoiceState(force: force));
  }

  Future<void> _syncTransportMuteFromVoiceState({bool force = false}) async {
    if (_voiceTransportMuteSyncRunning) {
      _voiceTransportMuteSyncQueued = true;
      if (force) {
        _lastAppliedMicSendPlan = null;
      }
      return;
    }

    if (force) {
      _lastAppliedMicSendPlan = null;
    }

    _voiceTransportMuteSyncRunning = true;
    try {
      do {
        _voiceTransportMuteSyncQueued = false;

        var plan = _desiredMicSendPlan();
        if (_lastAppliedMicSendPlan == plan) {
          continue;
        }

        // Close the gate before the track opens and open it after, so
        // nothing slips out in between.
        if (!plan.gateOpen) {
          await YappaNoiseSuppressionController.setGateOpen(false);
        }
        if (!YappaNoiseSuppressionController.gateSupported) {
          // The plugin turned out to have no gate: mute the track instead.
          plan = _desiredMicSendPlan();
        }
        try {
          await _voiceTransport.setMuted(plan.trackMuted);
        } catch (error) {
          // Publishing is held back (a room key is changing, or encryption
          // failed). Leave the plan unapplied: the transport asks for
          // another sync once a real key is installed.
          _lastAppliedMicSendPlan = null;
          ErrorLog.record(error, null, context: 'microphone send');
          continue;
        }
        if (plan.gateOpen) {
          await YappaNoiseSuppressionController.setGateOpen(true);
        }
        _lastAppliedMicSendPlan = plan;
      } while (_voiceTransportMuteSyncQueued);
    } finally {
      _voiceTransportMuteSyncRunning = false;
    }
  }

  ChatServer? _serverById(String? serverId) {
    if (serverId == null || serverId.isEmpty) {
      return null;
    }

    for (final server in _servers) {
      if (server.id == serverId) {
        return server;
      }
    }

    return null;
  }

  ChatChannel? _channelById(String? channelId) {
    if (channelId == null || channelId.isEmpty) {
      return null;
    }

    for (final channel in _channels) {
      if (channel.id == channelId) {
        return channel;
      }
    }

    return null;
  }

  List<ChatChannel> _channelsForServer(String serverId) {
    return _channels.where((channel) => channel.serverId == serverId).toList();
  }

  String _firstChannelIdForServer(String serverId) {
    final channels = _channelsForServer(serverId)
      ..sort((a, b) {
        final comparePosition = a.position.compareTo(b.position);
        if (comparePosition != 0) return comparePosition;
        return a.name.compareTo(b.name);
      });

    if (channels.isNotEmpty) {
      return channels.first.id;
    }

    return '';
  }

  void _upsertServer(ChatServer server) {
    final index = _servers.indexWhere((existing) => existing.id == server.id);
    if (index == -1) {
      _servers.add(server);
    } else {
      final existing = _servers[index];
      _servers[index] = server.copyWith(
        address: server.address.trim().isEmpty
            ? existing.address
            : server.address,
        accentColor: server.accentColor.trim().isEmpty
            ? existing.accentColor
            : server.accentColor,
        iconUrl: server.iconUrl ?? existing.iconUrl,
        bannerUrl: server.bannerUrl ?? existing.bannerUrl,
        brandFont: server.brandFont ?? existing.brandFont,
        identityPublicKey: server.identityPublicKey.trim().isEmpty
            ? existing.identityPublicKey
            : server.identityPublicKey,
        publicAddress: server.publicAddress.trim().isEmpty
            ? existing.publicAddress
            : server.publicAddress,
        lanAddress: server.lanAddress.trim().isEmpty
            ? existing.lanAddress
            : server.lanAddress,
        lanTlsPort: server.lanTlsPort ?? existing.lanTlsPort,
      );
    }

    _servers.sort(
      (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
    );
  }

  void _replaceChannelsForServer(String serverId, List<ChatChannel> channels) {
    _channels.removeWhere((channel) => channel.serverId == serverId);
    _channels.addAll(channels);

    _channels.sort((a, b) {
      final compareServer = a.serverId.compareTo(b.serverId);
      if (compareServer != 0) return compareServer;

      final comparePosition = a.position.compareTo(b.position);
      if (comparePosition != 0) return comparePosition;

      return a.name.compareTo(b.name);
    });

    // The deck this device is in may have just had its quality settings
    // changed by the owner.
    final joinedChannelId = _voiceTransport.snapshot.voiceChannelId;
    if (joinedChannelId != null) {
      for (final channel in channels) {
        if (channel.id == joinedChannelId &&
            channel.type == ChannelType.voice) {
          unawaited(
            _voiceTransport.updateChannelSettings(channel.voiceSettings),
          );
          break;
        }
      }
    }
  }

  void _upsertMessage(ChatMessage message) {
    final list = _messagesByChannel.putIfAbsent(message.channelId, () => []);
    final index = list.indexWhere((existing) => existing.id == message.id);

    if (index == -1) {
      if (_newerMessageCursorByChannel.containsKey(message.channelId)) {
        return;
      }
      list.add(message);
    } else {
      list[index] = message;
    }

    list.sort((a, b) => a.sentAt.compareTo(b.sentAt));
  }

  void _replaceMessageHistoryPage(String channelId, MessageHistoryPage page) {
    if (page.direction != 'before') {
      throw StateError('Initial message history must page backward.');
    }
    _messagesByChannel[channelId] = page.messages;
    _newerMessageCursorByChannel.remove(channelId);
    _hasOlderMessagesByChannel[channelId] = page.hasMore;
    if (page.nextCursor == null) {
      _olderMessageCursorByChannel.remove(channelId);
    } else {
      _olderMessageCursorByChannel[channelId] = page.nextCursor!;
    }
    if (page.forwardCursor == null) {
      _forwardMessageCursorByChannel.remove(channelId);
    } else {
      _forwardMessageCursorByChannel[channelId] = page.forwardCursor!;
    }
  }

  void _removeMessage(String channelId, String messageId) {
    final list = _messagesByChannel[channelId];
    if (list == null) {
      return;
    }

    list.removeWhere((message) => message.id == messageId);
  }

  void _setBusy(bool value) {
    _isBusy = value;
    notifyListeners();
  }

  void _restoreFromPrefs(SharedPreferences prefs) {
    _decodeServers(prefs.getString(_serversKey));
    _decodeChannels(prefs.getString(_channelsKey));
    _decodeMembers(prefs.getString(_membersKey));
    _decodeMessages(prefs.getString(_messagesKey));
    _decodeMessageCursors(
      prefs.getString(_messageForwardCursorsKey),
      _forwardMessageCursorByChannel,
    );
    _decodeMessageCursors(
      prefs.getString(_messageBackwardCursorsKey),
      _olderMessageCursorByChannel,
    );
    _decodeMessageCursors(
      prefs.getString(_messageNewerCursorsKey),
      _newerMessageCursorByChannel,
    );
    _hasOlderMessagesByChannel
      ..clear()
      ..addEntries(
        _olderMessageCursorByChannel.keys.map(
          (channelId) => MapEntry(channelId, true),
        ),
      );
    _decodeRememberedUsers(prefs.getString(_rememberedUsersKey));
    _decodeVoiceMemberVolumes(prefs.getString(_voiceMemberVolumesKey));
    _decodeChannelLayouts(prefs.getString(_channelLayoutsKey));

    _activeServerId = prefs.getString(_activeServerIdKey);
    _currentUsername = prefs.getString(_currentUsernameKey);
    _selectedServerId = prefs.getString(_selectedServerIdKey);
    _selectedChannelId = prefs.getString(_selectedChannelIdKey);
    _restoreSelectedApp(prefs.getString(_selectedAppKey));
    _globalYuid = prefs.getString(_globalYuidKey);

    _localDisplayNamesByAccount.clear();
    _localAvatarSourcesByAccount.clear();

    for (final entry in _membersByServer.entries.toList()) {
      _membersByServer[entry.key] = _applyLocalProfilesToMembers(
        entry.key,
        entry.value,
      );
    }

    if (_activeServerId != null && _serverById(_activeServerId) == null) {
      _activeServerId = null;
      _currentUsername = null;
    }

    if (_selectedServerId != null && _serverById(_selectedServerId) == null) {
      _selectedServerId = null;
      _selectedChannelId = null;
    }

    if (_selectedChannelId != null &&
        _channelById(_selectedChannelId) == null) {
      _selectedChannelId = null;
    }
  }

  Future<void> _persist() async {
    // Signing in or out of a server changes which background connections
    // listen for notifications.
    _scheduleBackgroundConnectionSync();
    final prefs = await SharedPreferences.getInstance();

    await _secretStorage.write(_secureTokensKey, jsonEncode(_tokensByServerId));
    await prefs.remove(_tokensKey);

    await prefs.setString(
      _serversKey,
      jsonEncode(_servers.map((server) => server.toJson()).toList()),
    );

    await prefs.setString(
      _channelsKey,
      jsonEncode(_channels.map((channel) => channel.toJson()).toList()),
    );

    await prefs.setString(
      _membersKey,
      jsonEncode({
        for (final entry in _membersByServer.entries)
          entry.key: entry.value.map((member) => member.toJson()).toList(),
      }),
    );

    await prefs.setString(
      _messagesKey,
      jsonEncode({
        for (final entry in _messagesByChannel.entries)
          entry.key: entry.value
              .skip(
                entry.value.length > _persistedMessagesPerChannel
                    ? entry.value.length - _persistedMessagesPerChannel
                    : 0,
              )
              .map((message) => message.toJson())
              .toList(),
      }),
    );
    await prefs.setString(
      _messageForwardCursorsKey,
      jsonEncode(_forwardMessageCursorByChannel),
    );
    await prefs.setString(
      _messageBackwardCursorsKey,
      jsonEncode(_olderMessageCursorByChannel),
    );
    await prefs.setString(
      _messageNewerCursorsKey,
      jsonEncode(_newerMessageCursorByChannel),
    );

    await prefs.setString(
      _rememberedUsersKey,
      jsonEncode(_rememberedUsersByServer),
    );

    await prefs.setString(
      _channelLayoutsKey,
      jsonEncode({
        for (final entry in _channelLayoutByServerId.entries)
          if (entry.value != null) entry.key: entry.value!.toJson(),
      }),
    );

    await prefs.setString(
      _voiceMemberVolumesKey,
      jsonEncode({
        for (final entry in _voiceMemberVolumesByServerId.entries)
          entry.key: entry.value,
      }),
    );

    if (_activeServerId != null) {
      await prefs.setString(_activeServerIdKey, _activeServerId!);
    } else {
      await prefs.remove(_activeServerIdKey);
    }

    if (_currentUsername != null) {
      await prefs.setString(_currentUsernameKey, _currentUsername!);
    } else {
      await prefs.remove(_currentUsernameKey);
    }

    if (_selectedServerId != null && _selectedServerId!.isNotEmpty) {
      await prefs.setString(_selectedServerIdKey, _selectedServerId!);
    } else {
      await prefs.remove(_selectedServerIdKey);
    }

    if (_selectedChannelId != null && _selectedChannelId!.isNotEmpty) {
      await prefs.setString(_selectedChannelIdKey, _selectedChannelId!);
    } else {
      await prefs.remove(_selectedChannelIdKey);
    }

    if (_globalYuid != null && _globalYuid!.isNotEmpty) {
      await prefs.setString(_globalYuidKey, _globalYuid!);
    } else {
      await prefs.remove(_globalYuidKey);
    }
    await prefs.remove(_localProfilesKey);
  }

  void _decodeChannelLayouts(String? raw) {
    _channelLayoutByServerId.clear();
    if (raw == null || raw.isEmpty) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      for (final entry in decoded.entries) {
        final layout = ChannelLayout.tryParse(entry.value);
        if (layout != null) {
          _channelLayoutByServerId[entry.key.toString()] = layout;
        }
      }
    } catch (_) {
      // A damaged cache is replaced by the next server update.
    }
  }

  void _decodeVoiceMemberVolumes(String? raw) {
    _voiceMemberVolumesByServerId.clear();

    if (raw == null || raw.isEmpty) return;

    final decoded = jsonDecode(raw);
    if (decoded is! Map) return;

    for (final entry in decoded.entries) {
      final serverId = entry.key.toString();
      final value = entry.value;
      if (value is! Map) continue;

      final volumes = <String, double>{};
      for (final subEntry in value.entries) {
        final parsed = switch (subEntry.value) {
          num value => value.toDouble(),
          String value => double.tryParse(value),
          _ => null,
        };
        if (parsed == null) continue;
        final safe = parsed.clamp(0.0, 1.5).toDouble();
        if ((safe - 1.0).abs() < 0.001) continue;
        volumes[subEntry.key.toString()] = safe;
      }

      if (volumes.isNotEmpty) {
        _voiceMemberVolumesByServerId[serverId] = volumes;
      }
    }
  }

  void _decodeServers(String? raw) {
    if (raw == null || raw.isEmpty) return;

    final decoded = jsonDecode(raw);
    if (decoded is! List) return;

    _servers
      ..clear()
      ..addAll(
        decoded.whereType<Map>().map(
          (item) => ChatServer.fromJson(Map<String, dynamic>.from(item)),
        ),
      );
  }

  void _decodeChannels(String? raw) {
    if (raw == null || raw.isEmpty) return;

    final decoded = jsonDecode(raw);
    if (decoded is! List) return;

    _channels
      ..clear()
      ..addAll(
        decoded.whereType<Map>().map(
          (item) => ChatChannel.fromJson(Map<String, dynamic>.from(item)),
        ),
      );
  }

  void _decodeMembers(String? raw) {
    if (raw == null || raw.isEmpty) return;

    final decoded = jsonDecode(raw);
    if (decoded is! Map) return;

    _membersByServer
      ..clear()
      ..addAll(
        decoded.map(
          (key, value) => MapEntry(
            key.toString(),
            (value as List)
                .whereType<Map>()
                .map((item) => Member.fromJson(Map<String, dynamic>.from(item)))
                .toList(),
          ),
        ),
      );
  }

  void _decodeMessages(String? raw) {
    if (raw == null || raw.isEmpty) return;

    final decoded = jsonDecode(raw);
    if (decoded is! Map) return;

    _messagesByChannel
      ..clear()
      ..addAll(
        decoded.map(
          (key, value) =>
              MapEntry(key.toString(), _decodeCachedMessageList(value)),
        ),
      );
  }

  static List<ChatMessage> _decodeCachedMessageList(dynamic value) {
    final messages = (value as List)
        .whereType<Map>()
        .map((item) => ChatMessage.fromJson(Map<String, dynamic>.from(item)))
        .toList();
    if (messages.length <= _persistedMessagesPerChannel) {
      return messages;
    }
    return messages.sublist(messages.length - _persistedMessagesPerChannel);
  }

  static void _decodeMessageCursors(
    String? raw,
    Map<String, String> destination,
  ) {
    destination.clear();
    if (raw == null || raw.isEmpty) return;
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return;
    for (final entry in decoded.entries) {
      final channelId = entry.key.toString();
      final cursor = entry.value.toString();
      if (channelId.isNotEmpty && cursor.isNotEmpty) {
        destination[channelId] = cursor;
      }
    }
  }

  void _decodeTokens(String? raw) {
    if (raw == null || raw.isEmpty) return;

    final decoded = jsonDecode(raw);
    if (decoded is! Map) return;

    _tokensByServerId
      ..clear()
      ..addAll(
        decoded.map((key, value) => MapEntry(key.toString(), value.toString())),
      );
  }

  Future<void> _restoreSecrets(SharedPreferences prefs) async {
    final securelyStoredTokens = await _secretStorage.read(_secureTokensKey);
    if ((securelyStoredTokens ?? '').isNotEmpty) {
      _decodeTokens(securelyStoredTokens);
      await prefs.remove(_tokensKey);
      return;
    }

    final legacyTokens = prefs.getString(_tokensKey);
    if ((legacyTokens ?? '').isEmpty) {
      return;
    }

    _decodeTokens(legacyTokens);
    await _secretStorage.write(_secureTokensKey, jsonEncode(_tokensByServerId));
    await prefs.remove(_tokensKey);
  }

  void _decodeRememberedUsers(String? raw) {
    if (raw == null || raw.isEmpty) return;

    final decoded = jsonDecode(raw);
    if (decoded is! Map) return;

    _rememberedUsersByServer
      ..clear()
      ..addAll(
        decoded.map((key, value) => MapEntry(key.toString(), value.toString())),
      );
  }
}

class _OutgoingMessage {
  /// The encrypted event id, so the confirmed message replaces this one in
  /// place; a local placeholder in a plaintext channel.
  final String id;

  /// Null in a plaintext channel.
  final String? operationId;
  final String serverId;
  final String channelId;
  final String content;
  final List<String> attachmentIds;
  final DateTime createdAt;
  bool failed = false;
  bool delivered = false;

  /// Its ciphertext is held by the MLS state and may have reached the server.
  bool staged = false;

  _OutgoingMessage({
    required this.id,
    required this.operationId,
    required this.serverId,
    required this.channelId,
    required this.content,
    required this.attachmentIds,
    required this.createdAt,
  });
}

class _VoiceRejoinIntent {
  final String serverId;
  final String channelId;
  final bool micMuted;
  final bool audioMuted;

  const _VoiceRejoinIntent({
    required this.serverId,
    required this.channelId,
    required this.micMuted,
    required this.audioMuted,
  });
}

String _attachmentMimeType(String name) {
  final extension = name.contains('.')
      ? name.split('.').last.toLowerCase()
      : '';
  return const {
        'png': 'image/png',
        'jpg': 'image/jpeg',
        'jpeg': 'image/jpeg',
        'gif': 'image/gif',
        'webp': 'image/webp',
        'mp4': 'video/mp4',
        'webm': 'video/webm',
        'mp3': 'audio/mpeg',
        'wav': 'audio/wav',
        'ogg': 'audio/ogg',
        'pdf': 'application/pdf',
        'txt': 'text/plain',
        'md': 'text/markdown',
        'json': 'application/json',
        'zip': 'application/zip',
      }[extension] ??
      'application/octet-stream';
}
