import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../data/video_preferences.dart';
import '../../models/voice_channel_settings.dart';

/// The "Voice quality" section of the channel editor for a voice deck.
class VoiceChannelSettingsEditor extends StatelessWidget {
  final VoiceChannelSettings value;
  final ValueChanged<VoiceChannelSettings>? onChanged;

  const VoiceChannelSettingsEditor({
    super.key,
    required this.value,
    required this.onChanged,
  });

  static String bitrateHint(int kbps) {
    if (kbps <= 32) return 'Saves data. Voices sound a little thin.';
    if (kbps <= 64) return 'Clear speech with modest data use.';
    if (kbps <= 96) return 'Full quality voice. Recommended.';
    return 'Extra headroom for singing and instruments.';
  }

  @override
  Widget build(BuildContext context) {
    final enabled = onChanged != null;
    final muted = TextStyle(
      color: NewChatColors.textMuted,
      fontSize: 12,
      height: 1.4,
    );
    final isDefault = value == VoiceChannelSettings.defaults;

    Widget heading(String text) => Padding(
      padding: const EdgeInsets.only(top: 16, bottom: 8),
      child: Text(text, style: Theme.of(context).textTheme.labelLarge),
    );

    void change(VoiceChannelSettings next) => onChanged?.call(next);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Voice quality',
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
            TextButton(
              key: const ValueKey('voice-settings-reset'),
              onPressed: enabled && !isDefault
                  ? () => change(VoiceChannelSettings.defaults)
                  : null,
              child: const Text('Reset to defaults'),
            ),
          ],
        ),
        Text(
          'Applies to everyone in this deck. None of these add delay.',
          style: muted,
        ),
        heading('Microphone bitrate'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final kbps in VoiceChannelSettings.audioBitrateChoicesKbps)
              ChoiceChip(
                key: ValueKey('voice-bitrate-$kbps'),
                label: Text('$kbps kbps'),
                selected: value.audioBitrateKbps == kbps,
                onSelected: enabled
                    ? (_) => change(value.copyWith(audioBitrateKbps: kbps))
                    : null,
              ),
          ],
        ),
        const SizedBox(height: 6),
        Text(bitrateHint(value.audioBitrateKbps), style: muted),
        SwitchListTile.adaptive(
          key: const ValueKey('voice-dtx'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Save data during silence'),
          subtitle: Text(
            'Stops sending while nobody is talking. The start of a word can '
            'occasionally be clipped. Applies the next time someone joins.',
            style: muted,
          ),
          value: value.audioDtx,
          onChanged: enabled
              ? (next) => change(value.copyWith(audioDtx: next))
              : null,
        ),
        heading('Camera'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final quality in VoiceCameraQuality.values)
              ChoiceChip(
                key: ValueKey('voice-camera-${quality.wireName}'),
                label: Text(quality.label),
                selected: value.cameraQuality == quality,
                onSelected: enabled
                    ? (_) => change(value.copyWith(cameraQuality: quality))
                    : null,
              ),
          ],
        ),
        heading('Best screen share allowed'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final quality in YappaScreenShareQuality.values)
              ChoiceChip(
                key: ValueKey('voice-screen-${quality.name}'),
                label: Text(quality.label),
                selected: value.screenShareMaxQuality == quality,
                onSelected: enabled
                    ? (_) =>
                          change(value.copyWith(screenShareMaxQuality: quality))
                    : null,
              ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          'People still choose their own screen share quality in Settings, '
          'up to this ceiling.',
          style: muted,
        ),
        heading('Member limit'),
        Row(
          children: [
            IconButton.filledTonal(
              key: const ValueKey('voice-limit-less'),
              tooltip: 'Fewer',
              onPressed: enabled && value.userLimit > 0
                  ? () => change(value.copyWith(userLimit: value.userLimit - 1))
                  : null,
              icon: const Icon(Icons.remove_rounded),
            ),
            SizedBox(
              width: 110,
              child: Text(
                value.userLimit == 0
                    ? 'No limit'
                    : value.userLimit == 1
                    ? '1 person'
                    : '${value.userLimit} people',
                key: const ValueKey('voice-limit-label'),
                textAlign: TextAlign.center,
              ),
            ),
            IconButton.filledTonal(
              key: const ValueKey('voice-limit-more'),
              tooltip: 'More',
              onPressed:
                  enabled && value.userLimit < VoiceChannelSettings.maxUserLimit
                  ? () => change(value.copyWith(userLimit: value.userLimit + 1))
                  : null,
              icon: const Icon(Icons.add_rounded),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text('The owner can always join a full deck.', style: muted),
      ],
    );
  }
}
