import 'package:flutter/material.dart';

import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../shared/avatar_image.dart';
import 'presence_status_menu.dart';

/// What the controls in the window's title bar do. The main screen fills
/// these in while it is showing, because the title bar sits above it and
/// cannot open the main screen's dialogs itself.
class ShellBarActions {
  ShellBarActions._();

  static VoidCallback? openUserSettings;
  static VoidCallback? openSettings;
  static VoidCallback? openAdminPanel;

  /// Opens the status menu under a spot of the title bar (global
  /// coordinates).
  static Future<void> Function(Rect anchor)? openStatusMenu;
}

/// The left side of Yappa's title bar on the main screen: the logo, who is
/// signed in, and the settings and admin buttons, in one row.
///
/// [blocked] makes the controls ignore clicks while something is open over
/// the main screen, and [dimmed] greys them out along with the screen when
/// that something is a dialog.
class ShellBarControls extends StatelessWidget {
  final AppState appState;
  final bool blocked;
  final bool dimmed;

  const ShellBarControls({
    super.key,
    required this.appState,
    this.blocked = false,
    this.dimmed = false,
  });

  @override
  Widget build(BuildContext context) {
    final member = appState.currentUserMemberForSelectedServer;
    final name = appState.currentDisplayName;
    final presence = appState.presenceNotifications;
    final initial = (name.isNotEmpty ? name.characters.first : '?')
        .toUpperCase();
    // The reconnect banner right below already says the server is away.
    final error = appState.isSelectedServerUnreachable
        ? null
        : appState.lastError;

    return IgnorePointer(
      ignoring: blocked,
      child: AnimatedOpacity(
        duration: const Duration(milliseconds: 150),
        opacity: dimmed ? 0.45 : 1,
        child: Padding(
          padding: const EdgeInsets.only(left: 14),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Not a button: this part of the bar still moves the window.
              IgnorePointer(
                child: SizedBox(
                  height: 24,
                  child: Image.asset(
                    'assets/branding/yappa_logo.png',
                    fit: BoxFit.contain,
                    filterQuality: FilterQuality.high,
                  ),
                ),
              ),
              const SizedBox(width: 14),
              // Opens the status menu (with Profile Settings under it).
              Builder(
                builder: (buttonContext) => _BarButton(
                  key: const ValueKey('bar-user'),
                  label: 'Your profile and status',
                  onTap: () {
                    final open = ShellBarActions.openStatusMenu;
                    final box = buttonContext.findRenderObject() as RenderBox?;
                    if (open == null || box == null) {
                      ShellBarActions.openUserSettings?.call();
                      return;
                    }
                    open(box.localToGlobal(Offset.zero) & box.size);
                  },
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      AvatarWithPresence(
                        presence: presence.shownStatus.wireName,
                        dotSize: 10,
                        avatar: ClipRRect(
                          borderRadius: BorderRadius.circular(7),
                          child: Container(
                            width: 22,
                            height: 22,
                            color: NewChatColors.panelAlt,
                            alignment: Alignment.center,
                            child: AvatarImage(
                              source: member?.avatarUrl,
                              fallbackInitial: initial,
                              size: 22,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 160),
                        child: Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 2),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 4),
              _BarButton(
                key: const ValueKey('bar-settings'),
                label: 'Settings',
                onTap: () => ShellBarActions.openSettings?.call(),
                child: const Icon(Icons.settings_rounded, size: 18),
              ),
              if (appState.canManageSelectedServer) ...[
                const SizedBox(width: 4),
                _BarButton(
                  key: const ValueKey('bar-admin'),
                  label: 'Admin Panel',
                  onTap: () => ShellBarActions.openAdminPanel?.call(),
                  child: const Icon(
                    Icons.admin_panel_settings_rounded,
                    size: 18,
                  ),
                ),
              ],
              if (error != null && error.isNotEmpty) ...[
                const SizedBox(width: 12),
                IgnorePointer(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 320),
                    child: Text(
                      error,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: Color(0xFFFFB4BF),
                      ),
                    ),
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

/// A quiet button for the title bar: no fill until the pointer is over it.
class _BarButton extends StatefulWidget {
  final String label;
  final VoidCallback onTap;
  final Widget child;

  const _BarButton({
    super.key,
    required this.label,
    required this.onTap,
    required this.child,
  });

  @override
  State<_BarButton> createState() => _BarButtonState();
}

class _BarButtonState extends State<_BarButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final foreground = _hovered
        ? NewChatColors.foreground
        : Color.lerp(NewChatColors.textMuted, NewChatColors.foreground, 0.6)!;
    return Semantics(
      button: true,
      label: widget.label,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            // A dialog is about to cover this button; drop the highlight.
            setState(() => _hovered = false);
            widget.onTap();
          },
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            height: 32,
            constraints: const BoxConstraints(minWidth: 32),
            padding: const EdgeInsets.symmetric(horizontal: 7),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: _hovered ? NewChatColors.veil(0.08) : Colors.transparent,
              borderRadius: BorderRadius.circular(9),
            ),
            child: IconTheme.merge(
              data: IconThemeData(color: foreground),
              child: DefaultTextStyle.merge(
                style: TextStyle(color: foreground),
                child: widget.child,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
