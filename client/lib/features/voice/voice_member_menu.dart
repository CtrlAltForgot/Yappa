import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../models/member_model.dart';

/// What a voice moderator may do to people in a call. Passed to the widgets
/// that show a call's members; null where the account has no such role.
class VoiceMemberModeration {
  /// Whether the controls apply to this member (a lower role than ours).
  final bool Function(Member member) canModerate;

  /// [action] is `disconnect`, `mute` or `deafen`; [enabled] turns a server
  /// mute or deafen on or off.
  final Future<void> Function(Member member, String action, bool? enabled) act;

  const VoiceMemberModeration({required this.canModerate, required this.act});
}

enum _MemberAction { serverMute, serverDeafen, disconnect }

/// Loudest a member can be made, as a fraction of normal.
const double voiceMemberMaxVolume = 1.5;

/// The menu for right-clicking someone in a call: a volume slider that only
/// changes what this person hears, and, for voice moderators, server mute,
/// server deafen and disconnect.
Future<void> showVoiceMemberMenu({
  required BuildContext context,
  required Offset position,
  required Member member,
  required double volume,
  required Future<void> Function(double volume) onVolumeChanged,
  VoiceMemberModeration? moderation,
}) async {
  final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
  final messenger = ScaffoldMessenger.maybeOf(context);
  final canModerate = moderation != null && moderation.canModerate(member);
  final state = member.voiceState;

  final selected = await showMenu<_MemberAction>(
    context: context,
    color: NewChatColors.panel,
    position: RelativeRect.fromRect(
      Rect.fromPoints(position, position),
      Offset.zero & overlay.size,
    ),
    items: [
      _VolumeSliderEntry(
        name: member.name,
        initialVolume: volume,
        onChanged: onVolumeChanged,
      ),
      if (canModerate) ...[
        const PopupMenuDivider(),
        PopupMenuItem<_MemberAction>(
          value: _MemberAction.serverMute,
          child: _ActionRow(
            icon: state.serverMuted ? Icons.mic_rounded : Icons.mic_off_rounded,
            label: state.serverMuted ? 'Remove server mute' : 'Server mute',
          ),
        ),
        PopupMenuItem<_MemberAction>(
          value: _MemberAction.serverDeafen,
          child: _ActionRow(
            icon: state.serverDeafened
                ? Icons.volume_up_rounded
                : Icons.volume_off_rounded,
            label: state.serverDeafened
                ? 'Remove server deafen'
                : 'Server deafen',
          ),
        ),
        const PopupMenuItem<_MemberAction>(
          value: _MemberAction.disconnect,
          child: _ActionRow(
            icon: Icons.call_end_rounded,
            label: 'Disconnect from call',
            color: Color(0xFFFF667E),
          ),
        ),
      ],
    ],
  );

  if (selected == null || moderation == null) return;

  final (String action, bool? enabled, String done) = switch (selected) {
    _MemberAction.serverMute => (
      'mute',
      !state.serverMuted,
      state.serverMuted
          ? '${member.name} is no longer server muted.'
          : '${member.name} is server muted.',
    ),
    _MemberAction.serverDeafen => (
      'deafen',
      !state.serverDeafened,
      state.serverDeafened
          ? '${member.name} is no longer server deafened.'
          : '${member.name} is server deafened.',
    ),
    _MemberAction.disconnect => (
      'disconnect',
      null,
      '${member.name} was disconnected from the call.',
    ),
  };

  String message = done;
  try {
    await moderation.act(member, action, enabled);
  } catch (error) {
    message = error.toString().replaceFirst('Exception: ', '');
  }
  messenger
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

class _ActionRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color? color;

  const _ActionRow({required this.icon, required this.label, this.color});

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, size: 18, color: color ?? NewChatColors.textMuted),
        const SizedBox(width: 10),
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: color),
          ),
        ),
      ],
    );
  }
}

class _VolumeSliderEntry extends PopupMenuEntry<_MemberAction> {
  final String name;
  final double initialVolume;
  final Future<void> Function(double volume) onChanged;

  const _VolumeSliderEntry({
    required this.name,
    required this.initialVolume,
    required this.onChanged,
  });

  @override
  double get height => 92;

  @override
  bool represents(_MemberAction? value) => false;

  @override
  State<_VolumeSliderEntry> createState() => _VolumeSliderEntryState();
}

class _VolumeSliderEntryState extends State<_VolumeSliderEntry> {
  late double _volume = widget.initialVolume
      .clamp(0.0, voiceMemberMaxVolume)
      .toDouble();

  void _set(double value) {
    // Whole percent steps, with a little pull towards 100%.
    var next = (value * 100).round() / 100;
    if ((next - 1.0).abs() <= 0.02) next = 1.0;
    if (next == _volume) return;
    setState(() => _volume = next);
    widget.onChanged(next);
  }

  @override
  Widget build(BuildContext context) {
    final percent = (_volume * 100).round();
    return SizedBox(
      width: 280,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 8, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    widget.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
                Text(
                  '$percent%',
                  key: const ValueKey('voice-member-volume-label'),
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
                SizedBox(
                  width: 36,
                  height: 28,
                  child: IconButton(
                    padding: EdgeInsets.zero,
                    iconSize: 16,
                    tooltip: 'Back to 100%',
                    onPressed: _volume == 1.0 ? null : () => _set(1.0),
                    icon: const Icon(Icons.restart_alt_rounded),
                  ),
                ),
              ],
            ),
            Row(
              children: [
                Icon(
                  _volume == 0
                      ? Icons.volume_off_rounded
                      : Icons.volume_down_rounded,
                  size: 18,
                  color: NewChatColors.textMuted,
                ),
                Expanded(
                  child: SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      trackHeight: 4,
                      overlayShape: const RoundSliderOverlayShape(
                        overlayRadius: 14,
                      ),
                    ),
                    child: Slider(
                      key: const ValueKey('voice-member-volume-slider'),
                      value: _volume,
                      max: voiceMemberMaxVolume,
                      onChanged: _set,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
              ],
            ),
            Text(
              'Only changes what you hear, TTS included',
              style: TextStyle(fontSize: 11, color: NewChatColors.textMuted),
            ),
          ],
        ),
      ),
    );
  }
}
