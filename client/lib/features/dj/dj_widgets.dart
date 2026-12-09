import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../data/dj_controller.dart';
import '../../models/dj_model.dart';

/// Cover art loaded through the server, with a record-sleeve placeholder.
class DjArtwork extends StatelessWidget {
  final DjController controller;
  final String? url;
  final double size;
  final double radius;

  const DjArtwork({
    super.key,
    required this.controller,
    required this.url,
    this.size = 48,
    this.radius = 10,
  });

  @override
  Widget build(BuildContext context) {
    final placeholder = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [NewChatColors.accent, NewChatColors.surfaceSoft],
        ),
      ),
      child: Icon(
        Icons.album_rounded,
        color: Colors.white.withValues(alpha: 0.75),
        size: size * 0.5,
      ),
    );
    final address = url;
    if (address == null) return placeholder;
    return FutureBuilder<Uint8List?>(
      future: controller.artwork(address),
      builder: (context, snapshot) {
        final bytes = snapshot.data;
        if (bytes == null) return placeholder;
        return ClipRRect(
          borderRadius: BorderRadius.circular(radius),
          child: Image.memory(
            bytes,
            width: size,
            height: size,
            fit: BoxFit.cover,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => placeholder,
          ),
        );
      },
    );
  }
}

/// A progress bar and times for the playing song, ticking every second.
class DjProgress extends StatefulWidget {
  final DjController controller;
  final bool compact;

  /// When set (owner only), clicking or dragging on the bar seeks there.
  final void Function(Duration position)? onSeek;

  const DjProgress({
    super.key,
    required this.controller,
    this.compact = false,
    this.onSeek,
  });

  @override
  State<DjProgress> createState() => _DjProgressState();
}

class _DjProgressState extends State<DjProgress> {
  Timer? _timer;
  double? _dragFraction;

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

  @override
  Widget build(BuildContext context) {
    final current = widget.controller.room.current;
    if (current == null) return const SizedBox.shrink();
    final position = widget.controller.position;
    final fraction =
        _dragFraction ??
        (current.durationMs <= 0
            ? 0.0
            : (position.inMilliseconds / current.durationMs).clamp(0.0, 1.0));
    final track = ClipRRect(
      borderRadius: BorderRadius.circular(4),
      child: LinearProgressIndicator(
        value: fraction,
        minHeight: widget.compact ? 3 : 5,
        backgroundColor: NewChatColors.outline,
        valueColor: AlwaysStoppedAnimation(NewChatColors.accentGlow),
      ),
    );
    // `track` stays the plain bar. The seek wrapper below must wrap that and
    // never `bar` itself: its builder runs later, when `bar` already names
    // the wrapper, which would nest it inside itself without end.
    Widget bar = track;
    final onSeek = widget.onSeek;
    if (onSeek != null && !widget.compact && current.durationMs > 0) {
      double at(Offset local, double width) =>
          width <= 0 ? 0 : (local.dx / width).clamp(0.0, 1.0);
      Duration toPosition(double value) =>
          Duration(milliseconds: (value * current.durationMs).round());
      bar = LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          return MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              key: const ValueKey('dj-seek-bar'),
              behavior: HitTestBehavior.opaque,
              onTapUp: (details) =>
                  onSeek(toPosition(at(details.localPosition, width))),
              onHorizontalDragUpdate: (details) => setState(
                () => _dragFraction = at(details.localPosition, width),
              ),
              onHorizontalDragEnd: (_) {
                final value = _dragFraction;
                setState(() => _dragFraction = null);
                if (value != null) onSeek(toPosition(value));
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: track,
              ),
            ),
          );
        },
      );
    }
    if (widget.compact) return bar;
    final style = TextStyle(
      color: NewChatColors.textMuted,
      fontSize: 12,
      fontWeight: FontWeight.w700,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        bar,
        const SizedBox(height: 6),
        Row(
          children: [
            Text(
              formatDjDuration(position.inMilliseconds / 1000),
              style: style,
            ),
            const Spacer(),
            Text(formatDjDuration(current.durationMs / 1000), style: style),
          ],
        ),
      ],
    );
  }
}

/// Mute toggle and volume slider for this device only.
class DjVolumeControl extends StatelessWidget {
  final DjController controller;
  final bool dense;

  const DjVolumeControl({
    super.key,
    required this.controller,
    this.dense = false,
  });

  @override
  Widget build(BuildContext context) {
    final listening = controller.listeningEnabled;
    final volume = controller.volume;
    final icon = !listening
        ? Icons.headset_off_rounded
        : volume == 0
        ? Icons.volume_off_rounded
        : volume < 0.5
        ? Icons.volume_down_rounded
        : Icons.volume_up_rounded;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          key: const ValueKey('dj-listen-toggle'),
          tooltip: listening ? 'Stop listening on this device' : 'Listen',
          visualDensity: dense ? VisualDensity.compact : null,
          iconSize: dense ? 18 : 22,
          onPressed: () => controller.setListeningEnabled(!listening),
          icon: Icon(
            icon,
            color: listening ? Colors.white : NewChatColors.textMuted,
          ),
        ),
        SizedBox(
          width: dense ? 96 : 140,
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 3,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
            ),
            child: Slider(
              key: const ValueKey('dj-volume'),
              value: volume,
              onChanged: listening ? controller.setVolume : null,
              activeColor: NewChatColors.accentGlow,
              inactiveColor: NewChatColors.outline,
            ),
          ),
        ),
      ],
    );
  }
}
