import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../data/video_preferences.dart';
import '../settings/voice_audio_settings.dart' show SettingsOptionTile;

/// The four stream quality choices as a row of tiles. Choices above
/// [ceiling] (a voice deck's limit) are locked.
class ScreenShareQualityPicker extends StatelessWidget {
  final YappaScreenShareQuality value;
  final YappaScreenShareQuality ceiling;
  final ValueChanged<YappaScreenShareQuality>? onChanged;

  const ScreenShareQualityPicker({
    super.key,
    required this.value,
    required this.onChanged,
    this.ceiling = YappaScreenShareQuality.high1440p60,
  });

  @override
  Widget build(BuildContext context) {
    final limited = ceiling != YappaScreenShareQuality.values.last;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            for (final quality in YappaScreenShareQuality.values) ...[
              if (quality.index > 0) const SizedBox(width: 10),
              Expanded(
                child: SettingsOptionTile(
                  key: ValueKey('share-quality-${quality.name}'),
                  title: quality.resolutionLabel,
                  detail:
                      '${quality.framesPerSecond} FPS · ${quality.nickname}',
                  selected: value == quality,
                  disabledIcon: Icons.lock_outline_rounded,
                  onTap: onChanged == null || quality.index > ceiling.index
                      ? null
                      : () => onChanged!(quality),
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 10),
        Text(
          '${value.description} Uses up to about '
          '${(value.maxBitrate / 1000000).round()} Mbps of upload and drops '
          'lower by itself on a slow connection.'
          '${limited ? ' This voice deck limits sharing to ${ceiling.label}.' : ''}',
          key: const ValueKey('share-quality-description'),
          style: TextStyle(
            color: NewChatColors.textMuted,
            fontSize: 12.5,
            height: 1.4,
          ),
        ),
      ],
    );
  }
}

/// The "also share computer sound" switch row, with the reason when the
/// platform cannot do it yet.
class ScreenShareSoundRow extends StatelessWidget {
  final bool value;
  final bool supported;
  final ValueChanged<bool> onChanged;

  const ScreenShareSoundRow({
    super.key,
    required this.value,
    required this.supported,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(
          supported && value
              ? Icons.volume_up_rounded
              : Icons.volume_off_rounded,
          size: 20,
          color: NewChatColors.textMuted,
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Share computer sound',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
              ),
              const SizedBox(height: 3),
              Text(
                supported
                    ? 'Viewers hear what your computer is playing. Your '
                          'microphone stays separate.'
                    : 'Not available on Windows yet. Viewers still hear '
                          'your microphone.',
                style: TextStyle(
                  color: NewChatColors.textMuted,
                  fontSize: 12.5,
                  height: 1.35,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 18),
        Switch(
          key: const ValueKey('share-sound'),
          value: supported && value,
          onChanged: supported ? onChanged : null,
        ),
      ],
    );
  }
}
