import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../data/watch_controller.dart';
import 'watch_player.dart';

/// Watch while another screen is open: a small card above the voice
/// controls that says what is playing, with play/pause and Leave, and the
/// player itself kept off screen so the sound goes on.
///
/// Shown only while this device is tuned in and the Watch tab is not the
/// screen in front ([hidden]). Nothing in it ticks or animates.
class WatchDock extends StatelessWidget {
  final WatchController watch;
  final VoidCallback onOpen;
  final bool hidden;

  const WatchDock({
    super.key,
    required this.watch,
    required this.onOpen,
    this.hidden = false,
  });

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: watch,
      builder: (context, _) {
        final current = watch.room.current;
        if (hidden || !watch.joined) return const SizedBox.shrink();
        final playing = watch.room.playing;
        final canControl = watch.info.canControl;
        return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Material(
            color: NewChatColors.surface,
            borderRadius: BorderRadius.circular(16),
            child: InkWell(
              key: const ValueKey('watch-dock'),
              borderRadius: BorderRadius.circular(16),
              onTap: onOpen,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
                child: Row(
                  children: [
                    // The player lives here, with no size, while the Watch
                    // tab is closed: it keeps playing and draws nothing.
                    if (current != null)
                      SizedBox.shrink(
                        child: WatchPlayer(
                          key: WatchPlayer.sharedKey,
                          watch: watch,
                          hidden: true,
                        ),
                      ),
                    Icon(
                      Icons.live_tv_rounded,
                      size: 18,
                      color: NewChatColors.accentGlow,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            current?.video.title ?? 'Watch',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 13,
                            ),
                          ),
                          Text(
                            current == null
                                ? 'Tuned in, nothing playing'
                                : playing
                                ? 'Watching'
                                : 'Paused',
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
                    if (current != null && canControl)
                      IconButton(
                        key: const ValueKey('watch-dock-play'),
                        tooltip: playing ? 'Pause for everyone' : 'Play',
                        visualDensity: VisualDensity.compact,
                        icon: Icon(
                          playing
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                        ),
                        onPressed: () =>
                            unawaited(playing ? watch.pause() : watch.play()),
                      ),
                    IconButton(
                      key: const ValueKey('watch-dock-leave'),
                      tooltip: 'Leave Watch',
                      visualDensity: VisualDensity.compact,
                      color: NewChatColors.accentGlow,
                      icon: const Icon(Icons.logout_rounded, size: 20),
                      onPressed: watch.leave,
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
