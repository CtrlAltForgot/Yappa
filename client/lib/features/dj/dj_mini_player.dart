import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../data/dj_controller.dart';
import 'dj_widgets.dart';

/// The playing song above the voice controls in the channel sidebar, so the
/// DJ keeps playing (and stays controllable) while you read other channels.
/// Hidden while the DJ app itself is open or nothing is playing.
class DjMiniPlayer extends StatelessWidget {
  final DjController controller;
  final VoidCallback onOpen;
  final bool hidden;

  const DjMiniPlayer({
    super.key,
    required this.controller,
    required this.onOpen,
    this.hidden = false,
  });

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
                padding: const EdgeInsets.fromLTRB(10, 10, 4, 8),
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
                              Text(
                                current.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w800,
                                  fontSize: 13,
                                ),
                              ),
                              Text(
                                current.artist ?? 'DJ',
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
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: DjProgress(controller: controller, compact: true),
                    ),
                    DjVolumeControl(controller: controller, dense: true),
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
