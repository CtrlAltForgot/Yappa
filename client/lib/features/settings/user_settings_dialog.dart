import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../app/yappa_fonts.dart';
import '../../data/api_client.dart';
import '../../models/member_model.dart';
import '../../shared/avatar_image.dart';
import 'settings_shell.dart';
import 'yappa_settings_dialog.dart' show YappaFontTile;

/// The pages of User Settings, in sidebar order.
enum UserSettingsPage {
  profile(
    label: 'Profile',
    hint: 'Name and picture',
    icon: Icons.person_outline_rounded,
  ),
  fonts(
    label: 'Fonts',
    hint: 'Name and message style',
    icon: Icons.text_fields_rounded,
  ),
  identity(
    label: 'Identity',
    hint: 'Your YUID',
    icon: Icons.fingerprint_rounded,
  ),
  devices(
    label: 'Devices',
    hint: 'Where you’re signed in',
    icon: Icons.devices_rounded,
  );

  final String label;
  final String hint;
  final IconData icon;

  const UserSettingsPage({
    required this.label,
    required this.hint,
    required this.icon,
  });
}

UserSettingsPage _lastUserSettingsPage = UserSettingsPage.profile;

Future<void> showUserSettingsDialog({
  required BuildContext context,
  required AppState appState,
  UserSettingsPage? initialPage,
}) async {
  await showDialog<void>(
    context: context,
    builder: (dialogContext) => YappaUserSettings(
      appState: appState,
      initialPage: initialPage ?? _lastUserSettingsPage,
      onClose: () => Navigator.of(dialogContext).pop(),
    ),
  );
}

/// User Settings: the signed-in person's profile on the selected server,
/// their fonts, identity and devices.
class YappaUserSettings extends StatefulWidget {
  final AppState appState;
  final UserSettingsPage initialPage;
  final VoidCallback onClose;

  const YappaUserSettings({
    super.key,
    required this.appState,
    required this.onClose,
    this.initialPage = UserSettingsPage.profile,
  });

  @override
  State<YappaUserSettings> createState() => _YappaUserSettingsState();
}

class _YappaUserSettingsState extends State<YappaUserSettings> {
  late UserSettingsPage _page = widget.initialPage;
  late final TextEditingController _nameController = TextEditingController(
    text: widget.appState.currentDisplayName,
  );
  late Future<List<DeviceSession>> _sessions = widget.appState
      .fetchCurrentDeviceSessions();
  String? _status;
  bool _statusIsError = false;
  bool _busy = false;

  AppState get _app => widget.appState;

  @override
  void initState() {
    super.initState();
    _app.addListener(_onAppChanged);
  }

  @override
  void dispose() {
    _app.removeListener(_onAppChanged);
    _nameController.dispose();
    super.dispose();
  }

  void _onAppChanged() {
    if (mounted) setState(() {});
  }

  void _select(UserSettingsPage page) {
    _lastUserSettingsPage = page;
    setState(() {
      _page = page;
      _status = null;
    });
  }

