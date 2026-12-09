import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// The closest a viewer can zoom into a stream.
const double videoStageMaxScale = 8.0;

/// How much one press of a zoom button changes the zoom.
const double videoStageZoomStep = 1.5;

/// Keeps a stage transform between 100% and [videoStageMaxScale] and stops it
/// from panning past the edges of a [viewport]-sized video.
Matrix4 clampVideoStageTransform(Matrix4 transform, Size viewport) {
  final scale = transform
      .getMaxScaleOnAxis()
      .clamp(1.0, videoStageMaxScale)
      .toDouble();
  if (scale <= 1.0001) return Matrix4.identity();
  final translation = transform.getTranslation();
  final minX = viewport.width - viewport.width * scale;
  final minY = viewport.height - viewport.height * scale;
  final x = translation.x.clamp(minX, 0.0).toDouble();
  final y = translation.y.clamp(minY, 0.0).toDouble();
  return Matrix4.identity()
    ..setEntry(0, 0, scale)
    ..setEntry(1, 1, scale)
    ..setEntry(0, 3, x)
    ..setEntry(1, 3, y);
}

/// Zooms [transform] by [factor] around [focal], a point in the viewport,
/// so that point stays under the pointer or in the middle of the view.
Matrix4 zoomVideoStage(
  Matrix4 transform,
  double factor,
  Offset focal,
  Size viewport,
) {
  final current = transform.getMaxScaleOnAxis();
  final target = (current * factor).clamp(1.0, videoStageMaxScale).toDouble();
  final applied = target / current;
  final zoomed = Matrix4.identity()
    ..setEntry(0, 3, focal.dx)
    ..setEntry(1, 3, focal.dy)
    ..multiply(
      Matrix4.identity()
        ..setEntry(0, 0, applied)
        ..setEntry(1, 1, applied),
    )
    ..multiply(
      Matrix4.identity()
        ..setEntry(0, 3, -focal.dx)
        ..setEntry(1, 3, -focal.dy),
    )
    ..multiply(transform);
  return clampVideoStageTransform(zoomed, viewport);
}

/// A large view of one person's screen share or camera that can be zoomed
/// (mouse wheel, pinch or the +/- buttons) and dragged around while zoomed.
///
/// Its toolbar appears while the pointer is over it and offers zoom, hiding
/// the other participants, and full screen. Double-clicking toggles full
/// screen, as in other chat apps.
class VideoStage extends StatefulWidget {
  /// The video itself, usually a LiveKit renderer.
  final Widget video;

  /// Drawn over the video, outside the zoom (the person's name pill).
  final Widget? overlay;

  /// Whether this stage is the full-screen one.
  final bool fullscreen;

  /// Enters or leaves full screen. Null hides the button.
  final VoidCallback? onToggleFullscreen;

  /// Shows or hides the strip of other people. Null hides the button.
  final VoidCallback? onToggleParticipants;

  /// Whether the strip of other people is hidden right now.
  final bool participantsHidden;
  final VoidCallback? onTap;
  final ValueChanged<TapDownDetails>? onSecondaryTapDown;

  /// How long the toolbar stays after the pointer stops moving.
  final Duration toolbarLinger;

  const VideoStage({
    super.key,
    required this.video,
    this.overlay,
    this.fullscreen = false,
    this.onToggleFullscreen,
    this.onToggleParticipants,
    this.participantsHidden = false,
    this.onTap,
    this.onSecondaryTapDown,
    this.toolbarLinger = const Duration(milliseconds: 2500),
  });

  @override
  State<VideoStage> createState() => _VideoStageState();
}

class _VideoStageState extends State<VideoStage> {
  final TransformationController _transform = TransformationController();
  Size _viewport = Size.zero;
  bool _toolbarVisible = false;
  bool _panning = false;
  Timer? _hideToolbar;

  double get _scale => _transform.value.getMaxScaleOnAxis();

  @override
  void initState() {
    super.initState();
    _transform.addListener(_handleTransform);
  }

  @override
  void dispose() {
    _hideToolbar?.cancel();
    _transform
      ..removeListener(_handleTransform)
      ..dispose();
    super.dispose();
  }

  void _handleTransform() {
    if (mounted) setState(() {});
  }

  void _showToolbar() {
    _hideToolbar?.cancel();
    if (!_toolbarVisible) setState(() => _toolbarVisible = true);
    _hideToolbar = Timer(widget.toolbarLinger, () {
      if (mounted) setState(() => _toolbarVisible = false);
    });
  }

  void _zoomBy(double factor) {
    _transform.value = zoomVideoStage(
      _transform.value,
      factor,
      _viewport.center(Offset.zero),
      _viewport,
    );
  }

  void _resetZoom() {
    _transform.value = Matrix4.identity();
  }

