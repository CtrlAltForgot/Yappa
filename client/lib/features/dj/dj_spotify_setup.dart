import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app/theme.dart';
import '../../data/spotify_import.dart';

/// Server Admin > DJ: connect Spotify so people can import whole playlists.
///
/// Spotify has no API for creating developer apps, so the owner makes one in
/// Spotify's dashboard. This walks them through it with the exact values to
/// copy, takes the Client ID, and then signs in with Spotify to prove it
/// works before saving it.
class DjSpotifySetup extends StatefulWidget {
  final String? clientId;
  final bool saving;
  final Future<bool> Function(String? clientId) save;

  /// Replaceable for tests.
  final SpotifyPlaylistImporter? importer;

  const DjSpotifySetup({
    super.key,
    required this.clientId,
    required this.saving,
    required this.save,
    this.importer,
  });

  static final Uri dashboard = Uri.parse(
    'https://developer.spotify.com/dashboard/create',
  );

  @override
  State<DjSpotifySetup> createState() => _DjSpotifySetupState();
}

class _DjSpotifySetupState extends State<DjSpotifySetup> {
  final _idController = TextEditingController();
  bool _wizard = false;
  bool _busy = false;
  String? _message;
  String? _error;

  SpotifyPlaylistImporter get _spotify =>
      widget.importer ?? SpotifyPlaylistImporter.session;

  @override
  void dispose() {
    _idController.dispose();
    super.dispose();
  }

  String _errorText(Object error) =>
      error.toString().replaceFirst(RegExp(r'^Exception: '), '');

