import 'dart:async';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import '../voice/call_connection_dialog.dart';
import '../voice/voice_member_menu.dart';
import 'package:flutter/services.dart';
import 'package:livekit_client/livekit_client.dart' as livekit;

import '../../app/theme.dart';
import '../../data/audio_preferences.dart';
import '../../data/media_e2ee_coordinator.dart';
import '../../data/mls_channel_runtime.dart';
import '../../data/voice_transport_service.dart';
import '../../data/web_drop.dart';
import '../../data/window_fullscreen.dart';
import '../../models/channel_model.dart';
import '../../models/member_model.dart';
import '../../models/link_preview_model.dart';
import '../../models/message_model.dart';
import '../../models/voice_models.dart';
import '../../shared/avatar_image.dart';
import '../../shared/avatar_palette.dart';
import '../voice/call_control_bar.dart';
import '../voice/video_stage.dart';
import 'message_input.dart';
import 'message_list.dart';
import 'slash_commands.dart';
import 'history_recovery_notice.dart';

/// How many columns the call grid uses for [count] people in a space of
/// [width] by [height].
int voiceGridColumns(
  int count, {
  required double width,
  required double height,
}) {
  if (count <= 1) return 1;
  if (count == 2) return width >= height ? 2 : 1;
  if (count <= 4) return 2;
  if (count <= 9) return 3;
  return 4;
}

class ChatArea extends StatefulWidget {
  /// An extra control beside the message box (the TTS button in voice chat).
  final Widget? composerAction;
  final ChatChannel channel;
  final List<ChatMessage> messages;
  final ValueChanged<String> onSend;
  final Future<void> Function(String content, List<String> attachmentIds)?
  onSendWithAttachments;
  final Future<ChatAttachment> Function(File file)? onUploadAttachment;
  final Future<void> Function(List<File> files, String content)?
  onSendEncryptedAttachment;
  final Future<void> Function(ChatAttachment attachment)?
  onDownloadEncryptedAttachment;
  final Future<void> Function(ChatAttachment attachment, String outputPath)?
  onPreviewEncryptedAttachment;
  final Future<void> Function(ChatMessage message, String emoji)?
  onToggleEncryptedReaction;
  final Future<LinkPreview?> Function(String url)? onLoadLinkPreview;

  /// Downloads a picture dropped from a web browser. Tests replace it.
  final Future<File> Function(Uri link)? fetchWebPicture;
  final Future<void> Function(ChatMessage message, String content)?
  onEditMessage;
  final Future<void> Function(ChatMessage message)? onDeleteMessage;

  /// For a message of this device that could not be sent.
  final ValueChanged<ChatMessage>? onRetryUnsentMessage;
  final ValueChanged<ChatMessage>? onDiscardUnsentMessage;

  /// Runs `/clear`. Null when this account may not clear messages.
  final Future<({int deleted, bool more})> Function(ClearCommand command)?
  onClearMessages;
  final Future<void> Function()? onLoadOlderMessages;
  final Future<void> Function()? onLoadNewerMessages;
  final bool hasOlderMessages;
  final bool hasNewerMessages;
  final bool loadingOlderMessages;
  final bool loadingNewerMessages;
  final bool canDeleteAnyMessage;
  final MlsChannelStartup? textE2eeStartup;
  final HistoryRecoveryUiState? historyRecovery;
  final Future<void> Function(String? destinationDeviceId)?
  onHistoryRecoveryAction;
  final Future<void> Function()? onCancelHistoryRecovery;

  final List<Member> members;
  final List<Member> voiceMembers;
  final VoiceDeckState? voiceDeckState;
  final bool isInSelectedVoiceDeck;
  final bool isBusy;

  final bool micMuted;
  final bool audioMuted;
  final bool cameraEnabled;
  final bool screenShareEnabled;
  final bool speaking;

  final bool micPermissionGranted;
  final bool micCaptureActive;
  final double micInputLevel;
  final double micInputPeak;
  final String? micInputError;

  final bool voiceTransportInitialized;
  final bool voiceTransportJoining;
  final bool voiceTransportJoined;
  final bool voiceTransportMicrophoneReady;
  final bool voiceTransportRemoteAudioAttached;
  final String? voiceTransportLocalPeerId;
  final String? voiceTransportChannelId;
  final String? voiceTransportError;
  final Map<String, VoiceTransportPeerState> voiceTransportPeers;
  final MediaE2eeStatus mediaE2eeStatus;

  /// Why call encryption failed on this device, when it has.
  final String? mediaE2eeFailureReason;

  /// Leaves and rejoins the voice deck to set call encryption up again.
  final Future<void> Function()? onRejoinVoiceDeck;
  final String? currentUserId;
  final double Function(String userId)? voiceMemberVolumeForUserId;
  final Future<void> Function(String userId, double volume)?
  onSetVoiceMemberVolume;

  /// Set when this account may moderate voice on this server.
  final VoiceMemberModeration? voiceModeration;
  final livekit.VideoTrack? localCameraTrack;
  final livekit.VideoTrack? localScreenShareTrack;
  final Map<String, livekit.VideoTrack> remoteCameraTracks;
  final Map<String, livekit.VideoTrack> remoteScreenShareTracks;

  final Future<void> Function()? onJoinVoiceDeck;
  final Future<void> Function()? onLeaveVoiceDeck;
  final Future<void> Function(bool value)? onSetMicMuted;
  final Future<void> Function(bool value)? onSetAudioMuted;
  final Future<void> Function(bool value)? onSetCameraEnabled;
  final Future<void> Function(bool value)? onSetScreenShareEnabled;

  /// Samples the call's connection for the readout behind the call bar.
  final CallConnectionSampler? sampleCallConnection;
  final Future<void> Function(bool value)? onSetSpeaking;

  /// Width of the voice channel's chat, which takes the member list's place
  /// on the right of a voice deck. Null keeps the call full width.
  final double? voiceChatWidth;

  /// Called with the horizontal drag distance on the chat's left edge.
  final ValueChanged<double>? onResizeVoiceChat;

  const ChatArea({
    super.key,
    required this.channel,
    required this.messages,
    this.onRetryUnsentMessage,
    this.onDiscardUnsentMessage,
    required this.onSend,
    this.composerAction,
    this.onSendWithAttachments,
    this.onUploadAttachment,
    this.onSendEncryptedAttachment,
    this.onDownloadEncryptedAttachment,
    this.onPreviewEncryptedAttachment,
    this.onToggleEncryptedReaction,
    this.onLoadLinkPreview,
    this.fetchWebPicture,
    this.onEditMessage,
    this.onDeleteMessage,
    this.onClearMessages,
    this.onLoadOlderMessages,
    this.onLoadNewerMessages,
    this.hasOlderMessages = false,
    this.hasNewerMessages = false,
    this.loadingOlderMessages = false,
    this.loadingNewerMessages = false,
    this.canDeleteAnyMessage = false,
    this.textE2eeStartup,
    this.historyRecovery,
    this.onHistoryRecoveryAction,
    this.onCancelHistoryRecovery,
    this.members = const [],
    this.voiceMembers = const [],
    this.voiceDeckState,
    this.isInSelectedVoiceDeck = false,
    this.isBusy = false,
    this.micMuted = false,
    this.audioMuted = false,
    this.cameraEnabled = false,
    this.screenShareEnabled = false,
    this.speaking = false,
    this.micPermissionGranted = false,
    this.micCaptureActive = false,
    this.micInputLevel = 0,
    this.micInputPeak = 0,
    this.micInputError,
    this.voiceTransportInitialized = false,
    this.voiceTransportJoining = false,
    this.voiceTransportJoined = false,
    this.voiceTransportMicrophoneReady = false,
    this.voiceTransportRemoteAudioAttached = false,
    this.voiceTransportLocalPeerId,
    this.voiceTransportChannelId,
    this.voiceTransportError,
    this.voiceTransportPeers = const {},
    this.mediaE2eeStatus = MediaE2eeStatus.idle,
    this.mediaE2eeFailureReason,
    this.onRejoinVoiceDeck,
    this.currentUserId,
    this.voiceMemberVolumeForUserId,
    this.onSetVoiceMemberVolume,
    this.voiceModeration,
    this.localCameraTrack,
    this.localScreenShareTrack,
    this.remoteCameraTracks = const {},
    this.remoteScreenShareTracks = const {},
    this.onJoinVoiceDeck,
    this.onLeaveVoiceDeck,
    this.onSetMicMuted,
    this.onSetAudioMuted,
    this.onSetCameraEnabled,
    this.onSetScreenShareEnabled,
    this.sampleCallConnection,
    this.onSetSpeaking,
    this.voiceChatWidth,
    this.onResizeVoiceChat,
  });

  @override
  State<ChatArea> createState() => _ChatAreaState();
}

class _EncryptedTextLifecycleNotice extends StatelessWidget {
  final MlsChannelStartup? startup;

  const _EncryptedTextLifecycleNotice({required this.startup});

