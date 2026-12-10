import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../app/yappa_fonts.dart';
import '../../data/api_client.dart';
import '../../shared/pick_and_adjust_image.dart';
import '../../shared/network_asset_scope.dart';
import '../calendar/calendar_admin_section.dart';
import '../dj/dj_admin_section.dart';
import '../tts/tts_admin_section.dart';
import '../watch/watch_admin_section.dart';
import '../files/file_library_admin_card.dart';
import 'apps_admin_section.dart';
import 'backend_update_admin_section.dart';
import 'bans_admin_section.dart';
import '../settings/settings_shell.dart';
import 'members_admin_section.dart';
import 'roles_admin_section.dart';

/// The pages of Server Admin, in sidebar order.
///
/// To add a page: add a value here with its sidebar group, then return its
/// widget from `_ServerAdminDialogState._buildPage`.
enum ServerAdminPage {
  branding(
    group: 'Server',
    label: 'Branding',
    hint: 'Name, icon and banner',
    icon: Icons.style_rounded,
    description: 'Change the server name, description, color, icon and banner.',
  ),
  storage(
    group: 'Server',
    label: 'Storage',
    hint: 'Disk space and file rules',
    icon: Icons.storage_rounded,
    description:
        'See how much space the server has, how long chat files are kept, and set up shared files.',
  ),
  updates(
    group: 'Server',
    label: 'Server Updates',
    hint: 'Version and auto updates',
    icon: Icons.system_update_alt_rounded,
    description:
        'Update this server to the newest Yappa release, by hand or automatically.',
  ),
  members(
    group: 'People',
    label: 'Members',
    hint: 'Display name rules',
    icon: Icons.groups_2_outlined,
    description: 'Member rules, such as how short display names can be.',
  ),
  roles(
    group: 'People',
    label: 'Roles',
    hint: 'Admins and permissions',
    icon: Icons.shield_outlined,
    description: 'See everyone\'s role and choose who is an admin.',
  ),
  bans(
    group: 'People',
    label: 'Bans',
    hint: 'Banned accounts',
    icon: Icons.block_outlined,
    description: 'See who is banned from this server and lift a ban.',
  ),
  apps(
    group: 'Apps',
    label: 'All apps',
    hint: 'Turn app tabs on or off',
    icon: Icons.apps_rounded,
    description:
        'Choose which apps this server has. Each one that is on gets a tab in the channel list.',
  ),
  calendar(
    group: 'Apps',
    label: 'Calendar',
    hint: 'Time zone and access',
    icon: Icons.calendar_month_rounded,
    description: 'Turn on the server calendar and choose who can use it.',
  ),
  dj(
    group: 'Apps',
    label: 'DJ',
    hint: 'Listening room, Spotify',
    icon: Icons.album_rounded,
    description:
        'Turn on the shared listening room and choose who can queue songs.',
  ),
  watch(
    group: 'Apps',
    label: 'Watch',
    hint: 'YouTube together',
    icon: Icons.live_tv_rounded,
    description:
        'Turn the shared YouTube room on or off and choose who controls it.',
  ),
  tts(
    group: 'Apps',
    label: 'TTS',
    hint: 'Read messages aloud, voices',
    icon: Icons.record_voice_over_rounded,
    description:
        'Read voice chat messages aloud, and choose the voices people can use.',
  );

  final String group;
  final String label;
  final String hint;
  final IconData icon;
  final String description;

  const ServerAdminPage({
    required this.group,
    required this.label,
    required this.hint,
    required this.icon,
    required this.description,
  });
}

/// Remembers the last page so reopening Server Admin returns to it.
ServerAdminPage _lastServerAdminPage = ServerAdminPage.branding;

Future<void> showServerAdminDialog(
  BuildContext context, {
  required AppState appState,
  ServerAdminPage? initialPage,
}) async {
  await showDialog<void>(
    context: context,
    barrierDismissible: true,
    builder: (context) => ServerAdminDialog(
      appState: appState,
      initialPage: initialPage ?? _lastServerAdminPage,
    ),
  );
}

