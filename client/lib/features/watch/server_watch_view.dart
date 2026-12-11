import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../data/watch_controller.dart';
import '../../data/youtube_session.dart';
import '../../models/watch_model.dart';
import '../../shared/window_activity.dart';
import 'watch_player.dart';
import 'youtube_sign_in.dart';

/// `1:02:03` or `4:05`.
String formatWatchTime(int milliseconds) {
  final total = (milliseconds < 0 ? 0 : milliseconds) ~/ 1000;
  final hours = total ~/ 3600;
  final minutes = (total % 3600) ~/ 60;
  final seconds = total % 60;
  final two = seconds.toString().padLeft(2, '0');
  if (hours > 0) return '$hours:${minutes.toString().padLeft(2, '0')}:$two';
  return '$minutes:$two';
}

/// The Watch app: one YouTube video for everyone in the server, in step,
/// with a shared queue beside it.
///
/// Opening this screen shows the room; Join tunes in like joining a call,
/// and the video then keeps playing on other screens until Leave.
class ServerWatchView extends StatefulWidget {
  final WatchController watch;
  final String? currentUserId;

  /// Stands in for the real player where a web view cannot run (tests).
  final WidgetBuilder? playerBuilder;

  const ServerWatchView({
    super.key,
    required this.watch,
    this.currentUserId,
    this.playerBuilder,
  });

  @override
  State<ServerWatchView> createState() => _ServerWatchViewState();
}

class _ServerWatchViewState extends State<ServerWatchView> {
  final _input = TextEditingController();
  final _inputFocus = FocusNode();
  List<WatchVideo>? _results;
  bool _busy = false;
  String? _notice;
  Timer? _noticeTimer;
  final Set<String> _adding = {};
  final Set<String> _added = {};
  bool _signingIn = false;
  int _reloadToken = 0;

  WatchController get _watch => widget.watch;

  @override
  void initState() {
    super.initState();
    _watch.addListener(_changed);
    _input.addListener(_changed);
    unawaited(YouTubeSession.load());
    // After the first frame, so opening the room never notifies listeners
    // while the app is still building.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _watch.open();
    });
  }

  @override
  void dispose() {
    _watch.removeListener(_changed);
    _noticeTimer?.cancel();
    _input.dispose();
    _inputFocus.dispose();
    // Closing notifies the app, which may be in the middle of a build.
    final watch = _watch;
    scheduleMicrotask(watch.close);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _say(String? message) {
    _noticeTimer?.cancel();
    if (!mounted) return;
    setState(() => _notice = message);
    if (message != null) {
      _noticeTimer = Timer(const Duration(seconds: 6), () {
        if (mounted) setState(() => _notice = null);
      });
    }
  }

  Future<void> _run(Future<String?> action) async => _say(await action);

  Future<void> _submit() async {
    final text = _input.text.trim();
    if (text.isEmpty || _busy) return;
    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      if (WatchController.looksLikeLink(text)) {
        final problem = await _watch.addLink(text);
        if (!mounted) return;
        if (problem == null) {
          _input.clear();
          setState(() => _results = null);
        } else {
          _say(problem);
        }
      } else {
        final results = await _watch.search(text);
        if (!mounted) return;
        setState(() => _results = results);
      }
    } catch (error) {
      _say(error.toString().replaceFirst(RegExp(r'^Exception: '), ''));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _addResult(WatchVideo video) async {
    if (!_adding.add(video.videoId)) return;
    setState(() {});
    final problem = await _watch.addVideo(video.videoId);
    _adding.remove(video.videoId);
    if (!mounted) return;
    if (problem == null) {
      setState(() => _added.add(video.videoId));
    } else {
      _say(problem);
    }
  }

  void _closeResults() {
    setState(() {
      _results = null;
      _added.clear();
    });
    _input.clear();
  }

  @override
  Widget build(BuildContext context) {
    final room = _watch.room;
    final current = room.current;
    final canControl = _watch.info.canControl;

    final stage = AnimatedSwitcher(
      duration: YappaMotion.enter,
      switchInCurve: YappaMotion.curve,
      child: _signingIn
          ? YouTubeSignIn(
              key: const ValueKey('watch-sign-in'),
              onClosed: (signedIn) => setState(() {
                _signingIn = false;
                // The player loads the video again to pick the account up.
                if (signedIn) _reloadToken += 1;
              }),
            )
          : current == null
          ? _EmptyStage(
              key: const ValueKey('watch-empty'),
              loaded: _watch.loaded,
              onAdd: _inputFocus.requestFocus,
            )
          : !_watch.joined
          ? _JoinStage(
              key: const ValueKey('watch-join-stage'),
              video: current.video,
              viewers: room.viewers.length,
              onJoin: _watch.join,
            )
          : KeyedSubtree(
              key: const ValueKey('watch-player'),
              child:
                  widget.playerBuilder?.call(context) ??
                  // The one shared player: the same page moves here from
                  // the sidebar (and back) without reloading.
                  WatchPlayer(
                    key: WatchPlayer.sharedKey,
                    watch: _watch,
                    reloadToken: _reloadToken,
                  ),
            ),
    );

    final main = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Header(
          viewers: room.viewers,
          joined: _watch.joined,
          onLeave: _watch.leave,
          signingIn: _signingIn,
          onSignIn: () => setState(() => _signingIn = true),
          onSignOut: () async {
            await signOutOfYouTube();
            if (mounted) setState(() => _reloadToken += 1);
          },
        ),
        const SizedBox(height: 14),
        Expanded(child: stage),
        if (current != null) ...[
          const SizedBox(height: 14),
          _NowPlaying(
            watch: _watch,
            current: current,
            canControl: canControl,
            onProblem: _say,
          ),
        ],
      ],
    );

    final side = _SidePanel(
      input: _input,
      inputFocus: _inputFocus,
      busy: _busy,
      notice: _notice,
      onSubmit: _submit,
      results: _results,
      adding: _adding,
      added: _added,
      onAddResult: _addResult,
      onCloseResults: _closeResults,
      queue: room.queue,
      canControl: canControl,
      currentUserId: widget.currentUserId,
      onPlay: (item) => _run(_watch.playQueued(item.id)),
      onRemove: (item) => _run(_watch.removeQueued(item.id)),
      onMove: (item, index) => _run(_watch.moveQueued(item.id, index)),
      onClear: () => _run(_watch.clearQueue()),
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 900;
        return Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 12, 12),
          child: wide
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: main),
                    const SizedBox(width: 16),
                    SizedBox(width: 340, child: side),
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(flex: 5, child: main),
                    const SizedBox(height: 12),
                    Expanded(flex: 2, child: side),
                  ],
                ),
        );
      },
    );
  }
}

