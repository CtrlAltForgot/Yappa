import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../data/dj_controller.dart';
import '../../models/dj_model.dart';
import '../../shared/marquee_text.dart';
import 'dj_widgets.dart';

/// The playing song above the voice controls in the channel sidebar, so the
/// DJ keeps playing (and stays controllable) while you read other channels.
/// People who run the room get back, play/pause, next and a seekable
/// timeline; everyone gets like, dislike, voteskip and their own volume.
/// Hidden while the DJ app itself is open or nothing is playing.
class DjMiniPlayer extends StatelessWidget {
  final DjController controller;
  final VoidCallback onOpen;
  final bool hidden;

  /// Who is looking, so their own votes show as pressed.
  final String? currentUserId;

  const DjMiniPlayer({
    super.key,
    required this.controller,
    required this.onOpen,
    this.currentUserId,
    this.hidden = false,
  });

  Future<void> _run(
    BuildContext context,
    Future<void> Function() action,
  ) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      await action();
    } catch (error) {
      messenger
        ?..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              error.toString().replaceFirst(RegExp(r'^Exception: '), ''),
            ),
          ),
        );
    }
  }

  Widget _controls(BuildContext context, DjNowPlaying current) {
    final room = controller.room;
    final manage = controller.info.canManage;
    final me = currentUserId;
    final liked = me != null && current.likes.contains(me);
    final disliked = me != null && current.dislikes.contains(me);
    final skipped = me != null && current.skipVotes.contains(me);
    final ownSong = me != null && current.queuedBy?.id == me;
    final like = _MiniVoteButton(
      buttonKey: 'dj-mini-like',
      icon: Icons.thumb_up_alt_rounded,
      label: '${current.likes.length}',
      active: liked,
      color: NewChatColors.success,
      tooltip: 'Woot',
      onPressed: () =>
          _run(context, () => controller.vote(liked ? 'none' : 'like')),
    );
    final dislike = _MiniVoteButton(
      buttonKey: 'dj-mini-dislike',
      icon: Icons.thumb_down_alt_rounded,
      label: '${current.dislikes.length}',
      active: disliked,
      color: NewChatColors.accentGlow,
      tooltip: 'Meh',
      onPressed: () =>
          _run(context, () => controller.vote(disliked ? 'none' : 'dislike')),
    );
    final middle = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (manage)
          DjTransportControls(
            compact: true,
            paused: room.paused,
            onPrevious: () => _run(context, controller.previous),
            onPlayPause: () =>
                _run(context, () => controller.setPaused(!room.paused)),
            onNext: () => _run(context, controller.skip),
          )
        else ...[
          _MiniVoteButton(
            buttonKey: 'dj-mini-voteskip',
            icon: Icons.skip_next_rounded,
            label: '${current.skipVotes.length}/${room.skipNeeded}',
            active: skipped,
            color: NewChatColors.warning,
            tooltip: 'Vote to skip this song',
            onPressed: () => _run(context, () => controller.skipVote(!skipped)),
          ),
          if (ownSong) ...[
            const SizedBox(width: 8),
            _MiniVoteButton(
              buttonKey: 'dj-mini-skip',
              icon: Icons.fast_forward_rounded,
              label: 'Skip',
              active: false,
              color: NewChatColors.warning,
              tooltip: 'Skip your song',
              onPressed: () => _run(context, controller.skip),
            ),
          ],
        ],
      ],
    );
    // Votes sit at the edges with the transport centred between them. A very
    // narrow sidebar shrinks the row instead of overflowing.
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= 210) {
          return Row(
            children: [
              Expanded(
                child: Align(alignment: Alignment.centerLeft, child: like),
              ),
              middle,
              Expanded(
                child: Align(alignment: Alignment.centerRight, child: dislike),
              ),
            ],
          );
        }
        return FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              like,
              const SizedBox(width: 8),
              middle,
              const SizedBox(width: 8),
              dislike,
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final current = controller.room.current;
        if (hidden || !controller.info.canView || current == null) {
          return const SizedBox.shrink();
        }
        return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Material(
            color: NewChatColors.surface,
            borderRadius: BorderRadius.circular(16),
            child: InkWell(
              key: const ValueKey('dj-mini-player'),
              borderRadius: BorderRadius.circular(16),
              onTap: onOpen,
              child: Container(
                padding: const EdgeInsets.fromLTRB(10, 10, 10, 4),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: NewChatColors.outline),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        DjArtwork(
                          controller: controller,
                          url: current.artwork,
                          size: 38,
                          radius: 8,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              MarqueeText(
                                current.title,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w800,
                                  fontSize: 13,
                                ),
                              ),
                              Text(
                                [
                                  if (controller.room.paused) 'Paused',
                                  current.artist ?? 'DJ',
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
                      ],
                    ),
                    const SizedBox(height: 6),
                    _MiniTimeline(
                      controller: controller,
                      onSeek: controller.info.canManage
                          ? (position) =>
                                _run(context, () => controller.seekTo(position))
                          : null,
                    ),
                    _controls(context, current),
                    Transform.translate(
                      offset: const Offset(-8, 0),
                      child: DjVolumeControl(
                        controller: controller,
                        dense: true,
                        fill: true,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Elapsed time, the song's progress and its length on one line. With
/// [onSeek] (people who run the room) the bar is a slider that seeks the
/// whole room when it is released.
class _MiniTimeline extends StatefulWidget {
  final DjController controller;
  final Future<void> Function(Duration position)? onSeek;

  const _MiniTimeline({required this.controller, this.onSeek});

  @override
  State<_MiniTimeline> createState() => _MiniTimelineState();
}

class _MiniTimelineState extends State<_MiniTimeline> {
  Timer? _timer;
  double? _drag;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _release(double value, int durationMs) async {
    final onSeek = widget.onSeek;
    if (onSeek == null) return;
    // Hold the thumb where it was dropped until the room has moved there.
    await onSeek(Duration(milliseconds: (value * durationMs).round()));
    if (mounted) setState(() => _drag = null);
  }

  @override
  Widget build(BuildContext context) {
    final current = widget.controller.room.current;
    if (current == null) return const SizedBox.shrink();
    final durationMs = current.durationMs;
    final live = durationMs <= 0
        ? 0.0
        : (widget.controller.position.inMilliseconds / durationMs).clamp(
            0.0,
            1.0,
          );
    final fraction = _drag ?? live;
    final style = TextStyle(
      color: NewChatColors.textMuted,
      fontSize: 10.5,
      fontWeight: FontWeight.w700,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final elapsed = formatDjDuration(fraction * durationMs / 1000);
    final Widget bar;
    if (widget.onSeek != null && durationMs > 0) {
      bar = SliderTheme(
        data: SliderTheme.of(context).copyWith(
          trackHeight: 3,
          thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
          overlayShape: const RoundSliderOverlayShape(overlayRadius: 10),
        ),
        child: Slider(
          key: const ValueKey('dj-mini-seek'),
          value: fraction,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          activeColor: NewChatColors.accentGlow,
          inactiveColor: NewChatColors.outline,
          onChanged: (value) => setState(() => _drag = value),
          onChangeEnd: (value) => _release(value, durationMs),
        ),
      );
    } else {
      bar = Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            value: fraction,
            minHeight: 3,
            backgroundColor: NewChatColors.outline,
            valueColor: AlwaysStoppedAnimation(NewChatColors.accentGlow),
          ),
        ),
      );
    }
    return SizedBox(
      height: 20,
      child: Row(
        children: [
          Text(elapsed.isEmpty ? '0:00' : elapsed, style: style),
          Expanded(child: bar),
          Text(formatDjDuration(durationMs / 1000), style: style),
        ],
      ),
    );
  }
}

/// A small icon-and-count pill for like, dislike and voteskip.
class _MiniVoteButton extends StatelessWidget {
  final String buttonKey;
  final IconData icon;
  final String label;
  final bool active;
  final Color color;
  final String tooltip;
  final VoidCallback onPressed;

  const _MiniVoteButton({
    required this.buttonKey,
    required this.icon,
    required this.label,
    required this.active,
    required this.color,
    required this.tooltip,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: active ? color.withValues(alpha: 0.22) : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          key: ValueKey(buttonKey),
          borderRadius: BorderRadius.circular(10),
          onTap: onPressed,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  icon,
                  size: 16,
                  color: active ? color : NewChatColors.textMuted,
                ),
                const SizedBox(width: 4),
                Text(
                  label,
                  style: TextStyle(
                    color: active ? Colors.white : NewChatColors.textMuted,
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    fontFeatures: const [FontFeature.tabularFigures()],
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