/// The Server Admin frame: the same sidebar and page layout as App Settings.
class ServerAdminPanel extends StatelessWidget {
  final String serverName;
  final ServerAdminPage selected;
  final ValueChanged<ServerAdminPage> onSelect;
  final VoidCallback onClose;
  final Widget Function(ServerAdminPage page) pageBuilder;

  /// Server Updates is for the owner only; admins do not see the page.
  final bool showUpdates;

  const ServerAdminPanel({
    super.key,
    required this.serverName,
    required this.selected,
    required this.onSelect,
    required this.onClose,
    required this.pageBuilder,
    this.showUpdates = true,
  });

  @override
  Widget build(BuildContext context) {
    return SettingsShell(
      title: 'Server Admin',
      subtitle: serverName,
      icon: Icons.admin_panel_settings_outlined,
      pages: [
        for (final page in ServerAdminPage.values)
          if (showUpdates || page != ServerAdminPage.updates)
            SettingsNavEntry(
              id: page.name,
              group: page.group,
              label: page.label,
              hint: page.hint,
              icon: page.icon,
              description: page.description,
            ),
      ],
      selectedId: selected.name,
      onSelect: (id) => onSelect(ServerAdminPage.values.byName(id)),
      onClose: onClose,
      body: pageBuilder(selected),
    );
  }
}

class ServerAdminDialog extends StatefulWidget {
  final AppState appState;
  final ServerAdminPage initialPage;

  const ServerAdminDialog({
    super.key,
    required this.appState,
    this.initialPage = ServerAdminPage.branding,
  });

  @override
  State<ServerAdminDialog> createState() => _ServerAdminDialogState();
}

class _ServerAdminDialogState extends State<ServerAdminDialog> {
  late final TextEditingController _nameController;
  late final TextEditingController _descriptionController;
  late final TextEditingController _accentController;
  late final TextEditingController _iconUrlController;
  late final TextEditingController _bannerUrlController;
  late final TextEditingController _retentionDaysController;

  late ServerAdminPage _selectedPage = widget.initialPage;

  bool _savingBranding = false;
  bool _uploadingIcon = false;
  bool _uploadingBanner = false;

  String? _brandingMessage;

  /// The name font being edited: a `YappaFonts` id, or '' for none.
  String _brandFont = '';
  Future<ServerStorageStatus>? _storageFuture;
  Future<ServerSettings?>? _storageSettingsFuture;
  bool _retentionDraftLoaded = false;
  bool _keepAttachmentsForever = true;
  bool _savingRetention = false;
  String? _retentionMessage;

  @override
  void initState() {
    super.initState();
    final server = widget.appState.selectedServer;
    _nameController = TextEditingController(text: server.name);
    _descriptionController = TextEditingController(text: server.description);
    _accentController = TextEditingController(text: server.accentColor);
    _iconUrlController = TextEditingController(text: server.iconUrl ?? '');
    _bannerUrlController = TextEditingController(text: server.bannerUrl ?? '');
    _brandFont = YappaFonts.byId(server.brandFont)?.id ?? '';
    _retentionDaysController = TextEditingController(text: '30');
  }

  @override
  void dispose() {
    _nameController.dispose();
    _descriptionController.dispose();
    _accentController.dispose();
    _iconUrlController.dispose();
    _bannerUrlController.dispose();
    _retentionDaysController.dispose();
    super.dispose();
  }

  String? _resolvedAssetUrl(String? rawUrl) {
    if (rawUrl == null || rawUrl.trim().isEmpty) {
      return null;
    }

    final trimmed = rawUrl.trim();
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      return trimmed;
    }

    final server = widget.appState.selectedServer;
    if (server.address.isEmpty) {
      return trimmed;
    }

    if (trimmed.startsWith('/')) {
      return '${server.address}$trimmed';
    }

