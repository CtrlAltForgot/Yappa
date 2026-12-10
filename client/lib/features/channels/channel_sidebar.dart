import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../models/channel_layout_model.dart';
import 'channel_emoji_catalog.dart';
import '../../models/channel_model.dart';
import '../../models/voice_channel_settings.dart';
import 'voice_channel_settings_editor.dart';
import '../../models/member_model.dart';
import '../../models/server_model.dart';
import '../../models/voice_models.dart';
import '../../shared/avatar_image.dart';
import '../../shared/network_asset_scope.dart';

class ChannelSidebar extends StatefulWidget {
  final ChatServer server;
  final List<ChatChannel> channels;
  final List<Member> members;
  final List<VoiceDeckState> voiceDeckStates;
  final String selectedChannelId;
  final ValueChanged<String> onChannelSelected;
  final bool canOpenAdminPanel;
  final VoidCallback? onOpenAdminPanel;
  final Future<void> Function(String channelId)? onVoiceDeckDoubleTap;
  final String? currentUserId;
  final double Function(String userId)? voiceMemberVolumeForUserId;
  final Future<void> Function(String userId, double volume)?
  onSetVoiceMemberVolume;
  final Future<void> Function({
    required String channelId,
    required String name,
    String? glyph,
    bool? enhancedEncryption,
    VoiceChannelSettings? voiceSettings,
  })?
  onUpdateChannel;

  /// Creates a channel. With [placeInCategory] it goes into [categoryId]
  /// (null meaning above every category); otherwise the server picks.
  final Future<void> Function({
    required String name,
    required ChannelType type,
    String? categoryId,
    bool placeInCategory,
  })?
  onCreateChannel;
  final Future<void> Function(String channelId)? onDeleteChannel;
  final Widget? bottomDock;

  /// Categories, channels and apps in sidebar order. When null the channels
  /// are shown in the old fixed Text Feeds / Voice Decks groups.
  final SidebarLayout? layout;

  /// The server app open in the main area, if any. A channel is shown as
  /// selected only while no app is open.
  final String? selectedAppId;
  final ValueChanged<String>? onAppSelected;
  final Future<void> Function(String name)? onCreateCategory;
  final Future<void> Function(String categoryId, String name)? onRenameCategory;
  final Future<void> Function(String categoryId)? onDeleteCategory;

  /// Saves a rearranged sidebar. Dragging is only offered when this is set
  /// and the server has categories.
  final Future<void> Function(SidebarLayout layout)? onSaveLayout;

  const ChannelSidebar({
    super.key,
    required this.server,
    required this.channels,
    required this.members,
    required this.voiceDeckStates,
    required this.selectedChannelId,
    required this.onChannelSelected,
    this.canOpenAdminPanel = false,
    this.onOpenAdminPanel,
    this.onVoiceDeckDoubleTap,
    this.currentUserId,
    this.voiceMemberVolumeForUserId,
    this.onSetVoiceMemberVolume,
    this.onUpdateChannel,
    this.onCreateChannel,
    this.onDeleteChannel,
    this.bottomDock,
    this.layout,
    this.selectedAppId,
    this.onAppSelected,
    this.onCreateCategory,
    this.onRenameCategory,
    this.onDeleteCategory,
    this.onSaveLayout,
  });

  @override
  State<ChannelSidebar> createState() => _ChannelSidebarState();
}

class _ChannelSidebarState extends State<ChannelSidebar> {
  Timer? _ticker;
  DateTime _now = DateTime.now();
  String? _lastTappedVoiceDeckId;
  DateTime? _lastTappedVoiceDeckAt;

  final Set<String> _mutedChannelIds = <String>{};

  /// Collapsed categories, by category id or fixed group label. Local to this
  /// device, like Discord.
  final Set<String> _collapsedSections = <String>{};
  final Map<String, _ChannelNotificationSettings> _notificationSettingsById =
      <String, _ChannelNotificationSettings>{};

  static const Duration _doubleTapWindow = Duration(milliseconds: 280);

  @override
  void initState() {
    super.initState();
    _syncTicker();
  }

  @override
  void didUpdateWidget(covariant ChannelSidebar oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncTicker();
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  void _syncTicker() {
    final shouldTick = widget.voiceDeckStates.any(
      (deck) => deck.activeSince != null,
    );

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
      if (mounted) {
        setState(() {
          _now = DateTime.now();
        });
      }
    }
  }

  String? _resolvedAssetUrl(String? rawUrl) {
    if (rawUrl == null || rawUrl.trim().isEmpty) {
      return null;
    }

    final trimmed = rawUrl.trim();
    if (trimmed.startsWith('http://') ||
        trimmed.startsWith('https://') ||
        trimmed.startsWith('data:image/')) {
      return trimmed;
    }

    if (widget.server.address.isEmpty) {
      return trimmed;
    }

    if (trimmed.startsWith('/')) {
      return '${widget.server.address}$trimmed';
    }

    return '${widget.server.address}/$trimmed';
  }

  VoiceDeckState? _voiceStateForChannel(String channelId) {
    for (final state in widget.voiceDeckStates) {
      if (state.channelId == channelId) {
        return state;
      }
    }
    return null;
  }

  List<Member> _membersForVoiceDeck(String channelId) {
    final members =
        widget.members
            .where((member) => member.voiceChannelId == channelId)
            .toList()
          ..sort((a, b) {
            if (a.isOwner != b.isOwner) {
              return a.isOwner ? -1 : 1;
            }
            return a.name.toLowerCase().compareTo(b.name.toLowerCase());
          });
    return members;
  }

