import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../data/dj_controller.dart';
import '../../models/dj_model.dart';
import '../../data/spotify_import.dart';
import 'dj_lyrics.dart';
import 'dj_spotify_import_dialog.dart';
import 'dj_widgets.dart';

/// The DJ room, shown in the main area when DJ is selected in the channel
/// sidebar: what everyone is hearing, likes, dislikes and voteskip, a search
/// and request bar, the queue, server playlists and recent history.
class ServerDjView extends StatefulWidget {
  final AppState? appState;

  /// The room to show without a whole [AppState], so tests can render every
  /// state of the view (owner controls included) before a release.
  final DjController? controller;
  final String? currentUserId;

  const ServerDjView({super.key, required AppState this.appState})
    : controller = null,
      currentUserId = null;

  @visibleForTesting
  const ServerDjView.forController({
    super.key,
    required DjController this.controller,
    this.currentUserId,
  }) : appState = null;

  @override
  State<ServerDjView> createState() => _ServerDjViewState();
}

class _ServerDjViewState extends State<ServerDjView> {
  final _requestController = TextEditingController();
  List<DjTrack>? _results;
  bool _searching = false;
  bool _queueing = false;
  int _shownNotice = 0;
  List<DjTrack>? _popular;
  bool _popularLoading = false;
  bool _popularWanted = true;

  DjController get _dj => widget.controller ?? widget.appState!.dj;
  String? get _me =>
      widget.currentUserId ?? widget.appState?.currentUserIdForSelectedServer;

  @override
  void initState() {
    super.initState();
    _shownNotice = _dj.noticeSerial;
    _dj.addListener(_handleDjChanged);
    unawaited(_dj.refreshState());
  }

  @override
  void dispose() {
    _dj.removeListener(_handleDjChanged);
    _requestController.dispose();
    super.dispose();
  }

  void _handleDjChanged() {
    if (!mounted) return;
    if (_dj.room.current != null) _popularWanted = true;
    if (_dj.noticeSerial != _shownNotice) {
      _shownNotice = _dj.noticeSerial;
      final notice = _dj.notice;
      if (notice != null) _snack(notice);
    }
    setState(() {});
  }

  void _snack(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  String _errorText(Object error) =>
      error.toString().replaceFirst(RegExp(r'^Exception: '), '');

  Future<void> _run(Future<void> Function() action) async {
    try {
      await action();
    } catch (error) {
      if (mounted) _snack(_errorText(error));
    }
  }

  bool get _looksLikeLink =>
      _requestController.text.trim().toLowerCase().startsWith('https://');

  void _openImport([String link = '']) {
    final clientId = _dj.info.spotifyClientId;
    if (clientId == null) return;
    unawaited(
      DjSpotifyImportDialog.show(
        context,
        dj: _dj,
        clientId: clientId,
        initialLink: link,
      ),
    );
  }

  Future<void> _loadPopular() async {
    if (_popularLoading) return;
    _popularLoading = true;
    try {
      final popular = await _dj.popular();
      if (mounted) setState(() => _popular = popular);
    } catch (_) {
      if (mounted) setState(() => _popular = const []);
    } finally {
      _popularLoading = false;
    }
  }

  Future<void> _queuePopular(DjTrack track) async {
    final id = track.historyId;
    if (id == null) return;
    await _run(() async {
      await _dj.queueFromHistory(id);
      if (mounted) _snack('Added "${track.title}" to the queue.');
    });
  }

  Future<void> _queueInput(String input) async {
    final value = input.trim();
    if (value.isEmpty || _queueing) return;
    if (_dj.info.spotifyClientId != null &&
        SpotifyPlaylistImporter.playlistIdFrom(value) != null) {
      _requestController.clear();
      setState(() {});
      return _openImport(value);
    }
    setState(() => _queueing = true);
    try {
      final note = await _dj.queue(value);
      if (!mounted) return;
      _requestController.clear();
      setState(() => _results = null);
      _snack(note ?? 'Added to the queue.');
    } catch (error) {
      if (mounted) _snack(_errorText(error));
    } finally {
      if (mounted) setState(() => _queueing = false);
    }
  }

  Future<void> _search() async {
    final query = _requestController.text.trim();
    if (query.isEmpty || _searching) return;
    if (_looksLikeLink) return _queueInput(query);
    setState(() => _searching = true);
    try {
      final results = await _dj.search(query);
      if (mounted) setState(() => _results = results);
    } catch (error) {
      if (mounted) _snack(_errorText(error));
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final info = _dj.info;
    if (!info.canView) {
      return Center(
        child: Text(
          'The DJ is not available right now.',
          style: TextStyle(
            color: NewChatColors.textMuted,
            fontWeight: FontWeight.w700,
          ),
        ),
      );
    }
    // One column at every width: the queue, playlists and history sit under
    // the player and search, which Tristan preferred over a side column.
    return LayoutBuilder(
      builder: (context, constraints) {
        final panelHeight = constraints.maxHeight.isFinite
            ? (constraints.maxHeight - 120).clamp(420.0, 900.0)
            : 520.0;
        return ListView(
          padding: const EdgeInsets.all(20),
          children: [
            if (!info.toolsReady)
              _banner(
                'This server\'s backend is missing its music tools. Press Update '
                'in Server Admin > Server Updates to rebuild it.',
              ),
            _buildNowPlaying(info),
            if (info.lyrics && _dj.showLyrics && _dj.room.current != null) ...[
              const SizedBox(height: 16),
              _card(
                child: DjLyricsPanel(
                  key: ValueKey('lyrics-${_dj.room.current!.playId}'),
                  controller: _dj,
                ),
              ),
            ],
            const SizedBox(height: 16),
            if (info.canQueue) _buildRequestBar(),
            if (info.canQueue && info.spotifyClientId != null)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  key: const ValueKey('dj-spotify-import'),
                  onPressed: _openImport,
                  icon: const Icon(Icons.queue_music_rounded),
                  label: const Text('Import a whole Spotify playlist'),
                ),
              ),
            if (_dj.room.current == null && !_dj.room.preparing)
              ..._buildPopular(info),
            if (_results != null) ...[
              const SizedBox(height: 10),
              _buildResults(_results!),
            ],
            const SizedBox(height: 16),
            SizedBox(
              height: panelHeight,
              child: _DjSidePanel(state: this),
            ),
          ],
        );
      },
    );
  }