  @override
  Widget build(BuildContext context) {
    final message = switch (startup?.readiness) {
      MlsChannelReadiness.waitingForWelcome =>
        'Encrypted messaging is waiting for this device to be added.',
      MlsChannelReadiness.waitingForMembership =>
        'Encrypted messaging is waiting for all enrolled devices.',
      MlsChannelReadiness.ready =>
        'End-to-end encrypted messaging is synchronized for this device.',
      null => 'Preparing encrypted messaging…',
    };
    return Container(
      margin: const EdgeInsets.fromLTRB(14, 8, 14, 14),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
      decoration: BoxDecoration(
        color: const Color(0xFF17211E),
        border: Border.all(color: const Color(0xFF31584C)),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          const Icon(Icons.lock_rounded, color: Color(0xFF8DD8BC), size: 19),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(
                color: Color(0xFFD5EDE4),
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ChatAreaState extends State<ChatArea> {
  final GlobalKey<MessageInputState> _messageInputKey =
      GlobalKey<MessageInputState>();
  final Map<String, GlobalKey> _messageItemKeys = {};
  final FocusNode _voiceKeyboardFocusNode = FocusNode(
    debugLabel: 'yappa_voice_keyboard_focus',
  );
  final ScrollController _messageScrollController = ScrollController();

  bool _isDragActive = false;
  bool _fetchingWebDrop = false;
  bool _isNearMessageBottom = true;
  bool _isNearMessageTop = false;
  bool _historyViewportShiftInProgress = false;
  int _unseenMessageCount = 0;
  bool _forceScrollToLatestOnNextMessage = false;
  Timer? _ticker;
  DateTime _now = DateTime.now();
  String? _focusedVoiceMemberId;

  /// The person this viewer clicked to see large, if any.
  String? _pinnedVoiceMemberId;

  /// Shows the full-screen stream above the whole window.
  final OverlayPortalController _voiceFullscreenPortal =
      OverlayPortalController(debugLabel: 'yappa_voice_fullscreen');

  /// The person whose stream fills the screen, if any.
  String? _fullscreenVoiceMemberId;

  /// Whether the strip of other people under a large stream is hidden.
  bool _voiceStripHidden = false;
  bool _pttPressed = false;
  bool _pttKeyboardDown = false;
  bool _pttMouseDown = false;
  ChatMessage? _editingMessage;

  /// Whether the voice channel's chat is showing beside the call.
  bool get _voiceChatOpen =>
      _isVoiceDeck &&
      widget.channel.hasTextFeed &&
      widget.voiceChatWidth != null;

  /// Whether files dropped on this chat can be attached: the chat has to be
  /// showing its message box, which then sends them the way this channel
  /// needs (plain upload, or encrypted for encrypted text and voice chats).
  bool get _canAttach {
    final channel = widget.channel;
    if (!channel.hasTextFeed) return false;
    if (_isVoiceDeck && !_voiceChatOpen) return false;
    if (channel.encryptionMode == ChannelEncryptionMode.e2ee) {
      return widget.onSendEncryptedAttachment != null &&
          widget.textE2eeStartup?.readiness == MlsChannelReadiness.ready;
    }
    return channel.allowsPlaintextMessaging &&
        widget.onUploadAttachment != null;
  }

  bool get _isVoiceDeck => widget.channel.type == ChannelType.voice;

  @override
  void initState() {
    super.initState();
    _messageScrollController.addListener(_handleMessageScroll);
    WebLinkDrops.instance.addListener(_handleWebLinkDrop);
    _syncTicker();
    _syncFocusedParticipant();
    _syncKeyboardFocus();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollToLatest(jump: true);
    });
  }

  @override
  void didUpdateWidget(covariant ChatArea oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncTicker();
    _syncFocusedParticipant();
    _syncKeyboardFocus();
    _syncVoiceFullscreen();

    if ((!widget.isInSelectedVoiceDeck || !_isVoiceDeck) && _pttPressed) {
      _pttPressed = false;
    }

    if (!_isVoiceDeck) {
      _pttKeyboardDown = false;
      _pttMouseDown = false;
    }

    if (_editingMessage != null &&
        !widget.messages.any((message) => message.id == _editingMessage!.id)) {
      _editingMessage = null;
    }

    if (widget.channel.id != oldWidget.channel.id) {
      _editingMessage = null;
      _unseenMessageCount = 0;
      _isNearMessageBottom = true;
      _isNearMessageTop = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _scrollToLatest(jump: true);
      });
      return;
    }

    if ((!_isVoiceDeck || _voiceChatOpen) &&
        !_historyViewportShiftInProgress &&
        _hasIncomingMessageChange(oldWidget)) {
      final shouldForceScroll = _forceScrollToLatestOnNextMessage;
      _forceScrollToLatestOnNextMessage = false;

      final wasNearBottom = _isNearMessageBottom;
      if (shouldForceScroll || wasNearBottom) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _scrollToLatest();
        });
      } else {
        final addedCount = widget.messages.length - oldWidget.messages.length;
        if (addedCount > 0) {
          setState(() {
            _unseenMessageCount += addedCount;
          });
        }
      }
    }
  }

  @override
  void dispose() {
    _ticker?.cancel();
    WebLinkDrops.instance.removeListener(_handleWebLinkDrop);
    if (_fullscreenVoiceMemberId != null) {
      unawaited(WindowFullscreen.set(false));
    }
    _messageScrollController
      ..removeListener(_handleMessageScroll)
      ..dispose();
    _voiceKeyboardFocusNode.dispose();
    super.dispose();
  }

  bool _hasIncomingMessageChange(ChatArea oldWidget) {
    if (widget.messages.length != oldWidget.messages.length) {
      return widget.messages.isEmpty ||
          oldWidget.messages.isEmpty ||
          widget.messages.last.id != oldWidget.messages.last.id;
    }

    if (widget.messages.isEmpty || oldWidget.messages.isEmpty) {
      return false;
    }

    return widget.messages.last.id != oldWidget.messages.last.id;
  }

  Future<void> _loadHistoryPreservingViewport({
    required bool older,
    required Future<void> Function()? load,
  }) async {
    if (load == null || widget.messages.isEmpty) {
      return;
    }
    final anchorId = _visibleHistoryAnchorId(older: older);
    if (anchorId == null) {
      await load();
      return;
    }
    final anchorContext = _messageItemKeys[anchorId]?.currentContext;
    final anchorBox = anchorContext?.findRenderObject() as RenderBox?;
    final originalY = anchorBox
        ?.localToGlobal(Offset(0, anchorBox.size.height))
        .dy;

    _historyViewportShiftInProgress = true;
    try {
      await load();
      if (!mounted || originalY == null) {
        return;
      }
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || !_messageScrollController.hasClients) {
        return;
      }
      var updatedContext = _messageItemKeys[anchorId]?.currentContext;
      if (updatedContext == null) {
        final sourceIndex = widget.messages.indexWhere(
          (message) => message.id == anchorId,
        );
        if (sourceIndex < 0) {
          return;
        }
        final position = _messageScrollController.position;
        final reverseIndex = widget.messages.length - 1 - sourceIndex;
        final denominator = (widget.messages.length - 1).clamp(1, 1 << 30);
        position.jumpTo(
          (position.maxScrollExtent * reverseIndex / denominator).clamp(
            position.minScrollExtent,
            position.maxScrollExtent,
          ),
        );
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted) {
          return;
        }
        updatedContext = _messageItemKeys[anchorId]?.currentContext;
      }
      final updatedBox = updatedContext?.findRenderObject() as RenderBox?;
      if (updatedBox == null || !updatedBox.attached) {
        return;
      }
      await _restoreHistoryAnchorY(anchorId, originalY);
    } finally {
      _historyViewportShiftInProgress = false;
    }
  }

  Future<void> _restoreHistoryAnchorY(String anchorId, double targetY) async {
    for (var attempt = 0; attempt < 3; attempt += 1) {
      if (!mounted || !_messageScrollController.hasClients) {
        return;
      }
      final context = _messageItemKeys[anchorId]?.currentContext;
      final box = context?.findRenderObject() as RenderBox?;
      if (box == null || !box.attached) {
        return;
      }
      final currentY = box.localToGlobal(Offset(0, box.size.height)).dy;
      if ((targetY - currentY).abs() < 0.5) {
        return;
      }

      final position = _messageScrollController.position;
      final positiveRoom = position.maxScrollExtent - position.pixels;
      final negativeRoom = position.pixels - position.minScrollExtent;
      final probeDelta = positiveRoom >= 8
          ? 8.0
          : negativeRoom >= 8
          ? -8.0
          : 0.0;
      if (probeDelta == 0) {
        return;
      }
      position.jumpTo(position.pixels + probeDelta);
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) {
        return;
      }
      final probeContext = _messageItemKeys[anchorId]?.currentContext;
      final probeBox = probeContext?.findRenderObject() as RenderBox?;
      if (probeBox == null || !probeBox.attached) {
        return;
      }
      final probeY = probeBox.localToGlobal(Offset(0, probeBox.size.height)).dy;
      final slope = (probeY - currentY) / probeDelta;
      if (slope.abs() < 0.01) {
        return;
      }
      final correctedPixels = position.pixels + ((targetY - probeY) / slope);
      position.jumpTo(
        correctedPixels.clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        ),
      );
      await WidgetsBinding.instance.endOfFrame;
    }
  }

  String? _visibleHistoryAnchorId({required bool older}) {
    if (!_messageScrollController.hasClients) {
      return null;
    }
    final viewportBox =
        _messageScrollController.position.context.storageContext
                .findRenderObject()
            as RenderBox?;
    if (viewportBox == null || !viewportBox.hasSize) {
      return null;
    }
    final viewport = viewportBox.localToGlobal(Offset.zero) & viewportBox.size;
    String? selectedId;
    double? selectedY;
    for (final message in widget.messages) {
      final box =
          _messageItemKeys[message.id]?.currentContext?.findRenderObject()
              as RenderBox?;
      if (box == null || !box.attached || !box.hasSize) {
        continue;
      }
      final bounds = box.localToGlobal(Offset.zero) & box.size;
      if (bounds.intersect(viewport).isEmpty) {
        continue;
      }
      final y = bounds.center.dy;
      if (selectedY == null || (older ? y < selectedY : y > selectedY)) {
        selectedId = message.id;
        selectedY = y;
      }
    }
    return selectedId;
  }

  bool _isScrolledNearBottom() {
    if (!_messageScrollController.hasClients) {
      return true;
    }

    final position = _messageScrollController.position;
    return (position.pixels - position.minScrollExtent) <= 36;
  }

  bool _isScrolledNearTop() {
    if (!_messageScrollController.hasClients) {
      return false;
    }

    final position = _messageScrollController.position;
    return (position.maxScrollExtent - position.pixels) <= 36;
  }

  void _handleMessageScroll() {
    final isNearBottom = _isScrolledNearBottom();
    final isNearTop = _isScrolledNearTop();
    if (isNearBottom == _isNearMessageBottom &&
        isNearTop == _isNearMessageTop &&
        (!isNearBottom || _unseenMessageCount == 0)) {
      return;
    }

    setState(() {
      _isNearMessageBottom = isNearBottom;
      _isNearMessageTop = isNearTop;
      if (isNearBottom) {
        _unseenMessageCount = 0;
      }
    });
  }

  Future<void> _scrollToLatest({bool jump = false}) async {
    if (!_messageScrollController.hasClients) {
      return;
    }

    final position = _messageScrollController.position;
    final target = position.minScrollExtent;

    if (jump) {
      _messageScrollController.jumpTo(target);
    } else {
      try {
        await _messageScrollController.animateTo(
          target,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
        );
      } catch (_) {}
    }

    _markMessagesAsSeen();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _settleScrollToLatest();
    });
  }

  void _settleScrollToLatest([int pass = 0]) {
    if (!mounted || !_messageScrollController.hasClients) {
      return;
    }

    final position = _messageScrollController.position;
    final target = position.minScrollExtent;
    final distance = target - position.pixels;

    if (distance.abs() > 1) {
      _messageScrollController.jumpTo(target);
    }

    _markMessagesAsSeen();

    if (pass < 1) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _settleScrollToLatest(pass + 1);
      });
    }
  }

  void _markMessagesAsSeen() {
    if (_unseenMessageCount == 0 && _isNearMessageBottom) {
      return;
    }

    setState(() {
      _unseenMessageCount = 0;
      _isNearMessageBottom = true;
    });
  }

  void _handleScrollToLatestPressed() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollToLatest();
    });
  }

  /// Runs [content] as a slash command when it is one. Every way of sending
  /// a text message has to come through here first.
  bool _interceptSlashCommand(String content) {
    final command = parseSlashCommand(content, widget.members);
    if (command is SlashNotACommand) return false;
    unawaited(_runSlashCommand(command));
    return true;
  }

  void _handleLocalSend(String content) {
    if (_interceptSlashCommand(content)) return;
    _forceScrollToLatestOnNextMessage = true;
    widget.onSend(content);
  }

  void _showCommandNotice(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _runSlashCommand(SlashCommandResult result) async {
    if (result is SlashCommandError) {
      _showCommandNotice(result.message);
      return;
    }
    if (result is! SlashClear) return;

    final clear = widget.onClearMessages;
    if (clear == null) {
      _showCommandNotice('Only the owner and admins can clear messages.');
      return;
    }
    final command = result.command;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: NewChatColors.panel,
        title: const Text('Clear messages'),
        content: Text(command.confirmationFor(widget.channel.name)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const ValueKey('clear-messages-confirm'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    try {
      final outcome = await clear(command);
      final amount = outcome.deleted == 1
          ? '1 message'
          : '${outcome.deleted} messages';
      _showCommandNotice(
        outcome.deleted == 0
            ? 'Nothing matched, so nothing was deleted.'
            : outcome.more
            ? 'Deleted $amount. Run it again to clear the rest.'
            : 'Deleted $amount.',
      );
    } catch (error) {
      _showCommandNotice(
        error.toString().replaceFirst(RegExp(r'^Exception: '), ''),
      );
    }
  }

  Future<void> _handleLocalSendWithAttachments(
    String content,
    List<String> attachmentIds,
  ) async {
    // Ordinary feeds send every message this way, with or without files.
    if (attachmentIds.isEmpty && _interceptSlashCommand(content)) return;
    _forceScrollToLatestOnNextMessage = true;
    await widget.onSendWithAttachments!(content, attachmentIds);
  }

  void _beginEditingMessage(ChatMessage message) {
    if (message.authorId != widget.currentUserId ||
        widget.onEditMessage == null) {
      return;
    }

    setState(() {
      _editingMessage = message;
    });
  }

  void _cancelEditingMessage() {
    if (_editingMessage == null) {
      return;
    }

    setState(() {
      _editingMessage = null;
    });
  }

  Future<void> _handleEditMessage(String messageId, String content) async {
    final editingMessage = _editingMessage;
    if (editingMessage == null || editingMessage.id != messageId) {
      return;
    }

    await widget.onEditMessage?.call(editingMessage, content);

    if (!mounted) return;
    setState(() {
      _editingMessage = null;
    });
  }

  Future<void> _handleDeleteMessage(ChatMessage message) async {
    final confirmed =
        await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            backgroundColor: NewChatColors.panel,
            title: const Text('Delete message?'),
            content: Text(
              message.authorId == widget.currentUserId
                  ? 'This will permanently remove your message.'
                  : "This will permanently remove ${message.author}'s message.",
              style: TextStyle(color: NewChatColors.textMuted),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: const Text('Delete'),
              ),
            ],
          ),
        ) ??
        false;

    if (!confirmed) {
      return;
    }

    await widget.onDeleteMessage?.call(message);

    if (!mounted) return;
    if (_editingMessage?.id == message.id) {
      setState(() {
        _editingMessage = null;
      });
    }
  }

  void _syncTicker() {
    final shouldTick =
        _isVoiceDeck && widget.voiceDeckState?.activeSince != null;

    if (shouldTick && _ticker == null) {
      _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        setState(() {
          _now = DateTime.now();
        });
      });
      return;
    }

    if (!shouldTick && _ticker != null) {
      _ticker?.cancel();
      _ticker = null;
      setState(() {
        _now = DateTime.now();
      });
    }
  }

  void _syncKeyboardFocus() {
    if (!_isVoiceDeck) {
      if (_voiceKeyboardFocusNode.hasFocus) {
        _voiceKeyboardFocusNode.unfocus();
      }
      return;
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_textInputHasFocus) return;
      if (!_voiceKeyboardFocusNode.hasFocus) {
        _voiceKeyboardFocusNode.requestFocus();
      }
    });
  }

  /// True while someone is typing in a text field, such as the voice
  /// channel's side chat. Push-to-talk keys and focus grabs stay out of it.
  bool get _textInputHasFocus {
    final primary = FocusManager.instance.primaryFocus;
    if (primary == null || primary == _voiceKeyboardFocusNode) return false;
    return primary.context?.findAncestorWidgetOfExactType<EditableText>() !=
        null;
  }

  bool _memberHasLiveScreenShare(Member member) {
    if (member.id == widget.currentUserId) {
      return widget.screenShareEnabled && widget.localScreenShareTrack != null;
    }
    return member.voiceState.screenShareEnabled &&
        widget.remoteScreenShareTracks.containsKey(member.id);
  }

  /// Whether one person fills the call view, with everyone else in a strip
  /// under them. Otherwise everyone gets an equal tile.
  bool get _voiceSpotlight {
    final focused = _focusedMember;
    if (focused == null) return false;
    return focused.id == _pinnedVoiceMemberId ||
        _memberHasLiveScreenShare(focused);
  }

  void _toggleVoicePin(Member member) {
    setState(() {
      if (_pinnedVoiceMemberId == member.id) {
        _pinnedVoiceMemberId = null;
        _syncFocusedParticipant();
      } else {
        _pinnedVoiceMemberId = member.id;
        _focusedVoiceMemberId = member.id;
      }
    });
  }

  bool _memberHasLiveVideo(Member member) {
    if (_memberHasLiveScreenShare(member)) return true;
    if (member.id == widget.currentUserId) {
      return widget.localCameraTrack != null;
    }
    return widget.remoteCameraTracks.containsKey(member.id);
  }

  void _enterVoiceFullscreen(Member member) {
    setState(() => _fullscreenVoiceMemberId = member.id);
    _voiceFullscreenPortal.show();
    unawaited(WindowFullscreen.set(true));
  }

  void _exitVoiceFullscreen() {
    if (_fullscreenVoiceMemberId == null) return;
    if (mounted) {
      setState(() => _fullscreenVoiceMemberId = null);
    }
    _voiceFullscreenPortal.hide();
    unawaited(WindowFullscreen.set(false));
    if (_isVoiceDeck && mounted) {
      _voiceKeyboardFocusNode.requestFocus();
    }
  }

  /// Leaves full screen once its stream ends, its person leaves, or the
  /// viewer moves to another channel.
  void _syncVoiceFullscreen() {
    final memberId = _fullscreenVoiceMemberId;
    if (memberId == null) return;
    final member = widget.voiceMembers.cast<Member?>().firstWhere(
      (member) => member?.id == memberId,
      orElse: () => null,
    );
    if (_isVoiceDeck && member != null && _memberHasLiveVideo(member)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_fullscreenVoiceMemberId == memberId) _exitVoiceFullscreen();
    });
  }

  void _toggleVoiceStrip() {
    setState(() => _voiceStripHidden = !_voiceStripHidden);
  }

  void _syncFocusedParticipant() {
    if (!_isVoiceDeck) {
      _focusedVoiceMemberId = null;
      _pinnedVoiceMemberId = null;
      return;
    }

    if (widget.voiceMembers.isEmpty) {
      _focusedVoiceMemberId = null;
      _pinnedVoiceMemberId = null;
      return;
    }

    final pinnedId = _pinnedVoiceMemberId;
    if (pinnedId != null) {
      if (widget.voiceMembers.any((member) => member.id == pinnedId)) {
        _focusedVoiceMemberId = pinnedId;
        return;
      }
      _pinnedVoiceMemberId = null;
    }

    final hasLiveScreenShare = _memberHasLiveScreenShare;

    bool hasLiveCamera(Member member) {
      if (member.id == widget.currentUserId) {
        return widget.localCameraTrack != null;
      }
      return widget.remoteCameraTracks.containsKey(member.id);
    }

    final sharingMember = widget.voiceMembers.cast<Member?>().firstWhere(
      (member) => member != null && hasLiveScreenShare(member),
      orElse: () => null,
    );

    if (sharingMember != null) {
      _focusedVoiceMemberId = sharingMember.id;
      return;
    }

    final cameraMember = widget.voiceMembers.cast<Member?>().firstWhere(
      (member) => member != null && hasLiveCamera(member),
      orElse: () => null,
    );

    if (cameraMember != null && _focusedVoiceMemberId == null) {
      _focusedVoiceMemberId = cameraMember.id;
      return;
    }

    final speakingMember = widget.voiceMembers.cast<Member?>().firstWhere(
      (member) => member?.voiceState.speaking == true,
      orElse: () => null,
    );

    if (speakingMember != null && _focusedVoiceMemberId == null) {
      _focusedVoiceMemberId = speakingMember.id;
      return;
    }

    final stillExists = widget.voiceMembers.any(
      (member) => member.id == _focusedVoiceMemberId,
    );

    if (!stillExists) {
      _focusedVoiceMemberId = widget.voiceMembers.first.id;
    }
  }

  void _showCallConnection() {
    final sample = widget.sampleCallConnection;
    if (sample == null) return;
    unawaited(
      showCallConnectionDialog(
        context: context,
        sample: sample,
        nameFor: (peerId) {
          for (final member in [...widget.voiceMembers, ...widget.members]) {
            if (member.id == peerId) return member.name;
          }
          return 'Someone';
        },
      ),
    );
  }

  String _formatElapsed(DateTime? since) {
    if (since == null) {
      return '00:00';
    }

    final duration = _now.difference(since.toLocal());
    final safe = duration.isNegative ? Duration.zero : duration;

    final hours = safe.inHours;
    final minutes = safe.inMinutes.remainder(60);
    final seconds = safe.inSeconds.remainder(60);

    final mm = minutes.toString().padLeft(2, '0');
    final ss = seconds.toString().padLeft(2, '0');

    if (hours > 0) {
      final hh = hours.toString().padLeft(2, '0');
      return '$hh:$mm:$ss';
    }

    return '$mm:$ss';
  }

  Future<void> _handleDroppedFiles(List<File> files) async {
    if (!_canAttach || files.isEmpty) return;
    await _messageInputKey.currentState?.uploadDroppedFiles(files);
  }

  /// Pictures dragged from a web browser arrive as addresses, not files:
  /// each is downloaded and then attached like a dropped file.
  void _handleWebLinkDrop(List<Uri> links, Offset position) {
    if (!mounted || !_canAttach || _fetchingWebDrop) return;
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    if (!box.paintBounds.contains(box.globalToLocal(position))) return;
    unawaited(_attachWebPictures(links));
  }

  Future<void> _attachWebPictures(List<Uri> links) async {
    _fetchingWebDrop = true;
    final fetch = widget.fetchWebPicture ?? fetchDroppedWebPicture;
    final files = <File>[];
    String? problem;
    try {
      for (final link in links) {
        try {
          files.add(await fetch(link));
        } on WebDropException catch (error) {
          problem ??= error.message;
        } catch (_) {
          problem ??= 'Could not download that picture.';
        }
      }
      if (!mounted) return;
      if (files.isNotEmpty) await _handleDroppedFiles(files);
      if (problem != null) {
        _messageInputKey.currentState?.showAttachError(problem);
      }
    } finally {
      _fetchingWebDrop = false;
      for (final file in files) {
        try {
          await file.parent.delete(recursive: true);
        } catch (_) {}
      }
    }
  }

  Future<void> _setSpeakingPressed(bool value) async {
    if (!widget.isInSelectedVoiceDeck) return;
    if (_pttPressed == value) return;

    setState(() {
      _pttPressed = value;
    });

    try {
      await widget.onSetSpeaking?.call(value);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _pttPressed = !value;
      });
    }
  }

  String _normalizedPttLabel() {
    return YappaAudioPreferences.pushToTalkKeyLabel.trim().toLowerCase();
  }

  bool get _pttModeEnabled =>
      YappaAudioPreferences.voiceInputMode == YappaVoiceInputMode.pushToTalk;

  Set<String> _bindingNamesForLogicalKey(LogicalKeyboardKey key) {
    final names = <String>{};

    final keyLabel = key.keyLabel.trim().toLowerCase();
    if (keyLabel.isNotEmpty) {
      names.add(keyLabel);
    }

    final debugName = (key.debugName ?? '').trim().toLowerCase();
    if (debugName.isNotEmpty) {
      names.add(debugName);
    }

    if (key == LogicalKeyboardKey.space) {
      names.addAll({'space', 'spacebar'});
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      names.addAll({'enter', 'return'});
    }
    if (key == LogicalKeyboardKey.escape) {
      names.addAll({'escape', 'esc'});
    }
    if (key == LogicalKeyboardKey.tab) {
      names.add('tab');
    }
    if (key == LogicalKeyboardKey.backspace) {
      names.add('backspace');
    }
    if (key == LogicalKeyboardKey.shiftLeft) {
      names.addAll({'left shift', 'shift left', 'lshift'});
    }
    if (key == LogicalKeyboardKey.shiftRight) {
      names.addAll({'right shift', 'shift right', 'rshift'});
    }
    if (key == LogicalKeyboardKey.shiftLeft ||
        key == LogicalKeyboardKey.shiftRight) {
      names.add('shift');
    }
    if (key == LogicalKeyboardKey.controlLeft) {
      names.addAll({
        'left ctrl',
        'ctrl left',
        'left control',
        'control left',
        'lctrl',
      });
    }
    if (key == LogicalKeyboardKey.controlRight) {
      names.addAll({
        'right ctrl',
        'ctrl right',
        'right control',
        'control right',
        'rctrl',
      });
    }
    if (key == LogicalKeyboardKey.controlLeft ||
        key == LogicalKeyboardKey.controlRight) {
      names.addAll({'ctrl', 'control'});
    }
    if (key == LogicalKeyboardKey.altLeft) {
      names.addAll({'left alt', 'alt left', 'lalt'});
    }
    if (key == LogicalKeyboardKey.altRight) {
      names.addAll({'right alt', 'alt right', 'ralt'});
    }
    if (key == LogicalKeyboardKey.altLeft ||
        key == LogicalKeyboardKey.altRight) {
      names.add('alt');
    }

    return names;
  }

  bool _matchesKeyboardPttBinding(LogicalKeyboardKey key) {
    final binding = _normalizedPttLabel();
    if (binding.isEmpty || binding.startsWith('mouse')) {
      return false;
    }

    return _bindingNamesForLogicalKey(key).contains(binding);
  }

  int? _mouseButtonMaskForBinding() {
    switch (_normalizedPttLabel()) {
      case 'left mouse':
      case 'mouse 1':
        return kPrimaryMouseButton;
      case 'right mouse':
      case 'mouse 2':
        return kSecondaryMouseButton;
      case 'middle mouse':
      case 'mouse 3':
        return kMiddleMouseButton;
      case 'mouse 4':
      case 'back mouse':
      case 'back button':
        return kBackMouseButton;
      case 'mouse 5':
      case 'forward mouse':
      case 'forward button':
        return kForwardMouseButton;
      default:
        return null;
    }
  }

  void _handleVoiceKeyEvent(KeyEvent event) {
    if (!_isVoiceDeck || !_pttModeEnabled) return;
    if (widget.micMuted) return;

    final key = event.logicalKey;
    if (!_matchesKeyboardPttBinding(key)) return;

    // Typing in the side chat must not key the microphone. A release still
    // goes through so a held key never leaves the mic open.
    if (event is KeyDownEvent && _textInputHasFocus) return;

    if (event is KeyDownEvent && !_pttKeyboardDown) {
      _pttKeyboardDown = true;
      _setSpeakingPressed(true);
      return;
    }

    if (event is KeyUpEvent) {
      _pttKeyboardDown = false;
      if (!_pttMouseDown) {
        _setSpeakingPressed(false);
      }
    }
  }

  void _handleVoicePointerDown(PointerDownEvent event) {
    if (!_isVoiceDeck || !_pttModeEnabled) return;
    if (widget.micMuted) return;

    final mask = _mouseButtonMaskForBinding();
    if (mask == null) return;

    if ((event.buttons & mask) != 0 && !_pttMouseDown) {
      _pttMouseDown = true;
      _setSpeakingPressed(true);
    }
  }

  void _handleVoicePointerUp(PointerEvent event) {
    if (!_isVoiceDeck) return;

    final mask = _mouseButtonMaskForBinding();
    if (mask == null) return;

    final stillPressed = (event.buttons & mask) != 0;
    if (!stillPressed && _pttMouseDown) {
      _pttMouseDown = false;
      if (!_pttKeyboardDown) {
        _setSpeakingPressed(false);
      }
    }
  }

  Member? get _focusedMember {
    if (_focusedVoiceMemberId == null) return null;
    for (final member in widget.voiceMembers) {
      if (member.id == _focusedVoiceMemberId) {
        return member;
      }
    }
    return null;
  }

  List<Member> get _otherVoiceMembers {
    final focusedId = _focusedMember?.id;
    return widget.voiceMembers
        .where((member) => member.id != focusedId)
        .toList(growable: false);
  }

  /// The text feed: history pagers, messages, encryption notices and the
  /// composer. Text channels show it full size; voice channels show it in the
  /// side chat next to the call.
  List<Widget> _buildTextFeedChildren() {
    return [
      if (widget.hasOlderMessages)
        _HistoryPager(
          loading: widget.loadingOlderMessages,
          enabledAtBoundary: _isNearMessageTop,
          direction: 'older',
          onLoad: () => _loadHistoryPreservingViewport(
            older: true,
            load: widget.onLoadOlderMessages,
          ),
        ),
      Expanded(
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned.fill(
              child: MessageList(
                messages: widget.messages,
                members: widget.members,
                controller: _messageScrollController,
                messageItemKeys: _messageItemKeys,
                previewLoader: widget.onLoadLinkPreview,
                currentUserId: widget.currentUserId,
                canDeleteAnyMessage: widget.canDeleteAnyMessage,
                onEditMessage: widget.onEditMessage == null
                    ? null
                    : _beginEditingMessage,
                onDeleteMessage: widget.onDeleteMessage == null
                    ? null
                    : _handleDeleteMessage,
                onQuoteMessage: widget.channel.hasTextFeed
                    ? (message) => _messageInputKey.currentState?.insertQuote(
                        quoteMessageText(message.content),
                      )
                    : null,
                onDownloadEncryptedAttachment:
                    widget.onDownloadEncryptedAttachment,
                onPreviewEncryptedAttachment:
                    widget.onPreviewEncryptedAttachment,
                onRetryUnsentMessage: widget.onRetryUnsentMessage,
                onDiscardUnsentMessage: widget.onDiscardUnsentMessage,
                onToggleReaction:
                    widget.channel.encryptionMode == ChannelEncryptionMode.e2ee
                    ? widget.onToggleEncryptedReaction
                    : null,
              ),
            ),
            if (!_isNearMessageBottom)
              Positioned(
                right: 28,
                bottom: 18,
                child: _ScrollToLatestButton(
                  unseenCount: _unseenMessageCount,
                  onPressed: _handleScrollToLatestPressed,
                ),
              ),
          ],
        ),
      ),
      if (widget.hasNewerMessages)
        _HistoryPager(
          loading: widget.loadingNewerMessages,
          enabledAtBoundary: _isNearMessageBottom,
          direction: 'newer',
          onLoad: () => _loadHistoryPreservingViewport(
            older: false,
            load: widget.onLoadNewerMessages,
          ),
        ),
      // Only setup that is still in progress or waiting gets a notice; a
      // ready feed needs no banner.
      if (widget.channel.encryptionMode == ChannelEncryptionMode.e2ee &&
          widget.textE2eeStartup?.readiness != MlsChannelReadiness.ready)
        _EncryptedTextLifecycleNotice(startup: widget.textE2eeStartup),
      // "History begins when this device joined" is the normal case and has
      // nothing to act on, so it stays hidden; recovery steps still show.
      if (widget.channel.encryptionMode == ChannelEncryptionMode.e2ee &&
          widget.textE2eeStartup?.readiness == MlsChannelReadiness.ready &&
          widget.historyRecovery != null &&
          widget.historyRecovery!.phase !=
              HistoryRecoveryUiPhase.beginsOnThisDevice)
        HistoryRecoveryNotice(
          state: widget.historyRecovery!,
          onAction: widget.onHistoryRecoveryAction,
          onCancel: widget.onCancelHistoryRecovery,
        ),
      if (widget.channel.encryptionMode != ChannelEncryptionMode.e2ee ||
          widget.textE2eeStartup?.readiness == MlsChannelReadiness.ready)
        MessageInput(
          key: _messageInputKey,
          channel: widget.channel,
          leadingAction: widget.composerAction,
          onSend: _handleLocalSend,
          onSendWithAttachments:
              widget.channel.encryptionMode == ChannelEncryptionMode.e2ee ||
                  widget.onSendWithAttachments == null
              ? null
              : _handleLocalSendWithAttachments,
          onUploadAttachment:
              widget.channel.encryptionMode == ChannelEncryptionMode.e2ee
              ? null
              : widget.onUploadAttachment,
          onSendEncryptedAttachment:
              widget.channel.encryptionMode == ChannelEncryptionMode.e2ee
              ? widget.onSendEncryptedAttachment
              : null,
          slashAssist: (text) => slashAssistFor(
            text,
            members: widget.members,
            canClear: widget.onClearMessages != null,
          ),
          editingMessageId: _editingMessage?.id,
          editingContent: _editingMessage?.content,
          editingAuthorName: _editingMessage?.author,
          onEdit: widget.onEditMessage == null ? null : _handleEditMessage,
          onCancelEdit: _editingMessage == null ? null : _cancelEditingMessage,
          dragHandlingEnabled: false,
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final content = Stack(
      children: [
        Container(
          color: NewChatColors.chrome,
          child: Column(
            children: [
              if (_isVoiceDeck)
                Expanded(
                  child: _VoiceDeckRoom(
                    channel: widget.channel,
                    isInSelectedVoiceDeck: widget.isInSelectedVoiceDeck,
                    voiceMembers: widget.voiceMembers,
                    focusedMember: _focusedMember,
                    otherMembers: _otherVoiceMembers,
                    elapsedLabel: _formatElapsed(
                      widget.voiceDeckState?.activeSince,
                    ),
                    micMuted: widget.micMuted,
                    audioMuted: widget.audioMuted,
                    cameraEnabled: widget.cameraEnabled,
                    screenShareEnabled: widget.screenShareEnabled,
                    speaking: widget.speaking,
                    isPttPressed: _pttPressed,
                    micPermissionGranted: widget.micPermissionGranted,
                    micCaptureActive: widget.micCaptureActive,
                    micInputLevel: widget.micInputLevel,
                    micInputPeak: widget.micInputPeak,
                    micInputError: widget.micInputError,
                    voiceTransportInitialized: widget.voiceTransportInitialized,
                    voiceTransportJoining: widget.voiceTransportJoining,
                    voiceTransportJoined: widget.voiceTransportJoined,
                    voiceTransportMicrophoneReady:
                        widget.voiceTransportMicrophoneReady,
                    voiceTransportRemoteAudioAttached:
                        widget.voiceTransportRemoteAudioAttached,
                    voiceTransportLocalPeerId: widget.voiceTransportLocalPeerId,
                    voiceTransportChannelId: widget.voiceTransportChannelId,
                    voiceTransportError: widget.voiceTransportError,
                    voiceTransportPeers: widget.voiceTransportPeers,
                    mediaE2eeStatus: widget.mediaE2eeStatus,
                    mediaE2eeFailureReason: widget.mediaE2eeFailureReason,
                    onRejoinVoiceDeck: widget.onRejoinVoiceDeck,
                    currentUserId: widget.currentUserId,
                    voiceMemberVolumeForUserId:
                        widget.voiceMemberVolumeForUserId,
                    onSetVoiceMemberVolume: widget.onSetVoiceMemberVolume,
                    voiceModeration: widget.voiceModeration,
                    localCameraTrack: widget.localCameraTrack,
                    localScreenShareTrack: widget.screenShareEnabled
                        ? widget.localScreenShareTrack
                        : null,
                    remoteCameraTracks: widget.remoteCameraTracks,
                    remoteScreenShareTracks: widget.remoteScreenShareTracks,
                    onPttChanged: _isVoiceDeck ? _setSpeakingPressed : null,
                    spotlight: _voiceSpotlight,
                    onFocusMember: _toggleVoicePin,
                    fullscreenPortal: _voiceFullscreenPortal,
                    fullscreenMemberId: _fullscreenVoiceMemberId,
                    onEnterFullscreen: _enterVoiceFullscreen,
                    onExitFullscreen: _exitVoiceFullscreen,
                    stripHidden: _voiceStripHidden,
                    onToggleStrip: _toggleVoiceStrip,
                    onPointerDown: _handleVoicePointerDown,
                    onPointerUp: _handleVoicePointerUp,
                    callBar: CallControlBar(
                      inCall: widget.isInSelectedVoiceDeck,
                      busy: widget.isBusy,
                      micMuted: widget.micMuted,
                      audioMuted: widget.audioMuted,
                      cameraEnabled: widget.cameraEnabled,
                      screenShareEnabled: widget.screenShareEnabled,
                      elapsedLabel: widget.voiceDeckState?.activeSince == null
                          ? null
                          : _formatElapsed(widget.voiceDeckState?.activeSince),
                      onJoin: widget.onJoinVoiceDeck,
                      onLeave: widget.onLeaveVoiceDeck,
                      onSetMicMuted: widget.onSetMicMuted,
                      onSetAudioMuted: widget.onSetAudioMuted,
                      onSetCameraEnabled: widget.onSetCameraEnabled,
                      onSetScreenShareEnabled: widget.onSetScreenShareEnabled,
                      onShowConnection: widget.sampleCallConnection == null
                          ? null
                          : _showCallConnection,
                    ),
                  ),
                )
              else
                ..._buildTextFeedChildren(),
            ],
          ),
        ),
        if (_isDragActive && _canAttach)
          Positioned.fill(
            child: IgnorePointer(
              child: Container(
                color: Colors.black.withValues(alpha: 0.18),
                child: Center(
                  child: Container(
                    width: 420,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 22,
                      vertical: 18,
                    ),
                    decoration: BoxDecoration(
                      color: NewChatColors.panel,
                      borderRadius: BorderRadius.circular(24),
                      border: Border.all(
                        color: NewChatColors.accentGlow,
                        width: 1.4,
                      ),
                      boxShadow: const [
                        BoxShadow(
                          color: Color(0x40100010),
                          blurRadius: 24,
                          offset: Offset(0, 10),
                        ),
                      ],
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.file_upload_rounded,
                          size: 28,
                          color: NewChatColors.accentGlow,
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Text(
                            'Drop files anywhere in this chat to attach them',
                            style: TextStyle(
                              color: NewChatColors.foreground,
                              fontWeight: FontWeight.w800,
                              fontSize: 15,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );

    return DropTarget(
      onDragEntered: (_) {
        if (!_canAttach) return;
        setState(() {
          _isDragActive = true;
        });
      },
      onDragExited: (_) {
        if (!_canAttach) return;
        setState(() {
          _isDragActive = false;
        });
      },
      onDragDone: (detail) async {
        if (!_canAttach) return;

        final files = <File>[];
        for (final item in detail.files) {
          final path = item.path;
          if (path.isEmpty) continue;
          files.add(File(path));
        }

        if (mounted) {
          setState(() {
            _isDragActive = false;
          });
        }

        await _handleDroppedFiles(files);
      },
      child: _isVoiceDeck
          ? Listener(
              behavior: HitTestBehavior.translucent,
              onPointerDown: _handleVoicePointerDown,
              onPointerUp: _handleVoicePointerUp,
              onPointerCancel: _handleVoicePointerUp,
              child: Focus(
                focusNode: _voiceKeyboardFocusNode,
                autofocus: true,
                onKeyEvent: (_, event) {
                  _handleVoiceKeyEvent(event);
                  return KeyEventResult.ignored;
                },
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onTap: () {
                    if (!_voiceKeyboardFocusNode.hasFocus) {
                      _voiceKeyboardFocusNode.requestFocus();
                    }
                  },
                  child: _VoiceDeckWithSideChat(
                    chatWidth: _voiceChatOpen ? widget.voiceChatWidth : null,
                    onResizeChat: widget.onResizeVoiceChat,
                    chatChildren: _voiceChatOpen
                        ? _buildTextFeedChildren()
                        : const <Widget>[],
                    room: content,
                  ),
                ),
              ),
            )
          : content,
    );
  }
}

class _HistoryPager extends StatelessWidget {
  final bool loading;
  final bool enabledAtBoundary;
  final String direction;
  final Future<void> Function()? onLoad;

  const _HistoryPager({
    required this.loading,
    required this.enabledAtBoundary,
    required this.direction,
    required this.onLoad,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      liveRegion: true,
      label:
          '${direction[0].toUpperCase()}${direction.substring(1)} messages '
          'are available',
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        color: NewChatColors.chrome,
        alignment: Alignment.center,
        child: TextButton.icon(
          onPressed: loading || !enabledAtBoundary || onLoad == null
              ? null
              : () => onLoad!(),
          icon: loading
              ? const SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Icon(
                  direction == 'older'
                      ? Icons.history_rounded
                      : Icons.update_rounded,
                  size: 18,
                ),
          label: Text(
            loading
                ? 'Loading $direction messages…'
                : enabledAtBoundary
                ? 'Load $direction messages'
                : 'Scroll to the $direction edge to continue',
          ),
        ),
      ),
    );
  }
}

/// The call view with the voice channel's own text chat on the right, where
/// the member list sits for text feeds. The chat is the channel's encrypted
/// feed, so it works like any text channel.
class _VoiceDeckWithSideChat extends StatelessWidget {
  final Widget room;
  final double? chatWidth;
  final ValueChanged<double>? onResizeChat;
  final List<Widget> chatChildren;

  const _VoiceDeckWithSideChat({
    required this.room,
    required this.chatWidth,
    required this.onResizeChat,
    required this.chatChildren,
  });

  @override
  Widget build(BuildContext context) {
    final width = chatWidth;
    if (width == null) return room;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(child: room),
        SizedBox(
          key: const ValueKey('voice-chat-panel'),
          width: width,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              // Taps in the chat stay in the chat instead of handing keyboard
              // focus back to push-to-talk.
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {},
                  // The same soft panel as the member list it replaces.
                  child: Container(
                    margin: const EdgeInsets.fromLTRB(
                      yappaPanelGap,
                      0,
                      yappaPanelGap,
                      yappaPanelGap,
                    ),
                    clipBehavior: Clip.antiAlias,
                    decoration: yappaPanelDecoration(),
                    child: Column(
                      children: [const _VoiceChatHeader(), ...chatChildren],
                    ),
                  ),
                ),
              ),
              if (onResizeChat != null)
                Positioned(
                  top: 0,
                  left: -6,
                  bottom: 0,
                  width: 12,
                  child: MouseRegion(
                    key: const ValueKey('voice-chat-resize'),
                    cursor: SystemMouseCursors.resizeColumn,
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onHorizontalDragUpdate: (details) =>
                          onResizeChat!(details.delta.dx),
                      child: const SizedBox.expand(),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _VoiceChatHeader extends StatelessWidget {
  const _VoiceChatHeader();

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 48,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: [
          Icon(
            Icons.chat_bubble_outline_rounded,
            size: 18,
            color: NewChatColors.textMuted,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'Chat',
              style: TextStyle(
                color: NewChatColors.foreground,
                fontWeight: FontWeight.w800,
                fontSize: 15,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ScrollToLatestButton extends StatelessWidget {
  final int unseenCount;
  final VoidCallback onPressed;

  const _ScrollToLatestButton({
    required this.unseenCount,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          InkWell(
            onTap: onPressed,
            borderRadius: BorderRadius.circular(22),
            child: Ink(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: NewChatColors.panel.withValues(alpha: 0.86),
                borderRadius: BorderRadius.circular(22),
                border: Border.all(color: NewChatColors.outline),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x40100010),
                    blurRadius: 14,
                    offset: Offset(0, 6),
                  ),
                ],
              ),
              child: Icon(
                Icons.keyboard_arrow_down_rounded,
                color: NewChatColors.foreground,
                size: 28,
              ),
            ),
          ),
          if (unseenCount > 0)
            Positioned(
              right: -2,
              top: -2,
              child: Container(
                constraints: const BoxConstraints(minWidth: 20),
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                decoration: BoxDecoration(
                  color: NewChatColors.accent,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: NewChatColors.accentGlow,
                    width: 1.2,
                  ),
                ),
                child: Text(
                  unseenCount > 99 ? '99+' : '$unseenCount',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    height: 1,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _VoiceDeckRoom extends StatelessWidget {
  final ChatChannel channel;
  final bool isInSelectedVoiceDeck;
  final List<Member> voiceMembers;
  final Member? focusedMember;
  final List<Member> otherMembers;

  /// Whether [focusedMember] fills the view with the rest in a strip.
  final bool spotlight;
  final String elapsedLabel;
  final bool micMuted;
  final bool audioMuted;
  final bool cameraEnabled;
  final bool screenShareEnabled;
  final bool speaking;
  final bool isPttPressed;
  final bool micPermissionGranted;
  final bool micCaptureActive;
  final double micInputLevel;
  final double micInputPeak;
  final String? micInputError;
  final bool voiceTransportInitialized;
  final bool voiceTransportJoining;
  final bool voiceTransportJoined;
  final bool voiceTransportMicrophoneReady;
  final bool voiceTransportRemoteAudioAttached;
  final String? voiceTransportLocalPeerId;
  final String? voiceTransportChannelId;
  final String? voiceTransportError;
  final Map<String, VoiceTransportPeerState> voiceTransportPeers;
  final MediaE2eeStatus mediaE2eeStatus;

  /// Why call encryption failed on this device, when it has.
  final String? mediaE2eeFailureReason;

  /// Leaves and rejoins the voice deck to set call encryption up again.
  final Future<void> Function()? onRejoinVoiceDeck;
  final String? currentUserId;
  final double Function(String userId)? voiceMemberVolumeForUserId;
  final Future<void> Function(String userId, double volume)?
  onSetVoiceMemberVolume;

  /// Set when this account may moderate voice on this server.
  final VoiceMemberModeration? voiceModeration;
  final livekit.VideoTrack? localCameraTrack;
  final livekit.VideoTrack? localScreenShareTrack;
  final Map<String, livekit.VideoTrack> remoteCameraTracks;
  final Map<String, livekit.VideoTrack> remoteScreenShareTracks;
  final Future<void> Function(bool value)? onPttChanged;
  final ValueChanged<Member> onFocusMember;

  /// Shows the full-screen stream above the whole window.
  final OverlayPortalController fullscreenPortal;

  /// The person whose stream fills the screen, if any.
  final String? fullscreenMemberId;
  final ValueChanged<Member> onEnterFullscreen;
  final VoidCallback onExitFullscreen;

  /// Whether the strip of other people under a large stream is hidden.
  final bool stripHidden;
  final VoidCallback onToggleStrip;

  /// Push-to-talk mouse handling, repeated inside the full-screen view
  /// because it sits outside the call view's own pointer listener.
  final PointerDownEventListener onPointerDown;
  final ValueChanged<PointerEvent> onPointerUp;

  /// The call controls docked under the tiles.
  final Widget callBar;

  const _VoiceDeckRoom({
    required this.channel,
    required this.isInSelectedVoiceDeck,
    required this.voiceMembers,
    required this.focusedMember,
    required this.otherMembers,
    required this.spotlight,
    required this.elapsedLabel,
    required this.micMuted,
    required this.audioMuted,
    required this.cameraEnabled,
    required this.screenShareEnabled,
    required this.speaking,
    required this.isPttPressed,
    required this.micPermissionGranted,
    required this.micCaptureActive,
    required this.micInputLevel,
    required this.micInputPeak,
    required this.micInputError,
    required this.voiceTransportInitialized,
    required this.voiceTransportJoining,
    required this.voiceTransportJoined,
    required this.voiceTransportMicrophoneReady,
    required this.voiceTransportRemoteAudioAttached,
    required this.voiceTransportLocalPeerId,
    required this.voiceTransportChannelId,
    required this.voiceTransportError,
    required this.voiceTransportPeers,
    required this.mediaE2eeStatus,
    required this.mediaE2eeFailureReason,
    required this.onRejoinVoiceDeck,
    required this.currentUserId,
    required this.voiceMemberVolumeForUserId,
    required this.onSetVoiceMemberVolume,
    required this.voiceModeration,
    required this.localCameraTrack,
    required this.localScreenShareTrack,
    required this.remoteCameraTracks,
    required this.remoteScreenShareTracks,
    required this.onPttChanged,
    required this.onFocusMember,
    required this.fullscreenPortal,
    required this.fullscreenMemberId,
    required this.onEnterFullscreen,
    required this.onExitFullscreen,
    required this.stripHidden,
    required this.onToggleStrip,
    required this.onPointerDown,
    required this.onPointerUp,
    required this.callBar,
  });

  double _volumeFor(Member member) {
    return voiceMemberVolumeForUserId?.call(member.id) ?? 1.0;
  }

  Future<void> _showVolumeMenu(
    BuildContext context,
    Member member,
    TapDownDetails details,
  ) async {
    if (member.id == currentUserId) {
      return;
    }

    final callback = onSetVoiceMemberVolume;
    if (callback == null) {
      return;
    }

    await showVoiceMemberMenu(
      context: context,
      position: details.globalPosition,
      member: member,
      volume: _volumeFor(member),
      onVolumeChanged: (volume) => callback(member.id, volume),
      moderation: voiceModeration,
    );
  }

  @override
  Widget build(BuildContext context) {
    livekit.VideoTrack? cameraTrackFor(Member member) {
      if (member.id == currentUserId) {
        return localCameraTrack;
      }
      return remoteCameraTracks[member.id];
    }

    livekit.VideoTrack? screenShareTrackFor(Member member) {
      if (member.id == currentUserId) {
        return screenShareEnabled ? localScreenShareTrack : null;
      }
      if (!member.voiceState.screenShareEnabled) {
        return null;
      }
      return remoteScreenShareTracks[member.id];
    }

    Widget tileFor(Member member) {
      final isLocal = member.id == currentUserId;
      final volume = _volumeFor(member);
      return _VoiceStageTile(
        key: ValueKey('voice-tile-${member.id}'),
        member: member,
        isLocalUser: isLocal,
        localMicMuted: micMuted,
        localAudioMuted: audioMuted,
        localSpeaking: speaking,
        cameraTrack: cameraTrackFor(member),
        screenShareTrack: screenShareTrackFor(member),
        volumeLabel: isLocal || (volume - 1.0).abs() < 0.001
            ? null
            : '${(volume * 100).round()}%',
        onTap: voiceMembers.length > 1 ? () => onFocusMember(member) : null,
        onSecondaryTapDown: isLocal
            ? null
            : (details) => _showVolumeMenu(context, member, details),
      );
    }

    bool speakingFor(Member member) {
      if (member.id == currentUserId) return speaking && !micMuted;
      return member.voiceState.speaking && !member.voiceState.micMuted;
    }

    /// The person's screen share, or else their camera, at full size.
    Widget? videoFor(Member member) {
      final screenShare = screenShareTrackFor(member);
      final track = screenShare ?? cameraTrackFor(member);
      if (track == null) return null;
      return livekit.VideoTrackRenderer(
        track,
        fit: screenShare != null
            ? livekit.VideoViewFit.contain
            : livekit.VideoViewFit.cover,
        mirrorMode: member.id == currentUserId && screenShare == null
            ? livekit.VideoViewMirrorMode.mirror
            : livekit.VideoViewMirrorMode.auto,
      );
    }

    Widget namePillFor(Member member) {
      final isLocal = member.id == currentUserId;
      return Positioned(
        left: 12,
        bottom: 12,
        right: 12,
        child: Align(
          alignment: Alignment.bottomLeft,
          child: _StageIdentityPill(
            label: member.name,
            micMuted: isLocal ? micMuted : member.voiceState.micMuted,
            audioMuted: isLocal ? audioMuted : member.voiceState.audioMuted,
          ),
        ),
      );
    }

    /// A large, zoomable view of [member]'s video, or null when they have
    /// none and their ordinary tile should be used.
    Widget? stageFor(Member member) {
      final video = videoFor(member);
      if (video == null) return null;
      final isLocal = member.id == currentUserId;
      final watchingFullscreen = fullscreenMemberId == member.id;
      return AnimatedContainer(
        key: ValueKey('voice-stage-${member.id}'),
        duration: const Duration(milliseconds: 160),
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: Colors.black,
          borderRadius: BorderRadius.circular(22),
        ),
        // Drawn over the video so the picture cannot cover the ring's
        // rounded corners.
        foregroundDecoration: BoxDecoration(
          borderRadius: BorderRadius.circular(22),
          border: Border.all(
            color: speakingFor(member)
                ? const Color(0xFF54D17A)
                : Colors.transparent,
            width: 2.5,
          ),
        ),
        child: VideoStage(
          // While it is full screen, only that view renders the stream.
          video: watchingFullscreen
              ? const Center(
                  child: Text(
                    'Watching in full screen',
                    style: TextStyle(
                      color: Colors.white70,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                )
              : video,
          overlay: namePillFor(member),
          onToggleFullscreen: () => onEnterFullscreen(member),
          onToggleParticipants: otherMembers.isEmpty ? null : onToggleStrip,
          participantsHidden: stripHidden,
          onTap: voiceMembers.length > 1 ? () => onFocusMember(member) : null,
          onSecondaryTapDown: isLocal
              ? null
              : (details) => _showVolumeMenu(context, member, details),
        ),
      );
    }

    Widget fullscreenView(BuildContext context) {
      Member? member;
      for (final candidate in voiceMembers) {
        if (candidate.id == fullscreenMemberId) member = candidate;
      }
      final video = member == null ? null : videoFor(member);
      if (member == null || video == null) return const SizedBox.shrink();
      return Positioned.fill(
        child: Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: onPointerDown,
          onPointerUp: onPointerUp,
          onPointerCancel: onPointerUp,
          child: VideoStageFullscreen(
            key: ValueKey('voice-fullscreen-${member.id}'),
            video: video,
            overlay: namePillFor(member),
            onExit: onExitFullscreen,
          ),
        ),
      );
    }

    final spotlightMember = spotlight ? focusedMember : null;
    final Widget stage;
    if (voiceMembers.isEmpty) {
      stage = _VoiceDeckEmptyState(
        key: const ValueKey('voice-empty'),
        channelName: channel.name,
        isInSelectedVoiceDeck: isInSelectedVoiceDeck,
      );
    } else if (spotlightMember != null) {
      final videoStage = stageFor(spotlightMember);
      stage = Column(
        key: const ValueKey('voice-spotlight'),
        children: [
          Expanded(child: videoStage ?? tileFor(spotlightMember)),
          if (otherMembers.isNotEmpty &&
              !(stripHidden && videoStage != null)) ...[
            const SizedBox(height: 12),
            SizedBox(
              height: 104,
              child: Center(
                child: ListView.separated(
                  shrinkWrap: true,
                  scrollDirection: Axis.horizontal,
                  itemCount: otherMembers.length,
                  separatorBuilder: (context, index) =>
                      const SizedBox(width: 12),
                  itemBuilder: (context, index) =>
                      SizedBox(width: 168, child: tileFor(otherMembers[index])),
                ),
              ),
            ),
          ],
        ],
      );
    } else {
      stage = _VoiceTileGrid(
        key: const ValueKey('voice-grid'),
        children: [for (final member in voiceMembers) tileFor(member)],
      );
    }

    return OverlayPortal(
      controller: fullscreenPortal,
      overlayChildBuilder: fullscreenView,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Stack(
          children: [
            Positioned.fill(
              bottom: 76,
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 220),
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeInCubic,
                layoutBuilder: (currentChild, previousChildren) => Stack(
                  fit: StackFit.expand,
                  children: [...previousChildren, ?currentChild],
                ),
                child: stage,
              ),
            ),
            Positioned(left: 0, right: 0, bottom: 0, child: callBar),
            if (isInSelectedVoiceDeck)
              Positioned(
                top: 10,
                right: 10,
                child: _MediaEncryptionBadge(
                  status: mediaE2eeStatus,
                  undecryptable: voiceTransportPeers.values
                      .where((peer) => peer.error == cannotDecryptPeerError)
                      .length,
                  enhanced: channel.enhancedEncryption,
                  failureReason: mediaE2eeFailureReason,
                  onRejoin: onRejoinVoiceDeck,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Lays call tiles out as an even grid that fills the space.
class _VoiceTileGrid extends StatelessWidget {
  final List<Widget> children;

  const _VoiceTileGrid({super.key, required this.children});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        const gap = 12.0;
        final count = children.length;
        final columns = voiceGridColumns(
          count,
          width: constraints.maxWidth,
          height: constraints.maxHeight,
        );
        final rows = (count / columns).ceil();
        final tileWidth =
            ((constraints.maxWidth - gap * (columns - 1)) / columns)
                .clamp(0.0, double.infinity)
                .floorToDouble();
        final tileHeight = ((constraints.maxHeight - gap * (rows - 1)) / rows)
            .clamp(0.0, double.infinity)
            .floorToDouble();

        return Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            for (var row = 0; row < rows; row += 1) ...[
              if (row > 0) const SizedBox(height: gap),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (
                    var index = row * columns;
                    index < count && index < (row + 1) * columns;
                    index += 1
                  ) ...[
                    if (index > row * columns) const SizedBox(width: gap),
                    SizedBox(
                      width: tileWidth,
                      height: tileHeight,
                      child: children[index],
                    ),
                  ],
                ],
              ),
            ],
          ],
        );
      },
    );
  }
}

class _VoiceDeckEmptyState extends StatelessWidget {
  final String channelName;
  final bool isInSelectedVoiceDeck;

  const _VoiceDeckEmptyState({
    super.key,
    required this.channelName,
    required this.isInSelectedVoiceDeck,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox.expand(
      child: Center(
        child: Container(
          constraints: const BoxConstraints(maxWidth: 420),
          padding: const EdgeInsets.all(28),
          decoration: BoxDecoration(
            color: NewChatColors.hover,
            borderRadius: BorderRadius.circular(28),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                isInSelectedVoiceDeck
                    ? Icons.multitrack_audio_rounded
                    : Icons.headset_rounded,
                size: 48,
                color: NewChatColors.warning,
              ),
              const SizedBox(height: 18),
              Text(
                isInSelectedVoiceDeck
                    ? 'Nobody else is in $channelName yet'
                    : 'Nobody is in $channelName',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleLarge,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MediaEncryptionBadge extends StatelessWidget {
  final MediaE2eeStatus status;

  /// The channel takes a fresh key whenever someone joins.
  final bool enhanced;
  final String? failureReason;
  final Future<void> Function()? onRejoin;

  /// How many people in the call this device cannot decrypt.
  final int undecryptable;

  const _MediaEncryptionBadge({
    required this.status,
    this.undecryptable = 0,
    this.enhanced = false,
    this.failureReason,
    this.onRejoin,
  });

  @override
  Widget build(BuildContext context) {
    final cannotDecrypt =
        undecryptable > 0 && status == MediaE2eeStatus.encrypted;
    final (label, icon, color) = cannotDecrypt
        ? (
            undecryptable == 1
                ? "Can't decrypt 1 person"
                : "Can't decrypt $undecryptable people",
            Icons.gpp_maybe_rounded,
            const Color(0xFFFFC857),
          )
        : switch (status) {
            MediaE2eeStatus.encrypted => (
              enhanced
                  ? 'End-to-end encrypted • new key on every join'
                  : 'End-to-end encrypted',
              enhanced ? Icons.shield_rounded : Icons.lock_rounded,
              const Color(0xFF54D17A),
            ),
            MediaE2eeStatus.establishing => (
              'Establishing encryption',
              Icons.lock_clock_rounded,
              const Color(0xFFFFC857),
            ),
            MediaE2eeStatus.failed => (
              'Encryption failed',
              Icons.gpp_bad_rounded,
              const Color(0xFFFF667E),
            ),
            MediaE2eeStatus.idle => (
              'Encryption inactive',
              Icons.lock_open_rounded,
              NewChatColors.textMuted,
            ),
          };
    final rejoin = status == MediaE2eeStatus.failed || cannotDecrypt
        ? onRejoin
        : null;
    final reason = cannotDecrypt
        ? "Their audio reaches you but can't be decrypted, so it plays as "
              'silence even while their speaking ring lights up. Yappa keeps '
              'retrying; rejoining fetches a fresh key.'
        : failureReason?.trim() ?? '';
    final badge = Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: Color.alphaBlend(
          color.withValues(alpha: 0.16),
          Colors.black.withValues(alpha: 0.6),
        ),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.34)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: color),
          // A working call only needs the lock; the words appear when there
          // is something to say.
          if (status != MediaE2eeStatus.encrypted || cannotDecrypt) ...[
            const SizedBox(width: 6),
            Text(
              rejoin == null ? label : '$label · Rejoin',
              style: TextStyle(
                color: color,
                fontSize: 12,
                fontWeight: FontWeight.w800,
              ),
            ),
          ],
        ],
      ),
    );
    final tappable = rejoin == null
        ? badge
        : MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              key: const ValueKey('media-encryption-rejoin'),
              behavior: HitTestBehavior.opaque,
              onTap: () => unawaited(rejoin().catchError((Object _) {})),
              child: badge,
            ),
          );
    if (status == MediaE2eeStatus.encrypted && !cannotDecrypt) {
      return Tooltip(message: label, child: tappable);
    }
    if (reason.isEmpty) return tappable;
    return Tooltip(message: reason, child: tappable);
  }
}

/// One person in a call: their video if they have any, otherwise their
/// avatar, with their name in the corner and a green ring while they talk.
class _VoiceStageTile extends StatelessWidget {
  final Member member;
  final bool isLocalUser;
  final bool localMicMuted;
  final bool localAudioMuted;
  final bool localSpeaking;
  final livekit.VideoTrack? cameraTrack;
  final livekit.VideoTrack? screenShareTrack;

  /// This viewer's own volume setting for the person, when it is not 100%.
  final String? volumeLabel;
  final VoidCallback? onTap;
  final ValueChanged<TapDownDetails>? onSecondaryTapDown;

  const _VoiceStageTile({
    super.key,
    required this.member,
    required this.isLocalUser,
    required this.localMicMuted,
    required this.localAudioMuted,
    required this.localSpeaking,
    required this.cameraTrack,
    required this.screenShareTrack,
    this.volumeLabel,
    this.onTap,
    this.onSecondaryTapDown,
  });

  bool get _micMutedActive =>
      isLocalUser ? localMicMuted : member.voiceState.micMuted;

  bool get _audioMutedActive =>
      isLocalUser ? localAudioMuted : member.voiceState.audioMuted;

  bool get _speakingActive =>
      (isLocalUser ? localSpeaking : member.voiceState.speaking) &&
      !_micMutedActive;

  @override
  Widget build(BuildContext context) {
    final screenShare = screenShareTrack;
    final activeTrack = screenShare ?? cameraTrack;

    return MouseRegion(
      cursor: onTap != null
          ? SystemMouseCursors.click
          : SystemMouseCursors.basic,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        onSecondaryTapDown: onSecondaryTapDown,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final shortest = constraints.biggest.shortestSide;
            final compact = shortest < 150;
            final avatarSize = shortest.isFinite
                ? (shortest * 0.44).clamp(36.0, 168.0).toDouble()
                : 168.0;
            final inset = compact ? 6.0 : 12.0;

            return AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                color: NewChatColors.surface,
                borderRadius: BorderRadius.circular(compact ? 16 : 22),
              ),
              // Drawn over the tile so its fill cannot cover the ring's
              // rounded corners.
              foregroundDecoration: BoxDecoration(
                borderRadius: BorderRadius.circular(compact ? 16 : 22),
                border: Border.all(
                  color: _speakingActive
                      ? const Color(0xFF54D17A)
                      : Colors.transparent,
                  width: 2.5,
                ),
              ),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (activeTrack != null) ...[
                    const ColoredBox(color: Colors.black),
                    livekit.VideoTrackRenderer(
                      activeTrack,
                      fit: screenShare != null
                          ? livekit.VideoViewFit.contain
                          : livekit.VideoViewFit.cover,
                      mirrorMode: isLocalUser && screenShare == null
                          ? livekit.VideoViewMirrorMode.mirror
                          : livekit.VideoViewMirrorMode.auto,
                    ),
                  ] else ...[
                    // The tile takes on the colors of the person's picture.
                    AvatarGradient(
                      source: member.avatarUrl,
                      fallbackColor: NewChatColors.surface,
                    ),
                    Center(
                      child: SizedBox(
                        width: avatarSize,
                        height: avatarSize,
                        child: _VoiceAvatarBubble(
                          member: member,
                          size: avatarSize,
                          animate: true,
                          borderRadius: BorderRadius.circular(avatarSize / 2),
                        ),
                      ),
                    ),
                  ],
                  Positioned(
                    left: inset,
                    right: inset,
                    bottom: inset,
                    child: Align(
                      alignment: Alignment.bottomLeft,
                      child: _StageIdentityPill(
                        label: member.name,
                        micMuted: _micMutedActive,
                        audioMuted: _audioMutedActive,
                        serverMuted: member.voiceState.serverMuted,
                        serverDeafened: member.voiceState.serverDeafened,
                        sharing:
                            screenShare == null &&
                            !isLocalUser &&
                            member.voiceState.screenShareEnabled,
                      ),
                    ),
                  ),
                  if (volumeLabel != null)
                    Positioned(
                      top: inset,
                      left: inset,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.55),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          volumeLabel!,
                          style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class _VoiceAvatarBubble extends StatelessWidget {
  final Member member;
  final double size;
  final bool animate;
  final BorderRadius borderRadius;

  const _VoiceAvatarBubble({
    required this.member,
    required this.size,
    required this.animate,
    required this.borderRadius,
  });

  @override
  Widget build(BuildContext context) {
    final initial =
        (member.name.isNotEmpty ? member.name.characters.first : '?')
            .toUpperCase();

    return DecoratedBox(
      decoration: BoxDecoration(
        color: member.isOwner
            ? const Color(0xFF2A2113)
            : const Color(0xFF1E2630),
        borderRadius: borderRadius,
      ),
      child: ClipRRect(
        borderRadius: borderRadius,
        child: AvatarImage(
          source: member.avatarUrl,
          fallbackInitial: initial,
          size: size,
          animate: animate,
        ),
      ),
    );
  }
}

class _StageIdentityPill extends StatelessWidget {
  final String label;
  final bool micMuted;
  final bool audioMuted;

  /// Muted or deafened by a voice moderator, not by their own choice.
  final bool serverMuted;
  final bool serverDeafened;

  /// They are sharing their screen but it is not showing here yet.
  final bool sharing;

  const _StageIdentityPill({
    required this.label,
    required this.micMuted,
    required this.audioMuted,
    this.serverMuted = false,
    this.serverDeafened = false,
    this.sharing = false,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800),
            ),
          ),
          if (micMuted) ...[
            const SizedBox(width: 6),
            Tooltip(
              message: serverMuted || serverDeafened ? 'Server muted' : 'Muted',
              child: Icon(
                Icons.mic_off_rounded,
                size: 15,
                color: serverMuted || serverDeafened
                    ? NewChatColors.warning
                    : const Color(0xFFFF667E),
              ),
            ),
          ],
          if (audioMuted) ...[
            const SizedBox(width: 6),
            Tooltip(
              message: serverDeafened ? 'Server deafened' : 'Deafened',
              child: Icon(
                Icons.volume_off_rounded,
                size: 15,
                color: serverDeafened
                    ? NewChatColors.warning
                    : const Color(0xFFFF667E),
              ),
            ),
          ],
          if (sharing) ...[
            const SizedBox(width: 6),
            const Icon(
              Icons.screen_share_rounded,
              size: 15,
              color: Color(0xFF54D17A),
            ),
          ],
        ],
      ),
    );
  }
}