  String _formatElapsed(DateTime? since) {
    if (since == null) {
      return 'Idle';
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

  String _channelLabel(ChatChannel channel) => channel.name;

  bool _isMuted(ChatChannel channel) => _mutedChannelIds.contains(channel.id);

  _ChannelNotificationSettings _notificationSettingsFor(String channelId) {
    return _notificationSettingsById[channelId] ??
        const _ChannelNotificationSettings();
  }

  double _voiceMemberVolumeFor(String userId) {
    return widget.voiceMemberVolumeForUserId?.call(userId) ?? 1.0;
  }

  String _formatVoiceMemberVolumeLabel(double volume) {
    return '${(volume * 100).round()}%';
  }

  Future<void> _showVoiceMemberContextMenu({
    required TapDownDetails details,
    required Member member,
  }) async {
    if (member.id == widget.currentUserId) {
      return;
    }

    final callback = widget.onSetVoiceMemberVolume;
    if (callback == null) {
      return;
    }

    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final currentVolume = _voiceMemberVolumeFor(member.id);

    final selected = await showMenu<double>(
      context: context,
      color: NewChatColors.panel,
      position: RelativeRect.fromRect(
        Rect.fromPoints(details.globalPosition, details.globalPosition),
        Offset.zero & overlay.size,
      ),
      items: [
        PopupMenuItem<double>(
          enabled: false,
          child: Text(
            '${member.name} • ${_formatVoiceMemberVolumeLabel(currentVolume)}',
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
        ),
        const PopupMenuDivider(),
        const PopupMenuItem<double>(value: 0.0, child: Text('Mute • 0%')),
        const PopupMenuItem<double>(
          value: 0.25,
          child: Text('Very quiet • 25%'),
        ),
        const PopupMenuItem<double>(
          value: 0.5,
          child: Text('Half volume • 50%'),
        ),
        const PopupMenuItem<double>(
          value: 0.75,
          child: Text('Lower volume • 75%'),
        ),
        const PopupMenuItem<double>(value: 1.0, child: Text('Normal • 100%')),
        const PopupMenuItem<double>(value: 1.25, child: Text('Boost • 125%')),
        const PopupMenuItem<double>(
          value: 1.5,
          child: Text('Boost more • 150%'),
        ),
      ],
    );

    if (selected == null) {
      return;
    }

    await callback(member.id, selected);
    if (!mounted) {
      return;
    }

    _showInfoSnack(
      '${member.name} volume set to ${_formatVoiceMemberVolumeLabel(selected)} for you.',
    );
  }

  Future<void> _handleVoiceDeckTap(String channelId) async {
    widget.onChannelSelected(channelId);

    final callback = widget.onVoiceDeckDoubleTap;
    if (callback == null) return;

    final now = DateTime.now();
    final isSecondTap =
        _lastTappedVoiceDeckId == channelId &&
        _lastTappedVoiceDeckAt != null &&
        now.difference(_lastTappedVoiceDeckAt!) <= _doubleTapWindow;

    _lastTappedVoiceDeckId = channelId;
    _lastTappedVoiceDeckAt = now;

    if (isSecondTap) {
      _lastTappedVoiceDeckId = null;
      _lastTappedVoiceDeckAt = null;
      await callback(channelId);
    }
  }

  Future<void> _showBlankAreaMenu(TapDownDetails details) async {
    if (!widget.canOpenAdminPanel) {
      return;
    }

    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final selected = await showMenu<_BlankAreaAction>(
      context: context,
      color: NewChatColors.panel,
      position: RelativeRect.fromRect(
        Rect.fromPoints(details.globalPosition, details.globalPosition),
        Offset.zero & overlay.size,
      ),
      items: const [
        PopupMenuItem<_BlankAreaAction>(
          value: _BlankAreaAction.createChannel,
          child: Text('Create Channel'),
        ),
        PopupMenuItem<_BlankAreaAction>(
          value: _BlankAreaAction.createCategory,
          child: Text('Create Category'),
        ),
      ],
    );

    switch (selected) {
      case _BlankAreaAction.createChannel:
        _showCreateChannelDialog();
        break;
      case _BlankAreaAction.createCategory:
        _showCategoryNameDialog();
        break;
      case null:
        break;
    }
  }

  Future<void> _showChannelContextMenu({
    required TapDownDetails details,
    required ChatChannel channel,
  }) async {
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final isMuted = _isMuted(channel);

    final selected = await showMenu<_ChannelAction>(
      context: context,
      color: NewChatColors.panel,
      position: RelativeRect.fromRect(
        Rect.fromPoints(details.globalPosition, details.globalPosition),
        Offset.zero & overlay.size,
      ),
      items: [
        PopupMenuItem<_ChannelAction>(
          value: _ChannelAction.mute,
          child: Text(isMuted ? 'Mute Settings…' : 'Mute Channel…'),
        ),
        const PopupMenuItem<_ChannelAction>(
          value: _ChannelAction.notifications,
          child: Text('Notification Settings…'),
        ),
        if (widget.canOpenAdminPanel) const PopupMenuDivider(),
        if (widget.canOpenAdminPanel)
          const PopupMenuItem<_ChannelAction>(
            value: _ChannelAction.edit,
            child: Text('Edit Channel'),
          ),
        if (widget.canOpenAdminPanel)
          const PopupMenuItem<_ChannelAction>(
            value: _ChannelAction.duplicate,
            child: Text('Duplicate Channel'),
          ),
        if (_canRearrange)
          const PopupMenuItem<_ChannelAction>(
            value: _ChannelAction.move,
            child: Text('Move to Category…'),
          ),
        if (widget.canOpenAdminPanel)
          const PopupMenuItem<_ChannelAction>(
            value: _ChannelAction.delete,
            child: Text('Delete Channel'),
          ),
      ],
    );

    switch (selected) {
      case _ChannelAction.mute:
        _showMuteDialog(channel);
        break;
      case _ChannelAction.notifications:
        _showNotificationDialog(channel);
        break;
      case _ChannelAction.edit:
        _showEditChannelDialog(channel);
        break;
      case _ChannelAction.duplicate:
        _duplicateChannel(channel);
        break;
      case _ChannelAction.move:
        _showMoveToCategoryDialog(SidebarChannelItem(channel));
        break;
      case _ChannelAction.delete:
        _confirmDeleteChannel(channel);
        break;
      case null:
        break;
    }
  }

  Future<void> _showCreateChannelDialog({
    bool placeInCategory = false,
    String? categoryId,
    String? categoryName,
    ChannelType initialType = ChannelType.text,
  }) async {
    final controller = TextEditingController();
    var channelType = initialType;
    var isSaving = false;

    await showDialog<void>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setStateDialog) => AlertDialog(
          backgroundColor: NewChatColors.panel,
          title: Text(
            categoryName == null
                ? 'Create Channel'
                : 'Create Channel in $categoryName',
          ),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: controller,
                  autofocus: true,
                  decoration: const InputDecoration(labelText: 'Channel name'),
                ),
                const SizedBox(height: 16),
                SegmentedButton<ChannelType>(
                  segments: const [
                    ButtonSegment(
                      value: ChannelType.text,
                      label: Text('Text'),
                      icon: Icon(Icons.tag_rounded),
                    ),
                    ButtonSegment(
                      value: ChannelType.voice,
                      label: Text('Voice'),
                      icon: Icon(Icons.graphic_eq_rounded),
                    ),
                  ],
                  selected: {channelType},
                  onSelectionChanged: isSaving
                      ? null
                      : (selection) => setStateDialog(() {
                          channelType = selection.first;
                        }),
                ),
                if (channelType == ChannelType.text) ...[
                  const SizedBox(height: 14),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.verified_user_rounded,
                        size: 18,
                        color: NewChatColors.success,
                      ),
                      const SizedBox(width: 9),
                      Expanded(
                        child: Text(
                          'New text feeds use end-to-end encryption. '
                          'This cannot be downgraded later.',
                          style: TextStyle(
                            color: NewChatColors.textMuted,
                            height: 1.35,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: isSaving ? null : () => Navigator.of(context).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: isSaving
                  ? null
                  : () async {
                      final callback = widget.onCreateChannel;
                      final name = controller.text.trim();
                      if (callback == null) {
                        _showInfoSnack('Channel creation is unavailable.');
                        return;
                      }
                      if (name.length < 2) {
                        _showInfoSnack(
                          'Channel name must be at least 2 characters.',
                        );
                        return;
                      }
                      setStateDialog(() => isSaving = true);
                      try {
                        await callback(
                          name: name,
                          type: channelType,
                          categoryId: categoryId,
                          placeInCategory: placeInCategory,
                        );
                        if (!mounted || !context.mounted) return;
                        Navigator.of(context).pop();
                        _showInfoSnack(
                          channelType == ChannelType.text
                              ? 'Encrypted text feed created.'
                              : 'Voice deck created.',
                        );
                      } catch (error) {
                        if (!mounted) return;
                        setStateDialog(() => isSaving = false);
                        _showInfoSnack(
                          error.toString().replaceFirst('Exception: ', ''),
                        );
                      }
                    },
              child: isSaving
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Create'),
            ),
          ],
        ),
      ),
    );
    controller.dispose();
  }

  Future<void> _duplicateChannel(ChatChannel channel) async {
    final callback = widget.onCreateChannel;
    if (callback == null) {
      _showInfoSnack('Channel duplication is unavailable.');
      return;
    }

    try {
      await callback(
        name: '${channel.name} copy',
        type: channel.type,
        categoryId: channel.categoryId,
        placeInCategory: _layout.editable,
      );
      if (!mounted) return;
      _showInfoSnack('Channel duplicated.');
    } catch (error) {
      if (!mounted) return;
      _showInfoSnack(error.toString().replaceFirst('Exception: ', ''));
    }
  }

  Future<void> _confirmDeleteChannel(ChatChannel channel) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: NewChatColors.panel,
        title: Text('Delete ${channel.name}?'),
        content: const Text(
          'This permanently deletes the channel, its messages, and its uploaded attachments.',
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
    );

    if (confirmed != true || !mounted) return;
    final callback = widget.onDeleteChannel;
    if (callback == null) {
      _showInfoSnack('Channel deletion is unavailable.');
      return;
    }