  @override
  Widget build(BuildContext context) {
    final zoomed = _scale > 1.0001;
    final percent = (_scale * 100).round();

    final viewer = LayoutBuilder(
      builder: (context, constraints) {
        _viewport = constraints.biggest;
        return InteractiveViewer(
          transformationController: _transform,
          minScale: 1,
          maxScale: videoStageMaxScale,
          clipBehavior: Clip.hardEdge,
          onInteractionStart: (_) => setState(() => _panning = true),
          onInteractionEnd: (_) => setState(() => _panning = false),
          child: SizedBox.fromSize(
            size: constraints.biggest,
            child: widget.video,
          ),
        );
      },
    );

    final toolbar = _VideoStageToolbar(
      percent: percent,
      zoomed: zoomed,
      canZoomIn: _scale < videoStageMaxScale - 0.0001,
      fullscreen: widget.fullscreen,
      participantsHidden: widget.participantsHidden,
      onZoomOut: zoomed ? () => _zoomBy(1 / videoStageZoomStep) : null,
      onZoomIn: () => _zoomBy(videoStageZoomStep),
      onReset: zoomed ? _resetZoom : null,
      onToggleParticipants: widget.onToggleParticipants,
      onToggleFullscreen: widget.onToggleFullscreen,
    );

    final showToolbar = _toolbarVisible || zoomed;

    return MouseRegion(
      onEnter: (_) => _showToolbar(),
      onHover: (_) => _showToolbar(),
      cursor: zoomed
          ? (_panning ? SystemMouseCursors.grabbing : SystemMouseCursors.grab)
          : MouseCursor.defer,
      // The toolbar sits beside the gesture detector rather than inside it,
      // so its buttons are not held back waiting for a possible double-click.
      child: Stack(
        fit: StackFit.expand,
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            onDoubleTap: widget.onToggleFullscreen,
            onSecondaryTapDown: widget.onSecondaryTapDown,
            child: Stack(
              fit: StackFit.expand,
              children: [
                const ColoredBox(color: Colors.black),
                viewer,
                ?widget.overlay,
              ],
            ),
          ),
          Positioned(
            right: 12,
            bottom: 12,
            child: AnimatedOpacity(
              opacity: showToolbar ? 1 : 0,
              duration: const Duration(milliseconds: 160),
              child: IgnorePointer(ignoring: !showToolbar, child: toolbar),
            ),
          ),
        ],
      ),
    );
  }
}

class _VideoStageToolbar extends StatelessWidget {
  final int percent;
  final bool zoomed;
  final bool canZoomIn;
  final bool fullscreen;
  final bool participantsHidden;
  final VoidCallback? onZoomOut;
  final VoidCallback? onZoomIn;
  final VoidCallback? onReset;
  final VoidCallback? onToggleParticipants;
  final VoidCallback? onToggleFullscreen;

  const _VideoStageToolbar({
    required this.percent,
    required this.zoomed,
    required this.canZoomIn,
    required this.fullscreen,
    required this.participantsHidden,
    required this.onZoomOut,
    required this.onZoomIn,
    required this.onReset,
    required this.onToggleParticipants,
    required this.onToggleFullscreen,
  });

  @override
  Widget build(BuildContext context) {
    Widget button({
      required String key,
      required IconData icon,
      required String tooltip,
      required VoidCallback? onPressed,
    }) {
      return IconButton(
        key: ValueKey(key),
        tooltip: tooltip,
        onPressed: onPressed,
        iconSize: 20,
        visualDensity: VisualDensity.compact,
        color: Colors.white,
        disabledColor: Colors.white38,
        icon: Icon(icon),
      );
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.66),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          button(
            key: 'video-stage-zoom-out',
            icon: Icons.zoom_out_rounded,
            tooltip: 'Zoom out',
            onPressed: onZoomOut,
          ),
          Tooltip(
            message: zoomed ? 'Reset zoom' : 'Scroll or pinch to zoom',
            child: TextButton(
              key: const ValueKey('video-stage-zoom-reset'),
              onPressed: onReset,
              style: TextButton.styleFrom(
                foregroundColor: Colors.white,
                disabledForegroundColor: Colors.white70,
                minimumSize: const Size(52, 32),
                padding: const EdgeInsets.symmetric(horizontal: 6),
              ),
              child: Text(
                '$percent%',
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ),
          button(
            key: 'video-stage-zoom-in',
            icon: Icons.zoom_in_rounded,
            tooltip: 'Zoom in',
            onPressed: canZoomIn ? onZoomIn : null,
          ),
          if (onToggleParticipants != null)
            button(
              key: 'video-stage-participants',
              icon: participantsHidden
                  ? Icons.people_rounded
                  : Icons.people_outline_rounded,
              tooltip: participantsHidden
                  ? 'Show other people'
                  : 'Hide other people',
              onPressed: onToggleParticipants,
            ),
          if (onToggleFullscreen != null)
            button(
              key: 'video-stage-fullscreen',
              icon: fullscreen
                  ? Icons.fullscreen_exit_rounded
                  : Icons.fullscreen_rounded,
              tooltip: fullscreen ? 'Exit full screen (Esc)' : 'Full screen',
              onPressed: onToggleFullscreen,
            ),
        ],
      ),
    );
  }
}

/// Fills the whole window with one [VideoStage] and leaves on Escape.
class VideoStageFullscreen extends StatelessWidget {
  final Widget video;
  final Widget? overlay;
  final VoidCallback onExit;

  const VideoStageFullscreen({
    super.key,
    required this.video,
    required this.onExit,
    this.overlay,
  });

  @override
  Widget build(BuildContext context) {
    return Focus(
      autofocus: true,
      onKeyEvent: (_, event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.escape) {
          onExit();
          return KeyEventResult.handled;
        }
        // Everything else (push-to-talk) carries on to the call view.
        return KeyEventResult.ignored;
      },
      child: Material(
        color: Colors.black,
        child: VideoStage(
          key: const ValueKey('video-stage-fullscreen-view'),
          video: video,
          overlay: overlay,
          fullscreen: true,
          onToggleFullscreen: onExit,
        ),
      ),
    );
  }
}
