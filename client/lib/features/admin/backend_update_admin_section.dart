import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../data/api_client.dart';
import '../../models/backend_update_model.dart';

/// The one-time command that installs the host updater on a Compose
/// deployment such as the project's Unraid server.
const String backendUpdaterInstallCommand =
    'curl -fsSL https://raw.githubusercontent.com/CtrlAltForgot/Yappa/main/'
    'server/backend-updater.sh | bash -s -- install';

/// Server Admin > Server Updates: shows the backend release the server runs
/// and the newest one, updates it with one click, and turns automatic
/// updates on or off. The server restarts during an update, so this keeps
/// polling through the outage and reports the result once it is back.
class BackendUpdateAdminSection extends StatefulWidget {
  final AppState appState;

  const BackendUpdateAdminSection({super.key, required this.appState});

  @override
  State<BackendUpdateAdminSection> createState() =>
      _BackendUpdateAdminSectionState();
}

class _BackendUpdateAdminSectionState extends State<BackendUpdateAdminSection> {
  static const _pollInterval = Duration(seconds: 3);
  static const _restartGiveUp = Duration(minutes: 30);

  BackendUpdateStatus? _status;
  bool _loading = true;
  bool _working = false;
  bool _checking = false;
  String? _error;

  /// Set after this client asked for an update, until the server reports a
  /// result again; while set, failed requests mean "restarting".
  DateTime? _watchingSince;
  bool _unreachable = false;
  Timer? _pollTimer;

  @override
  void initState() {
    super.initState();
    unawaited(_load(refresh: false));
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }

  static const _unreachableMessage =
      'Yappa can\'t reach this server right now. If it is updating, it '
      'restarts and is offline for a few minutes; this page keeps checking '
      'and updates by itself when the server is back.';

  /// True for network failures (refused, reset, timed out, TLS), as opposed
  /// to an answer from the server.
  static bool _isUnreachable(Object error) {
    if (error is ApiException) return false;
    final text = error.toString();
    return text.contains('SocketException') ||
        text.contains('ClientException') ||
        text.contains('Connection refused') ||
        text.contains('Connection reset') ||
        text.contains('TimeoutException') ||
        text.contains('HandshakeException') ||
        text.contains('Could not reach');
  }

  /// A plain-language message; raw exception text is never shown.
  String _message(Object error) {
    if (_isUnreachable(error)) return _unreachableMessage;
    if (error is ApiException) return error.message;
    final text = error.toString().replaceFirst(RegExp(r'^Exception: '), '');
    if (text.contains('Exception') || text.length > 240) {
      return 'Something went wrong while talking to the server. Try again '
          'in a moment.';
    }
    return text;
  }

  Future<void> _load({required bool refresh}) async {
    try {
      final status = await widget.appState.fetchSelectedBackendUpdate(
        refresh: refresh,
      );
      if (!mounted) return;
      setState(() {
        _status = status;
        _unreachable = false;
        _error = null;
        if (_watchingSince != null && !status.busy) {
          _watchingSince = null;
        }
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        if (_isUnreachable(error)) {
          // Expected while the backend restarts, whether this client started
          // the update or not: keep checking until it answers again.
          _unreachable = true;
          _error = null;
          _watchingSince ??= DateTime.now();
          if (DateTime.now().difference(_watchingSince!) > _restartGiveUp) {
            _watchingSince = null;
            _error =
                'The server has not come back after 30 minutes. It needs a '
                'look on the server itself; see the deployment guide.';
          }
        } else {
          _error = _message(error);
        }
      });
    } finally {
      if (mounted) {
        setState(() => _loading = false);
        _schedulePoll();
      }
    }
  }

  void _schedulePoll() {
    _pollTimer?.cancel();
    final busy = _status?.busy == true || _watchingSince != null;
    if (!busy) return;
    _pollTimer = Timer(_pollInterval, () => unawaited(_load(refresh: false)));
  }