  Future<void> _run(Future<String?> Function() action, String success) async {
    setState(() {
      _busy = true;
      _status = null;
    });
    String? error;
    try {
      error = await action();
    } catch (e) {
      error = e.toString().replaceFirst('Exception: ', '');
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _status = error ?? success;
      _statusIsError = error != null;
    });
  }

  Future<void> _saveName() => _run(
    () => _app.updateCurrentUserProfile(displayName: _nameController.text),
    'Display name saved.',
  );

  Future<void> _chooseAvatar() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['png', 'jpg', 'jpeg', 'webp', 'gif'],
      withData: true,
    );
    final picked = result?.files.single;
    final bytes =
        picked?.bytes ??
        (picked?.path != null ? await File(picked!.path!).readAsBytes() : null);
    if (bytes == null || bytes.isEmpty || !mounted) return;
    if (bytes.length > 1024 * 1024) {
      setState(() {
        _status = 'Please choose an image under 1 MB.';
        _statusIsError = true;
      });
      return;
    }
    final extension = (picked?.extension ?? 'png').toLowerCase();
    final mime = extension == 'jpg' ? 'jpeg' : extension;
    final dataUri = 'data:image/$mime;base64,${base64Encode(bytes)}';
    await _run(
      () => _app.updateCurrentUserAvatar(avatarSource: dataUri),
      'Profile picture updated.',
    );
  }

  Future<void> _removeAvatar() => _run(
    () => _app.updateCurrentUserAvatar(avatarSource: null),
    'Profile picture removed.',
  );

  Future<void> _setFonts({
    required String? nameFont,
    required String? messageFont,
  }) => _run(
    () => _app.updateCurrentUserFonts(
      nameFont: nameFont,
      messageFont: messageFont,
    ),
    'Fonts saved. Everyone on this server sees them.',
  );

  Future<void> _revoke(DeviceSession session) async {
    await _run(
      () async {
        await _app.revokeDeviceSession(session);
        return null;
      },
      session.current
          ? 'This device was signed out.'
          : '${session.deviceName} was signed out.',
    );
    if (!mounted) return;
    if (session.current && !_statusIsError) {
      widget.onClose();
      return;
    }
    setState(() => _sessions = _app.fetchCurrentDeviceSessions());
  }

  @override
  Widget build(BuildContext context) {
    final serverName = _app.selectedServer.name;
    String describe(UserSettingsPage page) => switch (page) {
      UserSettingsPage.profile =>
        'How you appear to people on $serverName. Each server has its own.',
      UserSettingsPage.fonts =>
        'Pick a font for your name and your messages on $serverName. '
            'Everyone sees them, whatever font they use.',
      UserSettingsPage.identity =>
        'Your YUID proves it’s you. It is the same on every server.',
      UserSettingsPage.devices =>
        'Computers signed in to your account on $serverName.',
    };

    return SettingsShell(
      title: 'User Settings',
      subtitle: serverName,
      icon: Icons.account_circle_outlined,
      pages: [
        for (final page in UserSettingsPage.values)
          SettingsNavEntry(
            id: page.name,
            label: page.label,
            hint: page.hint,
            icon: page.icon,
            description: describe(page),
          ),
      ],
      selectedId: _page.name,
      onSelect: (id) => _select(UserSettingsPage.values.byName(id)),
      onClose: widget.onClose,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: switch (_page) {
              UserSettingsPage.profile => _buildProfile(),
              UserSettingsPage.fonts => _buildFonts(),
              UserSettingsPage.identity => _buildIdentity(),
              UserSettingsPage.devices => _buildDevices(),
            },
          ),
          if (_status != null) ...[
            const SizedBox(height: 12),
            _StatusBanner(
              key: const ValueKey('user-settings-status'),
              text: _status!,
              error: _statusIsError,
            ),
          ],
        ],
      ),
    );
  }

  Member? get _me => _app.currentUserMemberForSelectedServer;

  Widget _buildProfile() {
    final me = _me;
    final name = me?.name ?? _app.currentDisplayName;
    final initial = (name.isNotEmpty ? name.characters.first : '?')
        .toUpperCase();

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 250,
          child: SettingsCard(
            title: 'Profile picture',
            child: Column(
              children: [
                Container(
                  width: 156,
                  height: 156,
                  decoration: BoxDecoration(
                    color: NewChatColors.panelAlt,
                    borderRadius: BorderRadius.circular(32),
                  ),
                  clipBehavior: Clip.antiAlias,
                  alignment: Alignment.center,
                  child: AvatarImage(
                    source: me?.avatarUrl,
                    fallbackInitial: initial,
                    size: 156,
                    animate: true,
                  ),
                ),
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    key: const ValueKey('choose-avatar'),
                    onPressed: _busy ? null : _chooseAvatar,
                    icon: const Icon(Icons.upload_rounded, size: 18),
                    label: const Text('Choose picture'),
                  ),
                ),
                const SizedBox(height: 6),
                SizedBox(
                  width: double.infinity,
                  child: TextButton.icon(
                    onPressed: _busy || me?.avatarUrl == null
                        ? null
                        : _removeAvatar,
                    icon: const Icon(Icons.delete_outline_rounded, size: 18),
                    label: const Text('Remove'),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'PNG, JPG, WebP or GIF under 1 MB.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: NewChatColors.textMuted,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 16),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SettingsCard(
                title: 'Display name',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: TextField(
                            key: const ValueKey('display-name-field'),
                            controller: _nameController,
                            maxLength: _app.selectedServer.displayNameMaxLength,
                            onChanged: (_) => setState(() {}),
                            onSubmitted: (_) => _busy ? null : _saveName(),
                            decoration: const InputDecoration(
                              hintText: 'Enter a display name',
                              counterText: '',
                              isDense: true,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        FilledButton(
                          key: const ValueKey('save-display-name'),
                          onPressed:
                              _busy ||
                                  _nameController.text.trim() ==
                                      (me?.name ?? '').trim()
                              ? null
                              : _saveName,
                          child: const Text('Save'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Signed in as @${_app.currentUsername}. Names on this '
                      'server are ${_app.selectedServer.displayNameLengthLabel}.',
                      style: TextStyle(
                        color: NewChatColors.textMuted,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              SettingsCard(
                title: 'How others see you',
                child: ProfileMessagePreview(
                  name: _nameController.text.trim().isEmpty
                      ? name
                      : _nameController.text.trim(),
                  avatarUrl: me?.avatarUrl,
                  nameFont: me?.nameFont,
                  messageFont: me?.messageFont,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildFonts() {
    final me = _me;
    final nameFont = YappaFonts.byId(me?.nameFont)?.id;
    final messageFont = YappaFonts.byId(me?.messageFont)?.id;

    Widget grid({
      required String keyPrefix,
      required String? selected,
      required ValueChanged<String?> onPick,
    }) {
      return GridView.count(
        key: ValueKey('$keyPrefix-grid'),
        crossAxisCount: 2,
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        mainAxisSpacing: 6,
        crossAxisSpacing: 6,
        childAspectRatio: 4.4,
        children: [
          YappaFontTile(
            key: ValueKey('$keyPrefix-default'),
            label: 'Default',
            family: null,
            selected: selected == null,
            onTap: _busy ? () {} : () => onPick(null),
          ),
          for (final font in YappaFonts.all)
            YappaFontTile(
              key: ValueKey('$keyPrefix-${font.id}'),
              label: font.label,
              family: font.family,
              selected: selected == font.id,
              onTap: _busy ? () {} : () => onPick(font.id),
            ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: SettingsCard(
                title: 'Name font',
                child: grid(
                  keyPrefix: 'name-font',
                  selected: nameFont,
                  onPick: (id) =>
                      _setFonts(nameFont: id, messageFont: messageFont),
                ),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: SettingsCard(
                title: 'Message font',
                child: grid(
                  keyPrefix: 'message-font',
                  selected: messageFont,
                  onPick: (id) =>
                      _setFonts(nameFont: nameFont, messageFont: id),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: NewChatColors.surface,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: NewChatColors.outline),
          ),
          child: ProfileMessagePreview(
            name: me?.name ?? _app.currentDisplayName,
            avatarUrl: me?.avatarUrl,
            nameFont: nameFont,
            messageFont: messageFont,
          ),
        ),
      ],
    );
  }

  Widget _buildIdentity() {
    final yuid = _app.currentYuid;
    return ListView(
      children: [
        SettingsCard(
          title: 'Your YUID',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: NewChatColors.panelAlt,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: NewChatColors.outline),
                ),
                child: SelectableText(
                  yuid,
                  key: const ValueKey('yuid-text'),
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    height: 1.4,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: yuid));
                  setState(() {
                    _status = 'YUID copied.';
                    _statusIsError = false;
                  });
                },
                icon: const Icon(Icons.copy_rounded, size: 16),
                label: const Text('Copy YUID'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        SettingsCard(
          title: 'What it’s for',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final line in const [
                'Servers use your YUID to recognize you, even if you change '
                    'your name.',
                'Share it when someone needs to be sure they’re talking to '
                    'you. It is not a password.',
                'Your display name, picture and fonts are set separately on '
                    'each server.',
              ])
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Icon(
                          Icons.check_circle_outline_rounded,
                          size: 16,
                          color: NewChatColors.accentGlow,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          line,
                          style: TextStyle(
                            color: NewChatColors.textMuted,
                            height: 1.4,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildDevices() {
    return FutureBuilder<List<DeviceSession>>(
      future: _sessions,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) {
          return Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Couldn’t load your devices.',
                  style: TextStyle(color: NewChatColors.textMuted),
                ),
                const SizedBox(height: 10),
                OutlinedButton(
                  onPressed: () => setState(
                    () => _sessions = _app.fetchCurrentDeviceSessions(),
                  ),
                  child: const Text('Try again'),
                ),
              ],
            ),
          );
        }
        final sessions = [...?snapshot.data]
          ..sort((a, b) => a.current == b.current ? 0 : (a.current ? -1 : 1));
        if (sessions.isEmpty) {
          return Center(
            child: Text(
              'No signed-in devices.',
              style: TextStyle(color: NewChatColors.textMuted),
            ),
          );
        }
        return ListView.separated(
          itemCount: sessions.length,
          separatorBuilder: (_, _) => const SizedBox(height: 10),
          itemBuilder: (context, index) {
            final session = sessions[index];
            return Material(
              color: NewChatColors.surface,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
                side: BorderSide(
                  color: session.current
                      ? NewChatColors.accentGlow
                      : NewChatColors.outline,
                ),
              ),
              child: ListTile(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 4,
                ),
                leading: Icon(
                  session.current
                      ? Icons.laptop_chromebook_rounded
                      : Icons.desktop_windows_rounded,
                  color: session.current
                      ? NewChatColors.accentGlow
                      : NewChatColors.textMuted,
                ),
                title: Text(
                  session.current
                      ? '${session.deviceName} · this device'
                      : session.deviceName,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                subtitle: Text(
                  _sessionDescription(session),
                  style: TextStyle(
                    color: NewChatColors.textMuted,
                    fontSize: 12,
                  ),
                ),
                trailing: OutlinedButton(
                  onPressed: _busy ? null : () => _revoke(session),
                  child: const Text('Sign out'),
                ),
              ),
            );
          },
        );
      },
    );
  }
}

/// A chat message as other people see it, with the person's own fonts.
class ProfileMessagePreview extends StatelessWidget {
  final String name;
  final String? avatarUrl;
  final String? nameFont;
  final String? messageFont;

  const ProfileMessagePreview({
    super.key,
    required this.name,
    required this.avatarUrl,
    required this.nameFont,
    required this.messageFont,
  });

  @override
  Widget build(BuildContext context) {
    final initial = (name.isNotEmpty ? name.characters.first : '?')
        .toUpperCase();
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: NewChatColors.panelAlt,
            borderRadius: BorderRadius.circular(13),
          ),
          clipBehavior: Clip.antiAlias,
          alignment: Alignment.center,
          child: AvatarImage(
            source: avatarUrl,
            fallbackInitial: initial,
            size: 40,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Flexible(
                    child: Text(
                      name,
                      key: const ValueKey('preview-name'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: YappaFonts.familyFor(nameFont),
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    'Today at 9:41',
                    style: TextStyle(
                      color: NewChatColors.textMuted,
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 3),
              Text(
                'Hey everyone! This is how my messages look.',
                key: const ValueKey('preview-message'),
                style: TextStyle(
                  fontFamily: YappaFonts.familyFor(messageFont),
                  height: 1.4,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _StatusBanner extends StatelessWidget {
  final String text;
  final bool error;

  const _StatusBanner({super.key, required this.text, required this.error});

  @override
  Widget build(BuildContext context) {
    final color = error ? const Color(0xFFFFB4BF) : NewChatColors.success;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Row(
        children: [
          Icon(
            error ? Icons.error_outline_rounded : Icons.check_circle_rounded,
            size: 18,
            color: color,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: TextStyle(color: color, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }
}

String _sessionDescription(DeviceSession session) {
  final lastSeen = session.lastSeenAt?.toLocal();
  final expires = session.expiresAt?.toLocal();
  final parts = <String>[];
  if (lastSeen != null) parts.add('Last active ${_shortDate(lastSeen)}');
  if (expires != null) parts.add('Signs out ${_shortDate(expires)}');
  return parts.isEmpty ? 'No details available' : parts.join(' · ');
}

String _shortDate(DateTime value) {
  String two(int number) => number.toString().padLeft(2, '0');
  return '${value.year}-${two(value.month)}-${two(value.day)} '
      '${two(value.hour)}:${two(value.minute)}';
}
