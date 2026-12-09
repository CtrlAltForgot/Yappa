import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../data/dj_controller.dart';
import '../../data/spotify_import.dart';

/// Imports a whole Spotify playlist into the queue or a new server playlist.
/// The person signs in to Spotify in their browser; the songs are read on
/// this device and sent to the server in batches, which matches each one on
/// YouTube just before it plays.
class DjSpotifyImportDialog extends StatefulWidget {
  final DjController dj;
  final String clientId;
  final String initialLink;

  /// Replaceable for tests.
  final SpotifyPlaylistImporter? importer;

  const DjSpotifyImportDialog({
    super.key,
    required this.dj,
    required this.clientId,
    this.initialLink = '',
    this.importer,
  });

  static Future<void> show(
    BuildContext context, {
    required DjController dj,
    required String clientId,
    String initialLink = '',
  }) => showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => DjSpotifyImportDialog(
      dj: dj,
      clientId: clientId,
      initialLink: initialLink,
    ),
  );

  @override
  State<DjSpotifyImportDialog> createState() => _DjSpotifyImportDialogState();
}

enum _Target { queue, newPlaylist }

class _DjSpotifyImportDialogState extends State<DjSpotifyImportDialog> {
  late final TextEditingController _link = TextEditingController(
    text: widget.initialLink,
  );
  late final SpotifyPlaylistImporter _importer =
      widget.importer ?? SpotifyPlaylistImporter.session;
  _Target _target = _Target.queue;
  bool _running = false;
  bool _done = false;
  String? _status;
  String? _error;
  double? _progress;

  @override
  void dispose() {
    _link.dispose();
    super.dispose();
  }

  void _set({String? status, double? progress}) {
    if (!mounted) return;
    setState(() {
      _status = status;
      _progress = progress;
    });
  }

  Future<void> _start() async {
    final id = SpotifyPlaylistImporter.playlistIdFrom(_link.text);
    if (id == null) {
      setState(() => _error = 'Paste a Spotify playlist link.');
      return;
    }
    setState(() {
      _running = true;
      _error = null;
    });
    try {
      _set(status: 'Sign in to Spotify in your browser to continue…');
      final playlist = await _importer.fetchPlaylist(
        widget.clientId,
        id,
        onProgress: (loaded, total) => _set(
          status: 'Reading $loaded of $total songs from Spotify…',
          progress: total > 0 ? loaded / total : null,
        ),
      );
      if (playlist.tracks.isEmpty) {
        throw Exception('That playlist has no songs Yappa can play.');
      }
      String? playlistId;
      if (_target == _Target.newPlaylist) {
        final created = await widget.dj.createPlaylist(
          playlist.name.length > 80
              ? playlist.name.substring(0, 80)
              : playlist.name,
        );
        playlistId = created.id;
      }
      final result = await widget.dj.importTracks(
        playlist.tracks,
        playlistId: playlistId,
        onProgress: (sent, total) => _set(
          status: 'Adding $sent of $total songs…',
          progress: total > 0 ? sent / total : null,
        ),
      );
      final left = result.skipped + playlist.skipped;
      final where = _target == _Target.queue
          ? 'the queue'
          : 'the new server playlist "${playlist.name}"';
      _set(
        status:
            'Added ${result.added} songs from "${playlist.name}" to $where.'
            '${left > 0 ? ' $left could not be added (local files, podcasts, the length limit or the queue limit).' : ''}'
            ' Each song is matched on YouTube just before it plays; songs '
            'with no reliable match are skipped.',
        progress: 1,
      );
      if (mounted) setState(() => _done = true);
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = error.toString().replaceFirst(RegExp(r'^Exception: '), '');
          _status = null;
          _progress = null;
        });
      }
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Import a Spotify playlist'),
      content: SizedBox(
        width: 460,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Brings in every song, not just the first 100. Spotify only '
              'shares playlists you own or collaborate on.',
              style: TextStyle(color: NewChatColors.textMuted),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('dj-spotify-link'),
              controller: _link,
              enabled: !_running && !_done,
              decoration: const InputDecoration(
                labelText: 'Spotify playlist link',
                hintText: 'https://open.spotify.com/playlist/…',
              ),
            ),
            const SizedBox(height: 12),
            RadioGroup<_Target>(
              groupValue: _target,
              onChanged: (value) {
                if (_running || _done || value == null) return;
                setState(() => _target = value);
              },
              child: const Column(
                children: [
                  RadioListTile<_Target>(
                    value: _Target.queue,
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text('Add to the queue'),
                  ),
                  RadioListTile<_Target>(
                    value: _Target.newPlaylist,
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text('Save as a new server playlist'),
                  ),
                ],
              ),
            ),
            if (_status != null) ...[
              const SizedBox(height: 12),
              Text(
                _status!,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              if (!_done) ...[
                const SizedBox(height: 8),
                LinearProgressIndicator(value: _progress, minHeight: 3),
              ],
            ],
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(
                _error!,
                style: const TextStyle(
                  color: Color(0xFFFFB4BF),
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () {
            if (_running) _importer.cancelSignIn();
            Navigator.of(context).pop();
          },
          child: Text(_done ? 'Close' : 'Cancel'),
        ),
        if (!_done)
          FilledButton(
            key: const ValueKey('dj-spotify-import-go'),
            onPressed: _running ? null : () => unawaited(_start()),
            child: const Text('Import'),
          ),
      ],
    );
  }
}