  Future<void> _checkNow() async {
    if (_checking) return;
    setState(() => _checking = true);
    await _load(refresh: true);
    if (mounted) setState(() => _checking = false);
  }

  Future<void> _startUpdate(BackendRelease latest) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Update the server to ${latest.label}?'),
        content: const Text(
          'The server is offline for a minute or two while it restarts, and '
          'everyone in a call is disconnected. Its data is backed up first, '
          'and the previous version comes back automatically if the new one '
          'does not start.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Update now'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _working = true;
      _error = null;
    });
    try {
      final status = await widget.appState.requestSelectedBackendUpdate();
      if (!mounted) return;
      setState(() {
        _status = status;
        _watchingSince = DateTime.now();
      });
      _schedulePoll();
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = _message(error));
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _setAutoUpdate(bool enabled) async {
    setState(() {
      _working = true;
      _error = null;
    });
    try {
      final status = await widget.appState.setSelectedBackendAutoUpdate(
        enabled,
      );
      if (!mounted) return;
      setState(() => _status = status);
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = _message(error));
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  String _date(DateTime? value) {
    if (value == null) return '';
    final local = value.toLocal();
    String two(int number) => number.toString().padLeft(2, '0');
    return '${local.year}-${two(local.month)}-${two(local.day)} '
        '${two(local.hour)}:${two(local.minute)}';
  }

  Widget _card({required String title, required Widget child}) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: NewChatColors.surface,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: NewChatColors.outline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.w800,
              color: Colors.white,
            ),
          ),
          const SizedBox(height: 14),
          child,
        ],
      ),
    );
  }

  Widget _row(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 120,
            child: Text(
              label,
              style: TextStyle(
                color: NewChatColors.textMuted,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }

  Widget _notice(Color color, IconData icon, String text) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: color, size: 20),
          const SizedBox(width: 10),
          Expanded(child: Text(text)),
        ],
      ),
    );
  }

  Widget _setupCard(BackendUpdateStatus status) {
    final lastSeen = status.helperLastSeenAt;
    return _card(
      title: status.helperInstalled
          ? 'The server updater is not responding'
          : 'One-time setup on the server',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            status.helperInstalled
                ? 'The updater on the server last checked in '
                      '${lastSeen == null ? 'a while ago' : 'at ${_date(lastSeen)}'}. '
                      'Make sure the server is on and its scheduled task is '
                      'still installed, or run the setup command again.'
                : 'Updating from here needs a small helper on the server that '
                      'does the actual update. The server itself is never given '
                      'access to the host. Run this once as root on the '
                      'server (on Unraid, in the web terminal):',
            style: TextStyle(color: NewChatColors.textMuted),
          ),
          const SizedBox(height: 12),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: NewChatColors.panel,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: NewChatColors.outline),
            ),
            child: Row(
              children: [
                const Expanded(
                  child: SelectableText(
                    backendUpdaterInstallCommand,
                    style: TextStyle(fontFamily: 'monospace', fontSize: 12),
                  ),
                ),
                IconButton(
                  tooltip: 'Copy',
                  icon: const Icon(Icons.copy_rounded, size: 18),
                  onPressed: () => Clipboard.setData(
                    const ClipboardData(text: backendUpdaterInstallCommand),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _progressView(BackendUpdateStatus status) {
    final progress = status.progress;
    if (_unreachable && _watchingSince != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const LinearProgressIndicator(),
          const SizedBox(height: 10),
          _notice(
            NewChatColors.warning,
            Icons.cloud_off_rounded,
            _unreachableMessage,
          ),
        ],
      );
    }
    if (status.busy) {
      final phase = status.requestPending
          ? 'Waiting for the server updater to start (up to a minute).'
          : (progress?.phase ?? 'Updating.');
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const LinearProgressIndicator(),
          const SizedBox(height: 10),
          Text(phase, style: TextStyle(color: NewChatColors.textMuted)),
        ],
      );
    }
    if (progress == null) return const SizedBox.shrink();
    final finished = progress.finishedAt == null
        ? ''
        : ' (${_date(progress.finishedAt)})';
    final how = progress.automatic ? 'Automatic update' : 'Update';
    switch (progress.state) {
      case BackendUpdateProgressState.succeeded:
        return _notice(
          NewChatColors.success,
          Icons.check_circle_outline_rounded,
          '$how to ${progress.targetTag ?? 'the newest release'} finished$finished.',
        );
      case BackendUpdateProgressState.rolledBack:
        return _notice(
          NewChatColors.warning,
          Icons.history_rounded,
          '$how to ${progress.targetTag ?? 'the newest release'} did not '
          'work, so the previous version was put back$finished. '
          '${progress.error ?? ''}',
        );
      case BackendUpdateProgressState.failed:
        return _notice(
          const Color(0xFFFF6B81),
          Icons.error_outline_rounded,
          '$how failed$finished. ${progress.error ?? ''}',
        );
      case BackendUpdateProgressState.upToDate:
      case BackendUpdateProgressState.idle:
      case BackendUpdateProgressState.updating:
        return const SizedBox.shrink();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    final status = _status;
    final error = _error;
    if (status == null) {
      return SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _card(
              title: 'Server version',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_unreachable) ...[
                    const LinearProgressIndicator(),
                    const SizedBox(height: 12),
                    _notice(
                      NewChatColors.warning,
                      Icons.cloud_off_rounded,
                      _unreachableMessage,
                    ),
                  ] else
                    _notice(
                      const Color(0xFFFF6B81),
                      Icons.error_outline_rounded,
                      error ?? 'Update information is not available.',
                    ),
                  const SizedBox(height: 14),
                  OutlinedButton(
                    onPressed: _checking ? null : () => unawaited(_checkNow()),
                    child: Text(_checking ? 'Checking…' : 'Try again'),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    final installed = status.installed;
    final latest = status.latest;
    final canUpdate =
        status.helperConnected &&
        latest != null &&
        status.updateAvailable &&
        !status.busy &&
        _watchingSince == null &&
        !_working;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (error != null) ...[
            _notice(
              const Color(0xFFFF6B81),
              Icons.error_outline_rounded,
              error,
            ),
            const SizedBox(height: 16),
          ],
          _card(
            title: 'Server version',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _row(
                  'Running',
                  installed == null
                      ? 'Unknown (not yet updated from Yappa)'
                      : '${installed.label}'
                            '${installed.installedAt == null ? '' : ', installed ${_date(installed.installedAt)}'}',
                ),
                _row(
                  'Newest',
                  latest == null
                      ? (status.latestError ?? 'No published release found')
                      : '${latest.label}'
                            '${latest.publishedAt == null ? '' : ', published ${_date(latest.publishedAt)}'}',
                ),
                const SizedBox(height: 8),
                _progressView(status),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    FilledButton.icon(
                      key: const ValueKey('backend-update-now'),
                      onPressed: canUpdate
                          ? () => unawaited(_startUpdate(latest))
                          : null,
                      icon: const Icon(Icons.system_update_alt_rounded),
                      label: Text(
                        latest != null && status.updateAvailable
                            ? 'Update to ${latest.label}'
                            : 'Up to date',
                      ),
                    ),
                    OutlinedButton(
                      onPressed: _checking || status.busy
                          ? null
                          : () => unawaited(_checkNow()),
                      child: Text(_checking ? 'Checking…' : 'Check now'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (!status.helperConnected) ...[
            const SizedBox(height: 16),
            _setupCard(status),
          ],
          const SizedBox(height: 16),
          _card(
            title: 'Automatic updates',
            child: Row(
              children: [
                Switch(
                  key: const ValueKey('backend-auto-update'),
                  value: status.autoUpdate,
                  onChanged: _working
                      ? null
                      : (value) => unawaited(_setAutoUpdate(value)),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'Install new Yappa server releases by itself, within an '
                    'hour of them being published. A release that fails is '
                    'rolled back and not retried automatically.',
                    style: TextStyle(color: NewChatColors.textMuted),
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