class _Header extends StatelessWidget {
  final List<WatchPerson> viewers;
  final bool joined;
  final VoidCallback onLeave;
  final bool signingIn;
  final VoidCallback onSignIn;
  final Future<void> Function() onSignOut;

  const _Header({
    required this.viewers,
    required this.joined,
    required this.onLeave,
    required this.signingIn,
    required this.onSignIn,
    required this.onSignOut,
  });

  @override
  Widget build(BuildContext context) {
    final shown = viewers.take(6).toList();
    final more = viewers.length - shown.length;
    return Row(
      children: [
        Icon(Icons.live_tv_rounded, color: NewChatColors.accentGlow, size: 22),
        const SizedBox(width: 10),
        const Text(
          'Watch',
          style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
        ),
        const SizedBox(width: 16),
        Expanded(
          child: AnimatedSwitcher(
            duration: YappaMotion.enter,
            child: Align(
              key: ValueKey(viewers.map((v) => v.id).join(',')),
              alignment: Alignment.centerLeft,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final viewer in shown) _ViewerPill(name: viewer.name),
                    if (more > 0)
                      Padding(
                        padding: const EdgeInsets.only(left: 4),
                        child: Text(
                          '+$more',
                          style: TextStyle(
                            color: NewChatColors.textMuted,
                            fontWeight: FontWeight.w700,
                            fontSize: 12,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 10),
        _YouTubeAccount(
          signingIn: signingIn,
          onSignIn: onSignIn,
          onSignOut: onSignOut,
        ),
        const SizedBox(width: 10),
        // Joining happens on the stage, where the video would be; once in,
        // Leave sits up here like hanging up a call.
        AnimatedSwitcher(
          duration: YappaMotion.enter,
          child: joined
              ? _PillButton(
                  key: const ValueKey('watch-leave'),
                  icon: Icons.logout_rounded,
                  label: 'Leave',
                  onPressed: onLeave,
                )
              : const SizedBox.shrink(),
        ),
      ],
    );
  }
}

/// "Sign in to YouTube", or who is signed in, in the Watch header.
class _YouTubeAccount extends StatelessWidget {
  final bool signingIn;
  final VoidCallback onSignIn;
  final Future<void> Function() onSignOut;

  const _YouTubeAccount({
    required this.signingIn,
    required this.onSignIn,
    required this.onSignOut,
  });

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: YouTubeSession.signedIn,
      builder: (context, signedIn, _) {
        if (signingIn) return const SizedBox.shrink();
        if (!signedIn) {
          return Tooltip(
            message:
                'With YouTube Premium, signing in removes ads on this '
                'computer. Friends without Premium may still see them.',
            child: _PillButton(
              key: const ValueKey('watch-youtube-sign-in'),
              icon: Icons.account_circle_outlined,
              label: 'Sign in to YouTube',
              onPressed: onSignIn,
            ),
          );
        }
        return PopupMenuButton<String>(
          key: const ValueKey('watch-youtube-account'),
          tooltip: 'YouTube account',
          color: NewChatColors.panel,
          onSelected: (_) => unawaited(onSignOut()),
          itemBuilder: (context) => const [
            PopupMenuItem(
              value: 'out',
              child: Text('Sign out of YouTube on this computer'),
            ),
          ],
          child: IgnorePointer(
            child: _PillButton(
              icon: Icons.check_circle_rounded,
              label: 'YouTube signed in',
              onPressed: () {},
            ),
          ),
        );
      },
    );
  }
}

/// A quiet pill: soft fill, no outline.
class _PillButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onPressed;

  const _PillButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: NewChatColors.hover,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onPressed,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 16, color: NewChatColors.textMuted),
              const SizedBox(width: 7),
              Text(
                label,
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A video is on but this device has not joined: its picture, who is
/// watching, and Join. Nothing loads or plays until then.
class _JoinStage extends StatelessWidget {
  final WatchVideo video;
  final int viewers;
  final VoidCallback onJoin;

  const _JoinStage({
    super.key,
    required this.video,
    required this.viewers,
    required this.onJoin,
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: AspectRatio(
        aspectRatio: 16 / 9,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(YappaRadii.control),
          child: Stack(
            fit: StackFit.expand,
            children: [
              const ColoredBox(color: Colors.black),
              if (video.thumbnail.isNotEmpty)
                Opacity(
                  opacity: 0.35,
                  child: Image.network(
                    video.thumbnail,
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => const SizedBox.shrink(),
                  ),
                ),
              Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      viewers == 0
                          ? 'Nobody is watching yet'
                          : viewers == 1
                          ? '1 person is watching'
                          : '$viewers people are watching',
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 14),
                    _AccentButton(
                      key: const ValueKey('watch-join-stage-button'),
                      icon: Icons.play_arrow_rounded,
                      label: 'Join',
                      onPressed: onJoin,
                    ),
                    const SizedBox(height: 10),
                    Text(
                      'Keeps playing while you use the rest of Yappa.',
                      style: TextStyle(
                        color: NewChatColors.textMuted,
                        fontSize: 12.5,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ViewerPill extends StatelessWidget {
  final String name;

  const _ViewerPill({required this.name});

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(right: 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: NewChatColors.hover,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              color: NewChatColors.success,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 7),
          Text(
            name,
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );
  }
}

class _EmptyStage extends StatelessWidget {
  final bool loaded;
  final VoidCallback onAdd;

  const _EmptyStage({super.key, required this.loaded, required this.onAdd});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: AnimatedOpacity(
        // Nothing flashes up before the room has arrived.
        opacity: loaded ? 1 : 0,
        duration: YappaMotion.enter,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 84,
              height: 84,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: [
                    NewChatColors.accentSoft.withValues(alpha: 0.34),
                    NewChatColors.accent.withValues(alpha: 0.16),
                    NewChatColors.accent.withValues(alpha: 0.05),
                    NewChatColors.accent.withValues(alpha: 0),
                  ],
                  stops: const [0, 0.45, 0.78, 1],
                ),
              ),
              child: Icon(
                Icons.play_arrow_rounded,
                size: 40,
                color: NewChatColors.accentGlow,
              ),
            ),
            const SizedBox(height: 18),
            const Text(
              'Nothing is on yet',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 8),
            Text(
              'Paste a YouTube link or search for a video.\n'
              'It plays for everyone here at the same moment.',
              textAlign: TextAlign.center,
              style: TextStyle(color: NewChatColors.textMuted, height: 1.4),
            ),
            const SizedBox(height: 18),
            _AccentButton(
              key: const ValueKey('watch-empty-add'),
              icon: Icons.add_rounded,
              label: 'Add a video',
              onPressed: onAdd,
            ),
          ],
        ),
      ),
    );
  }
}

class _AccentButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onPressed;

