import 'dart:async';

import 'package:flutter/material.dart';

import '../data/window_chrome.dart';
import 'theme.dart';
import 'yappa_fonts.dart';

/// Yappa's own title bar: a slim strip in the app's colors that moves the
/// window when dragged, with minimize, maximize and close at the right.
///
/// Takes no space while the system draws the title bar (see [WindowChrome])
/// and while Yappa is full screen.
class WindowTitleBar extends StatelessWidget {
  /// Shown in the middle of the bar, such as the open server's name.
  final String title;

  /// Id of the bundled font the title is drawn in, such as the open server's
  /// own name font. Null for the interface font.
  final String? titleFont;

  /// The bar's fill. Clear by default, so the window's ambient background
  /// runs up behind it and the bar reads as part of the screen below.
  final Color? color;

  /// Controls shown at the left of the bar, such as the logo and the
  /// signed-in person. With them the bar is taller ([tallHeight]) and stands
  /// in for the app's own top bar.
  final Widget? leading;

  const WindowTitleBar({
    super.key,
    this.title = 'Yappa',
    this.titleFont,
    this.color,
    this.leading,
  });

  static const double height = 32;

  /// The bar's height when it carries [leading] controls.
  static const double tallHeight = 46;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<WindowChromeState?>(
      valueListenable: WindowChrome.state,
      builder: (context, state, _) {
        if (state == null || state.fullscreen) {
          return const SizedBox.shrink();
        }
        return _Bar(
          title: title,
          titleFont: titleFont,
          color: color ?? NewChatColors.chrome,
          leading: leading,
          state: state,
        );
      },
    );
  }
}

/// Gives the whole window an [Overlay], title bar included.
///
/// The title bar sits above the app's screens, outside the Navigator and its
/// Overlay. Without this, a tooltip or other floating widget in the bar has
/// nowhere to open: it throws, and a release build paints its grey error box
/// over the title bar in place of the controls.
class WindowOverlay extends StatelessWidget {
  final Widget child;

  const WindowOverlay({super.key, required this.child});

  @override
  Widget build(BuildContext context) => Overlay.wrap(child: child);
}

class _Bar extends StatelessWidget {
  final String title;
  final String? titleFont;
  final Color color;
  final Widget? leading;
  final WindowChromeState state;

  const _Bar({
    required this.title,
    required this.titleFont,
    required this.color,
    required this.leading,
    required this.state,
  });

