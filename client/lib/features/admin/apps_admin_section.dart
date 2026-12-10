import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../models/channel_layout_model.dart';
import '../../shared/server_app_icons.dart';
import 'server_admin_dialog.dart';
import 'server_app_switches.dart';

/// The Apps page of Server Admin: every app tab with one switch each. An app
/// that is off has no tab in the channel list for anyone.
class AppsAdminSection extends StatefulWidget {
  /// Reads the current switches. Called on every rebuild.
  final List<ServerAppSwitch> Function() switches;

  /// Rebuilds the page when an app's settings change.
  final Listenable changes;

  /// Asks the server for fresh settings when the page opens.
  final Future<void> Function() refresh;

  /// Opens another Server Admin page, for "More settings".
  final ValueChanged<ServerAdminPage>? onOpenPage;

  const AppsAdminSection({
    super.key,
    required this.switches,
    required this.changes,
    required this.refresh,
    this.onOpenPage,
  });

  factory AppsAdminSection.forAppState(
    AppState appState, {
    Key? key,
    ValueChanged<ServerAdminPage>? onOpenPage,
  }) => AppsAdminSection(
    key: key,
    switches: () => serverAppSwitchesFor(appState),
    changes: Listenable.merge([
      appState,
      appState.dj,
      appState.tts,
      appState.agents,
    ]),
    refresh: () => refreshServerAppSwitches(appState),
    onOpenPage: onOpenPage,
  );

  @override
  State<AppsAdminSection> createState() => _AppsAdminSectionState();
}

class _AppsAdminSectionState extends State<AppsAdminSection> {
  bool _loading = true;

  /// The apps being saved, and the state each was asked to take. The switch
  /// shows that state at once and settles when the server answers.
  final _pending = <String, bool>{};
  final _errors = <String, String>{};

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
  }

  Future<void> _refresh() async {
    try {
      await widget.refresh();
    } catch (_) {}
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _set(ServerAppSwitch app, bool value) async {
    if (_pending.containsKey(app.appId)) return;
    setState(() {
      _pending[app.appId] = value;
      _errors.remove(app.appId);
    });
    String? error;
    try {
      await app.setEnabled(value);
    } catch (caught) {
      error = caught.toString().replaceFirst(RegExp(r'^Exception: '), '');
    }
    if (!mounted) return;
    setState(() {
      _pending.remove(app.appId);
      if (error != null) _errors[app.appId] = error;
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.changes,
      builder: (context, _) {
        final apps = widget.switches();
        if (apps.isEmpty) {
          return _loading
              ? const LinearProgressIndicator()
              : Text(
                  'There are no app tabs you can change on this server.',
                  style: TextStyle(
                    color: NewChatColors.textMuted,
                    fontWeight: FontWeight.w700,
                  ),
                );
        }
        return SingleChildScrollView(
          padding: const EdgeInsets.only(bottom: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 0, 4, 14),
                child: Text(
                  'Apps that are on show up as tabs in the channel list. '
                  'Turn one off and its tab disappears for everyone. Nothing '
                  'in it is deleted, so it is all there when you turn it '
                  'back on.',
                  style: TextStyle(color: NewChatColors.textMuted, height: 1.4),
                ),
              ),
              for (final app in apps) ...[
                _AppSwitchRow(
                  key: ValueKey('app-row-${app.appId}'),
                  app: app,
                  value: _pending[app.appId] ?? app.enabled,
                  saving: _pending.containsKey(app.appId),
                  error: _errors[app.appId],
                  onChanged: (value) => unawaited(_set(app, value)),
                  onOpenSettings:
                      app.settingsPage == null || widget.onOpenPage == null
                      ? null
                      : () => widget.onOpenPage!(app.settingsPage!),
                ),
                const SizedBox(height: yappaPanelGap),
              ],
            ],
          ),
        );
      },
    );
  }
}

class _AppSwitchRow extends StatelessWidget {
  final ServerAppSwitch app;
  final bool value;
  final bool saving;
  final String? error;
  final ValueChanged<bool> onChanged;
  final VoidCallback? onOpenSettings;

  const _AppSwitchRow({
    super.key,
    required this.app,
    required this.value,
    required this.saving,
    required this.error,
    required this.onChanged,
    required this.onOpenSettings,
  });

  @override
  Widget build(BuildContext context) {
    final title = ServerAppIds.title(app.appId);
    final state = error != null
        ? error!
        : !value
        ? 'Off'
        : app.hiddenReason ?? 'On';
    final stateColor = error != null
        ? NewChatColors.warning
        : value && app.hiddenReason == null
        ? NewChatColors.accentSoft
        : NewChatColors.textMuted;
    return DecoratedBox(
      decoration: yappaPanelDecoration(),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
        child: Row(
          children: [
            // The icon lights up in the accent when the app is on and fades
            // back when it is off.
            AnimatedContainer(
              duration: YappaMotion.enter,
              curve: YappaMotion.curve,
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: [
                    NewChatColors.accentSoft.withValues(
                      alpha: value ? 0.42 : 0.0,
                    ),
                    NewChatColors.accent.withValues(alpha: value ? 0.16 : 0.0),
                    Colors.white.withValues(alpha: value ? 0.0 : 0.05),
                  ],
                  stops: const [0.0, 0.6, 1.0],
                ),
              ),
              child: AnimatedOpacity(
                duration: YappaMotion.enter,
                curve: YappaMotion.curve,
                opacity: value ? 1 : 0.5,
                child: Icon(serverAppIcon(app.appId), size: 21),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 15,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    app.description,
                    style: TextStyle(
                      color: NewChatColors.textMuted,
                      height: 1.3,
                    ),
                  ),
                  const SizedBox(height: 4),
                  AnimatedSwitcher(
                    duration: YappaMotion.enter,
                    switchInCurve: YappaMotion.curve,
                    layoutBuilder: (current, previous) => Stack(
                      alignment: Alignment.centerLeft,
                      children: [...previous, ?current],
                    ),
                    child: Text(
                      state,
                      key: ValueKey(state),
                      style: TextStyle(
                        color: stateColor,
                        fontWeight: FontWeight.w700,
                        fontSize: 12.5,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (onOpenSettings != null) ...[
              const SizedBox(width: 8),
              TextButton(
                key: ValueKey('app-settings-${app.appId}'),
                onPressed: onOpenSettings,
                style: TextButton.styleFrom(
                  foregroundColor: NewChatColors.textMuted,
                  shape: const StadiumBorder(),
                ),
                child: const Text('More settings'),
              ),
            ],
            const SizedBox(width: 6),
            Switch(
              key: ValueKey('app-switch-${app.appId}'),
              value: value,
              onChanged: saving ? null : onChanged,
            ),
          ],
        ),
      ),
    );
  }
}