  const _AccentButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: Ink(
        decoration: BoxDecoration(
          gradient: yappaAccentGradient(),
          borderRadius: BorderRadius.circular(999),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(999),
          onTap: onPressed,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 18, color: Colors.white),
                const SizedBox(width: 8),
                Text(
                  label,
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Title, who added it, and the shared play, pause, seek and skip.
class _NowPlaying extends StatelessWidget {
  final WatchController watch;
  final WatchCurrent current;
  final bool canControl;
  final void Function(String? problem) onProblem;

  const _NowPlaying({
    required this.watch,
    required this.current,
    required this.canControl,
    required this.onProblem,
  });

  String? get _actionLine {
    final action = watch.room.lastAction;
    final who = action?.by?.name;
    if (action == null || who == null || who.isEmpty) return null;
    return switch (action.kind) {
      'play' => '$who pressed play',
      'pause' => '$who paused',
      'seek' => '$who moved the video',
      'skip' => '$who skipped to this',
      'jump' => '$who picked this',
      'start' => '$who started this',
      'add' => '$who added a video',
      _ => null,
    };
  }

  Future<void> _do(Future<String?> action) async => onProblem(await action);

  @override
  Widget build(BuildContext context) {
    final video = current.video;
    final playing = watch.room.playing;
    final details = [
      if ((video.channel ?? '').isNotEmpty) video.channel!,
      if (current.addedBy != null && current.addedBy!.name.isNotEmpty)
        'added by ${current.addedBy!.name}',
    ].join('  ·  ');
    final actionLine = _actionLine;

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
      decoration: yappaPanelDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Tooltip(
                message: !canControl
                    ? 'Only admins control the video here'
                    : (playing ? 'Pause for everyone' : 'Play for everyone'),
                child: _RoundPlayButton(
                  key: const ValueKey('watch-play-pause'),
                  playing: playing,
                  onPressed: !canControl
                      ? null
                      : () => _do(playing ? watch.pause() : watch.play()),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      video.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    if (details.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        details,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: NewChatColors.textMuted,
                          fontSize: 12.5,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (actionLine != null) ...[
                const SizedBox(width: 12),
                AnimatedSwitcher(
                  duration: YappaMotion.enter,
                  child: Text(
                    actionLine,
                    key: ValueKey('${watch.room.lastAction?.at}'),
                    style: TextStyle(
                      color: NewChatColors.textMuted,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
              if (canControl) ...[
                const SizedBox(width: 6),
                IconButton(
                  key: const ValueKey('watch-skip'),
                  tooltip: watch.room.queue.isEmpty
                      ? 'Stop this video'
                      : 'Skip to the next video',
                  onPressed: () => _do(watch.skip()),
                  icon: const Icon(Icons.skip_next_rounded),
                ),
              ],
            ],
          ),
          const SizedBox(height: 6),
          _SeekBar(watch: watch, current: current, canControl: canControl),
        ],
      ),
    );
  }
}

class _RoundPlayButton extends StatelessWidget {
  final bool playing;
  final VoidCallback? onPressed;

  const _RoundPlayButton({super.key, required this.playing, this.onPressed});

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: onPressed == null ? 0.45 : 1,
      child: Material(
        color: Colors.transparent,
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: Ink(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            gradient: yappaAccentGradient(),
            shape: BoxShape.circle,
          ),
          child: InkWell(
            onTap: onPressed,
            child: AnimatedSwitcher(
              duration: YappaMotion.feedback,
              child: Icon(
                playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                key: ValueKey(playing),
                color: Colors.white,
                size: 26,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Where the video is, for everyone. It only redraws itself, twice a
/// second, and only while the video plays and Yappa's window is in front.
class _SeekBar extends StatefulWidget {
  final WatchController watch;
  final WatchCurrent current;
  final bool canControl;

  const _SeekBar({
    required this.watch,
    required this.current,
    required this.canControl,
  });

  @override
  State<_SeekBar> createState() => _SeekBarState();
}

class _SeekBarState extends State<_SeekBar> {
  Timer? _timer;
  double? _dragMs;

  @override
  void initState() {
    super.initState();
    WindowActivity.inFront.addListener(_retime);
    widget.watch.addListener(_retime);
    _retime();
  }

  @override
  void dispose() {
    WindowActivity.inFront.removeListener(_retime);
    widget.watch.removeListener(_retime);
    _timer?.cancel();
    super.dispose();
  }

  void _retime() {
    final wanted = widget.watch.room.playing && WindowActivity.inFront.value;
    if (wanted && _timer == null) {
      _timer = Timer.periodic(const Duration(milliseconds: 500), (_) {
        if (mounted && _dragMs == null) setState(() {});
      });
    } else if (!wanted && _timer != null) {
      _timer?.cancel();
      _timer = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final video = widget.watch.room.current?.video ?? widget.current.video;
    final duration = video.durationMs;
    final position = widget.watch.positionMs;
    final style = TextStyle(
      color: NewChatColors.textMuted,
      fontSize: 12,
      fontWeight: FontWeight.w700,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    if (video.live) {
      return Padding(
        padding: const EdgeInsets.only(top: 6, bottom: 4),
        child: Row(
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: const BoxDecoration(
                color: Color(0xFFFF4D5E),
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 8),
            Text('Live', style: style),
          ],
        ),
      );
    }
    final known = duration > 0;
    final shown = (_dragMs ?? position.toDouble()).clamp(
      0.0,
      known ? duration.toDouble() : double.maxFinite,
    );
    final canSeek = widget.canControl && known;
    return Row(
      children: [
        SizedBox(
          width: 54,
          child: Text(formatWatchTime(shown.round()), style: style),
        ),
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 4,
              activeTrackColor: NewChatColors.accentGlow,
              inactiveTrackColor: NewChatColors.hover,
              disabledActiveTrackColor: NewChatColors.accentSoft,
              disabledInactiveTrackColor: NewChatColors.hover,
              thumbColor: Colors.white,
              disabledThumbColor: NewChatColors.accentSoft,
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
              thumbShape: RoundSliderThumbShape(
                enabledThumbRadius: 6,
                disabledThumbRadius: canSeek ? 6 : 0,
              ),
            ),
            child: Slider(
              key: const ValueKey('watch-seek'),
              min: 0,
              max: known ? duration.toDouble() : 1,
              value: known ? shown : 0,
              onChanged: canSeek
                  ? (value) => setState(() => _dragMs = value)
                  : null,
              onChangeEnd: canSeek
                  ? (value) {
                      setState(() => _dragMs = null);
                      unawaited(widget.watch.seek(value.round()));
                    }
                  : null,
            ),
          ),
        ),
        SizedBox(
          width: 54,
          child: Text(
            known ? formatWatchTime(duration) : '',
            textAlign: TextAlign.right,
            style: style,
          ),
        ),
      ],
    );
  }
}

/// The add box, and under it either search results or what is up next.
class _SidePanel extends StatelessWidget {
  final TextEditingController input;
  final FocusNode inputFocus;
  final bool busy;
  final String? notice;
  final VoidCallback onSubmit;
  final List<WatchVideo>? results;
  final Set<String> adding;
  final Set<String> added;
  final void Function(WatchVideo video) onAddResult;
  final VoidCallback onCloseResults;
  final List<WatchQueueItem> queue;
  final bool canControl;
  final String? currentUserId;
  final void Function(WatchQueueItem item) onPlay;
  final void Function(WatchQueueItem item) onRemove;
  final void Function(WatchQueueItem item, int toIndex) onMove;
  final VoidCallback onClear;

  const _SidePanel({
    required this.input,
    required this.inputFocus,
    required this.busy,
    required this.notice,
    required this.onSubmit,
    required this.results,
    required this.adding,
    required this.added,
    required this.onAddResult,
    required this.onCloseResults,
    required this.queue,
    required this.canControl,
    required this.currentUserId,
    required this.onPlay,
    required this.onRemove,
    required this.onMove,
    required this.onClear,
  });

  @override
  Widget build(BuildContext context) {
    final text = input.text.trim();
    final isLink = WatchController.looksLikeLink(text);
    final searching = results != null;
    final muted = TextStyle(color: NewChatColors.textMuted, fontSize: 13);

    Widget list;
    if (searching) {
      list = results!.isEmpty
          ? Center(
              key: const ValueKey('watch-no-results'),
              child: Text('No videos found.', style: muted),
            )
          : ListView.builder(
              key: const ValueKey('watch-results'),
              padding: const EdgeInsets.only(bottom: 8),
              itemCount: results!.length,
              itemBuilder: (context, index) {
                final video = results![index];
                final done = added.contains(video.videoId);
                final working = adding.contains(video.videoId);
                return _VideoRow(
                  key: ValueKey('watch-result-${video.videoId}'),
                  video: video,
                  onTap: done || working ? null : () => onAddResult(video),
                  trailing: [
                    if (working)
                      const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    else
                      Icon(
                        done ? Icons.check_rounded : Icons.add_rounded,
                        size: 20,
                        color: done
                            ? NewChatColors.success
                            : NewChatColors.textMuted,
                      ),
                  ],
                );
              },
            );
    } else if (queue.isEmpty) {
      list = Center(
        key: const ValueKey('watch-queue-empty'),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Text(
            'Videos you add line up here and play one after another.',
            textAlign: TextAlign.center,
            style: muted,
          ),
        ),
      );
    } else {
      list = ReorderableListView.builder(
        key: const ValueKey('watch-queue'),
        padding: const EdgeInsets.only(bottom: 8),
        buildDefaultDragHandles: false,
        proxyDecorator: (child, _, _) =>
            Material(color: Colors.transparent, child: child),
        itemCount: queue.length,
        onReorderItem: (from, to) {
          if (to != from) onMove(queue[from], to);
        },
        itemBuilder: (context, index) {
          final item = queue[index];
          final mine =
              currentUserId != null && item.addedBy?.id == currentUserId;
          final row = _VideoRow(
            key: ValueKey('watch-queue-${item.id}'),
            video: item.video,
            subtitle: item.addedBy == null || item.addedBy!.name.isEmpty
                ? null
                : 'added by ${item.addedBy!.name}',
            onTap: canControl ? () => onPlay(item) : null,
            tapTooltip: canControl ? 'Play now' : null,
            trailing: [
              if (canControl || mine)
                _SmallIcon(
                  key: ValueKey('watch-remove-${item.id}'),
                  icon: Icons.close_rounded,
                  tooltip: 'Remove',
                  onPressed: () => onRemove(item),
                ),
              if (canControl)
                ReorderableDragStartListener(
                  index: index,
                  child: MouseRegion(
                    cursor: SystemMouseCursors.grab,
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Icon(
                        Icons.drag_indicator_rounded,
                        size: 18,
                        color: NewChatColors.textMuted,
                      ),
                    ),
                  ),
                ),
            ],
          );
          return KeyedSubtree(key: ValueKey(item.id), child: row);
        },
      );
    }

    return Container(
      decoration: yappaPanelDecoration(),
      padding: const EdgeInsets.fromLTRB(12, 12, 8, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(right: 4),
            child: TextField(
              key: const ValueKey('watch-input'),
              controller: input,
              focusNode: inputFocus,
              onSubmitted: (_) => onSubmit(),
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                isDense: true,
                hintText: 'YouTube link or search',
                filled: true,
                fillColor: NewChatColors.hover,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(999),
                  borderSide: BorderSide.none,
                ),
                suffixIcon: busy
                    ? const Padding(
                        padding: EdgeInsets.all(12),
                        child: SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      )
                    : IconButton(
                        key: const ValueKey('watch-submit'),
                        tooltip: isLink ? 'Add this video' : 'Search',
                        onPressed: text.isEmpty ? null : onSubmit,
                        icon: Icon(
                          isLink ? Icons.add_rounded : Icons.search_rounded,
                          size: 20,
                        ),
                      ),
              ),
            ),
          ),
          AnimatedSize(
            duration: YappaMotion.enter,
            curve: YappaMotion.curve,
            alignment: Alignment.topCenter,
            child: notice == null
                ? const SizedBox(width: double.infinity)
                : Padding(
                    padding: const EdgeInsets.fromLTRB(8, 10, 8, 0),
                    child: Text(
                      notice!,
                      key: const ValueKey('watch-notice'),
                      style: const TextStyle(
                        color: Color(0xFFFFB4BF),
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 14, 4, 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    searching
                        ? 'Results'
                        : (queue.isEmpty
                              ? 'Up next'
                              : 'Up next  ·  ${queue.length}'),
                    style: TextStyle(
                      color: NewChatColors.textMuted,
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.4,
                    ),
                  ),
                ),
                if (searching)
                  _TextAction(
                    key: const ValueKey('watch-close-results'),
                    label: 'Back to queue',
                    onPressed: onCloseResults,
                  )
                else if (canControl && queue.length > 1)
                  _TextAction(
                    key: const ValueKey('watch-clear'),
                    label: 'Clear',
                    onPressed: onClear,
                  ),
              ],
            ),
          ),
          Expanded(
            child: AnimatedSwitcher(
              duration: YappaMotion.enter,
              switchInCurve: YappaMotion.curve,
              child: list,
            ),
          ),
        ],
      ),
    );
  }
}

class _TextAction extends StatelessWidget {
  final String label;
  final VoidCallback onPressed;