    return '${server.address}/$trimmed';
  }

  Future<void> _saveBranding() async {
    setState(() {
      _savingBranding = true;
      _brandingMessage = null;
    });

    try {
      final saved = await widget.appState.updateSelectedServerProfile(
        name: _nameController.text.trim(),
        description: _descriptionController.text.trim(),
        accentColor: _accentController.text.trim(),
        iconUrl: _iconUrlController.text.trim().isEmpty
            ? null
            : _iconUrlController.text.trim(),
        bannerUrl: _bannerUrlController.text.trim().isEmpty
            ? null
            : _bannerUrlController.text.trim(),
        brandFont: _brandFont.isEmpty ? null : _brandFont,
        setBrandFont: true,
      );

      if (!mounted) return;
      // A server from before name fonts saves the rest and drops the font.
      final fontKept = (saved.brandFont ?? '') == _brandFont;
      setState(() {
        _brandingMessage = fontKept
            ? 'Server branding saved.'
            : 'Saved, but this server needs an update before it can show a '
                  'name font. Update it under Server Updates, then save again.';
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _brandingMessage = error.toString();
      });
    } finally {
      if (mounted) {
        setState(() {
          _savingBranding = false;
        });
      }
    }
  }

  Future<void> _pickAndUploadBrandingAsset(String slot) async {
    setState(() {
      if (slot == 'icon') {
        _uploadingIcon = true;
      } else {
        _uploadingBanner = true;
      }
      _brandingMessage = null;
    });

    Directory? tempDir;
    try {
      final picked = await pickAndAdjustImage(
        context: context,
        aspectRatio: slot == 'icon' ? 1 : 16 / 5,
        title: slot == 'icon' ? 'Crop server icon' : 'Crop server banner',
        maxOutputDimension: slot == 'icon' ? 512 : 1600,
      );

      if (!mounted) return;

      if (picked == null) {
        setState(() {
          _brandingMessage = 'No image selected.';
        });
        return;
      }

      tempDir = await Directory.systemTemp.createTemp('yappa_branding_');
      final uploadFile = File('${tempDir.path}/$slot.${picked.extension}');
      await uploadFile.writeAsBytes(picked.bytes, flush: true);

      final updatedServer = await widget.appState
          .uploadSelectedServerBrandingAsset(slot: slot, file: uploadFile);

      if (!mounted) return;

      _iconUrlController.text = updatedServer.iconUrl ?? '';
      _bannerUrlController.text = updatedServer.bannerUrl ?? '';
      _nameController.text = updatedServer.name;
      _descriptionController.text = updatedServer.description;
      _accentController.text = updatedServer.accentColor;

      setState(() {
        _brandingMessage = slot == 'icon'
            ? 'Server icon uploaded.'
            : 'Server banner uploaded.';
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _brandingMessage = error.toString();
      });
    } finally {
      if (tempDir != null) {
        try {
          await tempDir.delete(recursive: true);
        } catch (_) {}
      }
      if (mounted) {
        setState(() {
          if (slot == 'icon') {
            _uploadingIcon = false;
          } else {
            _uploadingBanner = false;
          }
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final showUpdates =
        widget.appState.selectedServerPermissions.canManageUpdates;
    if (!showUpdates && _selectedPage == ServerAdminPage.updates) {
      _selectedPage = ServerAdminPage.branding;
    }
    return ServerAdminPanel(
      serverName: widget.appState.selectedServer.name,
      showUpdates: showUpdates,
      selected: _selectedPage,
      onSelect: (page) {
        _lastServerAdminPage = page;
        setState(() => _selectedPage = page);
      },
      onClose: () => Navigator.of(context).pop(),
      pageBuilder: _buildPage,
    );
  }

  Widget _buildPage(ServerAdminPage page) {
    return switch (page) {
      ServerAdminPage.branding => _buildBrandingSection(),
      ServerAdminPage.storage => _buildStorageSection(),
      ServerAdminPage.updates => BackendUpdateAdminSection(
        appState: widget.appState,
      ),
      ServerAdminPage.members => MembersAdminSection(appState: widget.appState),
      ServerAdminPage.roles => RolesAdminSection(appState: widget.appState),
      ServerAdminPage.bans => BansAdminSection(appState: widget.appState),
      ServerAdminPage.apps => AppsAdminSection.forAppState(
        widget.appState,
        onOpenPage: (page) => setState(() {
          _selectedPage = page;
          _lastServerAdminPage = page;
        }),
      ),
      ServerAdminPage.calendar => CalendarAdminSection(
        appState: widget.appState,
      ),
      ServerAdminPage.dj => DjAdminSection(appState: widget.appState),
      ServerAdminPage.watch => WatchAdminSection(watch: widget.appState.watch),
      ServerAdminPage.tts => TtsAdminSection.forAppState(widget.appState),
    };
  }

  Widget _buildStorageSection() {
    _storageFuture ??= widget.appState.fetchSelectedServerStorage();
    _storageSettingsFuture ??= widget.appState
        .ensureSelectedServerSettingsLoaded();
    return SingleChildScrollView(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildRetentionCard(),
          const SizedBox(height: 16),
          FileLibraryAdminCard(appState: widget.appState),
          const SizedBox(height: 16),
          FutureBuilder<ServerStorageStatus>(
            future: _storageFuture,
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const Center(child: CircularProgressIndicator());
              }
              if (snapshot.hasError || !snapshot.hasData) {
                return _buildSectionCard(
                  title: 'Storage status unavailable',
                  subtitle:
                      snapshot.error?.toString().replaceFirst(
                        RegExp(r'^Exception: '),
                        '',
                      ) ??
                      'Yappa could not safely inspect this server’s storage.',
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton.icon(
                      onPressed: _refreshStorage,
                      icon: const Icon(Icons.refresh_rounded),
                      label: const Text('Try again'),
                    ),
                  ),
                );
              }
              final storage = snapshot.data!;
              final statusColor = switch (storage.status) {
                'healthy' => const Color(0xFF78D7A5),
                'warning' => const Color(0xFFFFC857),
                _ => const Color(0xFFFF7A7A),
              };
              return Column(
                children: [
                  _buildSectionCard(
                    title: 'Durable chat storage',
                    subtitle:
                        'Yappa reserves emergency disk headroom so messages are '
                        'never accepted and silently discarded later.',
                    child: Column(
                      children: [
                        Row(
                          children: [
                            Icon(
                              storage.acceptsDurableWrites
                                  ? Icons.check_circle_rounded
                                  : Icons.error_rounded,
                              color: statusColor,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                storage.status.toUpperCase(),
                                style: TextStyle(
                                  color: statusColor,
                                  fontWeight: FontWeight.w900,
                                ),
                              ),
                            ),
                            OutlinedButton.icon(
                              onPressed: _refreshStorage,
                              icon: const Icon(Icons.refresh_rounded, size: 18),
                              label: const Text('Refresh'),
                            ),
                          ],
                        ),
                        const SizedBox(height: 18),
                        _storageMetric(
                          'Free on storage volume',
                          _formatBytes(storage.availableBytes),
                        ),
                        _storageMetric(
                          'Critical reserve',
                          _formatBytes(storage.criticalFreeBytes),
                        ),
                        _storageMetric(
                          'Warning threshold',
                          _formatBytes(storage.warningFreeBytes),
                        ),
                        _storageMetric(
                          'Database, WAL, and SHM',
                          _formatBytes(storage.databaseBytes),
                        ),
                        _storageMetric(
                          'Ordinary attachments',
                          _formatBytes(storage.ordinaryAttachmentBytes),
                        ),
                        _storageMetric(
                          'Images within ordinary attachments',
                          _formatBytes(storage.imageAttachmentBytes),
                        ),
                        _storageMetric(
                          'Encrypted attachments',
                          _formatBytes(storage.encryptedAttachmentBytes),
                        ),
                        if (storage.sharedFileBytes != null)
                          _storageMetric(
                            'Shared files',
                            _formatBytes(storage.sharedFileBytes!),
                          ),
                        _storageMetric(
                          'Portable backups',
                          storage.backupMonitoringEnabled
                              ? storage.backupBytes == null
                                    ? 'Backup folder unavailable'
                                    : _formatBytes(storage.backupBytes!)
                              : 'Not connected to backend monitoring',
                        ),
                      ],
                    ),
                  ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildRetentionCard() {
    return FutureBuilder<ServerSettings?>(
      future: _storageSettingsFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return _buildSectionCard(
            title: 'Chat file retention',
            subtitle: 'Loading this server’s attachment policy.',
            child: const LinearProgressIndicator(),
          );
        }
        final settings = snapshot.data;
        if (snapshot.hasError || settings == null) {
          return _buildSectionCard(
            title: 'Chat file retention unavailable',
            subtitle: 'The server’s retention setting could not be loaded.',
            child: Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: _refreshStorageSettings,
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('Try again'),
              ),
            ),
          );
        }
        if (!_retentionDraftLoaded) {
          _keepAttachmentsForever = settings.attachmentRetentionDays == 0;
          _retentionDaysController.text = settings.attachmentRetentionDays == 0
              ? '30'
              : settings.attachmentRetentionDays.toString();
          _retentionDraftLoaded = true;
        }
        return FutureBuilder<ServerStorageStatus>(
          future: _storageFuture,
          builder: (context, storageSnapshot) {
            final backendReady =
                storageSnapshot.connectionState == ConnectionState.done &&
                !(storageSnapshot.error is ApiException &&
                    (storageSnapshot.error as ApiException).code ==
                        'server_update_required');
            return _buildSectionCard(
              title: 'Chat file retention',
              subtitle:
                  'Choose how long this server keeps images and other chat '
                  'attachments. Message deletion still removes its files.',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Keep attachments forever'),
                    subtitle: const Text('Recommended while storage has room.'),
                    value: _keepAttachmentsForever,
                    onChanged: _savingRetention || !backendReady
                        ? null
                        : (value) => setState(() {
                            _keepAttachmentsForever = value;
                            _retentionMessage = null;
                          }),
                  ),
                  if (!_keepAttachmentsForever) ...[
                    const SizedBox(height: 10),
                    TextField(
                      controller: _retentionDaysController,
                      enabled: !_savingRetention && backendReady,
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      decoration: _decoration(
                        'Days to keep future uploads',
                        hint: '30',
                        icon: Icons.calendar_today_rounded,
                      ),
                    ),
                  ],
                  const SizedBox(height: 14),
                  Text(
                    'A time limit applies only to new uploads. Returning to '
                    '“Keep forever” also preserves files that have not expired. '
                    'Already deleted files cannot be restored here.',
                    style: TextStyle(
                      color: NewChatColors.textMuted,
                      fontSize: 12,
                    ),
                  ),
                  if (!backendReady) ...[
                    const SizedBox(height: 10),
                    Text(
                      'Update the server before changing this setting.',
                      style: TextStyle(color: NewChatColors.warning),
                    ),
                  ],
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      FilledButton.icon(
                        onPressed: _savingRetention || !backendReady
                            ? null
                            : () => _saveRetentionSetting(settings),
                        icon: _savingRetention
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.save_rounded),
                        label: const Text('Save retention'),
                      ),
                      const SizedBox(width: 12),
                      Text(
                        settings.attachmentRetentionDays == 0
                            ? 'Current: forever'
                            : 'Current: ${settings.attachmentRetentionDays} days',
                        style: TextStyle(color: NewChatColors.textMuted),
                      ),
                    ],
                  ),
                  if (_retentionMessage != null) ...[
                    const SizedBox(height: 12),
                    Text(_retentionMessage!),
                  ],
                ],
              ),
            );
          },
        );
      },
    );
  }

  void _refreshStorageSettings() {
    setState(() {
      _retentionDraftLoaded = false;
      _storageSettingsFuture = widget.appState.refreshSelectedServerSettings();
    });
  }

  Future<void> _saveRetentionSetting(ServerSettings settings) async {
    final days = _keepAttachmentsForever
        ? 0
        : int.tryParse(_retentionDaysController.text.trim());
    if (days == null ||
        days < 0 ||
        days > 3650 ||
        (!_keepAttachmentsForever && days == 0)) {
      setState(() {
        _retentionMessage = 'Enter a period from 1 to 3650 days.';
      });
      return;
    }
    if (days == settings.attachmentRetentionDays) {
      setState(() {
        _retentionMessage = 'This retention setting is already saved.';
      });
      return;
    }
    if (days > 0) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Set an attachment time limit?'),
          content: Text(
            'New images and other chat files will be removed $days days '
            'after upload. Existing files keep their current expiry.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Set time limit'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }
    setState(() {
      _savingRetention = true;
      _retentionMessage = null;
    });
    try {
      final updated = await widget.appState.updateSelectedServerSettings(
        patch: {'attachmentRetentionDays': days},
      );
      if (!mounted) return;
      setState(() {
        _storageSettingsFuture = Future.value(updated);
        _retentionMessage = days == 0
            ? 'Attachments are set to stay until explicitly deleted.'
            : 'Future uploads will expire after $days days.';
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _retentionMessage = error.toString().replaceFirst(
          RegExp(r'^Exception: '),
          '',
        );
      });
    } finally {
      if (mounted) {
        setState(() => _savingRetention = false);
      }
    }
  }

  void _refreshStorage() {
    setState(() {
      _storageFuture = widget.appState.fetchSelectedServerStorage();
    });
  }

  Widget _storageMetric(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(color: NewChatColors.textMuted),
            ),
          ),
          const SizedBox(width: 16),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }

  String _formatBytes(int bytes) {
    const units = ['B', 'KiB', 'MiB', 'GiB', 'TiB'];
    var value = bytes.toDouble();
    var unit = 0;
    while (value >= 1024 && unit < units.length - 1) {
      value /= 1024;
      unit += 1;
    }
    final precision = unit == 0 || value >= 100 ? 0 : 1;
    return '${value.toStringAsFixed(precision)} ${units[unit]}';
  }

  Widget _buildBrandingSection() {
    final server = widget.appState.selectedServer;
    final currentIconUrl = server.iconUrl ?? _iconUrlController.text;
    final currentBannerUrl = server.bannerUrl ?? _bannerUrlController.text;

    return SingleChildScrollView(
      padding: const EdgeInsets.only(bottom: 8),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= 700;

          final left = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _buildSectionCard(
                title: 'Server branding',
                subtitle:
                    'Change the server name, its font, description, accent color, icon, and banner.',
                child: Column(
                  children: [
                    TextField(
                      controller: _nameController,
                      decoration: _decoration(
                        'Server name',
                        hint: 'Night Wire',
                        icon: Icons.hub_rounded,
                      ),
                    ),
                    const SizedBox(height: 14),
                    TextField(
                      controller: _descriptionController,
                      minLines: 4,
                      maxLines: 6,
                      decoration: _decoration(
                        'Description',
                        hint: 'quiet grid for testing strange ideas',
                        icon: Icons.notes_rounded,
                      ),
                    ),
                    const SizedBox(height: 14),
                    TextField(
                      controller: _accentController,
                      decoration: _decoration(
                        'Accent color',
                        hint: '#7B1424',
                        icon: Icons.palette_outlined,
                      ),
                    ),
                    const SizedBox(height: 18),
                    SizedBox(
                      width: double.infinity,
                      child: _buildBrandFontPicker(),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 18),
              _buildSectionCard(
                title: 'Branding assets',
                subtitle:
                    'Paste image URLs or upload cropped assets directly to your server node.',
                child: Column(
                  children: [
                    TextField(
                      controller: _iconUrlController,
                      decoration: _decoration(
                        'Icon URL',
                        hint: 'https://example.com/icon.png',
                        icon: Icons.image_outlined,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        FilledButton.icon(
                          onPressed: _uploadingIcon
                              ? null
                              : () => _pickAndUploadBrandingAsset('icon'),
                          icon: _uploadingIcon
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.upload_rounded),
                          label: const Text('Choose Icon'),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            'Uploads the cropped icon asset to this server.',
                            style: TextStyle(
                              color: NewChatColors.textMuted,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 18),
                    TextField(
                      controller: _bannerUrlController,
                      decoration: _decoration(
                        'Banner URL',
                        hint: 'https://example.com/banner.png',
                        icon: Icons.photo_rounded,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        FilledButton.icon(
                          onPressed: _uploadingBanner
                              ? null
                              : () => _pickAndUploadBrandingAsset('banner'),
                          icon: _uploadingBanner
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.upload_file_rounded),
                          label: const Text('Choose Banner'),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            'Best for self-hosted banner art and server identity images.',
                            style: TextStyle(
                              color: NewChatColors.textMuted,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              if (_brandingMessage != null) ...[
                const SizedBox(height: 18),
                _buildMessage(_brandingMessage),
              ],
              const SizedBox(height: 18),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton.icon(
                  onPressed: _savingBranding ? null : _saveBranding,
                  icon: _savingBranding
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.save_rounded),
                  label: const Text('Save server branding'),
                ),
              ),
            ],
          );

          final right = Column(
            children: [
              _buildMockServerCardPreview(
                serverName: _nameController.text.trim().isEmpty
                    ? server.name
                    : _nameController.text.trim(),
                description: _descriptionController.text.trim().isEmpty
                    ? 'No description yet.'
                    : _descriptionController.text.trim(),
                iconUrl: currentIconUrl,
                bannerUrl: currentBannerUrl,
              ),
              const SizedBox(height: 18),
              _buildAssetPreviewCard(
                title: 'Current icon preview',
                rawUrl: currentIconUrl,
                height: 180,
                fallbackIcon: Icons.image_rounded,
              ),
              const SizedBox(height: 18),
              _buildAssetPreviewCard(
                title: 'Current banner preview',
                rawUrl: currentBannerUrl,
                height: 180,
                fallbackIcon: Icons.photo_rounded,
              ),
            ],
          );

          if (wide) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(flex: 7, child: left),
                const SizedBox(width: 18),
                Expanded(flex: 5, child: right),
              ],
            );
          }

          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [left, const SizedBox(height: 18), right],
          );
        },
      ),
    );
  }

  /// Pills for the font the server's name is shown in, each drawn in its
  /// own font. Everyone sees the choice; the fonts ship inside Yappa.
  Widget _buildBrandFontPicker() {
    Widget pill(String id, String label) {
      final selected = _brandFont == id;
      return Semantics(
        button: true,
        selected: selected,
        label: '$label name font',
        child: Material(
          color: selected
              ? NewChatColors.accent.withValues(alpha: 0.22)
              : Colors.white.withValues(alpha: 0.045),
          borderRadius: BorderRadius.circular(999),
          child: InkWell(
            key: ValueKey('brand-font-${id.isEmpty ? 'default' : id}'),
            borderRadius: BorderRadius.circular(999),
            onTap: () => setState(() => _brandFont = id),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOutCubic,
              height: 38,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: selected
                      ? NewChatColors.accentGlow.withValues(alpha: 0.7)
                      : Colors.transparent,
                ),
              ),
              child: Center(
                widthFactor: 1,
                child: ExcludeSemantics(
                  child: Text(
                    label,
                    style: YappaFonts.brandStyle(
                      TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        height: 1.1,
                        color: selected
                            ? Colors.white
                            : NewChatColors.textMuted,
                      ),
                      id,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Name font',
          style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
        ),
        const SizedBox(height: 4),
        Text(
          'How the server name looks to everyone here.',
          style: TextStyle(color: NewChatColors.textMuted, fontSize: 12),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            pill('', 'Default'),
            for (final font in YappaFonts.all) pill(font.id, font.label),
          ],
        ),
      ],
    );
  }

  Widget _buildSectionCard({
    required String title,
    required String subtitle,
    required Widget child,
  }) {
    return SizedBox(
      width: double.infinity,
      child: SettingsCard(title: title, subtitle: subtitle, child: child),
    );
  }

  Widget _buildMessage(String? message) {
    if (message == null || message.isEmpty) {
      return const SizedBox.shrink();
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: NewChatColors.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: NewChatColors.outline),
      ),
      child: Text(
        message,
        style: TextStyle(color: NewChatColors.textMuted, fontSize: 12),
      ),
    );
  }

  InputDecoration _decoration(String label, {String? hint, IconData? icon}) {
    return InputDecoration(
      labelText: label,
      hintText: hint,
      prefixIcon: icon == null ? null : Icon(icon),
    );
  }

  Widget _buildAssetPreviewCard({
    required String title,
    required String? rawUrl,
    required double height,
    required IconData fallbackIcon,
  }) {
    final resolvedUrl = _resolvedAssetUrl(rawUrl);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: NewChatColors.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: NewChatColors.outline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14),
          ),
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(18),
            child: Container(
              height: height,
              width: double.infinity,
              color: NewChatColors.panelAlt,
              child: resolvedUrl == null
                  ? Center(
                      child: Icon(
                        fallbackIcon,
                        size: 34,
                        color: NewChatColors.textMuted,
                      ),
                    )
                  : RoutedNetworkImage(
                      resolvedUrl,
                      fit: BoxFit.cover,
                      errorBuilder: (context, error, stackTrace) {
                        return Center(
                          child: Icon(
                            fallbackIcon,
                            size: 34,
                            color: NewChatColors.textMuted,
                          ),
                        );
                      },
                    ),
            ),
          ),
          const SizedBox(height: 10),
          Text(
            resolvedUrl ?? 'No image set yet.',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: NewChatColors.textMuted, fontSize: 11),
          ),
        ],
      ),
    );
  }

  Widget _buildMockServerCardPreview({
    required String serverName,
    required String description,
    required String? iconUrl,
    required String? bannerUrl,
  }) {
    final resolvedBannerUrl = _resolvedAssetUrl(bannerUrl);
    final resolvedIconUrl = _resolvedAssetUrl(iconUrl);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: NewChatColors.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: NewChatColors.outline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Quick preview',
            style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14),
          ),
          const SizedBox(height: 12),
          Container(
            decoration: BoxDecoration(
              color: NewChatColors.panelAlt,
              borderRadius: BorderRadius.circular(22),
              border: Border.all(color: NewChatColors.outline),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  height: 110,
                  width: double.infinity,
                  child: resolvedBannerUrl == null
                      ? DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                NewChatColors.accentGlow.withValues(
                                  alpha: 0.92,
                                ),
                                NewChatColors.accent.withValues(alpha: 0.74),
                              ],
                            ),
                          ),
                        )
                      : RoutedNetworkImage(
                          resolvedBannerUrl,
                          fit: BoxFit.cover,
                          errorBuilder: (context, error, stackTrace) {
                            return DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: [
                                    NewChatColors.accentGlow.withValues(
                                      alpha: 0.92,
                                    ),
                                    NewChatColors.accent.withValues(
                                      alpha: 0.74,
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  child: Transform.translate(
                    offset: const Offset(0, -28),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          width: 72,
                          height: 72,
                          decoration: BoxDecoration(
                            color: NewChatColors.surface,
                            borderRadius: BorderRadius.circular(24),
                            border: Border.all(
                              color: NewChatColors.panel,
                              width: 4,
                            ),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: resolvedIconUrl == null
                              ? Icon(
                                  Icons.image_rounded,
                                  color: NewChatColors.textMuted,
                                  size: 28,
                                )
                              : RoutedNetworkImage(
                                  resolvedIconUrl,
                                  fit: BoxFit.cover,
                                  errorBuilder: (context, error, stackTrace) {
                                    return Icon(
                                      Icons.image_rounded,
                                      color: NewChatColors.textMuted,
                                      size: 28,
                                    );
                                  },
                                ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          serverName,
                          key: const ValueKey('branding-preview-name'),
                          style: YappaFonts.brandStyle(
                            const TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.w800,
                              color: Colors.white,
                            ),
                            _brandFont,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          description,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: NewChatColors.textMuted,
                            height: 1.4,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