  Future<void> _copy(String text, String what) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) setState(() => _message = '$what copied.');
  }

  /// Signs in with the pasted ID, and saves it only if Spotify accepts it.
  Future<void> _connect(String clientId) async {
    setState(() {
      _busy = true;
      _error = null;
      _message = 'Finish signing in to Spotify in your browser…';
    });
    try {
      final name = await _spotify.connect(clientId);
      final saved = widget.clientId == clientId || await widget.save(clientId);
      if (!mounted) return;
      setState(() {
        _message = saved
            ? 'Connected as $name. People can now import whole Spotify '
                  'playlists from the DJ tab.'
            : null;
        if (saved) _wizard = false;
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _message = null;
          _error = _errorText(error);
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _startConnect() {
    final id = _idController.text.trim().toLowerCase();
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(id)) {
      setState(
        () => _error =
            'The Client ID is the 32 letters and numbers under your app\'s '
            'name in the Spotify dashboard.',
      );
      return;
    }
    unawaited(_connect(id));
  }

  Widget _copyRow(String label, String value) => Padding(
    padding: const EdgeInsets.only(top: 6),
    child: Row(
      children: [
        SizedBox(
          width: 120,
          child: Text(label, style: TextStyle(color: NewChatColors.textMuted)),
        ),
        Expanded(
          child: SelectableText(
            value,
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
        ),
        IconButton(
          tooltip: 'Copy',
          visualDensity: VisualDensity.compact,
          onPressed: () => unawaited(_copy(value, label)),
          icon: const Icon(Icons.copy_rounded, size: 18),
        ),
      ],
    ),
  );

  Widget _step(int number, String title, List<Widget> children) => Padding(
    padding: const EdgeInsets.only(top: 14),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        CircleAvatar(
          radius: 12,
          backgroundColor: NewChatColors.accentGlow.withValues(alpha: 0.25),
          child: Text(
            '$number',
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: const TextStyle(fontWeight: FontWeight.w800)),
              ...children,
            ],
          ),
        ),
      ],
    ),
  );

  Widget _buildWizard() {
    return Container(
      key: const ValueKey('dj-spotify-wizard'),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: NewChatColors.outline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Spotify makes every program that reads playlists register as a '
            'free "app". It takes about a minute, and you only do it once.',
            style: TextStyle(color: NewChatColors.textMuted),
          ),
          _step(1, 'Open the Spotify developer dashboard', [
            const SizedBox(height: 6),
            Text(
              'Sign in with your Spotify account and accept the terms if '
              'asked. The app owner needs Spotify Premium.',
              style: TextStyle(color: NewChatColors.textMuted, fontSize: 12),
            ),
            const SizedBox(height: 6),
            OutlinedButton.icon(
              key: const ValueKey('dj-spotify-open-dashboard'),
              onPressed: () => unawaited(
                launchUrl(
                  DjSpotifySetup.dashboard,
                  mode: LaunchMode.externalApplication,
                ),
              ),
              icon: const Icon(Icons.open_in_new_rounded),
              label: const Text('Open Spotify dashboard'),
            ),
          ]),
          _step(2, 'Create the app with these details', [
            _copyRow('App name', 'Yappa DJ'),
            _copyRow('Description', 'Imports playlists into our Yappa DJ'),
            _copyRow('Redirect URI', SpotifyPlaylistImporter.redirectUri),
            const SizedBox(height: 4),
            Text(
              'Paste the redirect URI and press Add. Under "Which API/SDKs '
              'are you planning to use?" tick Web API, accept the terms and '
              'press Save. Leave the website empty.',
              style: TextStyle(color: NewChatColors.textMuted, fontSize: 12),
            ),
          ]),
          _step(3, 'Paste the Client ID and log in', [
            const SizedBox(height: 6),
            Text(
              'Open the app\'s Settings in the dashboard and copy the Client '
              'ID. You don\'t need the client secret.',
              style: TextStyle(color: NewChatColors.textMuted, fontSize: 12),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SizedBox(
                  width: 340,
                  child: TextField(
                    key: const ValueKey('dj-spotify-client-id'),
                    controller: _idController,
                    enabled: !_busy,
                    onSubmitted: (_) => _startConnect(),
                    decoration: const InputDecoration(
                      labelText: 'Spotify Client ID',
                    ),
                  ),
                ),
                FilledButton.icon(
                  key: const ValueKey('dj-spotify-login'),
                  onPressed: _busy || widget.saving ? null : _startConnect,
                  icon: const Icon(Icons.login_rounded),
                  label: const Text('Log in with Spotify'),
                ),
                if (_busy)
                  TextButton(
                    onPressed: _spotify.cancelSignIn,
                    child: const Text('Cancel'),
                  ),
              ],
            ),
          ]),
          _step(4, 'Let your friends in', [
            const SizedBox(height: 6),
            Text(
              'New Spotify apps start in development mode, which allows up '
              'to 5 Spotify accounts. Add each person who wants to import '
              'under User Management in the app\'s settings (their name and '
              'Spotify email). People can only import playlists they own or '
              'collaborate on; anyone can still queue Spotify links, which '
              'bring in the first 100 songs.',
              style: TextStyle(color: NewChatColors.textMuted, fontSize: 12),
            ),
          ]),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: _busy
                  ? null
                  : () => setState(() {
                      _wizard = false;
                      _error = null;
                      _message = null;
                    }),
              child: const Text('Close'),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final id = widget.clientId;
    final signedIn = id != null && _spotify.signedInFor(id);
    final children = <Widget>[];
    if (_wizard) {
      children.add(_buildWizard());
    } else if (id == null) {
      children.addAll([
        Text(
          'Spotify links only bring in the first 100 songs of a playlist. '
          'Connect Spotify so people can import whole playlists, even '
          'thousands of songs.',
          style: TextStyle(color: NewChatColors.textMuted, fontSize: 12),
        ),
        const SizedBox(height: 8),
        FilledButton.icon(
          key: const ValueKey('dj-spotify-setup'),
          onPressed: widget.saving
              ? null
              : () => setState(() {
                  _wizard = true;
                  _idController.clear();
                }),
          icon: const Icon(Icons.queue_music_rounded),
          label: const Text('Set up Spotify'),
        ),
      ]);
    } else {
      children.addAll([
        Row(
          children: [
            const Icon(Icons.check_circle_rounded, size: 18),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                signedIn && _spotify.accountName != null
                    ? 'Spotify is set up. This device is logged in as '
                          '${_spotify.accountName}.'
                    : 'Spotify is set up (Client ID ending '
                          '${id.substring(id.length - 4)}).',
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 10,
          runSpacing: 8,
          children: [
            if (!signedIn)
              OutlinedButton.icon(
                key: const ValueKey('dj-spotify-login'),
                onPressed: _busy ? null : () => unawaited(_connect(id)),
                icon: const Icon(Icons.login_rounded),
                label: const Text('Log in with Spotify'),
              )
            else
              OutlinedButton(
                onPressed: () => setState(() {
                  _spotify.signOut();
                  _message = 'Logged out of Spotify on this device.';
                }),
                child: const Text('Log out of Spotify'),
              ),
            if (_busy)
              TextButton(
                onPressed: _spotify.cancelSignIn,
                child: const Text('Cancel'),
              ),
            TextButton(
              onPressed: _busy || widget.saving
                  ? null
                  : () => setState(() {
                      _wizard = true;
                      _idController.text = id;
                    }),
              child: const Text('Setup steps'),
            ),
            TextButton(
              onPressed: _busy || widget.saving
                  ? null
                  : () async {
                      _spotify.signOut();
                      await widget.save(null);
                    },
              child: const Text('Disconnect'),
            ),
          ],
        ),
      ]);
    }
    if (_message != null) {
      children.addAll([
        const SizedBox(height: 8),
        Text(_message!, style: const TextStyle(fontWeight: FontWeight.w700)),
      ]);
    }
    if (_error != null) {
      children.addAll([
        const SizedBox(height: 8),
        Text(
          _error!,
          style: const TextStyle(
            color: Color(0xFFFFB4BF),
            fontWeight: FontWeight.w700,
          ),
        ),
      ]);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    );
  }
}
