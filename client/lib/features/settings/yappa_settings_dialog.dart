import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../data/audio_preferences.dart';
import '../../data/system_fonts.dart';
import '../../data/video_preferences.dart';
import '../updates/app_update_controller.dart';

/// The pages of App Settings, in sidebar order.
enum YappaSettingsPage {
  appearance(
    label: 'Appearance',
    hint: 'Accent color and font',
    icon: Icons.palette_outlined,
    description: 'Pick a color and font for Yappa. Changes apply right away.',
  ),
  audio(
    label: 'Voice & audio',
    hint: 'Mic, speakers, push to talk',
    icon: Icons.mic_none_rounded,
    description:
        'Choose your devices, how your voice is sent, and how sensitive your microphone is.',
  ),
  video(
    label: 'Screen share',
    hint: 'Quality and capture',
    icon: Icons.screen_share_outlined,
    description: 'Control how your screen looks to others when you share it.',
  ),
  updates(
    label: 'Updates',
    hint: 'Automatic updates',
    icon: Icons.system_update_alt_rounded,
    description: 'Keep Yappa up to date without hunting for downloads.',
  ),
  about(
    label: 'About',
    hint: 'Version and what’s new',
    icon: Icons.info_outline_rounded,
    description: 'Your Yappa version and the latest release notes.',
  );

  final String label;
  final String hint;
  final IconData icon;
  final String description;

  const YappaSettingsPage({
    required this.label,
    required this.hint,
    required this.icon,
    required this.description,
  });
}

/// Remembers the last page so reopening settings returns to it.
YappaSettingsPage _lastSettingsPage = YappaSettingsPage.appearance;

Future<void> showYappaSettingsDialog({
  required BuildContext context,
  required AppState appState,
  required VoidCallback onThemeChanged,
  YappaSettingsPage? initialPage,
}) async {
  await YappaAudioPreferences.load();
  await YappaVideoPreferences.load();

  if (!context.mounted) return;

  var selected = initialPage ?? _lastSettingsPage;

  await showDialog<void>(
    context: context,
    barrierDismissible: true,
    builder: (dialogContext) {
      return StatefulBuilder(
        builder: (dialogContext, setDialogState) {
          void refreshAll() {
            setDialogState(() {});
            onThemeChanged();
          }

          void select(YappaSettingsPage page) {
            _lastSettingsPage = page;
            setDialogState(() => selected = page);
          }

          return YappaSettingsPanel(
            selected: selected,
            onSelect: select,
            onClose: () => Navigator.of(dialogContext).pop(),
            pageBuilder: (page) => switch (page) {
              YappaSettingsPage.appearance => YappaAppearanceSettings(
                onChanged: refreshAll,
              ),
              YappaSettingsPage.audio => _AudioSettingsTab(
                appState: appState,
                onChanged: refreshAll,
              ),
              YappaSettingsPage.video =>
                Platform.isLinux
                    ? const _VideoSettingsTab()
                    : const _SettingsPlaceholderTab(
                        title: 'More screen share options are coming',
                        description:
                            'Screen sharing on this platform uses the best available quality automatically.',
                        icon: Icons.screen_share_rounded,
                      ),
              YappaSettingsPage.updates => const YappaUpdateSettings(),
              YappaSettingsPage.about => const _InfoSettingsTab(),
            },
          );
        },
      );
    },
  );
}

/// The App Settings frame: a sidebar of pages and the selected page.
class YappaSettingsPanel extends StatelessWidget {
  final YappaSettingsPage selected;
  final ValueChanged<YappaSettingsPage> onSelect;
  final VoidCallback onClose;
  final Widget Function(YappaSettingsPage page) pageBuilder;

  const YappaSettingsPanel({
    super.key,
    required this.selected,
    required this.onSelect,
    required this.onClose,
    required this.pageBuilder,
  });