  @override
  Widget build(BuildContext context) {
    final titleColor = state.active
        ? NewChatColors.textMuted
        : NewChatColors.textMuted.withValues(alpha: 0.55);
    final edges = state.resizeFromTitleBar && !state.maximized;
    final tall = leading != null;
    final barHeight = tall ? WindowTitleBar.tallHeight : WindowTitleBar.height;

    return Semantics(
      container: true,
      label: 'Title bar',
      child: Material(
        color: color,
        child: SizedBox(
          height: barHeight,
          child: Stack(
            children: [
              // The whole strip moves the window; the buttons sit on top.
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onPanStart: (_) => unawaited(WindowChrome.startDrag()),
                  onDoubleTap: () => unawaited(WindowChrome.toggleMaximize()),
                  onSecondaryTapDown: (_) =>
                      unawaited(WindowChrome.showWindowMenu()),
                  child: Center(
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: tall ? 340 : 150,
                      ),
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: YappaFonts.brandStyle(
                          TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 0.2,
                            color: titleColor,
                          ),
                          titleFont,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              if (leading != null)
                Positioned(top: 0, left: 0, bottom: 0, child: leading!),
              Positioned(
                top: 0,
                right: 0,
                bottom: 0,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _WindowButton(
                      key: const ValueKey('window-minimize'),
                      label: 'Minimize',
                      glyph: _Glyph.minimize,
                      active: state.active,
                      onPressed: WindowChrome.minimize,
                    ),
                    _WindowButton(
                      key: ValueKey(
                        state.maximized ? 'window-restore' : 'window-maximize',
                      ),
                      label: state.maximized ? 'Restore' : 'Maximize',
                      glyph: state.maximized ? _Glyph.restore : _Glyph.maximize,
                      active: state.active,
                      onPressed: WindowChrome.toggleMaximize,
                    ),
                    _WindowButton(
                      key: const ValueKey('window-close'),
                      label: 'Close',
                      glyph: _Glyph.close,
                      active: state.active,
                      danger: true,
                      onPressed: WindowChrome.close,
                    ),
                  ],
                ),
              ),
              if (edges) ...[
                const Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  height: 4,
                  child: _ResizeEdge(
                    edge: WindowResizeEdge.top,
                    cursor: SystemMouseCursors.resizeUp,
                  ),
                ),
                const Positioned(
                  top: 0,
                  left: 0,
                  width: 8,
                  height: 8,
                  child: _ResizeEdge(
                    edge: WindowResizeEdge.topLeft,
                    cursor: SystemMouseCursors.resizeUpLeft,
                  ),
                ),
                const Positioned(
                  top: 0,
                  right: 0,
                  width: 8,
                  height: 8,
                  child: _ResizeEdge(
                    edge: WindowResizeEdge.topRight,
                    cursor: SystemMouseCursors.resizeUpRight,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ResizeEdge extends StatelessWidget {
  final WindowResizeEdge edge;
  final MouseCursor cursor;

  const _ResizeEdge({required this.edge, required this.cursor});

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: cursor,
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (_) => unawaited(WindowChrome.startResize(edge)),
      ),
    );
  }
}

enum _Glyph { minimize, maximize, restore, close }

class _WindowButton extends StatefulWidget {
  final String label;
  final _Glyph glyph;
  final bool active;
  final bool danger;
  final Future<void> Function() onPressed;

  const _WindowButton({
    super.key,
    required this.label,
    required this.glyph,
    required this.active,
    required this.onPressed,
    this.danger = false,
  });

  @override
  State<_WindowButton> createState() => _WindowButtonState();
}

class _WindowButtonState extends State<_WindowButton> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final Color background;
    if (!_hovered) {
      background = Colors.transparent;
    } else if (widget.danger) {
      background = _pressed ? const Color(0xFFB3261E) : const Color(0xFFD93025);
    } else {
      background = _pressed ? NewChatColors.surfaceSoft : NewChatColors.surface;
    }
    final Color foreground;
    if (_hovered) {
      foreground = NewChatColors.foreground;
    } else if (widget.active) {
      foreground = NewChatColors.textMuted;
    } else {
      foreground = NewChatColors.textMuted.withValues(alpha: 0.55);
    }

    return Semantics(
      button: true,
      label: widget.label,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() {
          _hovered = false;
          _pressed = false;
        }),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (_) => setState(() => _pressed = true),
          onTapCancel: () => setState(() => _pressed = false),
          onTap: () {
            // The pointer may never leave (the window can vanish under it),
            // so clear the highlight now.
            setState(() {
              _pressed = false;
              _hovered = false;
            });
            unawaited(widget.onPressed());
          },
          child: Container(
            width: 46,
            height: double.infinity,
            color: background,
            child: Center(
              child: CustomPaint(
                size: const Size(10, 10),
                painter: _GlyphPainter(widget.glyph, foreground),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Thin line icons drawn on whole pixels so they stay crisp at this size.
class _GlyphPainter extends CustomPainter {
  final _Glyph glyph;
  final Color color;

  const _GlyphPainter(this.glyph, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.1
      ..strokeCap = StrokeCap.square;
    final w = size.width;
    final h = size.height;
    switch (glyph) {
      case _Glyph.minimize:
        canvas.drawLine(Offset(0, h / 2 + 0.5), Offset(w, h / 2 + 0.5), paint);
      case _Glyph.maximize:
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(0.5, 0.5, w - 1, h - 1),
            const Radius.circular(1.5),
          ),
          paint,
        );
      case _Glyph.restore:
        // A front window with the corner of another one behind it.
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(0.5, 2.5, w - 3, h - 3),
            const Radius.circular(1.5),
          ),
          paint,
        );
        final back = Path()
          ..moveTo(2.5, 2.5)
          ..lineTo(2.5, 1.5)
          ..quadraticBezierTo(2.5, 0.5, 3.5, 0.5)
          ..lineTo(w - 1.5, 0.5)
          ..quadraticBezierTo(w - 0.5, 0.5, w - 0.5, 1.5)
          ..lineTo(w - 0.5, h - 3.5)
          ..quadraticBezierTo(w - 0.5, h - 2.5, w - 1.5, h - 2.5)
          ..lineTo(w - 2.5, h - 2.5);
        canvas.drawPath(back, paint);
      case _Glyph.close:
        canvas.drawLine(Offset.zero, Offset(w, h), paint);
        canvas.drawLine(Offset(w, 0), Offset(0, h), paint);
    }
  }

  @override
  bool shouldRepaint(_GlyphPainter oldDelegate) =>
      oldDelegate.glyph != glyph || oldDelegate.color != color;
}
