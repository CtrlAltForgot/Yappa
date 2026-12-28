import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../app/theme.dart';
import '../../data/dj_controller.dart';
import '../../models/dj_model.dart';

/// Lines light up this much early, so they are readable as they are sung.
const _leadMs = 150;

/// Stands in for a pause in the singing. An icon, because the bundled fonts
/// have no music note.
Widget _pause(double size, bool now) => Align(
  alignment: Alignment.centerLeft,
  child: Icon(
    Icons.music_note_rounded,
    size: size,
    color: now ? NewChatColors.foreground : NewChatColors.textMuted,
  ),
);

/// Rebuilds its widget when another line of the playing song starts.
mixin _FollowsLyrics<T extends StatefulWidget> on State<T> {
  DjController get dj;

  Timer? _ticker;
  int line = -1;

  int _currentLine() => dj.lyrics?.lineAt(dj.lyricsPositionMs + _leadMs) ?? -1;

  /// Called after [line] changed.
  void lineChanged() {}

  @override
  void initState() {
    super.initState();
    line = _currentLine();
    _ticker = Timer.periodic(const Duration(milliseconds: 100), (_) {
      final next = _currentLine();
      if (!mounted || next == line) return;
      setState(() => line = next);
      lineChanged();
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }
}

/// The playing song's lyrics in the DJ room. Timed lyrics follow the music
/// with the line being sung lit up; scrolling by hand holds that for a few
/// seconds. Lyrics without times are there to read. Dragging the grip at the
/// bottom makes the panel taller or shorter.
class DjLyricsPanel extends StatefulWidget {
  final DjController controller;

  const DjLyricsPanel({super.key, required this.controller});

  @override
  State<DjLyricsPanel> createState() => _DjLyricsPanelState();
}

class _DjLyricsPanelState extends State<DjLyricsPanel>
    with _FollowsLyrics<DjLyricsPanel> {
  static const _handHold = Duration(seconds: 5);

  final _scroll = ScrollController();
  final _lineKey = GlobalKey();
  Timer? _handTimer;
  DjLyrics? _shown;
  double _dragHeight = 0;

  @override
  DjController get dj => widget.controller;

  @override
  void dispose() {
    _handTimer?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  @override
  void lineChanged() => _follow();

  void _follow({bool jump = false}) {
    if (_handTimer != null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final still = jump || MediaQuery.disableAnimationsOf(context);
      final duration = still
          ? Duration.zero
          : const Duration(milliseconds: 350);
      final target = _lineKey.currentContext?.findRenderObject();
      if (target != null) {
        // The position's own ensureVisible moves only this list, never the
        // page around it.
        unawaited(
          _scroll.position.ensureVisible(
            target,
            alignment: 0.4,
            duration: duration,
            curve: Curves.easeOutCubic,
          ),
        );
      } else if (still) {
        _scroll.jumpTo(0);
      } else {
        unawaited(
          _scroll.animateTo(0, duration: duration, curve: Curves.easeOutCubic),
        );
      }
    });
  }

  bool _onUserScroll(UserScrollNotification notification) {
    if (notification.direction == ScrollDirection.idle) return true;
    _handTimer?.cancel();
    _handTimer = Timer(_handHold, () {
      _handTimer = null;
      if (mounted) _follow();
    });
    return true;
  }

  Widget _grip() => Tooltip(
    message: 'Drag to resize, double-click to reset',
    waitDuration: const Duration(milliseconds: 600),
    child: MouseRegion(
      cursor: SystemMouseCursors.resizeUpDown,
      child: GestureDetector(
        key: const ValueKey('dj-lyrics-resize'),
        behavior: HitTestBehavior.opaque,
        // Count from where the press began, so the edge stays under the
        // pointer.
        dragStartBehavior: DragStartBehavior.down,
        onVerticalDragStart: (_) => _dragHeight = dj.lyricsHeight,
        onVerticalDragUpdate: (details) {
          // Unclamped, so past a limit the edge waits for the pointer.
          _dragHeight += details.delta.dy;
          unawaited(dj.setLyricsHeight(_dragHeight, save: false));
        },
        onVerticalDragEnd: (_) {
          unawaited(dj.setLyricsHeight(dj.lyricsHeight));
          _follow();
        },
        onDoubleTap: () {
          unawaited(dj.setLyricsHeight(DjController.defaultLyricsHeight));
          _follow();
        },
        child: SizedBox(
          height: 18,
          child: Center(
            child: Container(
              width: 44,
              height: 4,
              decoration: BoxDecoration(
                color: NewChatColors.foreground.withValues(alpha: 0.28),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  Widget _note(String text, {bool busy = false}) => Row(
    children: [
      if (busy)
        const SizedBox.square(
          dimension: 16,
          child: CircularProgressIndicator(strokeWidth: 2),
        )
      else
        Icon(Icons.lyrics_rounded, size: 18, color: NewChatColors.textMuted),
      const SizedBox(width: 10),
      Expanded(
        child: Text(
          text,
          style: TextStyle(
            color: NewChatColors.textMuted,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final lyrics = dj.lyrics;
    if (lyrics == null) {
      return dj.lyricsLoading
          ? _note('Looking for lyrics…', busy: true)
          : _note('The lyrics could not be loaded.');
    }
    if (lyrics.lines.isEmpty) {
      return _note(
        lyrics.instrumental
            ? 'This song is instrumental.'
            : 'No lyrics found for this song.',
      );
    }
    if (!identical(lyrics, _shown)) {
      _shown = lyrics;
      line = _currentLine();
      _follow(jump: true);
    }
    final caption = [
      if (!lyrics.synced) 'Not timed to this version of the song',
      if (lyrics.source != null) 'Lyrics from ${lyrics.source}',
    ].join(' · ');
    final still = MediaQuery.disableAnimationsOf(context);
    final height = dj.lyricsHeight;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: height,
          child: ShaderMask(
            blendMode: BlendMode.dstIn,
            shaderCallback: (bounds) => const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Colors.transparent,
                Colors.black,
                Colors.black,
                Colors.transparent,
              ],
              stops: [0, 0.12, 0.85, 1],
            ).createShader(bounds),
            child: NotificationListener<UserScrollNotification>(
              onNotification: _onUserScroll,
              child: SingleChildScrollView(
                key: const ValueKey('dj-lyrics'),
                controller: _scroll,
                padding: EdgeInsets.symmetric(vertical: height * 0.12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final (index, entry) in lyrics.lines.indexed)
                      AnimatedContainer(
                        key: index == line ? _lineKey : null,
                        duration: still
                            ? Duration.zero
                            : const Duration(milliseconds: 200),
                        margin: const EdgeInsets.symmetric(vertical: 2),
                        padding: EdgeInsets.fromLTRB(
                          lyrics.synced ? 14 : 0,
                          3,
                          0,
                          3,
                        ),
                        // The accent marks the line; the words stay in the
                        // text color, because an accent can be hard to read.
                        decoration: BoxDecoration(
                          border: Border(
                            left: BorderSide(
                              width: 3,
                              color: index == line
                                  ? NewChatColors.accentGlow
                                  : NewChatColors.accentGlow.withValues(
                                      alpha: 0,
                                    ),
                            ),
                          ),
                        ),
                        child: AnimatedDefaultTextStyle(
                          duration: still
                              ? Duration.zero
                              : const Duration(milliseconds: 200),
                          style: DefaultTextStyle.of(context).style.copyWith(
                            // One size for every line, so lighting one up
                            // never moves the others.
                            fontSize: lyrics.synced ? 20 : 15,
                            height: 1.3,
                            fontWeight: lyrics.synced
                                ? FontWeight.w800
                                : FontWeight.w600,
                            color: !lyrics.synced || index == line
                                ? NewChatColors.foreground
                                : NewChatColors.foreground.withValues(
                                    alpha: index < line ? 0.3 : 0.5,
                                  ),
                          ),
                          child: entry.text.isEmpty && lyrics.synced
                              ? _pause(24, index == line)
                              : Text(entry.text),
                        ),
                      ),
                    // Room for the last line to come up to the middle.
                    if (lyrics.synced) SizedBox(height: height * 0.5),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (caption.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(
            caption,
            style: TextStyle(color: NewChatColors.textMuted, fontSize: 11),
          ),
        ],
        _grip(),
      ],
    );
  }
}

/// The line being sung, for the small player in the sidebar. Takes no space
/// when the song has no timed lyrics.
class DjLyricNow extends StatefulWidget {
  final DjController controller;

  const DjLyricNow({super.key, required this.controller});

  @override
  State<DjLyricNow> createState() => _DjLyricNowState();
}

class _DjLyricNowState extends State<DjLyricNow>
    with _FollowsLyrics<DjLyricNow> {
  @override
  DjController get dj => widget.controller;

  @override
  Widget build(BuildContext context) {
    final lyrics = dj.lyrics;
    if (lyrics == null || !lyrics.synced) return const SizedBox.shrink();
    final now = _currentLine();
    final text = now < 0 ? '' : lyrics.lines[now].text;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: SizedBox(
        // Always two lines tall, so the player does not jump as they change.
        height: 32,
        child: Align(
          alignment: Alignment.centerLeft,
          child: text.isEmpty
              ? _pause(16, now >= 0)
              : Text(
                  text,
                  key: const ValueKey('dj-mini-lyric'),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: NewChatColors.foreground,
                    fontSize: 12,
                    height: 1.25,
                    fontWeight: FontWeight.w700,
                  ),
                ),
        ),
      ),
    );
  }
}