  @override
  Widget build(BuildContext context) {
    final updates = AppUpdateScope.maybeOf(context);
    final updateWaiting =
        updates != null &&
        (updates.stage == AppUpdateStage.available ||
            updates.stage == AppUpdateStage.failed);

    return Dialog(
      insetPadding: const EdgeInsets.all(24),
      backgroundColor: Colors.transparent,
      child: Container(
        width: 1100,
        height: 720,
        decoration: BoxDecoration(
          color: NewChatColors.panel,
          borderRadius: BorderRadius.circular(26),
          border: Border.all(color: NewChatColors.outline),
          boxShadow: const [
            BoxShadow(
              color: Color(0x66000000),
              blurRadius: 40,
              offset: Offset(0, 18),
            ),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: Row(
          children: [
            Container(
              width: 244,
              decoration: BoxDecoration(
                color: NewChatColors.panelAlt,
                border: Border(right: BorderSide(color: NewChatColors.outline)),
              ),
              padding: const EdgeInsets.fromLTRB(14, 22, 14, 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Row(
                      children: [
                        Icon(
                          Icons.settings_rounded,
                          size: 20,
                          color: NewChatColors.accentGlow,
                        ),
                        const SizedBox(width: 10),
                        const Expanded(
                          child: Text(
                            'App Settings',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                  Expanded(
                    child: ListView(
                      padding: EdgeInsets.zero,
                      children: [
                        for (final page in YappaSettingsPage.values)
                          _SettingsSidebarItem(
                            key: ValueKey('settings-nav-${page.name}'),
                            label: page.label,
                            hint: page.hint,
                            icon: page.icon,
                            selected: page == selected,
                            badge:
                                page == YappaSettingsPage.updates &&
                                updateWaiting,
                            onTap: () => onSelect(page),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(30, 22, 18, 22),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                selected.label,
                                style: const TextStyle(
                                  fontSize: 24,
                                  fontWeight: FontWeight.w900,
                                  letterSpacing: -0.3,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                selected.description,
                                style: TextStyle(
                                  color: NewChatColors.textMuted,
                                  height: 1.35,
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: 'Close (Esc)',
                          onPressed: onClose,
                          icon: const Icon(Icons.close_rounded),
                        ),
                      ],
                    ),
                    const SizedBox(height: 18),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.only(right: 12),
                        child: KeyedSubtree(
                          key: ValueKey('settings-page-${selected.name}'),
                          child: pageBuilder(selected),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SettingsSidebarItem extends StatelessWidget {
  final String label;
  final String hint;
  final IconData icon;
  final bool selected;
  final bool badge;
  final VoidCallback onTap;

  const _SettingsSidebarItem({
    super.key,
    required this.label,
    required this.hint,
    required this.icon,
    required this.selected,
    required this.onTap,
    this.badge = false,
  });

  @override
  Widget build(BuildContext context) {
    final background = selected ? NewChatColors.surface : Colors.transparent;
    final borderColor = selected ? NewChatColors.outline : Colors.transparent;
    final foreground = selected ? Colors.white : NewChatColors.textMuted;

    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          mouseCursor: SystemMouseCursors.click,
          borderRadius: BorderRadius.circular(14),
          hoverColor: const Color(0x0FFFFFFF),
          child: Ink(
            padding: const EdgeInsets.fromLTRB(10, 9, 10, 9),
            decoration: BoxDecoration(
              color: background,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: borderColor),
            ),
            child: Row(
              children: [
                Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: selected
                        ? NewChatColors.accent.withValues(alpha: 0.55)
                        : NewChatColors.surface,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  alignment: Alignment.center,
                  child: Icon(
                    icon,
                    size: 18,
                    color: selected ? Colors.white : NewChatColors.textMuted,
                  ),
                ),
                const SizedBox(width: 11),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: foreground,
                          fontSize: 14,
                          fontWeight: selected
                              ? FontWeight.w800
                              : FontWeight.w700,
                        ),
                      ),
                      Text(
                        hint,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: NewChatColors.textMuted,
                          fontSize: 11.5,
                          height: 1.3,
                        ),
                      ),
                    ],
                  ),
                ),
                if (badge)
                  Container(
                    width: 9,
                    height: 9,
                    decoration: BoxDecoration(
                      color: NewChatColors.success,
                      shape: BoxShape.circle,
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

// ---------------------------------------------------------------------------
// Appearance

class _AccentPresetInfo {
  final YappaAccentPreset preset;
  final String label;
  final Color color;

  const _AccentPresetInfo(this.preset, this.label, this.color);
}

const List<_AccentPresetInfo> _accentPresets = [
  _AccentPresetInfo(YappaAccentPreset.crimson, 'Crimson', Color(0xFFDA5368)),
  _AccentPresetInfo(YappaAccentPreset.violet, 'Violet', Color(0xFFB07DFF)),
  _AccentPresetInfo(YappaAccentPreset.ocean, 'Ocean', Color(0xFF54C7EC)),
  _AccentPresetInfo(YappaAccentPreset.emerald, 'Emerald', Color(0xFF55D28E)),
  _AccentPresetInfo(YappaAccentPreset.amber, 'Amber', Color(0xFFFFB347)),
];

/// Accent color and font, laid out to fit the settings page without
/// scrolling at the dialog's normal size.
class YappaAppearanceSettings extends StatefulWidget {
  final VoidCallback onChanged;

  const YappaAppearanceSettings({super.key, required this.onChanged});

  @override
  State<YappaAppearanceSettings> createState() =>
      _YappaAppearanceSettingsState();
}

class _YappaAppearanceSettingsState extends State<YappaAppearanceSettings> {
  late HSVColor _hsv;
  final TextEditingController _hexController = TextEditingController();
  final FocusNode _hexFocus = FocusNode();
  Timer? _commitTimer;
  DateTime _lastCommit = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void initState() {
    super.initState();
    _loadFromTheme();
  }

  @override
  void dispose() {
    _commitTimer?.cancel();
    _hexController.dispose();
    _hexFocus.dispose();
    super.dispose();
  }

  void _loadFromTheme() {
    final source = YappaAppearance.accentPreset == YappaAccentPreset.custom
        ? YappaAppearance.customAccentGlow
        : NewChatColors.accentGlow;
    _hsv = HSVColor.fromColor(source);
    _syncHex();
  }

  void _syncHex() {
    if (_hexFocus.hasFocus) return;
    _hexController.text = YappaAppearance.colorToRgbHex(_hsv.toColor());
  }

  Future<void> _setPreset(YappaAccentPreset preset) async {
    _commitTimer?.cancel();
    await YappaAppearance.setAccentPreset(preset);
    if (!mounted) return;
    setState(_loadFromTheme);
    widget.onChanged();
  }

  /// Updates the picker immediately and applies the accent to the app at
  /// most every ~100 ms while dragging, then once more when [finished].
  void _pick(HSVColor next, {bool finished = false}) {
    setState(() {
      _hsv = next;
      _syncHex();
    });
    _commitTimer?.cancel();
    final now = DateTime.now();
    if (finished || now.difference(_lastCommit).inMilliseconds >= 100) {
      unawaited(_commit());
    } else {
      _commitTimer = Timer(const Duration(milliseconds: 100), _commit);
    }
  }

  Future<void> _commit() async {
    _lastCommit = DateTime.now();
    await YappaAppearance.setCustomAccentColor(_hsv.toColor());
    if (!mounted) return;
    widget.onChanged();
  }

  void _submitHex(String text) {
    final parsed = YappaAppearance.parseColorHex(text);
    if (parsed == null) {
      setState(() {});
      return;
    }
    _pick(HSVColor.fromColor(parsed), finished: true);
  }

  Future<void> _chooseFont() async {
    final choice = await showYappaFontPicker(context);
    if (choice == null) return;
    if (choice.family != null) {
      await YappaAppearance.setFontFamily(choice.family);
    } else {
      await YappaAppearance.setFontPreset(choice.preset!);
    }
    if (!mounted) return;
    setState(() {});
    widget.onChanged();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide =
            constraints.maxWidth >= 700 && constraints.maxHeight >= 470;
        final accent = _buildAccentCard();
        final font = _buildFontCard();
        if (wide) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(flex: 13, child: accent),
              const SizedBox(width: 16),
              Expanded(flex: 10, child: font),
            ],
          );
        }
        return SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [accent, const SizedBox(height: 16), font],
          ),
        );
      },
    );
  }

  Widget _buildAccentCard() {
    final isCustom = YappaAppearance.accentPreset == YappaAccentPreset.custom;
    final picked = _hsv.toColor();
    final shades = YappaAppearance.accentShades(picked);
    final hexValid = YappaAppearance.parseColorHex(_hexController.text) != null;

    return _SettingsCard(
      title: 'Accent color',
      subtitle: 'Choose a preset or pick any color on the wheel.',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              for (final info in _accentPresets)
                _AccentSwatch(
                  key: ValueKey('accent-${info.preset.name}'),
                  label: info.label,
                  color: info.color,
                  selected: YappaAppearance.accentPreset == info.preset,
                  onTap: () => _setPreset(info.preset),
                ),
              _AccentSwatch(
                key: const ValueKey('accent-custom'),
                label: 'Custom',
                color: YappaAppearance.customAccentGlow,
                selected: isCustom,
                rainbow: true,
                onTap: () => _setPreset(YappaAccentPreset.custom),
              ),
            ],
          ),
          const SizedBox(height: 18),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              YappaColorWheel(
                key: const ValueKey('accent-color-wheel'),
                color: _hsv,
                size: 228,
                onChanged: (next) => _pick(next),
                onChangeEnd: (next) => _pick(next, finished: true),
              ),
              const SizedBox(width: 20),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const _FieldLabel('Brightness'),
                    const SizedBox(height: 8),
                    _GradientSlider(
                      key: const ValueKey('accent-brightness'),
                      value: _hsv.value,
                      colors: [Colors.black, _hsv.withValue(1).toColor()],
                      onChanged: (v) => _pick(_hsv.withValue(v)),
                      onChangeEnd: (v) =>
                          _pick(_hsv.withValue(v), finished: true),
                    ),
                    const SizedBox(height: 16),
                    const _FieldLabel('Hex code'),
                    const SizedBox(height: 8),
                    SizedBox(
                      height: 44,
                      child: TextField(
                        key: const ValueKey('accent-hex'),
                        controller: _hexController,
                        focusNode: _hexFocus,
                        maxLength: 7,
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                        inputFormatters: [
                          FilteringTextInputFormatter.allow(
                            RegExp(r'[#0-9a-fA-F]'),
                          ),
                        ],
                        decoration: InputDecoration(
                          counterText: '',
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 12,
                          ),
                          prefixIcon: Padding(
                            padding: const EdgeInsets.all(10),
                            child: Container(
                              width: 20,
                              height: 20,
                              decoration: BoxDecoration(
                                color: picked,
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(
                                  color: NewChatColors.outline,
                                ),
                              ),
                            ),
                          ),
                          prefixIconConstraints: const BoxConstraints(
                            minWidth: 40,
                          ),
                          errorText: hexValid ? null : '',
                          errorStyle: const TextStyle(height: 0, fontSize: 0),
                        ),
                        onChanged: (text) {
                          final parsed = YappaAppearance.parseColorHex(text);
                          if (parsed != null &&
                              text.replaceFirst('#', '').length == 6) {
                            _pick(HSVColor.fromColor(parsed), finished: true);
                          } else {
                            setState(() {});
                          }
                        },
                        onSubmitted: _submitHex,
                        onTapOutside: (_) {
                          _hexFocus.unfocus();
                          setState(_syncHex);
                        },
                      ),
                    ),
                    const SizedBox(height: 16),
                    const _FieldLabel('Shades Yappa uses'),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        _ShadeChip(color: shades.accent, label: 'Buttons'),
                        const SizedBox(width: 8),
                        _ShadeChip(color: shades.accentSoft, label: 'Hover'),
                        const SizedBox(width: 8),
                        _ShadeChip(color: shades.accentGlow, label: 'Glow'),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildFontCard() {
    final family = YappaAppearance.currentFontFamily;
    return _SettingsCard(
      title: 'Font',
      subtitle: 'Use any font installed on this computer.',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Material(
            color: NewChatColors.panelAlt,
            borderRadius: BorderRadius.circular(14),
            child: InkWell(
              key: const ValueKey('font-picker-button'),
              borderRadius: BorderRadius.circular(14),
              onTap: _chooseFont,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: NewChatColors.outline),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.text_fields_rounded,
                      size: 20,
                      color: NewChatColors.textMuted,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        YappaAppearance.currentFontLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontFamily: family,
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    Icon(
                      Icons.unfold_more_rounded,
                      color: NewChatColors.textMuted,
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 18),
          const _FieldLabel('Preview'),
          const SizedBox(height: 8),
          const _AppearancePreview(),
        ],
      ),
    );
  }
}

class _FieldLabel extends StatelessWidget {
  final String text;

  const _FieldLabel(this.text);

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: TextStyle(
        color: NewChatColors.textMuted,
        fontSize: 12,
        fontWeight: FontWeight.w800,
        letterSpacing: 0.3,
      ),
    );
  }
}

class _AccentSwatch extends StatelessWidget {
  final String label;
  final Color color;
  final bool selected;
  final bool rainbow;
  final VoidCallback onTap;

  const _AccentSwatch({
    super.key,
    required this.label,
    required this.color,
    required this.selected,
    required this.onTap,
    this.rainbow = false,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: label,
      child: Semantics(
        button: true,
        selected: selected,
        label: '$label accent',
        child: GestureDetector(
          onTap: onTap,
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              width: 40,
              height: 40,
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                border: Border.all(
                  color: selected ? Colors.white : Colors.transparent,
                  width: 2,
                ),
              ),
              child: Container(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: rainbow ? null : color,
                  gradient: rainbow
                      ? const SweepGradient(
                          colors: [
                            Color(0xFFFF4D4D),
                            Color(0xFFFFD84D),
                            Color(0xFF4DFF88),
                            Color(0xFF4DD2FF),
                            Color(0xFF8C4DFF),
                            Color(0xFFFF4DD2),
                            Color(0xFFFF4D4D),
                          ],
                        )
                      : null,
                ),
                alignment: Alignment.center,
                child: rainbow
                    ? Container(
                        width: 16,
                        height: 16,
                        decoration: BoxDecoration(
                          color: color,
                          shape: BoxShape.circle,
                          border: Border.all(color: Colors.white, width: 1.5),
                        ),
                      )
                    : selected
                    ? const Icon(
                        Icons.check_rounded,
                        size: 18,
                        color: Colors.white,
                      )
                    : null,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ShadeChip extends StatelessWidget {
  final Color color;
  final String label;

  const _ShadeChip({required this.color, required this.label});

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Column(
        children: [
          Container(
            height: 22,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(7),
              border: Border.all(color: NewChatColors.outline),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            label,
            style: TextStyle(color: NewChatColors.textMuted, fontSize: 11),
          ),
        ],
      ),
    );
  }
}

class _AppearancePreview extends StatelessWidget {
  const _AppearancePreview();

  @override
  Widget build(BuildContext context) {
    final family = YappaAppearance.currentFontFamily;
    final base = TextStyle(fontFamily: family);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: NewChatColors.background,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: NewChatColors.outline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              CircleAvatar(
                radius: 17,
                backgroundColor: NewChatColors.accentSoft,
                child: Text(
                  'Y',
                  style: base.copyWith(
                    color: Colors.white,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Yappa',
                      style: base.copyWith(
                        color: NewChatColors.accentGlow,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'The quick brown fox jumps over the lazy dog. 0123456789',
                      style: base.copyWith(height: 1.4),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              FilledButton(
                onPressed: () {},
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 10,
                  ),
                ),
                child: Text('Send', style: base),
              ),
              const SizedBox(width: 10),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: NewChatColors.accentGlow),
                ),
                child: Text(
                  '# general',
                  style: base.copyWith(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// A hue and saturation disc. Angle is hue (red at the right, clockwise) and
/// distance from the center is saturation. The disc is always drawn at full
/// brightness so it stays easy to read; the marker shows the actual color.
class YappaColorWheel extends StatelessWidget {
  final HSVColor color;
  final double size;
  final ValueChanged<HSVColor> onChanged;
  final ValueChanged<HSVColor>? onChangeEnd;

  const YappaColorWheel({
    super.key,
    required this.color,
    required this.onChanged,
    this.onChangeEnd,
    this.size = 200,
  });

  /// The color at [position] inside a wheel of [size], keeping [current]'s
  /// brightness. Points outside the disc clamp to its edge.
  static HSVColor colorAt(Offset position, double size, HSVColor current) {
    final radius = size / 2;
    final dx = position.dx - radius;
    final dy = position.dy - radius;
    final distance = math.sqrt(dx * dx + dy * dy);
    var hue = math.atan2(dy, dx) * 180 / math.pi;
    if (hue < 0) hue += 360;
    final saturation = (distance / radius).clamp(0.0, 1.0);
    return HSVColor.fromAHSV(1, hue % 360, saturation, current.value);
  }

  @override
  Widget build(BuildContext context) {
    HSVColor at(Offset local) => colorAt(local, size, color);

    return Semantics(
      label: 'Color wheel',
      value: YappaAppearance.colorToRgbHex(color.toColor()),
      child: MouseRegion(
        cursor: SystemMouseCursors.precise,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanDown: (d) => onChanged(at(d.localPosition)),
          onPanUpdate: (d) => onChanged(at(d.localPosition)),
          onPanEnd: (_) => onChangeEnd?.call(color),
          onTapUp: (d) => onChangeEnd?.call(at(d.localPosition)),
          child: SizedBox.square(
            dimension: size,
            child: CustomPaint(painter: _ColorWheelPainter(color)),
          ),
        ),
      ),
    );
  }
}

class _ColorWheelPainter extends CustomPainter {
  final HSVColor color;

  _ColorWheelPainter(this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.shortestSide / 2;
    final rect = Rect.fromCircle(center: center, radius: radius);

    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..shader = SweepGradient(
          colors: [
            for (var h = 0; h <= 360; h += 30)
              HSVColor.fromAHSV(1, h % 360, 1, 1).toColor(),
          ],
        ).createShader(rect),
    );
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..shader = const RadialGradient(
          colors: [Colors.white, Color(0x00FFFFFF)],
        ).createShader(rect),
    );
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = NewChatColors.outline,
    );

    final angle = color.hue * math.pi / 180;
    final marker =
        center +
        Offset(math.cos(angle), math.sin(angle)) * (color.saturation * radius);
    canvas.drawCircle(marker, 10, Paint()..color = color.toColor());
    canvas.drawCircle(
      marker,
      10,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..color = Colors.white,
    );
    canvas.drawCircle(
      marker,
      11.5,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = const Color(0x66000000),
    );
  }

  @override
  bool shouldRepaint(_ColorWheelPainter oldDelegate) =>
      oldDelegate.color != color;
}

/// A horizontal 0..1 slider drawn over a color gradient.
class _GradientSlider extends StatelessWidget {
  final double value;
  final List<Color> colors;
  final ValueChanged<double> onChanged;
  final ValueChanged<double>? onChangeEnd;

  const _GradientSlider({
    super.key,
    required this.value,
    required this.colors,
    required this.onChanged,
    this.onChangeEnd,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        double at(Offset local) => (local.dx / width).clamp(0.0, 1.0);
        final thumbLeft = (value.clamp(0.0, 1.0) * width - 11).clamp(
          -11.0,
          width - 11,
        );
        return MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onHorizontalDragDown: (d) => onChanged(at(d.localPosition)),
            onHorizontalDragUpdate: (d) => onChanged(at(d.localPosition)),
            onHorizontalDragEnd: (_) => onChangeEnd?.call(value),
            onTapUp: (d) => onChangeEnd?.call(at(d.localPosition)),
            child: SizedBox(
              height: 26,
              child: Stack(
                clipBehavior: Clip.none,
                alignment: Alignment.centerLeft,
                children: [
                  Container(
                    height: 14,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(999),
                      gradient: LinearGradient(colors: colors),
                      border: Border.all(color: NewChatColors.outline),
                    ),
                  ),
                  Positioned(
                    left: thumbLeft,
                    child: Container(
                      width: 22,
                      height: 22,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: Color.lerp(
                          colors.first,
                          colors.last,
                          value.clamp(0.0, 1.0),
                        ),
                        border: Border.all(color: Colors.white, width: 3),
                        boxShadow: const [
                          BoxShadow(color: Color(0x66000000), blurRadius: 4),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// What the font picker returned: an installed [family], or a built-in
/// [preset].
class YappaFontChoice {
  final String? family;
  final YappaFontPreset? preset;

  const YappaFontChoice.family(String this.family) : preset = null;
  const YappaFontChoice.preset(YappaFontPreset this.preset) : family = null;
}

/// A searchable list of the fonts installed on this computer, each shown in
/// its own typeface.
Future<YappaFontChoice?> showYappaFontPicker(
  BuildContext context, {
  Future<List<String>> Function()? loadFamilies,
}) {
  return showDialog<YappaFontChoice>(
    context: context,
    builder: (context) => _FontPickerDialog(
      loadFamilies: loadFamilies ?? SystemFonts.installedFamilies,
    ),
  );
}

class _FontPickerDialog extends StatefulWidget {
  final Future<List<String>> Function() loadFamilies;

  const _FontPickerDialog({required this.loadFamilies});

  @override
  State<_FontPickerDialog> createState() => _FontPickerDialogState();
}

class _FontPickerDialogState extends State<_FontPickerDialog> {
  late final Future<List<String>> _families = widget.loadFamilies();
  String _query = '';

  static const _builtIns = [
    (YappaFontPreset.system, 'Default', null),
    (YappaFontPreset.serif, 'Serif', 'serif'),
    (YappaFontPreset.monospace, 'Monospace', 'monospace'),
  ];

  @override
  Widget build(BuildContext context) {
    final currentFamily = YappaAppearance.fontFamily;
    final query = _query.trim().toLowerCase();

    return Dialog(
      backgroundColor: NewChatColors.panel,
      insetPadding: const EdgeInsets.all(32),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(22),
        side: BorderSide(color: NewChatColors.outline),
      ),
      child: SizedBox(
        width: 460,
        height: 560,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 18, 18, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Choose a font',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                key: const ValueKey('font-search'),
                autofocus: true,
                decoration: const InputDecoration(
                  hintText: 'Search fonts',
                  prefixIcon: Icon(Icons.search_rounded),
                  isDense: true,
                ),
                onChanged: (value) => setState(() => _query = value),
              ),
              const SizedBox(height: 12),
              Expanded(
                child: FutureBuilder<List<String>>(
                  future: _families,
                  builder: (context, snapshot) {
                    final loading =
                        snapshot.connectionState != ConnectionState.done;
                    final installed = (snapshot.data ?? const <String>[])
                        .where((f) => f.toLowerCase().contains(query))
                        .toList();
                    final builtIns = _builtIns
                        .where((b) => b.$2.toLowerCase().contains(query))
                        .toList();

                    final rows = <Widget>[
                      if (builtIns.isNotEmpty) const _FontSection('Built in'),
                      for (final b in builtIns)
                        _FontRow(
                          name: b.$2,
                          family: b.$3,
                          selected:
                              currentFamily == null &&
                              YappaAppearance.fontPreset == b.$1,
                          onTap: () => Navigator.of(
                            context,
                          ).pop(YappaFontChoice.preset(b.$1)),
                        ),
                      const _FontSection('Installed on this computer'),
                    ];

                    return ListView.builder(
                      itemCount:
                          rows.length +
                          (loading || installed.isEmpty ? 1 : installed.length),
                      itemBuilder: (context, index) {
                        if (index < rows.length) return rows[index];
                        if (loading) {
                          return const Padding(
                            padding: EdgeInsets.all(20),
                            child: Center(child: CircularProgressIndicator()),
                          );
                        }
                        if (installed.isEmpty) {
                          return Padding(
                            padding: const EdgeInsets.all(14),
                            child: Text(
                              query.isEmpty
                                  ? 'Yappa couldn’t list the fonts on this computer.'
                                  : 'No installed fonts match “$_query”.',
                              style: TextStyle(color: NewChatColors.textMuted),
                            ),
                          );
                        }
                        final family = installed[index - rows.length];
                        return _FontRow(
                          name: family,
                          family: family,
                          selected:
                              currentFamily?.toLowerCase() ==
                              family.toLowerCase(),
                          onTap: () => Navigator.of(
                            context,
                          ).pop(YappaFontChoice.family(family)),
                        );
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FontSection extends StatelessWidget {
  final String title;

  const _FontSection(this.title);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 10, 10, 6),
      child: Text(
        title.toUpperCase(),
        style: TextStyle(
          color: NewChatColors.textMuted,
          fontSize: 11,
          fontWeight: FontWeight.w900,
          letterSpacing: 0.7,
        ),
      ),
    );
  }
}

class _FontRow extends StatelessWidget {
  final String name;
  final String? family;
  final bool selected;
  final VoidCallback onTap;

  const _FontRow({
    required this.name,
    required this.family,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? NewChatColors.surface : Colors.transparent,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontFamily: family, fontSize: 15),
                ),
              ),
              if (selected)
                Icon(
                  Icons.check_rounded,
                  size: 18,
                  color: NewChatColors.accentGlow,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Updates

/// The Updates page: automatic update opt-in, current version and a manual
/// check. Reads the app's updater from [AppUpdateScope].
class YappaUpdateSettings extends StatelessWidget {
  const YappaUpdateSettings({super.key});

  static final Uri releasesPage = Uri.parse(
    'https://github.com/CtrlAltForgot/Yappa/releases',
  );

  @override
  Widget build(BuildContext context) {
    final updates = AppUpdateScope.maybeOf(context);
    final canUpdate = updates?.canUpdate ?? false;

    return ListView(
      children: [
        _SettingsCard(
          title: 'Automatic updates',
          child: SwitchListTile.adaptive(
            key: const ValueKey('auto-update-switch'),
            value: updates?.autoInstall ?? false,
            onChanged: updates == null || !canUpdate
                ? null
                : (value) => updates.setAutoInstall(value),
            contentPadding: EdgeInsets.zero,
            title: const Text(
              'Install updates automatically',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
            subtitle: Text(
              'When a new version is out, Yappa downloads it, checks it, and '
              'restarts to finish. It waits until you leave a voice call.',
              style: TextStyle(color: NewChatColors.textMuted, height: 1.35),
            ),
          ),
        ),
        const SizedBox(height: 16),
        _SettingsCard(
          title: 'This version',
          child: _UpdateStatus(updates: updates),
        ),
        const SizedBox(height: 16),
        Text(
          'Yappa is in early testing. Updates come from the test releases '
          'published on GitHub and are checked against their published '
          'checksum before installing.',
          style: TextStyle(
            color: NewChatColors.textMuted,
            fontSize: 12,
            height: 1.45,
          ),
        ),
      ],
    );
  }
}

class _UpdateStatus extends StatelessWidget {
  final AppUpdateController? updates;

  const _UpdateStatus({required this.updates});

  @override
  Widget build(BuildContext context) {
    final updates = this.updates;
    if (updates == null || !updates.platformSupported) {
      return _statusRow(
        icon: Icons.info_outline_rounded,
        color: NewChatColors.textMuted,
        title: 'Updates aren’t available here',
        detail:
            'Yappa can update itself on Linux and Windows. Get new versions '
            'from the releases page.',
        action: _releasesButton(),
      );
    }
    if (!updates.started) {
      return const LinearProgressIndicator();
    }
    final build = updates.build;
    if (build == null) {
      return _statusRow(
        icon: Icons.construction_rounded,
        color: NewChatColors.warning,
        title: 'Development build',
        detail:
            'This copy of Yappa was built from source, so it can’t update '
            'itself. Packaged releases from GitHub can.',
        action: _releasesButton(),
      );
    }

    final version = build.version.isNotEmpty
        ? build.version
        : build.commit.substring(0, 7);
    final release = updates.release;
    final checked = updates.lastCheckAt;
    final checkedText = updates.checking
        ? 'Checking…'
        : checked == null
        ? 'Not checked yet'
        : updates.lastCheckFailed
        ? 'Couldn’t reach GitHub ${_ago(checked)}'
        : 'Checked ${_ago(checked)}';

    final Widget status = switch (updates.stage) {
      AppUpdateStage.available => _statusRow(
        icon: Icons.new_releases_rounded,
        color: NewChatColors.success,
        title: 'A new version is ready',
        detail: release?.tag ?? '',
        action: FilledButton.icon(
          key: const ValueKey('update-now'),
          onPressed: updates.installNow,
          icon: const Icon(Icons.download_rounded, size: 18),
          label: const Text('Update now'),
        ),
      ),
      AppUpdateStage.downloading => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _statusRow(
            icon: Icons.downloading_rounded,
            color: NewChatColors.info,
            title: 'Downloading ${release?.tag ?? 'update'}',
            detail: '${(updates.progress * 100).round()}%',
          ),
          const SizedBox(height: 10),
          LinearProgressIndicator(value: updates.progress),
        ],
      ),
      AppUpdateStage.installing => _statusRow(
        icon: Icons.restart_alt_rounded,
        color: NewChatColors.info,
        title: 'Installing',
        detail: 'Yappa will restart in a moment.',
      ),
      AppUpdateStage.failed => _statusRow(
        icon: Icons.error_outline_rounded,
        color: NewChatColors.warning,
        title: 'The update didn’t install',
        detail: updates.error ?? 'Try again, or download it manually.',
        action: FilledButton(
          onPressed: updates.installNow,
          child: const Text('Try again'),
        ),
      ),
      AppUpdateStage.hidden => _statusRow(
        icon: Icons.check_circle_rounded,
        color: NewChatColors.success,
        title: 'You’re up to date',
        detail: 'Running $version',
      ),
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        status,
        const SizedBox(height: 14),
        Divider(height: 1, color: NewChatColors.outline),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: Text(
                'Version $version · $checkedText',
                style: TextStyle(color: NewChatColors.textMuted, fontSize: 12),
              ),
            ),
            OutlinedButton.icon(
              key: const ValueKey('check-for-updates'),
              onPressed:
                  updates.checking ||
                      updates.stage == AppUpdateStage.downloading ||
                      updates.stage == AppUpdateStage.installing
                  ? null
                  : updates.checkNowFromSettings,
              icon: updates.checking
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('Check now'),
            ),
          ],
        ),
      ],
    );
  }

  static String _ago(DateTime time) {
    final diff = DateTime.now().difference(time);
    if (diff.inSeconds < 45) return 'just now';
    if (diff.inMinutes < 60) {
      return '${diff.inMinutes.clamp(1, 59)} min ago';
    }
    if (diff.inHours < 24) return '${diff.inHours} h ago';
    return '${diff.inDays} d ago';
  }

  static Widget _releasesButton() {
    return OutlinedButton.icon(
      onPressed: () => launchUrl(
        YappaUpdateSettings.releasesPage,
        mode: LaunchMode.externalApplication,
      ),
      icon: const Icon(Icons.open_in_new_rounded, size: 16),
      label: const Text('Releases'),
    );
  }

  static Widget _statusRow({
    required IconData icon,
    required Color color,
    required String title,
    required String detail,
    Widget? action,
  }) {
    return Row(
      children: [
        Icon(icon, color: color, size: 28),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 15,
                ),
              ),
              if (detail.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(detail, style: TextStyle(color: NewChatColors.textMuted)),
              ],
            ],
          ),
        ),
        if (action != null) ...[const SizedBox(width: 12), action],
      ],
    );
  }
}

class _AudioSettingsTab extends StatefulWidget {
  final AppState appState;
  final VoidCallback onChanged;

  const _AudioSettingsTab({required this.appState, required this.onChanged});

  @override
  State<_AudioSettingsTab> createState() => _AudioSettingsTabState();
}

class _AudioSettingsTabState extends State<_AudioSettingsTab> {
  bool _loadingDevices = true;
  List<MediaDeviceInfo> _inputDevices = const [];
  List<MediaDeviceInfo> _outputDevices = const [];
  bool _capturingBinding = false;

  @override
  void initState() {
    super.initState();
    _initAudioTab();
  }

  Future<void> _initAudioTab() async {
    await _loadDevices();

    try {
      await widget.appState.ensureMicInputPermission();
      await widget.appState.startMicInputCapture();
    } catch (_) {}
  }

  Future<void> _loadDevices() async {
    if (!mounted) return;
    setState(() {
      _loadingDevices = true;
    });

    try {
      await YappaAudioPreferences.load();
      final devices = await navigator.mediaDevices.enumerateDevices();
      final inputs = _uniqueDevices(
        devices.where((device) => device.kind == 'audioinput'),
      );
      final outputs = _uniqueDevices(
        devices.where((device) => device.kind == 'audiooutput'),
      );

      if (!mounted) return;
      setState(() {
        _inputDevices = inputs;
        _outputDevices = outputs;
        _loadingDevices = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _inputDevices = const [];
        _outputDevices = const [];
        _loadingDevices = false;
      });
    }
  }

  List<MediaDeviceInfo> _uniqueDevices(Iterable<MediaDeviceInfo> devices) {
    final seenIds = <String>{};
    return devices.where((device) {
      final id = device.deviceId.trim();
      return id.isNotEmpty && seenIds.add(id);
    }).toList();
  }

  String? _availableDeviceId(
    String? preferredId,
    List<MediaDeviceInfo> devices,
  ) {
    if (preferredId == null) {
      return null;
    }
    return devices.any((device) => device.deviceId == preferredId)
        ? preferredId
        : null;
  }

  Future<void> _run(Future<void> Function() action) async {
    await action();
    if (!mounted) return;
    setState(() {});
    widget.onChanged();
  }

  Future<void> _restartMicMonitor() async {
    try {
      await widget.appState.stopMicInputCapture();
    } catch (_) {}
    try {
      await widget.appState.startMicInputCapture();
    } catch (_) {}
  }

  String _deviceLabel(MediaDeviceInfo device, int index, String fallback) {
    final label = device.label.trim();
    if (label.isNotEmpty) return label;
    return '$fallback ${index + 1}';
  }

  String? _labelForPointerButtons(int buttons) {
    if ((buttons & kPrimaryMouseButton) != 0) {
      return 'Mouse 1';
    }
    if ((buttons & kSecondaryMouseButton) != 0) {
      return 'Mouse 2';
    }
    if ((buttons & kMiddleMouseButton) != 0) {
      return 'Mouse 3';
    }
    if ((buttons & kBackMouseButton) != 0) {
      return 'Mouse 4';
    }
    if ((buttons & kForwardMouseButton) != 0) {
      return 'Mouse 5';
    }
    return null;
  }

  String _labelForLogicalKey(LogicalKeyboardKey key) {
    final label = key.keyLabel.trim();
    if (label.isNotEmpty) return label;

    if (key == LogicalKeyboardKey.space) return 'Space';
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      return 'Enter';
    }
    if (key == LogicalKeyboardKey.escape) return 'Escape';
    if (key == LogicalKeyboardKey.tab) return 'Tab';
    if (key == LogicalKeyboardKey.backspace) return 'Backspace';
    if (key == LogicalKeyboardKey.shiftLeft) return 'Left Shift';
    if (key == LogicalKeyboardKey.shiftRight) return 'Right Shift';
    if (key == LogicalKeyboardKey.controlLeft) return 'Left Ctrl';
    if (key == LogicalKeyboardKey.controlRight) return 'Right Ctrl';
    if (key == LogicalKeyboardKey.altLeft) return 'Left Alt';
    if (key == LogicalKeyboardKey.altRight) return 'Right Alt';

    final debugName = key.debugName?.trim();
    if (debugName != null && debugName.isNotEmpty) {
      return debugName;
    }

    return 'Unknown Key';
  }

  Future<void> _capturePushToTalkKey() async {
    if (!mounted) return;

    setState(() {
      _capturingBinding = true;
    });

    final result = await showDialog<String>(
      context: context,
      barrierDismissible: true,
      useRootNavigator: false,
      builder: (keybindDialogContext) {
        final focusNode = FocusNode();

        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (focusNode.canRequestFocus) {
            focusNode.requestFocus();
          }
        });

        return Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (event) {
            final mouseLabel = _labelForPointerButtons(event.buttons);
            if (mouseLabel == null) return;
            Navigator.of(keybindDialogContext).pop(mouseLabel);
          },
          child: KeyboardListener(
            autofocus: true,
            focusNode: focusNode,
            onKeyEvent: (event) {
              if (event is! KeyDownEvent) return;
              final label = _labelForLogicalKey(event.logicalKey);
              Navigator.of(keybindDialogContext).pop(label);
            },
            child: AlertDialog(
              backgroundColor: NewChatColors.panel,
              title: const Text('Set Push to Talk Key'),
              content: const Text(
                'Press a keyboard key or mouse button to use for push to talk.',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(keybindDialogContext).pop(),
                  child: const Text('Cancel'),
                ),
              ],
            ),
          ),
        );
      },
    );

    if (!mounted) return;

    setState(() {
      _capturingBinding = false;
    });

    if (result == null || result.trim().isEmpty) return;

    await _run(() async {
      await YappaAudioPreferences.setPushToTalkKeyLabel(result);
    });
  }

  @override
  Widget build(BuildContext context) {
    final appState = widget.appState;
    final level = appState.micInputLevel.clamp(0.0, 1.0);
    final peak = appState.micInputPeak.clamp(0.0, 1.0);
    final threshold = appState.micInputThreshold.clamp(0.0, 0.95);
    final automatic = YappaAudioPreferences.automaticSensitivity;
    final talking = appState.micCaptureActive && appState.micVoiceDetected;
    final isPtt =
        YappaAudioPreferences.voiceInputMode == YappaVoiceInputMode.pushToTalk;

    return ListView(
      children: [
        _SettingsCard(
          title: 'Devices',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (_loadingDevices)
                const LinearProgressIndicator()
              else
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: DropdownButtonFormField<String?>(
                        isExpanded: true,
                        initialValue: _availableDeviceId(
                          YappaAudioPreferences.preferredInputDeviceId,
                          _inputDevices,
                        ),
                        items: [
                          const DropdownMenuItem<String?>(
                            value: null,
                            child: Text('System default microphone'),
                          ),
                          ...List.generate(_inputDevices.length, (index) {
                            final device = _inputDevices[index];
                            return DropdownMenuItem<String?>(
                              value: device.deviceId,
                              child: Text(
                                _deviceLabel(device, index, 'Microphone'),
                                overflow: TextOverflow.ellipsis,
                              ),
                            );
                          }),
                        ],
                        onChanged: (value) async {
                          await _run(() async {
                            await YappaAudioPreferences.setPreferredInputDeviceId(
                              value,
                            );
                            await _restartMicMonitor();
                          });
                        },
                        decoration: const InputDecoration(
                          labelText: 'Microphone',
                          prefixIcon: Icon(Icons.mic_rounded),
                        ),
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: DropdownButtonFormField<String?>(
                        isExpanded: true,
                        initialValue: _availableDeviceId(
                          YappaAudioPreferences.preferredOutputDeviceId,
                          _outputDevices,
                        ),
                        items: [
                          const DropdownMenuItem<String?>(
                            value: null,
                            child: Text('System default output'),
                          ),
                          ...List.generate(_outputDevices.length, (index) {
                            final device = _outputDevices[index];
                            return DropdownMenuItem<String?>(
                              value: device.deviceId,
                              child: Text(
                                _deviceLabel(device, index, 'Output'),
                                overflow: TextOverflow.ellipsis,
                              ),
                            );
                          }),
                        ],
                        onChanged: (value) async {
                          await _run(() async {
                            await YappaAudioPreferences.setPreferredOutputDeviceId(
                              value,
                            );
                          });
                        },
                        decoration: const InputDecoration(
                          labelText: 'Speakers or headphones',
                          prefixIcon: Icon(Icons.volume_up_rounded),
                        ),
                      ),
                    ),
                  ],
                ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        _SettingsCard(
          title: 'How your voice is sent',
          child: SegmentedButton<YappaVoiceInputMode>(
            key: const ValueKey('voice-input-mode'),
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(
                value: YappaVoiceInputMode.voiceActivityDetection,
                icon: Icon(Icons.graphic_eq_rounded, size: 18),
                label: Text('When I talk'),
              ),
              ButtonSegment(
                value: YappaVoiceInputMode.pushToTalk,
                icon: Icon(Icons.keyboard_rounded, size: 18),
                label: Text('Push to talk'),
              ),
              ButtonSegment(
                value: YappaVoiceInputMode.alwaysOn,
                icon: Icon(Icons.mic_rounded, size: 18),
                label: Text('Always on'),
              ),
            ],
            selected: {YappaAudioPreferences.voiceInputMode},
            onSelectionChanged: (selection) async {
              await _run(() async {
                await YappaAudioPreferences.setVoiceInputMode(selection.first);
              });
            },
          ),
        ),
        if (isPtt) ...[
          const SizedBox(height: 18),
          _SettingsCard(
            title: 'Push to talk key',
            subtitle:
                'Hold this key or mouse button while Yappa is focused to talk.',
            child: Row(
              children: [
                Expanded(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 14,
                    ),
                    decoration: BoxDecoration(
                      color: NewChatColors.panelAlt,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: NewChatColors.outline),
                    ),
                    child: Text(
                      YappaAudioPreferences.pushToTalkKeyLabel,
                      style: const TextStyle(fontWeight: FontWeight.w800),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                OutlinedButton.icon(
                  onPressed: _capturingBinding ? null : _capturePushToTalkKey,
                  icon: const Icon(Icons.keyboard_rounded, size: 18),
                  label: Text(_capturingBinding ? 'Waiting…' : 'Set key'),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 18),
        _SettingsCard(
          title: 'Microphone',
          headerTrailing: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: talking ? const Color(0x2643C083) : NewChatColors.panelAlt,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: talking ? NewChatColors.success : NewChatColors.outline,
              ),
            ),
            child: Text(
              !appState.micCaptureActive
                  ? 'Mic off'
                  : talking
                  ? 'Talking'
                  : 'Quiet',
              style: TextStyle(
                fontWeight: FontWeight.w800,
                fontSize: 12,
                color: talking ? Colors.white : NewChatColors.textMuted,
              ),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 12),
              _LevelBar(value: level, peak: peak, threshold: threshold),
              if (appState.micInputError?.trim().isNotEmpty == true) ...[
                const SizedBox(height: 8),
                Text(
                  appState.micInputError!,
                  style: const TextStyle(color: Color(0xFFFFB4BF)),
                ),
              ],
              const SizedBox(height: 18),
              Row(
                children: [
                  const SizedBox(
                    width: 92,
                    child: Text(
                      'Sensitivity',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                  SegmentedButton<bool>(
                    key: const ValueKey('mic-sensitivity-mode'),
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment<bool>(
                        value: true,
                        label: Text('Automatic'),
                      ),
                      ButtonSegment<bool>(value: false, label: Text('Manual')),
                    ],
                    selected: {automatic},
                    onSelectionChanged: (selection) async {
                      await _run(() async {
                        await YappaAudioPreferences.setAutomaticSensitivity(
                          selection.first,
                        );
                      });
                    },
                  ),
                ],
              ),
              AnimatedSize(
                duration: const Duration(milliseconds: 160),
                curve: Curves.easeOutCubic,
                alignment: Alignment.topCenter,
                child: automatic
                    ? const SizedBox(width: double.infinity)
                    : Padding(
                        padding: const EdgeInsets.only(top: 10),
                        child: _LabeledSliderRow(
                          label: 'Level',
                          value: YappaAudioPreferences.manualSensitivity,
                          min: 0.0,
                          max: 0.95,
                          displayText:
                              '${(YappaAudioPreferences.manualSensitivity * 100).round()}%',
                          onChanged: (value) async {
                            await _run(() async {
                              await YappaAudioPreferences.setManualSensitivity(
                                value,
                              );
                            });
                          },
                        ),
                      ),
              ),
              const SizedBox(height: 10),
              _LabeledSliderRow(
                label: 'Gain',
                value: YappaAudioPreferences.inputGain,
                min: 0.5,
                max: 3.0,
                displayText:
                    '${YappaAudioPreferences.inputGain.toStringAsFixed(2)}x',
                onChanged: (value) async {
                  await _run(() async {
                    await YappaAudioPreferences.setInputGain(value);
                  });
                },
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        _SettingsCard(
          title: 'Voice processing',
          subtitle:
              'Clean up echo and background noise, and keep your volume even.',
          child: Column(
            children: [
              SwitchListTile.adaptive(
                value: YappaAudioPreferences.echoCancellation,
                onChanged: (value) async {
                  await _run(() async {
                    await YappaAudioPreferences.setEchoCancellation(value);
                    await _restartMicMonitor();
                  });
                },
                contentPadding: EdgeInsets.zero,
                title: const Text('Echo cancellation'),
              ),
              SwitchListTile.adaptive(
                value: YappaAudioPreferences.noiseSuppression,
                onChanged: (value) async {
                  await _run(() async {
                    await YappaAudioPreferences.setNoiseSuppression(value);
                    await _restartMicMonitor();
                  });
                },
                contentPadding: EdgeInsets.zero,
                title: const Text('Noise suppression'),
              ),
              SwitchListTile.adaptive(
                value: YappaAudioPreferences.autoGainControl,
                onChanged: (value) async {
                  await _run(() async {
                    await YappaAudioPreferences.setAutoGainControl(value);
                    await _restartMicMonitor();
                  });
                },
                contentPadding: EdgeInsets.zero,
                title: const Text('Automatic gain control'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        _SettingsCard(
          title: 'Call connection',
          subtitle: 'Helpful when something sounds wrong during a call.',
          child: Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              _StatusPill(
                label: appState.voiceTransportInitialized
                    ? 'Transport ready'
                    : 'Not initialized',
                active: appState.voiceTransportInitialized,
              ),
              _StatusPill(
                label: appState.voiceTransportJoined
                    ? 'Joined voice'
                    : 'Not in voice',
                active: appState.voiceTransportJoined,
              ),
              _StatusPill(
                label: appState.voiceTransportMicrophoneReady
                    ? 'Mic ready'
                    : 'Mic not ready',
                active: appState.voiceTransportMicrophoneReady,
              ),
              _StatusPill(
                label: appState.voiceTransportRemoteAudioAttached
                    ? 'Remote audio attached'
                    : 'No remote audio',
                active: appState.voiceTransportRemoteAudioAttached,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _VideoSettingsTab extends StatefulWidget {
  const _VideoSettingsTab();

  @override
  State<_VideoSettingsTab> createState() => _VideoSettingsTabState();
}

class _VideoSettingsTabState extends State<_VideoSettingsTab> {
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
        _SettingsCard(
          title: 'Screen share quality',
          subtitle:
              'Choose the maximum capture quality. Yappa can reduce bitrate or delivered quality when the network cannot sustain this ceiling.',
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
                children: YappaScreenShareQuality.values
                    .map(
                      (value) => ChoiceChip(
                        label: Text(value.label),
                        selected: quality == value,
                        onSelected: _saving
                            ? null
                            : (_) => _setScreenShareQuality(value),
                      ),
                    )
                    .toList(),
              ),
              const SizedBox(height: 14),
              Text(
                quality.description,
                style: TextStyle(color: NewChatColors.textMuted, height: 1.45),
              ),
              const SizedBox(height: 8),
              Text(
                'Maximum upload: about ${(quality.maxBitrate / 1000000).round()} Mbps. The selection applies the next time screen sharing starts.',
                style: TextStyle(
                  color: NewChatColors.textMuted,
                  fontSize: 12,
                  height: 1.45,
                ),
              ),
            ],
          ),
        ),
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
              _SettingsCard(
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
                        const _StatusPill(label: 'Linux build', active: true),
                        _StatusPill(
                          label: 'Detected: $detectedSession',
                          active: detectedSession != 'Unknown',
                        ),
                        _StatusPill(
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
              _SettingsCard(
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
                                  YappaLinuxScreenShareBackend.disableOnWayland,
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
    );
  }
}

class _SettingsCard extends StatelessWidget {
  final String title;
  final String subtitle;
  final Widget child;
  final bool expandChild;
  final Widget? headerTrailing;

  const _SettingsCard({
    required this.title,
    this.subtitle = '',
    required this.child,
    this.expandChild = false,
    this.headerTrailing,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: NewChatColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: NewChatColors.outline),
      ),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: const TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 15,
                    ),
                  ),
                ),
                if (headerTrailing != null) ...[
                  const SizedBox(width: 12),
                  headerTrailing!,
                ],
              ],
            ),
            if (subtitle.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                subtitle,
                style: TextStyle(color: NewChatColors.textMuted, height: 1.35),
              ),
              const SizedBox(height: 14),
            ] else
              const SizedBox(height: 12),
            if (expandChild) Expanded(child: child) else child,
          ],
        ),
      ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  final String label;
  final bool active;

  const _StatusPill({required this.label, required this.active});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: active ? const Color(0x1F2A5E40) : NewChatColors.panelAlt,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: active ? NewChatColors.accentGlow : NewChatColors.outline,
        ),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontWeight: FontWeight.w700,
          fontSize: 12,
          color: active ? Colors.white : NewChatColors.textMuted,
        ),
      ),
    );
  }
}

class _LevelBar extends StatelessWidget {
  final double value;
  final double peak;
  final double threshold;

  const _LevelBar({
    required this.value,
    required this.peak,
    required this.threshold,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 18,
      decoration: BoxDecoration(
        color: NewChatColors.panelAlt,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: NewChatColors.outline),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          final levelWidth = width * value.clamp(0.0, 1.0);
          final peakLeft = (width * peak.clamp(0.0, 1.0)).clamp(0.0, width - 2);
          final thresholdLeft = (width * threshold.clamp(0.0, 1.0)).clamp(
            0.0,
            width - 2,
          );

          final greenEnd = width * 0.60;
          final yellowEnd = width * 0.82;

          return Stack(
            children: [
              Row(
                children: [
                  Container(
                    width: greenEnd,
                    decoration: const BoxDecoration(color: Color(0xFF1E5E3B)),
                  ),
                  Container(
                    width: yellowEnd - greenEnd,
                    decoration: const BoxDecoration(color: Color(0xFF8A6A18)),
                  ),
                  Expanded(
                    child: Container(
                      decoration: const BoxDecoration(color: Color(0xFF7C2525)),
                    ),
                  ),
                ],
              ),
              AnimatedContainer(
                duration: const Duration(milliseconds: 90),
                width: levelWidth,
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: [
                      Color(0xFF00E676),
                      Color(0xFFFFD54F),
                      Color(0xFFFF5252),
                    ],
                  ),
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
              Positioned(
                left: thresholdLeft,
                top: 0,
                bottom: 0,
                child: Container(
                  width: 2,
                  decoration: const BoxDecoration(
                    color: Color(0xFFFFD28A),
                    borderRadius: BorderRadius.all(Radius.circular(999)),
                  ),
                ),
              ),
              Positioned(
                left: peakLeft,
                top: 0,
                bottom: 0,
                child: Container(
                  width: 2,
                  decoration: const BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.all(Radius.circular(999)),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _LabeledSliderRow extends StatelessWidget {
  final String label;
  final double value;
  final double min;
  final double max;
  final ValueChanged<double> onChanged;
  final String? displayText;

  const _LabeledSliderRow({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
    this.displayText,
  });

  @override
  Widget build(BuildContext context) {
    final display =
        displayText ??
        (max == 360 ? value.round().toString() : '${(value * 100).round()}%');

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          SizedBox(
            width: 92,
            child: Text(
              label,
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
          Expanded(
            child: Slider(
              value: value.clamp(min, max),
              min: min,
              max: max,
              onChanged: onChanged,
            ),
          ),
          SizedBox(
            width: 72,
            child: Text(
              display,
              textAlign: TextAlign.right,
              style: TextStyle(color: NewChatColors.textMuted),
            ),
          ),
        ],
      ),
    );
  }
}

class _SettingsPlaceholderTab extends StatelessWidget {
  final String title;
  final String description;
  final IconData icon;

  const _SettingsPlaceholderTab({
    required this.title,
    required this.description,
    required this.icon,
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Container(
        constraints: const BoxConstraints(maxWidth: 480),
        padding: const EdgeInsets.all(26),
        decoration: BoxDecoration(
          color: NewChatColors.surface,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: NewChatColors.outline),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 42, color: NewChatColors.accentGlow),
            const SizedBox(height: 18),
            Text(
              title,
              style: Theme.of(context).textTheme.titleLarge,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            Text(
              description,
              textAlign: TextAlign.center,
              style: TextStyle(color: NewChatColors.textMuted, height: 1.45),
            ),
          ],
        ),
      ),
    );
  }
}

class _InfoSettingsTab extends StatefulWidget {
  const _InfoSettingsTab();

  @override
  State<_InfoSettingsTab> createState() => _InfoSettingsTabState();
}

class _InfoSettingsTabState extends State<_InfoSettingsTab> {
  static const String _rawUrl =
      'https://raw.githubusercontent.com/CtrlAltForgot/Yappa/main/client_information.txt';

  late Future<_ClientInfoPayload> _future;

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  static const String _fallbackVersion = String.fromEnvironment(
    'YAPPA_VERSION',
    defaultValue: 'alpha 1.1',
  );
  static const String _fallbackBuild = String.fromEnvironment(
    'YAPPA_BUILD',
    defaultValue: '0317261606',
  );

  Future<_ClientInfoPayload> _load() async {
    String changelog;

    try {
      final response = await http
          .get(
            Uri.parse(_rawUrl),
            headers: const {
              'Accept': 'text/plain',
              'Cache-Control': 'no-cache',
            },
          )
          .timeout(const Duration(seconds: 8));
      if (response.statusCode >= 200 && response.statusCode < 300) {
        changelog = response.body.trim();
        if (changelog.isEmpty) {
          changelog =
              'The remote changelog is currently empty. Add text to client_information.txt and it will appear here.';
        }
      } else {
        changelog =
            'Unable to load the remote changelog right now (HTTP ${response.statusCode}).';
      }
    } catch (_) {
      changelog =
          'Unable to reach the remote changelog right now. Later we can cache this on boot for offline viewing too.';
    }

    return _ClientInfoPayload(
      version: _fallbackVersion,
      buildNumber: _fallbackBuild,
      changelog: changelog,
    );
  }

  Future<void> _refresh() async {
    setState(() {
      _future = _load();
    });
    await _future;
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<_ClientInfoPayload>(
      future: _future,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }

        if (snapshot.hasError) {
          return Center(
            child: Container(
              constraints: const BoxConstraints(maxWidth: 520),
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: NewChatColors.surface,
                borderRadius: BorderRadius.circular(24),
                border: Border.all(color: NewChatColors.outline),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.error_outline_rounded,
                    size: 42,
                    color: NewChatColors.warning,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'Could not load client info',
                    style: Theme.of(context).textTheme.titleLarge,
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 10),
                  Text(
                    '${snapshot.error}',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: NewChatColors.textMuted,
                      height: 1.4,
                    ),
                  ),
                  const SizedBox(height: 18),
                  FilledButton.tonal(
                    onPressed: _refresh,
                    child: const Text('Retry'),
                  ),
                ],
              ),
            ),
          );
        }

        final data = snapshot.data!;
        final buildLabel = data.buildNumber.trim().isEmpty
            ? 'Unspecified'
            : data.buildNumber;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                _InfoPill(label: 'Version', value: data.version),
                _InfoPill(label: 'Build', value: buildLabel),
              ],
            ),
            const SizedBox(height: 16),
            Expanded(
              child: _SettingsCard(
                title: 'Announcements and Changelog',
                expandChild: true,
                headerTrailing: OutlinedButton.icon(
                  onPressed: _refresh,
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: const Text('Refresh'),
                ),
                child: Container(
                  width: double.infinity,
                  constraints: const BoxConstraints(minHeight: 360),
                  decoration: BoxDecoration(
                    color: NewChatColors.panelAlt,
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: NewChatColors.outline),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(18),
                    child: Scrollbar(
                      thumbVisibility: true,
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
                        child: SelectableText(
                          data.changelog,
                          style: const TextStyle(height: 1.5, fontSize: 14),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _ClientInfoPayload {
  final String version;
  final String buildNumber;
  final String changelog;

  const _ClientInfoPayload({
    required this.version,
    required this.buildNumber,
    required this.changelog,
  });
}

class _InfoPill extends StatelessWidget {
  final String label;
  final String value;

  const _InfoPill({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: NewChatColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: NewChatColors.outline),
      ),
      child: RichText(
        text: TextSpan(
          style: const TextStyle(fontSize: 14),
          children: [
            TextSpan(
              text: '$label  ',
              style: TextStyle(
                color: NewChatColors.textMuted,
                fontWeight: FontWeight.w700,
              ),
            ),
            TextSpan(
              text: value,
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w800,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
