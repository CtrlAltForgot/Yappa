import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../data/spotify_import.dart';
import '../../models/dj_model.dart';

/// Server Admin controls for the DJ app: on or off, who can listen and who
/// can queue, the longest song, how many songs one person may queue, and the
/// share of listeners needed to vote a song off.
class DjAdminSection extends StatefulWidget {
  final AppState appState;

  const DjAdminSection({super.key, required this.appState});

  @override
  State<DjAdminSection> createState() => _DjAdminSectionState();
}

class _DjAdminSectionState extends State<DjAdminSection> {
  bool _loading = true;
  bool _saving = false;
  String? _error;
  final _minutesController = TextEditingController();
  final _perUserController = TextEditingController();
  final _spotifyController = TextEditingController();
  double? _skipPercent;
  bool _limitPerUser = true;

  @override
  void initState() {
    super.initState();
    widget.appState.dj.addListener(_changed);
    unawaited(_refresh());
  }

  @override
  void dispose() {
    widget.appState.dj.removeListener(_changed);
    _minutesController.dispose();
    _perUserController.dispose();
    _spotifyController.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _fill(ServerDj dj) {
    _minutesController.text = (dj.maxTrackSeconds / 60).round().toString();
    _limitPerUser = dj.maxQueuePerUser > 0;
    _perUserController.text = dj.maxQueuePerUser > 0
        ? dj.maxQueuePerUser.toString()
        : '10';
    _skipPercent = dj.skipPercent.toDouble();
    _spotifyController.text = dj.spotifyClientId ?? '';
  }

  Future<void> _refresh() async {
    await widget.appState.dj.refreshInfo();
    if (!mounted) return;
    _fill(widget.appState.dj.info);
    setState(() => _loading = false);
  }

  Future<void> _apply(Map<String, dynamic> patch) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final updated = await widget.appState.dj.updateSettings(patch);
      if (patch.containsKey('maxTrackSeconds') ||
          patch.containsKey('maxQueuePerUser') ||
          patch.containsKey('spotifyClientId')) {
        _fill(updated);
      }
    } catch (error) {
      _error = error.toString().replaceFirst(RegExp(r'^Exception: '), '');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _saveLimits() {
    final minutes = int.tryParse(_minutesController.text.trim());
    final perUser = _limitPerUser
        ? int.tryParse(_perUserController.text.trim())
        : 0;
    if (minutes == null ||
        perUser == null ||
        minutes < 1 ||
        (_limitPerUser && perUser < 1)) {
      setState(() => _error = 'Enter the limits as whole numbers.');
      return;
    }
    unawaited(
      _apply({'maxTrackSeconds': minutes * 60, 'maxQueuePerUser': perUser}),
    );
  }

  String _roleLabel(String role) => switch (role) {
    'owner' => 'Owner',
    'member' => 'Members',
    _ => role,
  };

  Widget _roleChips(
    ServerDj dj,
    List<String> selected,
    String field, {
    List<String>? limitedTo,
  }) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final role in dj.availableRoles)
          FilterChip(
            label: Text(_roleLabel(role)),
            selected: selected.contains(role),
            onSelected:
                role == 'owner' ||
                    _saving ||
                    (limitedTo != null && !limitedTo.contains(role))
                ? null
                : (value) {
                    final next = [
                      for (final item in dj.availableRoles)
                        if (item == role ? value : selected.contains(item))
                          item,
                    ];
                    unawaited(_apply({field: next}));
                  },
          ),
      ],
    );
  }

  Widget _label(String text) => Padding(
    padding: const EdgeInsets.only(top: 18, bottom: 8),
    child: Text(
      text,
      style: const TextStyle(fontWeight: FontWeight.w800, color: Colors.white),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final dj = widget.appState.dj.info;
    Widget child;
    if (_loading) {
      child = const LinearProgressIndicator();
    } else if (!dj.canManage) {
      child = Text(
        'Update this server\'s backend to use the DJ.',
        style: TextStyle(
          color: NewChatColors.textMuted,
          fontWeight: FontWeight.w700,
        ),
      );
    } else {
      child = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Switch(
                key: const ValueKey('dj-enabled'),
                value: dj.enabled,
                onChanged: _saving
                    ? null
                    : (value) => unawaited(_apply({'enabled': value})),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  dj.enabled ? 'On. DJ appears in the channel list.' : 'Off',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
          if (!dj.toolsReady)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                'This backend is missing its music tools (FFmpeg and yt-dlp). '
                'Run Server Updates to rebuild it with them.',
                style: TextStyle(
                  color: NewChatColors.warning,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          _label('Who can listen'),
          _roleChips(dj, dj.viewRoles, 'viewRoles'),
          _label('Who can queue songs and make playlists'),
          _roleChips(dj, dj.queueRoles, 'queueRoles', limitedTo: dj.viewRoles),
          _label('Limits'),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: 170,
                child: TextField(
                  key: const ValueKey('dj-max-minutes'),
                  controller: _minutesController,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Longest song (minutes)',
                  ),
                ),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Checkbox(
                    key: const ValueKey('dj-limit-per-user'),
                    value: _limitPerUser,
                    onChanged: _saving
                        ? null
                        : (value) =>
                              setState(() => _limitPerUser = value ?? false),
                  ),
                  const Text('Limit songs per person'),
                ],
              ),
              SizedBox(
                width: 190,
                child: TextField(
                  key: const ValueKey('dj-max-per-user'),
                  controller: _perUserController,
                  enabled: _limitPerUser,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Songs per person in queue',
                  ),
                ),
              ),
              OutlinedButton(
                onPressed: _saving ? null : _saveLimits,
                child: const Text('Save limits'),
              ),
            ],
          ),
          _label('Spotify playlist imports'),
          Text(
            'Spotify links show at most 100 songs of a playlist. To let people '
            'import whole playlists (thousands of songs), create a free app at '
            'developer.spotify.com, add the redirect URI '
            '${SpotifyPlaylistImporter.redirectUri}, tick Web API, and paste '
            'its Client ID here. While the app is in development mode, add '
            'each person\'s Spotify account under User Management (up to 5, '
            'and the app owner needs Spotify Premium). Spotify only lets '
            'people import playlists they own or collaborate on.',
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
                  controller: _spotifyController,
                  decoration: const InputDecoration(
                    labelText: 'Spotify Client ID',
                  ),
                ),
              ),
              OutlinedButton(
                onPressed: _saving
                    ? null
                    : () => unawaited(
                        _apply({
                          'spotifyClientId': _spotifyController.text.trim(),
                        }),
                      ),
                child: const Text('Save'),
              ),
            ],
          ),
          _label(
            'Voteskip: ${(_skipPercent ?? dj.skipPercent).round()}% of listeners',
          ),
          SizedBox(
            width: 360,
            child: Slider(
              key: const ValueKey('dj-skip-percent'),
              min: 1,
              max: 100,
              divisions: 99,
              value: (_skipPercent ?? dj.skipPercent.toDouble()).clamp(1, 100),
              onChanged: _saving
                  ? null
                  : (value) => setState(() => _skipPercent = value),
              onChangeEnd: (value) =>
                  unawaited(_apply({'skipPercent': value.round()})),
            ),
          ),
          _label('Autoplay'),
          Text(
            dj.autoplayPlaylist == null
                ? 'Off. Pick "Autoplay when the queue is empty" on a playlist '
                      'in the DJ app to keep music going.'
                : 'When the queue is empty, songs from '
                      '"${dj.autoplayPlaylist!.name}" play.',
            style: TextStyle(color: NewChatColors.textMuted),
          ),
          if (dj.autoplayPlaylist != null)
            TextButton(
              onPressed: _saving
                  ? null
                  : () => unawaited(_apply({'autoplayPlaylistId': null})),
              child: const Text('Turn autoplay off'),
            ),
          const SizedBox(height: 10),
          Text(
            'Everyone with the server open hears the same song at the same '
            'time, at their own volume, without joining voice. Songs come from '
            'YouTube and SoundCloud; Spotify links are matched to YouTube the '
            'same way the Synopti bot does it. The server fetches each song '
            'once and keeps a few gigabytes of recent songs as 320 kbps MP3s.',
            style: TextStyle(color: NewChatColors.textMuted, fontSize: 12),
          ),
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
      );
    }
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Container(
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
            const Text(
              'DJ',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w800,
                color: Colors.white,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'A shared listening room in the channel list, with a queue, '
              'likes, dislikes, voteskip and server playlists.',
              style: TextStyle(color: NewChatColors.textMuted),
            ),
            const SizedBox(height: 14),
            child,
          ],
        ),
      ),
    );
  }
}
