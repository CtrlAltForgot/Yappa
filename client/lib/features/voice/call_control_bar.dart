import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/theme.dart';

/// The controls under the call view of a voice deck: microphone, sound,
/// camera, screen share and leave while in the call, or a join button when
/// only looking at it.
class CallControlBar extends StatelessWidget {
  final bool inCall;
  final bool busy;
  final bool micMuted;
  final bool audioMuted;
  final bool cameraEnabled;
  final bool screenShareEnabled;

  /// How long the call has been running, shown beside the controls.
  final String? elapsedLabel;
  final Future<void> Function()? onJoin;
  final Future<void> Function()? onLeave;
  final Future<void> Function(bool value)? onSetMicMuted;
  final Future<void> Function(bool value)? onSetAudioMuted;
  final Future<void> Function(bool value)? onSetCameraEnabled;
  final Future<void> Function(bool value)? onSetScreenShareEnabled;

  /// Opens the connection readout (route, ping, packet loss).
  final VoidCallback? onShowConnection;

  const CallControlBar({
    super.key,
    required this.inCall,
    this.busy = false,
    this.micMuted = false,
    this.audioMuted = false,
    this.cameraEnabled = false,
    this.screenShareEnabled = false,
    this.elapsedLabel,
    this.onJoin,
    this.onLeave,
    this.onSetMicMuted,
    this.onSetAudioMuted,
    this.onSetCameraEnabled,
    this.onSetScreenShareEnabled,
    this.onShowConnection,
  });

  static const Color _off = Color(0xFFFF667E);
  static const Color _live = Color(0xFF54D17A);

  VoidCallback? _toggle(Future<void> Function(bool value)? setter, bool next) {
    if (setter == null) return null;
    return () => unawaited(setter(next).catchError((Object _) {}));
  }

  VoidCallback? _run(Future<void> Function()? action) {
    if (action == null || busy) return null;
    return () => unawaited(action().catchError((Object _) {}));
  }

  @override
  Widget build(BuildContext context) {
    if (!inCall) {
      final join = _run(onJoin);
      if (onJoin == null) return const SizedBox.shrink();
      return Center(
        child: _CallPillButton(
          key: const ValueKey('call-bar-join'),
          icon: Icons.call_rounded,
          label: 'Join call',
          gradient: yappaAccentGradient(),
          onTap: join,
        ),
      );
    }

    final elapsed = elapsedLabel?.trim() ?? '';
    return Center(
      child: Container(
        key: const ValueKey('call-control-bar'),
        padding: const EdgeInsets.all(8),
        decoration: yappaPanelDecoration(radius: 999),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _CallRoundButton(
                key: const ValueKey('call-bar-mic'),
                tooltip: micMuted ? 'Unmute microphone' : 'Mute microphone',
                icon: micMuted ? Icons.mic_off_rounded : Icons.mic_rounded,
                tint: micMuted ? _off : null,
                onTap: _toggle(onSetMicMuted, !micMuted),
              ),
              const SizedBox(width: 8),
              _CallRoundButton(
                key: const ValueKey('call-bar-audio'),
                tooltip: audioMuted ? 'Turn sound on' : 'Turn sound off',
                icon: audioMuted
                    ? Icons.headset_off_rounded
                    : Icons.headset_rounded,
                tint: audioMuted ? _off : null,
                onTap: _toggle(onSetAudioMuted, !audioMuted),
              ),
              const SizedBox(width: 8),
              _CallRoundButton(
                key: const ValueKey('call-bar-camera'),
                tooltip: cameraEnabled ? 'Turn camera off' : 'Turn camera on',
                icon: cameraEnabled
                    ? Icons.videocam_rounded
                    : Icons.videocam_off_rounded,
                tint: cameraEnabled ? _live : null,
                onTap: _toggle(onSetCameraEnabled, !cameraEnabled),
              ),
              const SizedBox(width: 8),
              _CallRoundButton(
                key: const ValueKey('call-bar-share'),
                tooltip: screenShareEnabled
                    ? 'Stop sharing your screen'
                    : 'Share your screen',
                icon: screenShareEnabled
                    ? Icons.stop_screen_share_rounded
                    : Icons.screen_share_rounded,
                tint: screenShareEnabled ? _live : null,
                onTap: _toggle(onSetScreenShareEnabled, !screenShareEnabled),
              ),
              if (onShowConnection != null) ...[
                const SizedBox(width: 8),
                _CallRoundButton(
                  key: const ValueKey('call-bar-connection'),
                  tooltip: 'Call connection',
                  icon: Icons.network_check_rounded,
                  tint: null,
                  onTap: onShowConnection,
                ),
              ],
              if (elapsed.isNotEmpty) ...[
                const SizedBox(width: 14),
                Text(
                  elapsed,
                  style: TextStyle(
                    color: NewChatColors.textMuted,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
              const SizedBox(width: 14),
              _CallPillButton(
                key: const ValueKey('call-bar-leave'),
                icon: Icons.call_end_rounded,
                label: 'Leave',
                color: const Color(0xFFE5484D),
                onTap: _run(onLeave),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CallRoundButton extends StatefulWidget {
  final String tooltip;
  final IconData icon;

  /// Set when the control is in a state worth noticing (muted, live).
  final Color? tint;
  final VoidCallback? onTap;

  const _CallRoundButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.tint,
    required this.onTap,
  });

  @override
  State<_CallRoundButton> createState() => _CallRoundButtonState();
}

class _CallRoundButtonState extends State<_CallRoundButton> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    final tint = widget.tint;
    final fill = tint != null
        ? tint.withValues(alpha: _hovering ? 0.26 : 0.18)
        : NewChatColors.veil(_hovering ? 0.14 : 0.07);
    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        onEnter: (_) => setState(() => _hovering = true),
        onExit: (_) => setState(() => _hovering = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: Opacity(
            opacity: enabled ? 1 : 0.4,
            child: AnimatedContainer(
              duration: YappaMotion.feedback,
              curve: YappaMotion.curve,
              width: 48,
              height: 48,
              decoration: BoxDecoration(color: fill, shape: BoxShape.circle),
              child: Icon(
                widget.icon,
                size: 22,
                color: tint ?? NewChatColors.foreground,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CallPillButton extends StatefulWidget {
  final IconData icon;
  final String label;
  final Color? color;
  final Gradient? gradient;
  final VoidCallback? onTap;

  const _CallPillButton({
    super.key,
    required this.icon,
    required this.label,
    this.color,
    this.gradient,
    required this.onTap,
  });

  @override
  State<_CallPillButton> createState() => _CallPillButtonState();
}

class _CallPillButtonState extends State<_CallPillButton> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    return MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovering = true),
      onExit: (_) => setState(() => _hovering = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedOpacity(
          duration: YappaMotion.feedback,
          opacity: !enabled ? 0.4 : (_hovering ? 1 : 0.9),
          child: Container(
            height: 48,
            padding: const EdgeInsets.symmetric(horizontal: 20),
            decoration: BoxDecoration(
              color: widget.gradient == null ? widget.color : null,
              gradient: widget.gradient,
              borderRadius: BorderRadius.circular(999),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(widget.icon, size: 20, color: Colors.white),
                const SizedBox(width: 8),
                Text(
                  widget.label,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 14,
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
