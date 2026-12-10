import 'dart:io';

import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../data/video_preferences.dart';
import '../voice/screen_share_quality_picker.dart';
import 'settings_shell.dart';
import 'voice_audio_settings.dart' show SettingsStatusPill;

/// App Settings > Screen share: the choices the go-live dialog starts
/// from, and the Linux capture options.
class ScreenShareSettingsPage extends StatefulWidget {
  /// Whether to offer the Linux capture options. Tests set it; the app
  /// uses the platform.
  final bool? showLinuxOptions;

  /// Whether this platform can share computer sound. Tests set it.
  final bool? audioSupported;

  const ScreenShareSettingsPage({
    super.key,
    this.showLinuxOptions,
    this.audioSupported,
  });

  @override
  State<ScreenShareSettingsPage> createState() =>
      _ScreenShareSettingsPageState();
}

class _ScreenShareSettingsPageState extends State<ScreenShareSettingsPage> {
  bool _saving = false;

  Future<void> _setBackend(YappaLinuxScreenShareBackend value) async {
    setState(() {
      _saving = true;
    });

    await YappaVideoPreferences.setLinuxScreenShareBackend(value);
    await YappaVideoPreferences.load();

    if (!mounted) {
      return;
    }

    setState(() {
      _saving = false;
    });
  }