    try {
      await callback(channel.id);
      if (!mounted) return;
      _showInfoSnack('Channel deleted.');
    } catch (error) {
      if (!mounted) return;
      _showInfoSnack(error.toString().replaceFirst('Exception: ', ''));
    }
  }

  Future<void> _showMuteDialog(ChatChannel channel) async {
    final initialMuted = _isMuted(channel);
    String mode = initialMuted ? 'forever' : 'hour';

    await showDialog<void>(
      context: context,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setStateDialog) {
            return AlertDialog(
              backgroundColor: NewChatColors.panel,
              title: Text('Mute ${_channelLabel(channel)}'),
              content: SizedBox(
                width: 360,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Choose how long this channel should stay muted locally.',
                      style: TextStyle(color: NewChatColors.textMuted),
                    ),
                    const SizedBox(height: 14),
                    Wrap(
                      spacing: 10,
                      runSpacing: 10,
                      children: [
                        _ChoiceChipButton(
                          label: '1 hour',
                          selected: mode == 'hour',
                          onTap: () => setStateDialog(() => mode = 'hour'),
                        ),
                        _ChoiceChipButton(
                          label: '1 day',
                          selected: mode == 'day',
                          onTap: () => setStateDialog(() => mode = 'day'),
                        ),
                        _ChoiceChipButton(
                          label: 'Forever',
                          selected: mode == 'forever',
                          onTap: () => setStateDialog(() => mode = 'forever'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    Text(
                      initialMuted
                          ? 'This channel is currently muted.'
                          : 'This channel is currently unmuted.',
                      style: TextStyle(color: NewChatColors.textMuted),
                    ),
                  ],
                ),
              ),
              actions: [
                if (initialMuted)
                  TextButton(
                    onPressed: () {
                      setState(() {
                        _mutedChannelIds.remove(channel.id);
                      });
                      Navigator.of(context).pop();
                    },
                    child: const Text('Unmute'),
                  ),
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: () {
                    setState(() {
                      _mutedChannelIds.add(channel.id);
                    });
                    Navigator.of(context).pop();
                  },
                  child: const Text('Save'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Future<void> _showNotificationDialog(ChatChannel channel) async {
    var current = _notificationSettingsFor(channel.id);

    await showDialog<void>(
      context: context,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setStateDialog) {
            return AlertDialog(
              backgroundColor: NewChatColors.panel,
              title: Text('Notification Settings • ${_channelLabel(channel)}'),
              content: SizedBox(
                width: 380,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    CheckboxListTile(
                      value: current.mentions,
                      onChanged: (value) {
                        setStateDialog(() {
                          current = current.copyWith(mentions: value ?? false);
                        });
                      },
                      title: const Text('@mentions'),
                      activeColor: NewChatColors.accentGlow,
                      contentPadding: EdgeInsets.zero,
                    ),
                    CheckboxListTile(
                      value: current.everyone,
                      onChanged: (value) {
                        setStateDialog(() {
                          current = current.copyWith(everyone: value ?? false);
                        });
                      },
                      title: const Text('@everyone'),
                      activeColor: NewChatColors.accentGlow,
                      contentPadding: EdgeInsets.zero,
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: () {
                    setState(() {
                      _notificationSettingsById[channel.id] = current;
                    });
                    Navigator.of(context).pop();
                  },
                  child: const Text('Save'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Future<void> _showEditChannelDialog(ChatChannel channel) async {
    final controller = TextEditingController(text: _channelLabel(channel));
    var selectedGlyph = channel.glyph;
    var enhancedEncryption = channel.enhancedEncryption;
    final canEnhance = channel.encryptionMode == ChannelEncryptionMode.e2ee;
    var isSaving = false;
    final isVoice = channel.type == ChannelType.voice;
    var voiceSettings = channel.voiceSettings;

    await showDialog<void>(
      context: context,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setStateDialog) {
            return AlertDialog(
              backgroundColor: NewChatColors.panel,
              title: Text('Edit Channel • ${channel.name}'),
              content: SizedBox(
                width: isVoice ? 520 : 460,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      TextField(
                        controller: controller,
                        decoration: const InputDecoration(
                          labelText: 'Channel name',
                        ),
                      ),
                      const SizedBox(height: 18),
                      Text(
                        'Icon or Emoji',
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          _ChannelGlyphPreview(
                            channel: channel,
                            glyph: selectedGlyph,
                            selected: true,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              selectedGlyph == null
                                  ? 'Using the default channel icon.'
                                  : 'Custom picker selection applied.',
                              style: TextStyle(color: NewChatColors.textMuted),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 10,
                        runSpacing: 10,
                        children: [
                          FilledButton.tonalIcon(
                            onPressed: () async {
                              final picked = await _showChannelGlyphPicker(
                                context,
                                initialValue: selectedGlyph,
                                channelType: channel.type,
                              );
                              if (!mounted || !context.mounted) return;
                              if (picked != null) {
                                setStateDialog(() {
                                  selectedGlyph = picked;
                                });
                              }
                            },
                            icon: const Icon(Icons.emoji_emotions_outlined),
                            label: const Text('Choose Icon / Emoji'),
                          ),
                          OutlinedButton.icon(
                            onPressed: selectedGlyph == null
                                ? null
                                : () {
                                    setStateDialog(() {
                                      selectedGlyph = null;
                                    });
                                  },
                            icon: const Icon(Icons.delete_outline_rounded),
                            label: const Text('Clear'),
                          ),
                        ],
                      ),
                      if (isVoice) ...[
                        const SizedBox(height: 14),
                        const Divider(),
                        VoiceChannelSettingsEditor(
                          value: voiceSettings,
                          onChanged: isSaving
                              ? null
                              : (next) => setStateDialog(() {
                                  voiceSettings = next;
                                }),
                        ),
                      ],
                      if (canEnhance) ...[
                        const SizedBox(height: 14),
                        SwitchListTile(
                          key: const ValueKey('channel-enhanced-encryption'),
                          contentPadding: EdgeInsets.zero,
                          secondary: Icon(
                            Icons.shield_rounded,
                            color: enhancedEncryption
                                ? NewChatColors.success
                                : NewChatColors.textMuted,
                          ),
                          title: const Text('Enhanced encryption'),
                          subtitle: Text(
                            enhancedEncryptionSummary(channel.type),
                            style: TextStyle(
                              color: NewChatColors.textMuted,
                              height: 1.35,
                            ),
                          ),
                          value: enhancedEncryption,
                          onChanged: isSaving
                              ? null
                              : (value) => setStateDialog(() {
                                  enhancedEncryption = value;
                                }),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: isSaving
                      ? null
                      : () async {
                          final callback = widget.onUpdateChannel;
                          if (callback == null) {
                            _showInfoSnack(
                              'Channel editing is not connected yet.',
                            );
                            return;
                          }

                          final trimmedName = controller.text.trim();
                          final normalizedName = trimmedName.isEmpty
                              ? channel.name
                              : trimmedName;
                          final normalizedGlyph =
                              (selectedGlyph == null || selectedGlyph!.isEmpty)
                              ? null
                              : selectedGlyph;

                          setStateDialog(() {
                            isSaving = true;
                          });

                          try {
                            await callback(
                              channelId: channel.id,
                              name: normalizedName,
                              glyph: normalizedGlyph,
                              enhancedEncryption:
                                  enhancedEncryption ==
                                      channel.enhancedEncryption
                                  ? null
                                  : enhancedEncryption,
                              // Only when changed, so editing a name on an
                              // older server keeps working.
                              voiceSettings:
                                  isVoice &&
                                      voiceSettings != channel.voiceSettings
                                  ? voiceSettings
                                  : null,
                            );
                            if (!mounted || !context.mounted) return;
                            Navigator.of(context).pop();
                            _showInfoSnack('Channel updated.');
                          } catch (error) {
                            if (!mounted) return;
                            setStateDialog(() {
                              isSaving = false;
                            });
                            _showInfoSnack(
                              error.toString().replaceFirst('Exception: ', ''),
                            );
                          }
                        },
                  child: isSaving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('Save'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Future<String?> _showChannelGlyphPicker(
    BuildContext context, {
    required ChannelType channelType,
    String? initialValue,
  }) async {
    _GlyphTab activeTab =
        initialValue != null && initialValue.startsWith('emoji:')
        ? _GlyphTab.emojis
        : _GlyphTab.icons;
    String? pendingValue = initialValue;
    var query = '';

    return showDialog<String?>(
      context: context,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setStateDialog) {
            final iconOptions = channelType == ChannelType.voice
                ? _voiceIconOptions
                : _textIconOptions;
            final terms = query
                .toLowerCase()
                .split(RegExp(r'\s+'))
                .where((term) => term.isNotEmpty)
                .toList();
            bool matches(String words) =>
                terms.every((term) => words.contains(term));
            final visibleIcons = iconOptions
                .where((option) => matches(option.searchWords))
                .toList();
            final visibleEmojis = channelEmojiCatalog
                .where((entry) => matches(entry.$2))
                .map((entry) => entry.$1)
                .toList();

            return AlertDialog(
              backgroundColor: NewChatColors.panel,
              title: const Text('Pick Channel Icon or Emoji'),
              content: SizedBox(
                width: 560,
                height: 500,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 10,
                      runSpacing: 10,
                      children: [
                        _ChoiceChipButton(
                          label: 'Icons',
                          selected: activeTab == _GlyphTab.icons,
                          onTap: () => setStateDialog(() {
                            activeTab = _GlyphTab.icons;
                          }),
                        ),
                        _ChoiceChipButton(
                          label: 'Emojis',
                          selected: activeTab == _GlyphTab.emojis,
                          onTap: () => setStateDialog(() {
                            activeTab = _GlyphTab.emojis;
                          }),
                        ),
                        if (pendingValue != null)
                          OutlinedButton.icon(
                            onPressed: () => setStateDialog(() {
                              pendingValue = null;
                            }),
                            icon: const Icon(Icons.clear_rounded),
                            label: const Text('Clear selection'),
                          ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    TextField(
                      autofocus: true,
                      onChanged: (value) => setStateDialog(() => query = value),
                      decoration: InputDecoration(
                        prefixIcon: const Icon(Icons.search_rounded),
                        hintText: activeTab == _GlyphTab.icons
                            ? 'Search icons, for example "game" or "music"'
                            : 'Search emojis, for example "heart" or "cat"',
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Expanded(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: const Color(0xFF121924),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: NewChatColors.outline),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child:
                              (activeTab == _GlyphTab.icons
                                  ? visibleIcons.isEmpty
                                  : visibleEmojis.isEmpty)
                              ? Center(
                                  child: Text(
                                    'Nothing matches "${query.trim()}".',
                                    style: TextStyle(
                                      color: NewChatColors.textMuted,
                                    ),
                                  ),
                                )
                              : activeTab == _GlyphTab.icons
                              ? GridView.builder(
                                  gridDelegate:
                                      const SliverGridDelegateWithFixedCrossAxisCount(
                                        crossAxisCount: 5,
                                        mainAxisSpacing: 10,
                                        crossAxisSpacing: 10,
                                        childAspectRatio: 1.2,
                                      ),
                                  itemCount: visibleIcons.length,
                                  itemBuilder: (context, index) {
                                    final option = visibleIcons[index];
                                    final value = 'icon:${option.keyName}';
                                    final isSelected = pendingValue == value;
                                    return _GlyphGridButton(
                                      selected: isSelected,
                                      onTap: () => setStateDialog(() {
                                        pendingValue = value;
                                      }),
                                      child: Icon(
                                        option.icon,
                                        size: 22,
                                        color: isSelected
                                            ? Colors.white
                                            : NewChatColors.textMuted,
                                      ),
                                    );
                                  },
                                )
                              : GridView.builder(
                                  gridDelegate:
                                      const SliverGridDelegateWithFixedCrossAxisCount(
                                        crossAxisCount: 7,
                                        mainAxisSpacing: 10,
                                        crossAxisSpacing: 10,
                                        childAspectRatio: 1.08,
                                      ),
                                  itemCount: visibleEmojis.length,
                                  itemBuilder: (context, index) {
                                    final emoji = visibleEmojis[index];
                                    final value = 'emoji:$emoji';
                                    final isSelected = pendingValue == value;
                                    return _GlyphGridButton(
                                      selected: isSelected,
                                      onTap: () => setStateDialog(() {
                                        pendingValue = value;
                                      }),
                                      child: Center(
                                        child: Text(
                                          emoji,
                                          style: yappaEmojiTextStyle(22),
                                        ),
                                      ),
                                    );
                                  },
                                ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: () => Navigator.of(context).pop(pendingValue),
                  child: const Text('Use Selection'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  SidebarLayout get _layout =>
      widget.layout ??
      SidebarLayout.build(
        channels: widget.channels,
        layout: null,
        visibleApps: const {},
      );

  bool get _canEditCategories => widget.canOpenAdminPanel && _layout.editable;

  bool get _canRearrange => _canEditCategories && widget.onSaveLayout != null;

  String _sectionKey(SidebarSection section) =>
      section.category?.id ?? 'fixed:${section.fallbackLabel}';

  Future<void> _saveLayout(SidebarLayout? next) async {
    final callback = widget.onSaveLayout;
    if (next == null || callback == null) return;
    try {
      await callback(next);
    } catch (error) {
      if (!mounted) return;
      _showInfoSnack(error.toString().replaceFirst('Exception: ', ''));
    }
  }

  void _dropItem(String itemKey, int sectionIndex, String? beforeKey) {
    unawaited(
      _saveLayout(
        _layout.moveItem(
          itemKey: itemKey,
          toSection: sectionIndex,
          beforeKey: beforeKey,
        ),
      ),
    );
  }

  void _dropCategory(String categoryId, String? beforeId) {
    unawaited(
      _saveLayout(
        _layout.moveCategory(categoryId: categoryId, beforeId: beforeId),
      ),
    );
  }

  /// Opens the category settings: its name today, and the place where its
  /// role permissions (and syncing them to its channels) will live.
  Future<void> _showCategorySettings(ChannelCategory category) async {
    final rename = widget.onRenameCategory;
    if (rename == null) {
      _showInfoSnack('Categories are unavailable.');
      return;
    }
    final channelCount = _layout.sections
        .where((section) => section.category?.id == category.id)
        .expand((section) => section.items)
        .whereType<SidebarChannelItem>()
        .length;
    final deleteRequested = await showDialog<bool>(
      context: context,
      builder: (context) => _CategorySettingsDialog(
        category: category,
        channelCount: channelCount,
        onRename: (name) => rename(category.id, name),
        canDelete: widget.onDeleteCategory != null,
        onError: _showInfoSnack,
      ),
    );
    if (deleteRequested == true && mounted) {
      await _confirmDeleteCategory(category);
    }
  }

  Future<void> _showCategoryNameDialog({ChannelCategory? existing}) async {
    final create = widget.onCreateCategory;
    final rename = widget.onRenameCategory;
    if (existing == null ? create == null : rename == null) {
      _showInfoSnack('Categories are unavailable.');
      return;
    }
    if (!_layout.editable) {
      _showInfoSnack(
        'This server needs a Yappa backend update before it can use categories.',
      );
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (context) => _CategoryNameDialog(
        initialName: existing?.name ?? '',
        isRename: existing != null,
        onSubmit: (name) =>
            existing == null ? create!(name) : rename!(existing.id, name),
        onError: _showInfoSnack,
      ),
    );
  }

  Future<void> _confirmDeleteCategory(ChannelCategory category) async {
    final callback = widget.onDeleteCategory;
    if (callback == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: NewChatColors.panel,
        title: Text('Delete ${category.name}?'),
        content: const Text(
          'The category is removed. Its channels and apps are kept and move '
          'above the remaining categories.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Delete Category'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await callback(category.id);
      if (!mounted) return;
      _showInfoSnack('Category deleted.');
    } catch (error) {
      if (!mounted) return;
      _showInfoSnack(error.toString().replaceFirst('Exception: ', ''));
    }
  }

  Future<void> _showCategoryContextMenu({
    required TapDownDetails details,
    required SidebarSection section,
  }) async {
    final category = section.category;
    if (category == null || !_canEditCategories) return;
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final selected = await showMenu<_CategoryAction>(
      context: context,
      color: NewChatColors.panel,
      position: RelativeRect.fromRect(
        Rect.fromPoints(details.globalPosition, details.globalPosition),
        Offset.zero & overlay.size,
      ),
      items: const [
        PopupMenuItem(
          value: _CategoryAction.createChannel,
          child: Text('Create Channel'),
        ),
        PopupMenuItem(
          value: _CategoryAction.edit,
          child: Text('Edit Category'),
        ),
        PopupMenuItem(
          value: _CategoryAction.delete,
          child: Text('Delete Category'),
        ),
        PopupMenuDivider(),
        PopupMenuItem(
          value: _CategoryAction.createCategory,
          child: Text('Create Category'),
        ),
      ],
    );
    switch (selected) {
      case _CategoryAction.createChannel:
        _showCreateChannelDialog(
          placeInCategory: true,
          categoryId: category.id,
          categoryName: category.name,
        );
      case _CategoryAction.edit:
        _showCategorySettings(category);
      case _CategoryAction.delete:
        _confirmDeleteCategory(category);
      case _CategoryAction.createCategory:
        _showCategoryNameDialog();
      case null:
        break;
    }
  }

  Future<void> _showMoveToCategoryDialog(SidebarItem item) async {
    final sections = _layout.sections;
    final choice = await showDialog<int>(
      context: context,
      builder: (context) => SimpleDialog(
        backgroundColor: NewChatColors.panel,
        title: const Text('Move to Category'),
        children: [
          for (var i = 0; i < sections.length; i++)
            SimpleDialogOption(
              onPressed: () => Navigator.of(context).pop(i),
              child: Text(
                sections[i].category?.name ?? 'No category (top of the list)',
              ),
            ),
        ],
      ),
    );
    if (choice == null || !mounted) return;
    _dropItem(item.key, choice, null);
  }

  Future<void> _showAppContextMenu({
    required TapDownDetails details,
    required SidebarAppItem item,
  }) async {
    if (!_canRearrange) return;
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final selected = await showMenu<bool>(
      context: context,
      color: NewChatColors.panel,
      position: RelativeRect.fromRect(
        Rect.fromPoints(details.globalPosition, details.globalPosition),
        Offset.zero & overlay.size,
      ),
      items: const [
        PopupMenuItem(value: true, child: Text('Move to Category…')),
      ],
    );
    if (selected == true) _showMoveToCategoryDialog(item);
  }

  /// Wraps a sidebar entry so the owner can drag it, and so other entries
  /// and categories can be dropped anywhere on it: over the top half to go
  /// above it, over the bottom half to go below it.
  Widget _draggableEntry({
    required String dragKey,
    required String label,
    required IconData icon,
    required Widget child,
    required void Function(String key, bool after) onDrop,
  }) {
    if (!_canRearrange) return child;
    return _DropZone(
      dragKey: dragKey,
      onDrop: onDrop,
      child: Draggable<String>(
        data: dragKey,
        axis: Axis.vertical,
        dragAnchorStrategy: pointerDragAnchorStrategy,
        feedback: Transform.translate(
          offset: const Offset(-28, -20),
          child: _DragFeedback(label: label, icon: icon),
        ),
        childWhenDragging: Opacity(opacity: 0.35, child: child),
        child: child,
      ),
    );
  }

  /// Where a category dropped on an entry of section [sectionIndex] goes:
  /// right after that section's category (first, for the entries above
  /// every category).
  void _dropCategoryAfterSection(String dragged, int sectionIndex) {
    final categoryId = dragged.substring('category:'.length);
    final sections = _layout.sections;
    if (sectionIndex == 0) {
      final firstOther = sections
          .skip(1)
          .map((s) => s.category?.id)
          .firstWhere(
            (id) => id != null && id != categoryId,
            orElse: () => null,
          );
      _dropCategory(categoryId, firstOther);
      return;
    }
    String? beforeId;
    for (final section in sections.skip(sectionIndex + 1)) {
      final id = section.category?.id;
      if (id != null && id != categoryId) {
        beforeId = id;
        break;
      }
    }
    _dropCategory(categoryId, beforeId);
  }

  /// A thin drop zone at the end of a section, for dropping an entry last.
  Widget _sectionEndDropZone(int sectionIndex) {
    if (!_canRearrange) return const SizedBox(height: 4);
    return DragTarget<String>(
      onWillAcceptWithDetails: (details) =>
          !details.data.startsWith('category:'),
      onAcceptWithDetails: (details) =>
          _dropItem(details.data, sectionIndex, null),
      builder: (context, candidates, rejected) => SizedBox(
        height: 10,
        child: candidates.isEmpty
            ? null
            : const Padding(
                padding: EdgeInsets.symmetric(horizontal: 16),
                child: Align(
                  alignment: Alignment.topCenter,
                  child: _DropIndicator(),
                ),
              ),
      ),
    );
  }

  List<Widget> _buildSidebarEntries() {
    final layout = _layout;
    final selectedApp = widget.selectedAppId;
    final widgets = <Widget>[];

    for (var index = 0; index < layout.sections.length; index++) {
      final section = layout.sections[index];
      final sectionIndex = index;
      final visible = section.visibleItems;
      final key = _sectionKey(section);
      final collapsed = _collapsedSections.contains(key);
      final category = section.category;

      if (section.label != null) {
        final header = _CategoryHeader(
          label: section.label!,
          collapsed: collapsed,
          onToggle: () => setState(() {
            if (!_collapsedSections.remove(key)) _collapsedSections.add(key);
          }),
          onSecondaryTapDown: category != null && _canEditCategories
              ? (details) =>
                    _showCategoryContextMenu(details: details, section: section)
              : null,
          onCreateChannel: category != null && _canEditCategories
              ? () => _showCreateChannelDialog(
                  placeInCategory: true,
                  categoryId: category.id,
                  categoryName: category.name,
                )
              : null,
          onEdit: category != null && _canEditCategories
              ? () => _showCategorySettings(category)
              : null,
        );
        widgets.add(
          category == null
              ? header
              : _draggableEntry(
                  dragKey: 'category:${category.id}',
                  label: category.name,
                  icon: Icons.folder_rounded,
                  child: header,
                  onDrop: (dragged, after) {
                    if (dragged.startsWith('category:')) {
                      if (after) {
                        _dropCategoryAfterSection(dragged, sectionIndex);
                      } else {
                        _dropCategory(
                          dragged.substring('category:'.length),
                          category.id,
                        );
                      }
                    } else if (after) {
                      // Below a heading: first in that category.
                      _dropItem(
                        dragged,
                        sectionIndex,
                        visible.isEmpty ? null : visible.first.key,
                      );
                    } else {
                      // Above a heading: last in the group before it.
                      _dropItem(dragged, sectionIndex - 1, null);
                    }
                  },
                ),
        );
      } else if (index == 0 && visible.isNotEmpty) {
        widgets.add(const SizedBox(height: 8));
      }

      for (var position = 0; position < visible.length; position++) {
        final item = visible[position];
        final nextKey = position + 1 < visible.length
            ? visible[position + 1].key
            : null;
        final isSelectedChannel =
            item is SidebarChannelItem &&
            selectedApp == null &&
            item.channel.id == widget.selectedChannelId;
        final isSelectedApp =
            item is SidebarAppItem && item.appId == selectedApp;
        if (collapsed && !isSelectedChannel && !isSelectedApp) continue;

        final Widget tile;
        final String label;
        final IconData icon;
        switch (item) {
          case SidebarChannelItem(:final channel):
            label = channel.name;
            icon = channel.type == ChannelType.voice
                ? Icons.graphic_eq_rounded
                : Icons.notes_rounded;
            tile = channel.type == ChannelType.voice
                ? _VoiceDeckTile(
                    channel: channel,
                    displayName: _channelLabel(channel),
                    glyph: channel.glyph,
                    selected: isSelectedChannel,
                    muted: _isMuted(channel),
                    onTap: () => _handleVoiceDeckTap(channel.id),
                    onSecondaryTapDown: (details) {
                      _showChannelContextMenu(
                        details: details,
                        channel: channel,
                      );
                    },
                    state: _voiceStateForChannel(channel.id),
                    members: _membersForVoiceDeck(channel.id),
                    elapsedLabel: _formatElapsed(
                      _voiceStateForChannel(channel.id)?.activeSince,
                    ),
                    currentUserId: widget.currentUserId,
                    voiceMemberVolumeForUserId: _voiceMemberVolumeFor,
                    onVoiceMemberSecondaryTapDown: (member, details) =>
                        _showVoiceMemberContextMenu(
                          details: details,
                          member: member,
                        ),
                    resolveAvatarUrl: _resolvedAssetUrl,
                  )
                : _ChannelTile(
                    channel: channel,
                    displayName: _channelLabel(channel),
                    glyph: channel.glyph,
                    selected: isSelectedChannel,
                    muted: _isMuted(channel),
                    onTap: () => widget.onChannelSelected(channel.id),
                    onSecondaryTapDown: (details) {
                      _showChannelContextMenu(
                        details: details,
                        channel: channel,
                      );
                    },
                  );
          case SidebarAppItem(:final appId):
            label = ServerAppIds.title(appId);
            icon = _appIcon(appId);
            tile = _AppTile(
              title: label,
              icon: icon,
              selected: isSelectedApp,
              onTap: () => widget.onAppSelected?.call(appId),
              onSecondaryTapDown: (details) =>
                  _showAppContextMenu(details: details, item: item),
            );
        }

        widgets.add(
          KeyedSubtree(
            key: ValueKey(item.key),
            child: _draggableEntry(
              dragKey: item.key,
              label: label,
              icon: icon,
              child: tile,
              onDrop: (dragged, after) {
                if (dragged.startsWith('category:')) {
                  _dropCategoryAfterSection(dragged, sectionIndex);
                } else {
                  _dropItem(dragged, sectionIndex, after ? nextKey : item.key);
                }
              },
            ),
          ),
        );
      }

      if (!collapsed) widgets.add(_sectionEndDropZone(sectionIndex));
      widgets.add(const SizedBox(height: 2));
    }
    return widgets;
  }

  static IconData _appIcon(String appId) => switch (appId) {
    ServerAppIds.calendar => Icons.calendar_month_rounded,
    ServerAppIds.files => Icons.folder_shared_rounded,
    ServerAppIds.dj => Icons.album_rounded,
    ServerAppIds.voices => Icons.record_voice_over_rounded,
    _ => Icons.apps_rounded,
  };

  void _showInfoSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final bannerUrl = _resolvedAssetUrl(widget.server.bannerUrl);

    return Container(
      color: NewChatColors.panelAlt,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _ServerHeader(server: widget.server, bannerUrl: bannerUrl),
          Expanded(
            child: Column(
              children: [
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      return CustomScrollView(
                        slivers: [
                          SliverList(
                            delegate: SliverChildListDelegate([
                              ..._buildSidebarEntries(),
                              if (widget.canOpenAdminPanel)
                                const SizedBox(height: 18),
                            ]),
                          ),
                          if (widget.canOpenAdminPanel)
                            SliverFillRemaining(
                              hasScrollBody: false,
                              fillOverscroll: true,
                              child: _ChannelListAdminContextRegion(
                                onSecondaryTapDown: _showBlankAreaMenu,
                                onDrop: _canRearrange
                                    ? (dragged) {
                                        if (dragged.startsWith('category:')) {
                                          _dropCategory(
                                            dragged.substring(
                                              'category:'.length,
                                            ),
                                            null,
                                          );
                                        } else {
                                          _dropItem(
                                            dragged,
                                            _layout.sections.length - 1,
                                            null,
                                          );
                                        }
                                      }
                                    : null,
                              ),
                            )
                          else
                            SliverToBoxAdapter(
                              child: SizedBox(
                                height: constraints.maxHeight > 0 ? 12 : 0,
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                ),
                if (widget.bottomDock != null) ...[
                  const SizedBox(height: 10),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 14),
                    child: widget.bottomDock!,
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ChannelListAdminContextRegion extends StatelessWidget {
  final ValueChanged<TapDownDetails> onSecondaryTapDown;

  /// Accepts entries and categories dropped below the list, placing them
  /// last.
  final ValueChanged<String>? onDrop;

  const _ChannelListAdminContextRegion({
    required this.onSecondaryTapDown,
    this.onDrop,
  });

  @override
  Widget build(BuildContext context) {
    final region = MouseRegion(
      cursor: SystemMouseCursors.contextMenu,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onSecondaryTapDown: onSecondaryTapDown,
        child: const SizedBox.expand(),
      ),
    );
    final drop = onDrop;
    if (drop == null) return region;
    return DragTarget<String>(
      onAcceptWithDetails: (details) => drop(details.data),
      builder: (context, candidates, rejected) => Stack(
        children: [
          Positioned.fill(child: region),
          if (candidates.isNotEmpty)
            const Positioned(
              left: 16,
              right: 16,
              top: 0,
              child: _DropIndicator(),
            ),
        ],
      ),
    );
  }
}

enum _CategorySettingsPage { overview, permissions }

/// Category settings, laid out like a small settings window: pages on the
/// left, the selected page on the right. Overview holds the name. The
/// Permissions page is where role permissions and syncing them to the
/// category's channels will go once roles exist; until then it says so.
/// Pops `true` when the owner asks to delete the category.
class _CategorySettingsDialog extends StatefulWidget {
  final ChannelCategory category;
  final int channelCount;
  final Future<void> Function(String name) onRename;
  final bool canDelete;
  final ValueChanged<String> onError;

  const _CategorySettingsDialog({
    required this.category,
    required this.channelCount,
    required this.onRename,
    required this.canDelete,
    required this.onError,
  });

  @override
  State<_CategorySettingsDialog> createState() =>
      _CategorySettingsDialogState();
}

class _CategorySettingsDialogState extends State<_CategorySettingsDialog> {
  late final TextEditingController _name = TextEditingController(
    text: widget.category.name,
  );
  late String _savedName = widget.category.name;
  _CategorySettingsPage _page = _CategorySettingsPage.overview;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _name.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  bool get _dirty => _name.text.trim() != _savedName;

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty || name.length > 40) {
      widget.onError('Category name must be 1-40 characters.');
      return;
    }
    setState(() => _saving = true);
    try {
      await widget.onRename(name);
      if (!mounted) return;
      setState(() {
        _saving = false;
        _savedName = name;
      });
      widget.onError('Category saved.');
    } catch (error) {
      if (!mounted) return;
      setState(() => _saving = false);
      widget.onError(error.toString().replaceFirst('Exception: ', ''));
    }
  }

  Widget _navItem(_CategorySettingsPage page, String label, IconData icon) {
    final selected = _page == page;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Material(
        color: selected ? const Color(0xFF23151B) : Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => setState(() => _page = page),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                Icon(
                  icon,
                  size: 17,
                  color: selected ? Colors.white : NewChatColors.textMuted,
                ),
                const SizedBox(width: 10),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                      color: selected ? Colors.white : NewChatColors.textMuted,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _overview() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Overview', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 18),
        TextField(
          controller: _name,
          maxLength: 40,
          enabled: !_saving,
          decoration: const InputDecoration(labelText: 'Category name'),
          onSubmitted: (_) {
            if (_dirty && !_saving) _save();
          },
        ),
        const SizedBox(height: 6),
        Text(
          widget.channelCount == 1
              ? '1 channel in this category.'
              : '${widget.channelCount} channels in this category.',
          style: TextStyle(color: NewChatColors.textMuted),
        ),
        const Spacer(),
        Wrap(
          alignment: WrapAlignment.end,
          spacing: 8,
          runSpacing: 8,
          children: [
            if (_dirty)
              TextButton(
                onPressed: _saving ? null : () => _name.text = _savedName,
                child: const Text('Reset'),
              ),
            FilledButton(
              onPressed: _dirty && !_saving ? _save : null,
              child: const Text('Save Changes'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _permissions() {
    return SingleChildScrollView(child: _permissionsBody());
  }

  Widget _permissionsBody() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Permissions', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 18),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: NewChatColors.panelAlt,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: NewChatColors.outline),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.lock_outline_rounded, color: NewChatColors.textMuted),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  'Roles and permissions are not in Yappa yet. When they '
                  'arrive, this is where you choose what each role can see '
                  'and do in this category, and its channels can stay synced '
                  'with these settings or keep their own.',
                  style: TextStyle(color: NewChatColors.textMuted, height: 1.4),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: NewChatColors.panel,
      insetPadding: const EdgeInsets.all(24),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        width: 760,
        height: 460,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              width: MediaQuery.sizeOf(context).width < 700 ? 150 : 220,
              color: NewChatColors.panelAlt,
              padding: const EdgeInsets.fromLTRB(14, 22, 14, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                    child: Text(
                      _savedName.toUpperCase(),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: NewChatColors.textMuted,
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.9,
                      ),
                    ),
                  ),
                  _navItem(
                    _CategorySettingsPage.overview,
                    'Overview',
                    Icons.tune_rounded,
                  ),
                  _navItem(
                    _CategorySettingsPage.permissions,
                    'Permissions',
                    Icons.shield_outlined,
                  ),
                  const Spacer(),
                  if (widget.canDelete)
                    TextButton(
                      onPressed: _saving
                          ? null
                          : () => Navigator.of(context).pop(true),
                      style: TextButton.styleFrom(
                        foregroundColor: const Color(0xFFE5484D),
                      ),
                      child: const Text('Delete Category'),
                    ),
                ],
              ),
            ),
            Expanded(
              child: Stack(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(28, 24, 28, 22),
                    child: switch (_page) {
                      _CategorySettingsPage.overview => _overview(),
                      _CategorySettingsPage.permissions => _permissions(),
                    },
                  ),
                  Positioned(
                    top: 10,
                    right: 10,
                    child: IconButton(
                      tooltip: 'Close',
                      onPressed: () => Navigator.of(context).pop(false),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Asks for a category name and saves it. It owns its text controller so the
/// controller outlives the closing animation.
class _CategoryNameDialog extends StatefulWidget {
  final String initialName;
  final bool isRename;
  final Future<void> Function(String name) onSubmit;
  final ValueChanged<String> onError;

  const _CategoryNameDialog({
    required this.initialName,
    required this.isRename,
    required this.onSubmit,
    required this.onError,
  });

  @override
  State<_CategoryNameDialog> createState() => _CategoryNameDialogState();
}

class _CategoryNameDialogState extends State<_CategoryNameDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialName,
  );
  bool _saving = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final name = _controller.text.trim();
    if (name.isEmpty || name.length > 40) {
      widget.onError('Category name must be 1-40 characters.');
      return;
    }
    setState(() => _saving = true);
    try {
      await widget.onSubmit(name);
      if (!mounted) return;
      Navigator.of(context).pop();
    } catch (error) {
      if (!mounted) return;
      setState(() => _saving = false);
      widget.onError(error.toString().replaceFirst('Exception: ', ''));
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: NewChatColors.panel,
      title: Text(widget.isRename ? 'Rename Category' : 'Create Category'),
      content: SizedBox(
        width: 380,
        child: TextField(
          controller: _controller,
          autofocus: true,
          maxLength: 40,
          decoration: const InputDecoration(labelText: 'Category name'),
          onSubmitted: _saving ? null : (_) => _submit(),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _saving ? null : _submit,
          child: Text(widget.isRename ? 'Save' : 'Create'),
        ),
      ],
    );
  }
}

class _CategoryHeader extends StatefulWidget {
  final String label;
  final bool collapsed;
  final VoidCallback onToggle;
  final ValueChanged<TapDownDetails>? onSecondaryTapDown;
  final VoidCallback? onCreateChannel;

  /// Opens the category's settings; shown as a gear while hovering.
  final VoidCallback? onEdit;

  const _CategoryHeader({
    required this.label,
    required this.collapsed,
    required this.onToggle,
    this.onSecondaryTapDown,
    this.onCreateChannel,
    this.onEdit,
  });

  @override
  State<_CategoryHeader> createState() => _CategoryHeaderState();
}

class _CategoryHeaderState extends State<_CategoryHeader> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final color = _hovering ? Colors.white : NewChatColors.textMuted;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovering = true),
      onExit: (_) => setState(() => _hovering = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onToggle,
        onSecondaryTapDown: widget.onSecondaryTapDown,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 14, 10, 4),
          child: Row(
            children: [
              AnimatedRotation(
                turns: widget.collapsed ? -0.25 : 0,
                duration: const Duration(milliseconds: 120),
                child: Icon(Icons.expand_more_rounded, size: 16, color: color),
              ),
              const SizedBox(width: 2),
              Expanded(
                child: Text(
                  widget.label.toUpperCase(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: color,
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.9,
                  ),
                ),
              ),
              if (widget.onEdit != null && _hovering)
                Tooltip(
                  message: 'Edit Category',
                  child: InkWell(
                    onTap: widget.onEdit,
                    borderRadius: BorderRadius.circular(8),
                    child: Padding(
                      padding: const EdgeInsets.all(2),
                      child: Icon(
                        Icons.settings_rounded,
                        size: 15,
                        color: color,
                      ),
                    ),
                  ),
                ),
              if (widget.onCreateChannel != null)
                Tooltip(
                  message: 'Create Channel',
                  child: InkWell(
                    onTap: widget.onCreateChannel,
                    borderRadius: BorderRadius.circular(8),
                    child: Padding(
                      padding: const EdgeInsets.all(2),
                      child: Icon(Icons.add_rounded, size: 17, color: color),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A server app (such as the calendar) shown in the channel list.
class _AppTile extends StatefulWidget {
  final String title;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;
  final ValueChanged<TapDownDetails> onSecondaryTapDown;

  const _AppTile({
    required this.title,
    required this.icon,
    required this.selected,
    required this.onTap,
    required this.onSecondaryTapDown,
  });

  @override
  State<_AppTile> createState() => _AppTileState();
}

class _AppTileState extends State<_AppTile> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final background = widget.selected
        ? const Color(0xFF23151B)
        : const Color(0xFF202837).withValues(alpha: _hovering ? 0.72 : 0.0);
    final foreground = widget.selected ? Colors.white : NewChatColors.textMuted;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovering = true),
        onExit: (_) => setState(() => _hovering = false),
        child: GestureDetector(
          onSecondaryTapDown: widget.onSecondaryTapDown,
          child: InkWell(
            onTap: widget.onTap,
            borderRadius: BorderRadius.circular(8),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(8),
                color: background,
                border: Border.all(
                  color: widget.selected
                      ? NewChatColors.accentGlow
                      : Colors.transparent,
                ),
              ),
              child: Row(
                children: [
                  Icon(widget.icon, size: 18, color: foreground),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      widget.title,
                      style: TextStyle(
                        fontWeight: widget.selected
                            ? FontWeight.w800
                            : FontWeight.w600,
                        color: foreground,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Accepts a dragged sidebar entry anywhere over [child] and remembers
/// whether the pointer is over its top or bottom half, drawing the insertion
/// line on that edge.
class _DropZone extends StatefulWidget {
  final String dragKey;
  final void Function(String key, bool after) onDrop;
  final Widget child;

  const _DropZone({
    required this.dragKey,
    required this.onDrop,
    required this.child,
  });

  @override
  State<_DropZone> createState() => _DropZoneState();
}

class _DropZoneState extends State<_DropZone> {
  bool _after = false;

  bool _isLowerHalf(Offset globalPointer) {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return false;
    return box.globalToLocal(globalPointer).dy > box.size.height / 2;
  }

  @override
  Widget build(BuildContext context) {
    return DragTarget<String>(
      onWillAcceptWithDetails: (details) {
        if (details.data == widget.dragKey) return false;
        _after = _isLowerHalf(details.offset);
        return true;
      },
      onMove: (details) {
        final after = _isLowerHalf(details.offset);
        if (after != _after) setState(() => _after = after);
      },
      onAcceptWithDetails: (details) =>
          widget.onDrop(details.data, _isLowerHalf(details.offset)),
      builder: (context, candidates, rejected) {
        return Stack(
          clipBehavior: Clip.none,
          children: [
            widget.child,
            if (candidates.isNotEmpty)
              Positioned(
                left: 16,
                right: 16,
                top: _after ? null : -1,
                bottom: _after ? -1 : null,
                child: const _DropIndicator(),
              ),
          ],
        );
      },
    );
  }
}

class _DropIndicator extends StatelessWidget {
  const _DropIndicator();

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 3,
      decoration: BoxDecoration(
        color: NewChatColors.accentGlow,
        borderRadius: BorderRadius.circular(2),
      ),
    );
  }
}

class _DragFeedback extends StatelessWidget {
  final String label;
  final IconData icon;

  const _DragFeedback({required this.label, required this.icon});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: Container(
        width: 220,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: NewChatColors.panel,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: NewChatColors.accentGlow),
          boxShadow: const [
            BoxShadow(color: Color(0x66000000), blurRadius: 14),
          ],
        ),
        child: Row(
          children: [
            Icon(icon, size: 18, color: Colors.white),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ServerHeader extends StatelessWidget {
  final ChatServer server;
  final String? bannerUrl;

  const _ServerHeader({required this.server, required this.bannerUrl});

  @override
  Widget build(BuildContext context) {
    final hasBanner = bannerUrl != null && bannerUrl!.isNotEmpty;
    final tagline = server.tagline.trim();

    return SizedBox(
      height: 106,
      child: Container(
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: NewChatColors.outline)),
        ),
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (hasBanner)
              ClipRect(
                child: RoutedNetworkImage(
                  bannerUrl!,
                  fit: BoxFit.cover,
                  errorBuilder: (context, error, stackTrace) {
                    return Container(color: NewChatColors.panel);
                  },
                ),
              ),
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: hasBanner
                      ? const [
                          Color(0x26000000),
                          Color(0x9A090B0E),
                          Color(0xFF0E1013),
                        ]
                      : [NewChatColors.panelAlt, NewChatColors.panel],
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
              child: Align(
                alignment: Alignment.bottomLeft,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.end,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            server.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.titleLarge,
                          ),
                          if (tagline.isNotEmpty) ...[
                            const SizedBox(height: 4),
                            Text(
                              tagline,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: hasBanner
                                    ? Colors.white.withValues(alpha: 0.84)
                                    : NewChatColors.textMuted,
                                fontSize: 12,
                                height: 1.2,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ChannelTile extends StatefulWidget {
  final ChatChannel channel;
  final String displayName;
  final String? glyph;
  final bool selected;
  final bool muted;
  final VoidCallback onTap;
  final ValueChanged<TapDownDetails> onSecondaryTapDown;

  const _ChannelTile({
    required this.channel,
    required this.displayName,
    required this.glyph,
    required this.selected,
    required this.muted,
    required this.onTap,
    required this.onSecondaryTapDown,
  });

  @override
  State<_ChannelTile> createState() => _ChannelTileState();
}

class _ChannelTileState extends State<_ChannelTile> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final hoverColor = widget.selected
        ? const Color(0xFF23151B)
        : const Color(0xFF202837).withValues(alpha: _hovering ? 0.72 : 0.0);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovering = true),
        onExit: (_) => setState(() => _hovering = false),
        child: GestureDetector(
          onSecondaryTapDown: widget.onSecondaryTapDown,
          child: InkWell(
            onTap: widget.onTap,
            borderRadius: BorderRadius.circular(8),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(8),
                color: hoverColor,
                border: Border.all(
                  color: widget.selected
                      ? NewChatColors.accentGlow
                      : Colors.transparent,
                ),
              ),
              child: Row(
                children: [
                  _ChannelGlyphPreview(
                    channel: widget.channel,
                    glyph: widget.glyph,
                    selected: widget.selected,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      widget.displayName,
                      style: TextStyle(
                        fontWeight: widget.selected
                            ? FontWeight.w800
                            : FontWeight.w600,
                        color: widget.selected
                            ? Colors.white
                            : NewChatColors.textMuted,
                      ),
                    ),
                  ),
                  if (widget.channel.enhancedEncryption) ...[
                    const _EnhancedEncryptionBadge(),
                    const SizedBox(width: 6),
                  ],
                  if (widget.muted)
                    Icon(
                      Icons.volume_off_rounded,
                      size: 15,
                      color: NewChatColors.textMuted,
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _VoiceDeckTile extends StatefulWidget {
  final ChatChannel channel;
  final String displayName;
  final String? glyph;
  final VoiceDeckState? state;
  final List<Member> members;
  final bool selected;
  final bool muted;
  final String elapsedLabel;
  final VoidCallback onTap;
  final ValueChanged<TapDownDetails> onSecondaryTapDown;
  final String? currentUserId;
  final double Function(String userId)? voiceMemberVolumeForUserId;
  final Future<void> Function(Member member, TapDownDetails details)?
  onVoiceMemberSecondaryTapDown;
  final String? Function(String? rawUrl) resolveAvatarUrl;

  const _VoiceDeckTile({
    required this.channel,
    required this.displayName,
    required this.glyph,
    required this.state,
    required this.members,
    required this.selected,
    required this.muted,
    required this.elapsedLabel,
    required this.onTap,
    required this.onSecondaryTapDown,
    required this.currentUserId,
    required this.voiceMemberVolumeForUserId,
    required this.onVoiceMemberSecondaryTapDown,
    required this.resolveAvatarUrl,
  });

  @override
  State<_VoiceDeckTile> createState() => _VoiceDeckTileState();
}

class _VoiceDeckTileState extends State<_VoiceDeckTile> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final occupancy = widget.state?.occupancy ?? widget.members.length;
    final hasActiveDeck = occupancy > 0 || widget.state?.activeSince != null;
    final showMembers = widget.members.isNotEmpty;

    final hoverColor = widget.selected
        ? const Color(0xFF23151B)
        : const Color(0xFF202837).withValues(alpha: _hovering ? 0.72 : 0.0);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovering = true),
        onExit: (_) => setState(() => _hovering = false),
        child: GestureDetector(
          onSecondaryTapDown: widget.onSecondaryTapDown,
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              color: hoverColor,
              border: Border.all(
                color: widget.selected
                    ? NewChatColors.accentGlow
                    : Colors.transparent,
              ),
            ),
            child: InkWell(
              onTap: widget.onTap,
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 7, 10, 7),
                child: Column(
                  children: [
                    Row(
                      children: [
                        _ChannelGlyphPreview(
                          channel: widget.channel,
                          glyph: widget.glyph,
                          selected: widget.selected,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            widget.displayName,
                            style: TextStyle(
                              fontWeight: widget.selected
                                  ? FontWeight.w800
                                  : FontWeight.w600,
                              color: widget.selected
                                  ? Colors.white
                                  : NewChatColors.textMuted,
                            ),
                          ),
                        ),
                        if (widget.channel.enhancedEncryption) ...[
                          const _EnhancedEncryptionBadge(),
                          const SizedBox(width: 6),
                        ],
                        if (hasActiveDeck) ...[
                          Icon(
                            Icons.timer_outlined,
                            size: 13,
                            color: NewChatColors.accentGlow,
                          ),
                          const SizedBox(width: 5),
                          Text(
                            widget.elapsedLabel,
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 12,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 5,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFF18202E),
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(color: NewChatColors.outline),
                            ),
                            child: Text(
                              '$occupancy',
                              style: TextStyle(
                                color: widget.selected
                                    ? Colors.white
                                    : NewChatColors.textMuted,
                                fontWeight: FontWeight.w700,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        ],
                        if (widget.muted) ...[
                          const SizedBox(width: 8),
                          Icon(
                            Icons.volume_off_rounded,
                            size: 15,
                            color: NewChatColors.textMuted,
                          ),
                        ],
                      ],
                    ),
                    if (showMembers) ...[
                      const SizedBox(height: 6),
                      Column(
                        children: [
                          for (final member in widget.members)
                            Builder(
                              builder: (context) {
                                final memberVolume =
                                    widget.voiceMemberVolumeForUserId?.call(
                                      member.id,
                                    ) ??
                                    1.0;
                                final canAdjustVolume =
                                    member.id != widget.currentUserId &&
                                    widget.onVoiceMemberSecondaryTapDown !=
                                        null;

                                return MouseRegion(
                                  cursor: canAdjustVolume
                                      ? SystemMouseCursors.click
                                      : SystemMouseCursors.basic,
                                  child: GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onSecondaryTapDown: canAdjustVolume
                                        ? (details) =>
                                              widget
                                                  .onVoiceMemberSecondaryTapDown!(
                                                member,
                                                details,
                                              )
                                        : null,
                                    child: Container(
                                      margin: const EdgeInsets.only(top: 3),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 5,
                                      ),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFF131923),
                                        borderRadius: BorderRadius.circular(8),
                                        border: Border.all(
                                          color: NewChatColors.outline,
                                        ),
                                      ),
                                      child: Row(
                                        children: [
                                          Stack(
                                            clipBehavior: Clip.none,
                                            children: [
                                              Container(
                                                width: 26,
                                                height: 26,
                                                decoration: BoxDecoration(
                                                  color: const Color(
                                                    0xFF2D3547,
                                                  ),
                                                  borderRadius:
                                                      BorderRadius.circular(9),
                                                ),
                                                clipBehavior: Clip.antiAlias,
                                                alignment: Alignment.center,
                                                child: AvatarImage(
                                                  source: widget
                                                      .resolveAvatarUrl(
                                                        member.avatarUrl,
                                                      ),
                                                  fallbackInitial:
                                                      member.name.isNotEmpty
                                                      ? member.name[0]
                                                            .toUpperCase()
                                                      : '?',
                                                  size: 26,
                                                  animate: true,
                                                ),
                                              ),
                                              if (member.isOwner)
                                                Positioned(
                                                  left: -4,
                                                  top: -7,
                                                  child: Transform.rotate(
                                                    angle: -0.42,
                                                    alignment:
                                                        Alignment.bottomRight,
                                                    child: Text(
                                                      '👑',
                                                      style:
                                                          yappaEmojiTextStyle(
                                                            10,
                                                            height: 1,
                                                          ),
                                                    ),
                                                  ),
                                                ),
                                            ],
                                          ),
                                          const SizedBox(width: 10),
                                          Expanded(
                                            child: Text(
                                              member.name,
                                              style: const TextStyle(
                                                fontWeight: FontWeight.w700,
                                              ),
                                            ),
                                          ),
                                          if (canAdjustVolume &&
                                              (memberVolume - 1.0).abs() >=
                                                  0.001)
                                            Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 8,
                                                    vertical: 4,
                                                  ),
                                              decoration: BoxDecoration(
                                                color: const Color(0xFF18202E),
                                                borderRadius:
                                                    BorderRadius.circular(999),
                                                border: Border.all(
                                                  color: NewChatColors.outline,
                                                ),
                                              ),
                                              child: Text(
                                                '${(memberVolume * 100).round()}%',
                                                style: TextStyle(
                                                  color:
                                                      NewChatColors.textMuted,
                                                  fontSize: 11,
                                                  fontWeight: FontWeight.w700,
                                                ),
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// What the per-channel enhanced encryption switch adds, in the words shown
/// beside it.
String enhancedEncryptionSummary(ChannelType type) => switch (type) {
  ChannelType.voice =>
    'The call switches to a new key every time someone joins, so nobody can '
        'decode what was said before they arrived. Side chat history is '
        'never copied to another device. Joining can cause a split-second '
        'audio blip.',
  ChannelType.text =>
    'Messages are never copied to another device, so a new or stolen '
        'sign-in starts with an empty channel. Your own new devices start '
        'empty too.',
};

class _EnhancedEncryptionBadge extends StatelessWidget {
  const _EnhancedEncryptionBadge();

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: 'Enhanced encryption',
      child: Icon(Icons.shield_rounded, size: 14, color: NewChatColors.success),
    );
  }
}

class _ChannelGlyphPreview extends StatelessWidget {
  final ChatChannel channel;
  final String? glyph;
  final bool selected;

  const _ChannelGlyphPreview({
    required this.channel,
    required this.glyph,
    required this.selected,
  });

  @override
  Widget build(BuildContext context) {
    final iconColor = selected ? Colors.white : NewChatColors.textMuted;
    final parsed = _parseChannelGlyph(glyph);

    if (parsed is _EmojiGlyph) {
      return SizedBox(
        width: 18,
        height: 18,
        child: Center(
          child: Text(parsed.emoji, style: yappaEmojiTextStyle(16, height: 1)),
        ),
      );
    }

    if (parsed is _IconGlyph) {
      return Icon(parsed.icon, size: 18, color: iconColor);
    }

    final fallbackIcon = channel.type == ChannelType.text
        ? Icons.notes_rounded
        : Icons.graphic_eq_rounded;
    return Icon(fallbackIcon, size: 18, color: iconColor);
  }
}

class _ChoiceChipButton extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _ChoiceChipButton({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: selected ? const Color(0xFF23151B) : const Color(0xFF18202E),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: selected
                  ? NewChatColors.accentGlow
                  : NewChatColors.outline,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: selected ? Colors.white : NewChatColors.textMuted,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ),
    );
  }
}

class _GlyphGridButton extends StatelessWidget {
  final bool selected;
  final VoidCallback onTap;
  final Widget child;

  const _GlyphGridButton({
    required this.selected,
    required this.onTap,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          decoration: BoxDecoration(
            color: selected ? const Color(0xFF23151B) : const Color(0xFF18202E),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected
                  ? NewChatColors.accentGlow
                  : NewChatColors.outline,
            ),
          ),
          child: child,
        ),
      ),
    );
  }
}

class _ChannelNotificationSettings {
  final bool mentions;
  final bool everyone;

  const _ChannelNotificationSettings({
    this.mentions = true,
    this.everyone = true,
  });

  _ChannelNotificationSettings copyWith({bool? mentions, bool? everyone}) {
    return _ChannelNotificationSettings(
      mentions: mentions ?? this.mentions,
      everyone: everyone ?? this.everyone,
    );
  }
}

enum _BlankAreaAction { createChannel, createCategory }

enum _CategoryAction { createChannel, edit, delete, createCategory }

enum _ChannelAction { mute, notifications, edit, duplicate, move, delete }

enum _GlyphTab { icons, emojis }

abstract class _ParsedGlyph {
  const _ParsedGlyph();
}

class _IconGlyph extends _ParsedGlyph {
  final IconData icon;
  const _IconGlyph(this.icon);
}

class _EmojiGlyph extends _ParsedGlyph {
  final String emoji;
  const _EmojiGlyph(this.emoji);
}

class _IconOption {
  final String keyName;
  final IconData icon;

  const _IconOption(this.keyName, this.icon);

  /// The words an icon is found by: its name without the style suffix,
  /// plus a few everyday synonyms.
  String get searchWords {
    final base = keyName.replaceAll('_rounded', '').replaceAll('_', ' ');
    return '$base ${_iconSynonyms[keyName] ?? ''}'.toLowerCase();
  }
}

_ParsedGlyph? _parseChannelGlyph(String? value) {
  if (value == null || value.isEmpty) {
    return null;
  }

  if (value.startsWith('emoji:')) {
    return _EmojiGlyph(value.substring(6));
  }

  if (value.startsWith('icon:')) {
    final key = value.substring(5);
    final icon = _iconLookup[key];
    if (icon != null) {
      return _IconGlyph(icon);
    }
  }

  return null;
}

const List<_IconOption> _textIconOptions = [
  _IconOption('notes_rounded', Icons.notes_rounded),
  _IconOption('tag_rounded', Icons.tag_rounded),
  _IconOption('alternate_email_rounded', Icons.alternate_email_rounded),
  _IconOption('forum_rounded', Icons.forum_rounded),
  _IconOption('article_rounded', Icons.article_rounded),
  _IconOption('announcement_rounded', Icons.campaign_rounded),
  _IconOption('terminal_rounded', Icons.terminal_rounded),
  _IconOption('code_rounded', Icons.code_rounded),
  _IconOption('palette_rounded', Icons.palette_rounded),
  _IconOption('sports_esports_rounded', Icons.sports_esports_rounded),
  _IconOption('image_rounded', Icons.image_rounded),
  _IconOption('movie_rounded', Icons.movie_rounded),
  _IconOption('music_note_rounded', Icons.music_note_rounded),
  _IconOption('camera_alt_rounded', Icons.camera_alt_rounded),
  _IconOption('rocket_launch_rounded', Icons.rocket_launch_rounded),
  _IconOption('bug_report_rounded', Icons.bug_report_rounded),
  _IconOption('shopping_bag_rounded', Icons.shopping_bag_rounded),
  _IconOption('school_rounded', Icons.school_rounded),
  _IconOption('event_rounded', Icons.event_rounded),
  _IconOption('shield_rounded', Icons.shield_rounded),
  _IconOption('inventory_2_rounded', Icons.inventory_2_rounded),
  _IconOption('lightbulb_rounded', Icons.lightbulb_rounded),
  _IconOption('place_rounded', Icons.place_rounded),
  _IconOption('build_rounded', Icons.build_rounded),
  _IconOption('auto_awesome_rounded', Icons.auto_awesome_rounded),
  _IconOption('favorite_rounded', Icons.favorite_rounded),
  _IconOption('star_rounded', Icons.star_rounded),
  _IconOption('explore_rounded', Icons.explore_rounded),
  _IconOption('flag_rounded', Icons.flag_rounded),
  _IconOption('description_rounded', Icons.description_rounded),
];

const List<_IconOption> _voiceIconOptions = [
  _IconOption('graphic_eq_rounded', Icons.graphic_eq_rounded),
  _IconOption('headset_mic_rounded', Icons.headset_mic_rounded),
  _IconOption('mic_rounded', Icons.mic_rounded),
  _IconOption('record_voice_over_rounded', Icons.record_voice_over_rounded),
  _IconOption('podcasts_rounded', Icons.podcasts_rounded),
  _IconOption('campaign_rounded', Icons.campaign_rounded),
  _IconOption('theaters_rounded', Icons.theaters_rounded),
  _IconOption('sports_esports_rounded', Icons.sports_esports_rounded),
  _IconOption('videocam_rounded', Icons.videocam_rounded),
  _IconOption('live_tv_rounded', Icons.live_tv_rounded),
  _IconOption('music_note_rounded', Icons.music_note_rounded),
  _IconOption('radio_rounded', Icons.radio_rounded),
  _IconOption('groups_rounded', Icons.groups_rounded),
  _IconOption('rocket_launch_rounded', Icons.rocket_launch_rounded),
  _IconOption('auto_awesome_rounded', Icons.auto_awesome_rounded),
];

const Map<String, IconData> _iconLookup = {
  'notes_rounded': Icons.notes_rounded,
  'tag_rounded': Icons.tag_rounded,
  'alternate_email_rounded': Icons.alternate_email_rounded,
  'forum_rounded': Icons.forum_rounded,
  'article_rounded': Icons.article_rounded,
  'announcement_rounded': Icons.campaign_rounded,
  'terminal_rounded': Icons.terminal_rounded,
  'code_rounded': Icons.code_rounded,
  'palette_rounded': Icons.palette_rounded,
  'sports_esports_rounded': Icons.sports_esports_rounded,
  'image_rounded': Icons.image_rounded,
  'movie_rounded': Icons.movie_rounded,
  'music_note_rounded': Icons.music_note_rounded,
  'camera_alt_rounded': Icons.camera_alt_rounded,
  'rocket_launch_rounded': Icons.rocket_launch_rounded,
  'bug_report_rounded': Icons.bug_report_rounded,
  'shopping_bag_rounded': Icons.shopping_bag_rounded,
  'school_rounded': Icons.school_rounded,
  'event_rounded': Icons.event_rounded,
  'shield_rounded': Icons.shield_rounded,
  'inventory_2_rounded': Icons.inventory_2_rounded,
  'lightbulb_rounded': Icons.lightbulb_rounded,
  'place_rounded': Icons.place_rounded,
  'build_rounded': Icons.build_rounded,
  'auto_awesome_rounded': Icons.auto_awesome_rounded,
  'favorite_rounded': Icons.favorite_rounded,
  'star_rounded': Icons.star_rounded,
  'explore_rounded': Icons.explore_rounded,
  'flag_rounded': Icons.flag_rounded,
  'description_rounded': Icons.description_rounded,
  'graphic_eq_rounded': Icons.graphic_eq_rounded,
  'headset_mic_rounded': Icons.headset_mic_rounded,
  'mic_rounded': Icons.mic_rounded,
  'record_voice_over_rounded': Icons.record_voice_over_rounded,
  'podcasts_rounded': Icons.podcasts_rounded,
  'campaign_rounded': Icons.campaign_rounded,
  'theaters_rounded': Icons.theaters_rounded,
  'videocam_rounded': Icons.videocam_rounded,
  'live_tv_rounded': Icons.live_tv_rounded,
  'radio_rounded': Icons.radio_rounded,
  'groups_rounded': Icons.groups_rounded,
};

const Map<String, String> _iconSynonyms = {
  'alternate_email_rounded': 'at mention email',
  'announcement_rounded': 'news announce megaphone',
  'article_rounded': 'post document text',
  'auto_awesome_rounded': 'sparkle magic new stars',
  'bug_report_rounded': 'bug issue report debug',
  'build_rounded': 'tools wrench fix',
  'camera_alt_rounded': 'photo picture screenshot',
  'campaign_rounded': 'news announce megaphone',
  'code_rounded': 'programming dev developer',
  'description_rounded': 'document file docs',
  'event_rounded': 'calendar date schedule',
  'explore_rounded': 'compass discover',
  'favorite_rounded': 'heart love like',
  'flag_rounded': 'report goal',
  'forum_rounded': 'chat talk discussion',
  'graphic_eq_rounded': 'voice audio sound',
  'groups_rounded': 'people team community',
  'headset_mic_rounded': 'voice headphones call',
  'image_rounded': 'photo picture art',
  'lightbulb_rounded': 'idea suggestion',
  'live_tv_rounded': 'stream television watch',
  'mic_rounded': 'voice microphone talk',
  'movie_rounded': 'film video cinema',
  'music_note_rounded': 'song audio',
  'notes_rounded': 'text general',
  'palette_rounded': 'art design paint',
  'place_rounded': 'location map pin',
  'podcasts_rounded': 'podcast audio show',
  'radio_rounded': 'music broadcast',
  'record_voice_over_rounded': 'voice speaking talk',
  'rocket_launch_rounded': 'launch space ship',
  'school_rounded': 'study education learn',
  'shield_rounded': 'security protect mod',
  'shopping_bag_rounded': 'shop store buy trade',
  'sports_esports_rounded': 'game gaming controller',
  'star_rounded': 'favorite featured',
  'tag_rounded': 'hash text channel',
  'terminal_rounded': 'console shell code',
  'theaters_rounded': 'movie film cinema',
  'videocam_rounded': 'video camera stream',
};