  Widget _banner(String text) => Container(
    margin: const EdgeInsets.only(bottom: 14),
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: NewChatColors.warning.withValues(alpha: 0.15),
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: NewChatColors.warning.withValues(alpha: 0.5)),
    ),
    child: Text(text, style: const TextStyle(fontWeight: FontWeight.w700)),
  );

  Widget _card({required Widget child}) => Container(
    padding: const EdgeInsets.all(20),
    decoration: BoxDecoration(
      color: NewChatColors.surface,
      borderRadius: BorderRadius.circular(24),
      border: Border.all(color: NewChatColors.outline),
    ),
    child: child,
  );

  Widget _buildNowPlaying(ServerDj info) {
    final room = _dj.room;
    final current = room.current;
    final listeners = room.listeners.length;
    final listenerText =
        '$listeners ${listeners == 1 ? 'person' : 'people'} listening';
    if (current == null) {
      final canStart =
          info.canQueue &&
          !room.preparing &&
          (room.queueLength > 0 || room.autoplayPlaylist != null);
      final idleText = room.preparing
          ? 'Getting the next song ready…'
          : canStart
          ? '${room.queueLength} ${room.queueLength == 1 ? 'song is' : 'songs are'} waiting. Press Play to start the music.'
          : room.queue.isNotEmpty && listeners == 0
          ? 'The queue starts as soon as someone is listening.'
          : room.autoplayPlaylist != null
          ? 'Nothing queued. "${room.autoplayPlaylist!.name}" plays when someone is listening.'
          : info.canQueue
          ? 'Nothing is playing. Search for a song or paste a link below to start the room.'
          : 'Nothing is playing yet.';
      return _card(
        child: Row(
          children: [
            DjArtwork(controller: _dj, url: null, size: 96, radius: 18),
            const SizedBox(width: 18),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    idleText,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    listenerText,
                    style: TextStyle(color: NewChatColors.textMuted),
                  ),
                  if (room.preparing) ...[
                    const SizedBox(height: 10),
                    const LinearProgressIndicator(minHeight: 2),
                  ],
                ],
              ),
            ),
            if (canStart) ...[
              FilledButton.icon(
                key: const ValueKey('dj-start'),
                onPressed: () => _run(_dj.startRoom),
                icon: const Icon(Icons.play_arrow_rounded),
                label: const Text('Play'),
              ),
              const SizedBox(width: 12),
            ],
            DjVolumeControl(controller: _dj),
          ],
        ),
      );
    }
    final me = _me;
    final liked = me != null && current.likes.contains(me);
    final disliked = me != null && current.dislikes.contains(me);
    final skipped = me != null && current.skipVotes.contains(me);
    final canSkip =
        info.canManage || (me != null && current.queuedBy?.id == me);
    final byLine = current.autoplay
        ? 'Autoplay from ${room.autoplayPlaylist?.name ?? 'a playlist'}'
        : current.queuedBy != null
        ? 'Queued by ${current.queuedBy!.displayName}'
        : null;
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              DjArtwork(
                controller: _dj,
                url: current.artwork,
                size: 132,
                radius: 18,
              ),
              const SizedBox(width: 18),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'NOW PLAYING',
                      style: TextStyle(
                        color: NewChatColors.accentGlow,
                        fontWeight: FontWeight.w900,
                        fontSize: 11,
                        letterSpacing: 1.2,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      current.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    if (current.artist != null)
                      Text(
                        current.artist!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: NewChatColors.textMuted,
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    const SizedBox(height: 8),
                    Text(
                      [
                        if (room.paused) 'Paused',
                        ?byLine,
                        listenerText,
                      ].join(' · '),
                      style: TextStyle(
                        color: NewChatColors.textMuted,
                        fontSize: 12,
                      ),
                    ),
                    if (current.matchedTitle != null &&
                        current.matchedTitle != current.title)
                      Text(
                        'Playing "${current.matchedTitle}"',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: NewChatColors.textMuted,
                          fontSize: 12,
                        ),
                      ),
                    if (_dj.playbackProblem != null && _dj.listeningEnabled)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          _dj.playbackProblem!,
                          style: TextStyle(
                            color: NewChatColors.warning,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          DjProgress(
            controller: _dj,
            onSeek: info.canManage
                ? (position) => _run(() => _dj.seekTo(position))
                : null,
          ),
          const SizedBox(height: 6),
          // One line: votes, then the room's transport, then playlist, stop
          // and volume at the right. A narrow window wraps instead.
          LayoutBuilder(
            builder: (context, constraints) {
              final leading = <Widget>[
                _voteButton(
                  key: 'dj-like',
                  icon: Icons.thumb_up_alt_rounded,
                  label: '${current.likes.length}',
                  active: liked,
                  color: NewChatColors.success,
                  tooltip: 'Woot',
                  onPressed: () =>
                      _run(() => _dj.vote(liked ? 'none' : 'like')),
                ),
                _voteButton(
                  key: 'dj-dislike',
                  icon: Icons.thumb_down_alt_rounded,
                  label: '${current.dislikes.length}',
                  active: disliked,
                  color: NewChatColors.accentGlow,
                  tooltip: 'Meh',
                  onPressed: () =>
                      _run(() => _dj.vote(disliked ? 'none' : 'dislike')),
                ),
                _voteButton(
                  key: 'dj-voteskip',
                  icon: Icons.skip_next_rounded,
                  label:
                      'Voteskip ${current.skipVotes.length}/${room.skipNeeded}',
                  active: skipped,
                  color: NewChatColors.warning,
                  tooltip: 'Vote to skip this song',
                  onPressed: () => _run(() => _dj.skipVote(!skipped)),
                ),
                if (canSkip && !info.canManage)
                  TextButton.icon(
                    key: const ValueKey('dj-skip'),
                    onPressed: () => _run(_dj.skip),
                    icon: const Icon(Icons.fast_forward_rounded),
                    label: const Text('Skip'),
                  ),
                if (info.canManage)
                  DjTransportControls(
                    medium: true,
                    paused: room.paused,
                    onPrevious: () => _run(_dj.previous),
                    onPlayPause: () => _run(() => _dj.setPaused(!room.paused)),
                    onNext: () => _run(_dj.skip),
                  ),
              ];
              final tools = <Widget>[
                if (info.lyrics)
                  IconButton(
                    key: const ValueKey('dj-lyrics-toggle'),
                    tooltip: _dj.showLyrics ? 'Hide lyrics' : 'Show lyrics',
                    onPressed: () => _dj.setShowLyrics(!_dj.showLyrics),
                    icon: Icon(
                      Icons.lyrics_rounded,
                      color: _dj.showLyrics
                          ? NewChatColors.accentGlow
                          : NewChatColors.textMuted,
                    ),
                  ),
                if (info.canQueue)
                  _AddToPlaylistButton(
                    dj: _dj,
                    onError: _snack,
                    add: (playlistId) =>
                        _dj.addToPlaylist(playlistId, fromCurrent: true),
                  ),
                if (info.canManage)
                  IconButton(
                    tooltip: 'Stop the room',
                    onPressed: () => _run(_dj.stopRoom),
                    icon: const Icon(Icons.stop_circle_outlined),
                  ),
              ];
              if (constraints.maxWidth < 640) {
                return Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    ...leading,
                    ...tools,
                    DjVolumeControl(controller: _dj),
                  ],
                );
              }
              return Row(
                children: [
                  for (final widget in leading) ...[
                    widget,
                    const SizedBox(width: 8),
                  ],
                  Expanded(
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        ...tools,
                        Flexible(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 190),
                            child: DjVolumeControl(controller: _dj, fill: true),
                          ),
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

  Widget _voteButton({
    required String key,
    required IconData icon,
    required String label,
    required bool active,
    required Color color,
    required String tooltip,
    required VoidCallback onPressed,
  }) {
    return Tooltip(
      message: tooltip,
      child: OutlinedButton.icon(
        key: ValueKey(key),
        style: OutlinedButton.styleFrom(
          foregroundColor: active
              ? NewChatColors.foreground
              : NewChatColors.textMuted,
          backgroundColor: active ? color.withValues(alpha: 0.28) : null,
          side: BorderSide(color: active ? color : NewChatColors.outline),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          visualDensity: VisualDensity.compact,
        ),
        onPressed: onPressed,
        icon: Icon(icon, size: 18, color: active ? color : null),
        label: Text(label, style: const TextStyle(fontWeight: FontWeight.w800)),
      ),
    );
  }

  List<Widget> _buildPopular(ServerDj info) {
    // Reload each time the room goes idle, so it reflects the latest votes.
    if (_popularWanted) {
      _popularWanted = false;
      unawaited(_loadPopular());
    }
    final popular = _popular;
    if (popular == null || popular.isEmpty) return const [];
    return [
      const SizedBox(height: 16),
      _card(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Popular in this server',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 4),
            Text(
              'The most liked and most played songs lately.',
              style: TextStyle(color: NewChatColors.textMuted, fontSize: 12),
            ),
            const SizedBox(height: 8),
            for (final (index, track) in popular.take(5).indexed)
              _TrackRow(
                key: ValueKey('dj-popular-$index'),
                dj: _dj,
                track: track,
                leading: '${index + 1}',
                subtitle: [
                  ?track.artist,
                  '${track.plays} ${track.plays == 1 ? 'play' : 'plays'}',
                  if (track.likes > 0) '👍 ${track.likes}',
                ].join(' · '),
                trailing: info.canQueue
                    ? Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: 'Add to the queue',
                            onPressed: () => _queuePopular(track),
                            icon: const Icon(Icons.playlist_add_rounded),
                          ),
                          if (track.historyId != null)
                            _AddToPlaylistButton(
                              dj: _dj,
                              onError: _snack,
                              add: (playlistId) => _dj.addToPlaylist(
                                playlistId,
                                fromHistoryId: track.historyId,
                              ),
                            ),
                        ],
                      )
                    : null,
              ),
          ],
        ),
      ),
    ];
  }

  Widget _buildRequestBar() {
    return Row(
      children: [
        Expanded(
          child: TextField(
            key: const ValueKey('dj-request'),
            controller: _requestController,
            enabled: !_queueing,
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => _search(),
            decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search_rounded),
              hintText:
                  'Search for a song, or paste a YouTube, Spotify or SoundCloud link',
              suffixIcon: _results != null
                  ? IconButton(
                      tooltip: 'Close results',
                      onPressed: () => setState(() => _results = null),
                      icon: const Icon(Icons.close_rounded),
                    )
                  : null,
            ),
          ),
        ),
        const SizedBox(width: 10),
        FilledButton.icon(
          key: const ValueKey('dj-request-go'),
          onPressed: _queueing || _searching ? null : _search,
          icon: _queueing || _searching
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Icon(
                  _looksLikeLink
                      ? Icons.playlist_add_rounded
                      : Icons.search_rounded,
                ),
          label: Text(_looksLikeLink ? 'Queue link' : 'Search'),
        ),
        if (!_looksLikeLink) ...[
          const SizedBox(width: 6),
          Tooltip(
            message: 'Queue the best match without picking',
            child: OutlinedButton(
              onPressed: _queueing || _requestController.text.trim().isEmpty
                  ? null
                  : () => _queueInput(_requestController.text),
              child: const Text('Queue top match'),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildResults(List<DjTrack> results) {
    if (results.isEmpty) {
      return Text(
        'No songs found. Try another search or paste a link.',
        style: TextStyle(color: NewChatColors.textMuted),
      );
    }
    return _card(
      child: Column(
        children: [
          for (final track in results)
            _TrackRow(
              dj: _dj,
              track: track,
              subtitle: [
                ?track.artist,
                ?track.source,
                if (track.explicit) 'Explicit',
              ].join(' · '),
              trailing: IconButton(
                tooltip: 'Add to the queue',
                onPressed: _queueing || track.link == null
                    ? null
                    : () => _queueInput(track.link!),
                icon: const Icon(Icons.playlist_add_rounded),
              ),
            ),
        ],
      ),
    );
  }
}

/// One song in a list: art, title, a muted line and an action.
class _TrackRow extends StatelessWidget {
  final DjController dj;
  final DjTrack track;
  final String? leading;
  final String subtitle;
  final Widget? trailing;

  const _TrackRow({
    super.key,
    required this.dj,
    required this.track,
    required this.subtitle,
    this.leading,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    final duration = formatDjDuration(track.durationSeconds);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          if (leading != null)
            SizedBox(
              width: 26,
              child: Text(
                leading!,
                style: TextStyle(
                  color: NewChatColors.textMuted,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          DjArtwork(controller: dj, url: track.artwork, size: 40, radius: 8),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  track.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
                Text(
                  [
                    if (subtitle.isNotEmpty) subtitle,
                    if (duration.isNotEmpty) duration,
                  ].join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: NewChatColors.textMuted,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

/// A menu that adds something to one of the server playlists.
class _AddToPlaylistButton extends StatelessWidget {
  final DjController dj;
  final Future<String?> Function(String playlistId) add;
  final void Function(String message) onError;

  const _AddToPlaylistButton({
    required this.dj,
    required this.add,
    required this.onError,
  });

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: 'Save to a playlist',
      icon: const Icon(Icons.library_add_rounded),
      onPressed: () async {
        List<DjPlaylist> lists;
        try {
          lists = await dj.playlists();
        } catch (error) {
          onError(error.toString().replaceFirst('Exception: ', ''));
          return;
        }
        if (!context.mounted) return;
        if (lists.isEmpty) {
          onError('Make a playlist in the Playlists tab first.');
          return;
        }
        final box = context.findRenderObject() as RenderBox?;
        final origin = box?.localToGlobal(Offset.zero) ?? Offset.zero;
        final picked = await showMenu<String>(
          context: context,
          position: RelativeRect.fromLTRB(
            origin.dx,
            origin.dy + 40,
            origin.dx + 1,
            0,
          ),
          items: [
            for (final list in lists)
              PopupMenuItem(value: list.id, child: Text(list.name)),
          ],
        );
        if (picked == null) return;
        try {
          await add(picked);
          onError('Saved to the playlist.');
        } catch (error) {
          onError(error.toString().replaceFirst('Exception: ', ''));
        }
      },
    );
  }
}

/// Queue, playlists and history below the stage.
class _DjSidePanel extends StatefulWidget {
  final _ServerDjViewState state;

  const _DjSidePanel({required this.state});

  @override
  State<_DjSidePanel> createState() => _DjSidePanelState();
}

class _DjSidePanelState extends State<_DjSidePanel> {
  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 3,
      child: Column(
        children: [
          TabBar(
            indicatorColor: NewChatColors.accentGlow,
            labelStyle: const TextStyle(fontWeight: FontWeight.w800),
            tabs: [
              Tab(text: 'Queue (${widget.state._dj.room.queueLength})'),
              const Tab(text: 'Playlists'),
              const Tab(text: 'History'),
            ],
          ),
          Expanded(
            child: TabBarView(
              children: [
                _QueueTab(state: widget.state),
                _PlaylistsTab(state: widget.state),
                _HistoryTab(state: widget.state),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _QueueTab extends StatelessWidget {
  final _ServerDjViewState state;

  const _QueueTab({required this.state});

  @override
  Widget build(BuildContext context) {
    final dj = state._dj;
    final queue = dj.room.queue;
    final me = state._me;
    final owner = dj.info.canManage;
    final more = dj.room.queueLength - queue.length;
    if (queue.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            'The queue is empty.',
            style: TextStyle(color: NewChatColors.textMuted),
          ),
        ),
      );
    }
    return Column(
      children: [
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
            itemCount: queue.length + (more > 0 ? 1 : 0),
            itemBuilder: (context, index) {
              if (index >= queue.length) {
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Text(
                    '+ $more more ${more == 1 ? 'song' : 'songs'}',
                    style: TextStyle(
                      color: NewChatColors.textMuted,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                );
              }
              final track = queue[index];
              final mine = me != null && track.by?.id == me;
              return _TrackRow(
                dj: dj,
                track: track,
                leading: '${index + 1}',
                subtitle: [
                  if (track.by != null) track.by!.displayName,
                  if (index < 2 && track.ready) 'Ready',
                ].join(' · '),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (owner && index > 0)
                      IconButton(
                        tooltip: 'Move up',
                        visualDensity: VisualDensity.compact,
                        onPressed: () => state._run(
                          () => dj.moveQueueItem(track.id, index - 1),
                        ),
                        icon: const Icon(Icons.arrow_upward_rounded, size: 18),
                      ),
                    if (owner || mine)
                      IconButton(
                        tooltip: 'Remove',
                        visualDensity: VisualDensity.compact,
                        onPressed: () =>
                            state._run(() => dj.removeQueueItem(track.id)),
                        icon: const Icon(Icons.close_rounded, size: 18),
                      ),
                  ],
                ),
              );
            },
          ),
        ),
        if (owner)
          Padding(
            padding: const EdgeInsets.all(10),
            child: TextButton.icon(
              onPressed: () => state._run(dj.clearQueue),
              icon: const Icon(Icons.clear_all_rounded),
              label: const Text('Clear the queue'),
            ),
          ),
      ],
    );
  }
}

class _PlaylistsTab extends StatefulWidget {
  final _ServerDjViewState state;

  const _PlaylistsTab({required this.state});

  @override
  State<_PlaylistsTab> createState() => _PlaylistsTabState();
}

class _PlaylistsTabState extends State<_PlaylistsTab> {
  List<DjPlaylist>? _lists;
  String? _openId;
  List<DjTrack>? _tracks;
  DjPlaylist? _open;
  int _revision = -1;
  final _addController = TextEditingController();
  bool _adding = false;

  DjController get _dj => widget.state._dj;

  @override
  void dispose() {
    _addController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    _revision = _dj.playlistsRevision;
    try {
      final lists = await _dj.playlists();
      List<DjTrack>? tracks;
      DjPlaylist? open;
      if (_openId != null && lists.any((l) => l.id == _openId)) {
        final detail = await _dj.playlist(_openId!);
        tracks = detail.tracks;
        open = detail.playlist;
      } else {
        _openId = null;
      }
      if (!mounted) return;
      setState(() {
        _lists = lists;
        _tracks = tracks;
        _open = open;
      });
    } catch (error) {
      if (mounted) widget.state._snack(widget.state._errorText(error));
    }
  }

  Future<String?> _askName(String title, {String initial = ''}) {
    final controller = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 60,
          decoration: const InputDecoration(labelText: 'Name'),
          onSubmitted: (value) => Navigator.of(context).pop(value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text),
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_revision != _dj.playlistsRevision) {
      _revision = _dj.playlistsRevision;
      unawaited(_load());
    }
    final lists = _lists;
    if (lists == null) return const Center(child: CircularProgressIndicator());
    if (_openId != null && _open != null) return _buildOpen(_open!);
    return Column(
      children: [
        if (_dj.info.canQueue)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
            child: SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: () async {
                  final name = await _askName('New playlist');
                  if (name == null || name.trim().isEmpty) return;
                  await widget.state._run(() async {
                    await _dj.createPlaylist(name);
                    await _load();
                  });
                },
                icon: const Icon(Icons.add_rounded),
                label: const Text('New playlist'),
              ),
            ),
          ),
        Expanded(
          child: lists.isEmpty
              ? Center(
                  child: Text(
                    'No server playlists yet.',
                    style: TextStyle(color: NewChatColors.textMuted),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.all(8),
                  children: [
                    for (final list in lists)
                      ListTile(
                        leading: Icon(
                          _dj.room.autoplayPlaylist?.id == list.id
                              ? Icons.all_inclusive_rounded
                              : Icons.queue_music_rounded,
                        ),
                        title: Text(
                          list.name,
                          style: const TextStyle(fontWeight: FontWeight.w800),
                        ),
                        subtitle: Text(
                          '${list.trackCount} ${list.trackCount == 1 ? 'song' : 'songs'}'
                          '${list.createdBy != null ? ' · ${list.createdBy!.displayName}' : ''}',
                        ),
                        onTap: () {
                          setState(() => _openId = list.id);
                          unawaited(_load());
                        },
                      ),
                  ],
                ),
        ),
      ],
    );
  }

  Widget _buildOpen(DjPlaylist list) {
    final tracks = _tracks ?? const <DjTrack>[];
    final me = widget.state._me;
    final owner = _dj.info.canManage;
    final isAutoplay = _dj.room.autoplayPlaylist?.id == list.id;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 8, 8, 0),
          child: Row(
            children: [
              IconButton(
                tooltip: 'All playlists',
                onPressed: () => setState(() {
                  _openId = null;
                  _open = null;
                }),
                icon: const Icon(Icons.arrow_back_rounded),
              ),
              Expanded(
                child: Text(
                  list.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 16,
                  ),
                ),
              ),
              PopupMenuButton<String>(
                onSelected: (value) async {
                  switch (value) {
                    case 'queue':
                    case 'shuffle':
                      await widget.state._run(() async {
                        final added = await _dj.queuePlaylist(
                          list.id,
                          shuffle: value == 'shuffle',
                        );
                        widget.state._snack('Queued $added songs.');
                      });
                    case 'autoplay':
                      await widget.state._run(
                        () => _dj.updateSettings({
                          'autoplayPlaylistId': isAutoplay ? null : list.id,
                        }),
                      );
                    case 'rename':
                      final name = await _askName(
                        'Rename playlist',
                        initial: list.name,
                      );
                      if (name == null || name.trim().isEmpty) return;
                      await widget.state._run(() async {
                        await _dj.renamePlaylist(list.id, name);
                        await _load();
                      });
                    case 'delete':
                      await widget.state._run(() async {
                        await _dj.deletePlaylist(list.id);
                        _openId = null;
                        await _load();
                      });
                  }
                },
                itemBuilder: (context) => [
                  if (_dj.info.canQueue) ...[
                    const PopupMenuItem(
                      value: 'queue',
                      child: Text('Queue all'),
                    ),
                    const PopupMenuItem(
                      value: 'shuffle',
                      child: Text('Queue all shuffled'),
                    ),
                  ],
                  if (owner)
                    PopupMenuItem(
                      value: 'autoplay',
                      child: Text(
                        isAutoplay
                            ? 'Stop autoplaying this'
                            : 'Autoplay when the queue is empty',
                      ),
                    ),
                  if (list.canChange) ...[
                    const PopupMenuItem(value: 'rename', child: Text('Rename')),
                    const PopupMenuItem(value: 'delete', child: Text('Delete')),
                  ],
                ],
              ),
            ],
          ),
        ),
        if (_dj.info.canQueue)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
            child: TextField(
              controller: _addController,
              enabled: !_adding,
              decoration: InputDecoration(
                isDense: true,
                hintText: 'Add a song name or link',
                suffixIcon: _adding
                    ? const Padding(
                        padding: EdgeInsets.all(12),
                        child: SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      )
                    : const Icon(Icons.add_rounded),
              ),
              onSubmitted: (value) async {
                if (value.trim().isEmpty) return;
                setState(() => _adding = true);
                await widget.state._run(() async {
                  final note = await _dj.addToPlaylist(list.id, input: value);
                  _addController.clear();
                  if (note != null) widget.state._snack(note);
                  await _load();
                });
                if (mounted) setState(() => _adding = false);
              },
            ),
          ),
        Expanded(
          child: tracks.isEmpty
              ? Center(
                  child: Text(
                    'No songs yet.',
                    style: TextStyle(color: NewChatColors.textMuted),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.fromLTRB(14, 6, 8, 10),
                  children: [
                    for (final (index, track) in tracks.indexed)
                      _TrackRow(
                        dj: _dj,
                        track: track,
                        leading: '${index + 1}',
                        subtitle: track.artist ?? '',
                        trailing:
                            list.canChange || (me != null && track.by?.id == me)
                            ? IconButton(
                                tooltip: 'Remove from playlist',
                                visualDensity: VisualDensity.compact,
                                onPressed: () => widget.state._run(() async {
                                  await _dj.removeFromPlaylist(
                                    list.id,
                                    track.id,
                                  );
                                  await _load();
                                }),
                                icon: const Icon(Icons.close_rounded, size: 18),
                              )
                            : null,
                      ),
                  ],
                ),
        ),
      ],
    );
  }
}