  Future<void> _setScreenShareQuality(YappaScreenShareQuality value) async {
    setState(() {
      _saving = true;
    });

    await YappaVideoPreferences.setScreenShareQuality(value);

    if (!mounted) {
      return;
    }

    setState(() {
      _saving = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final backend = YappaVideoPreferences.linuxScreenShareBackend;
    final quality = YappaVideoPreferences.screenShareQuality;
    final detectedSession = YappaVideoPreferences.detectedLinuxSessionType;
    final effectivePath = YappaVideoPreferences.effectiveLinuxScreenSharePath;
    final blockMessage = YappaVideoPreferences.linuxScreenShareBlockMessage();

    String backendSummary() {
      switch (backend) {
        case YappaLinuxScreenShareBackend.auto:
          return 'Yappa uses the native Linux share flow first and keeps an X11 fallback ready when needed.';
        case YappaLinuxScreenShareBackend.nativePortal:
          return 'Always use the native Linux screen capture path.';
        case YappaLinuxScreenShareBackend.x11Only:
          return 'Only allow screen sharing when the app is actually running in an X11 session, using the legacy X11 capture path.';
        case YappaLinuxScreenShareBackend.disableOnWayland:
          return 'Block screen sharing entirely when Yappa is running in Wayland.';
      }
    }

    return ListView(
      children: [
        Container(
          key: const ValueKey('share-settings-note'),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: NewChatColors.panelAlt,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: NewChatColors.outline),
          ),
          child: Row(
            children: [
              Icon(Icons.podcasts_rounded, color: NewChatColors.accentGlow),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  'Yappa asks for these each time you start sharing, so '
                  'you never have to come here first. What you pick there '
                  'is remembered for next time.',
                  style: TextStyle(color: NewChatColors.textMuted, height: 1.4),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        SettingsCard(
          title: 'Stream quality',
          headerTrailing: _saving
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : null,
          child: ScreenShareQualityPicker(
            value: quality,
            onChanged: _saving ? null : _setScreenShareQuality,
          ),
        ),
        const SizedBox(height: 16),
        SettingsCard(
          title: 'Sound',
          child: ScreenShareSoundRow(
            value: YappaVideoPreferences.screenShareAudio,
            supported:
                widget.audioSupported ??
                YappaVideoPreferences.screenShareAudioSupported,
            onChanged: (value) async {
              await YappaVideoPreferences.setScreenShareAudio(value);
              if (mounted) setState(() {});
            },
          ),
        ),
        if (widget.showLinuxOptions ?? Platform.isLinux) ...[
          const SizedBox(height: 18),
          Material(
            color: NewChatColors.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
              side: BorderSide(color: NewChatColors.outline),
            ),
            clipBehavior: Clip.antiAlias,
            child: ExpansionTile(
              key: const ValueKey('linux-share-advanced'),
              initiallyExpanded: blockMessage != null,
              shape: const Border(),
              collapsedShape: const Border(),
              tilePadding: const EdgeInsets.symmetric(
                horizontal: 18,
                vertical: 4,
              ),
              childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              title: const Text(
                'Advanced Linux options',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
              ),
              subtitle: Text(
                'Wayland and X11 capture. Auto works for most people. '
                'This doesn’t change your desktop session.',
                style: TextStyle(color: NewChatColors.textMuted, fontSize: 12),
              ),
              children: [
                const SizedBox(height: 8),
                SettingsCard(
                  title: 'Session detection',
                  subtitle:
                      'Yappa auto-detects the current Linux session every time screen share is started.',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 10,
                        runSpacing: 10,
                        children: [
                          const SettingsStatusPill(
                            label: 'Linux build',
                            active: true,
                          ),
                          SettingsStatusPill(
                            label: 'Detected: $detectedSession',
                            active: detectedSession != 'Unknown',
                          ),
                          SettingsStatusPill(
                            label: effectivePath,
                            active: blockMessage == null,
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      Text(
                        detectedSession == 'Wayland'
                            ? 'Wayland uses the desktop portal chooser directly, so the system picker is expected to own the final share selection.'
                            : detectedSession == 'X11'
                            ? 'X11 now uses the native Linux share flow in Auto mode first, with a legacy X11 fallback only when Yappa needs it.'
                            : 'Yappa could not confidently detect the desktop session, so Auto will fall back to the safest built-in path.',
                        style: TextStyle(
                          color: NewChatColors.textMuted,
                          fontSize: 12,
                          height: 1.45,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                SettingsCard(
                  title: 'Linux screen share backend',
                  subtitle:
                      'Pick how Yappa should behave before it attempts Linux screen capture.',
                  headerTrailing: _saving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : null,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 12,
                        runSpacing: 12,
                        children: [
                          ChoiceChip(
                            label: const Text('Auto'),
                            selected:
                                backend == YappaLinuxScreenShareBackend.auto,
                            onSelected: _saving
                                ? null
                                : (_) => _setBackend(
                                    YappaLinuxScreenShareBackend.auto,
                                  ),
                          ),
                          ChoiceChip(
                            label: const Text('Native Linux capture'),
                            selected:
                                backend ==
                                YappaLinuxScreenShareBackend.nativePortal,
                            onSelected: _saving
                                ? null
                                : (_) => _setBackend(
                                    YappaLinuxScreenShareBackend.nativePortal,
                                  ),
                          ),
                          ChoiceChip(
                            label: const Text('X11 only'),
                            selected:
                                backend == YappaLinuxScreenShareBackend.x11Only,
                            onSelected: _saving
                                ? null
                                : (_) => _setBackend(
                                    YappaLinuxScreenShareBackend.x11Only,
                                  ),
                          ),
                          ChoiceChip(
                            label: const Text('Disable on Wayland'),
                            selected:
                                backend ==
                                YappaLinuxScreenShareBackend.disableOnWayland,
                            onSelected: _saving
                                ? null
                                : (_) => _setBackend(
                                    YappaLinuxScreenShareBackend
                                        .disableOnWayland,
                                  ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      Text(
                        backendSummary(),
                        style: TextStyle(
                          color: NewChatColors.textMuted,
                          height: 1.45,
                        ),
                      ),
                      if (blockMessage != null) ...[
                        const SizedBox(height: 12),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: const Color(0x221B2433),
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: const Color(0x55FFB4BF)),
                          ),
                          child: Text(
                            blockMessage,
                            style: const TextStyle(
                              color: Color(0xFFFFC6CF),
                              height: 1.4,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