  const _TextAction({super.key, required this.label, required this.onPressed});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(999),
      onTap: onPressed,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        child: Text(
          label,
          style: TextStyle(
            color: NewChatColors.accentGlow,
            fontSize: 12,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}

class _SmallIcon extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  const _SmallIcon({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onPressed,
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: Icon(icon, size: 18, color: NewChatColors.textMuted),
        ),
      ),
    );
  }
}

/// One video in the results or the queue: picture, title, and a line under
/// it. No outline; a faint lift under the pointer.
class _VideoRow extends StatefulWidget {
  final WatchVideo video;
  final String? subtitle;
  final VoidCallback? onTap;
  final String? tapTooltip;
  final List<Widget> trailing;

  const _VideoRow({
    super.key,
    required this.video,
    this.subtitle,
    this.onTap,
    this.tapTooltip,
    this.trailing = const [],
  });

  @override
  State<_VideoRow> createState() => _VideoRowState();
}

class _VideoRowState extends State<_VideoRow> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final video = widget.video;
    final line = [
      if ((video.channel ?? '').isNotEmpty) video.channel!,
      if (widget.subtitle != null) widget.subtitle!,
    ].join('  ·  ');
    final length = video.live
        ? 'LIVE'
        : (video.durationMs > 0 ? formatWatchTime(video.durationMs) : null);

    Widget picture = ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: SizedBox(
        width: 96,
        height: 54,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(color: NewChatColors.surface),
            if (video.thumbnail.isNotEmpty)
              Image.network(
                video.thumbnail,
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => Icon(
                  Icons.smart_display_rounded,
                  color: NewChatColors.textMuted,
                ),
              ),
            if (length != null)
              Positioned(
                right: 4,
                bottom: 4,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xCC000000),
                    borderRadius: BorderRadius.circular(5),
                  ),
                  child: Text(
                    length,
                    style: const TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
    if (widget.tapTooltip != null) {
      picture = Tooltip(message: widget.tapTooltip!, child: picture);
    }

    return MouseRegion(
      onEnter: (_) => setState(() => _hovering = true),
      onExit: (_) => setState(() => _hovering = false),
      cursor: widget.onTap == null
          ? MouseCursor.defer
          : SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: YappaMotion.feedback,
          margin: const EdgeInsets.only(bottom: 2, right: 4),
          padding: const EdgeInsets.all(6),
          decoration: yappaRowDecoration(selected: false, hovering: _hovering),
          child: Row(
            children: [
              picture,
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      video.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        height: 1.2,
                      ),
                    ),
                    if (line.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        line,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: NewChatColors.textMuted,
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              ...widget.trailing,
            ],
          ),
        ),
      ),
    );
  }
}

/// Shown beside the Watch row in the channel list while a video is on: how
/// many people are in the room.
class WatchActivityBadge extends StatelessWidget {
  final WatchController watch;

  const WatchActivityBadge({super.key, required this.watch});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: watch,
      builder: (context, _) {
        final activity = watch.activity;
        if (!activity.active || activity.viewers == 0) {
          return const SizedBox.shrink();
        }
        return Tooltip(
          message: activity.title == null
              ? '${activity.viewers} watching'
              : '${activity.viewers} watching ${activity.title}',
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            decoration: BoxDecoration(
              color: NewChatColors.accentSoft.withValues(alpha: 0.28),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  activity.playing
                      ? Icons.play_arrow_rounded
                      : Icons.pause_rounded,
                  size: 12,
                  color: Colors.white,
                ),
                const SizedBox(width: 2),
                Text(
                  '${activity.viewers}',
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: Colors.white,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