class _HistoryTab extends StatefulWidget {
  final _ServerDjViewState state;

  const _HistoryTab({required this.state});

  @override
  State<_HistoryTab> createState() => _HistoryTabState();
}

class _HistoryTabState extends State<_HistoryTab> {
  List<DjTrack>? _history;
  String? _loadedFor;

  Future<void> _load() async {
    try {
      final history = await widget.state._dj.history();
      if (mounted) setState(() => _history = history);
    } catch (_) {
      if (mounted) setState(() => _history = const []);
    }
  }

  /// Sets a rating on a played song; pressing your own rating takes it
  /// back. The list reloads so the totals come from the server.
  Future<void> _rate(DjTrack track, String vote) => widget.state._run(() async {
    await widget.state._dj.rateHistory(
      track.id,
      track.myVote == vote ? 'none' : vote,
    );
    await _load();
  });

  @override
  Widget build(BuildContext context) {
    final dj = widget.state._dj;
    final playId = dj.room.current?.playId ?? 'none';
    if (_loadedFor != playId) {
      _loadedFor = playId;
      unawaited(_load());
    }
    final history = _history;
    if (history == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final finished = history.where((t) => t.endReason != null).toList();
    if (finished.isEmpty) {
      return Center(
        child: Text(
          'Songs appear here after they play.',
          style: TextStyle(color: NewChatColors.textMuted),
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
      children: [
        for (final track in finished)
          _TrackRow(
            dj: dj,
            track: track,
            subtitle: [
              if (track.by != null) track.by!.displayName,
              if (track.endReason == 'voteskip') 'voted off',
            ].join(' · '),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                DjVotePill(
                  key: ValueKey('dj-history-like-${track.id}'),
                  buttonKey: 'dj-history-like-button-${track.id}',
                  icon: Icons.thumb_up_alt_rounded,
                  label: '${track.likes}',
                  active: track.myVote == 'like',
                  color: NewChatColors.success,
                  tooltip: 'Woot',
                  onPressed: () => _rate(track, 'like'),
                ),
                const SizedBox(width: 4),
                DjVotePill(
                  key: ValueKey('dj-history-dislike-${track.id}'),
                  buttonKey: 'dj-history-dislike-button-${track.id}',
                  icon: Icons.thumb_down_alt_rounded,
                  label: '${track.dislikes}',
                  active: track.myVote == 'dislike',
                  color: NewChatColors.accentGlow,
                  tooltip: 'Meh',
                  onPressed: () => _rate(track, 'dislike'),
                ),
                if (dj.info.canQueue) ...[
                  const SizedBox(width: 4),
                  IconButton(
                    tooltip: 'Queue again',
                    onPressed: () => widget.state._run(() async {
                      await dj.queueFromHistory(track.id);
                      widget.state._snack('Added to the queue.');
                    }),
                    icon: const Icon(Icons.replay_rounded),
                  ),
                  _AddToPlaylistButton(
                    dj: dj,
                    onError: widget.state._snack,
                    add: (playlistId) =>
                        dj.addToPlaylist(playlistId, fromHistoryId: track.id),
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }
}
