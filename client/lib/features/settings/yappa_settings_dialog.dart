import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import '../../app/app_state.dart';
import '../../app/theme.dart';
import '../../app/yappa_fonts.dart';
import '../../data/audio_preferences.dart';
import '../../data/video_preferences.dart';
import '../updates/app_update_controller.dart';
import 'notification_settings.dart';
import 'screen_share_settings.dart';
import 'settings_shell.dart';
import 'voice_audio_settings.dart';

export 'screen_share_settings.dart';
export 'voice_audio_settings.dart';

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
    hint: 'Quality and sound',
    icon: Icons.screen_share_outlined,
    description:
        'What a share starts with. Yappa also asks each time you go live.',
  ),
  notifications(
    label: 'Notifications',
    hint: 'Alerts, status, away',
    icon: Icons.notifications_none_rounded,
    description:
        'Desktop notifications, your status, and when Yappa shows you as Away.',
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
              YappaSettingsPage.audio => VoiceAudioSettingsPage(
                appState: appState,
                onChanged: refreshAll,
              ),
              YappaSettingsPage.video => const ScreenShareSettingsPage(),
              YappaSettingsPage.notifications => NotificationSettingsPage(
                appState: appState,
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

    return SettingsShell(
      title: 'App Settings',
      icon: Icons.settings_rounded,
      pages: [
        for (final page in YappaSettingsPage.values)
          SettingsNavEntry(
            id: page.name,
            label: page.label,
            hint: page.hint,
            icon: page.icon,
            description: page.description,
            badge: page == YappaSettingsPage.updates && updateWaiting,
          ),
      ],
      selectedId: selected.name,
      onSelect: (id) => onSelect(YappaSettingsPage.values.byName(id)),
      onClose: onClose,
      body: pageBuilder(selected),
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

  Future<void> _setFont(String? id) async {
    await YappaAppearance.setInterfaceFont(id);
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

  Future<void> _setThemeMode(YappaThemeMode mode) async {
    await YappaAppearance.setThemeMode(mode);
    if (!mounted) return;
    setState(() {});
    widget.onChanged();
  }

  Future<void> _setGlowLevel(double value, {required bool save}) async {
    await YappaAppearance.setGlowLevel(value, save: save);
    if (!mounted) return;
    setState(() {});
    if (save) widget.onChanged();
  }

  Future<void> _setMovingBackground(bool value) async {
    await YappaAppearance.setMovingBackground(value);
    if (!mounted) return;
    setState(() {});
    widget.onChanged();
  }

  Widget _buildAccentCard() {
    final isCustom = YappaAppearance.accentPreset == YappaAccentPreset.custom;
    final picked = _hsv.toColor();
    final shades = YappaAppearance.accentShades(picked);
    final hexValid = YappaAppearance.parseColorHex(_hexController.text) != null;

    return SettingsCard(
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
          const SizedBox(height: 10),
          const _FieldLabel('Mode'),
          SegmentedButton<YappaThemeMode>(
            key: const ValueKey('theme-mode'),
            showSelectedIcon: false,
            style: SegmentedButton.styleFrom(
              selectedBackgroundColor: NewChatColors.accentSoft,
              selectedForegroundColor: Colors.white,
              foregroundColor: NewChatColors.textMuted,
              side: BorderSide(color: NewChatColors.outline),
            ),
            segments: const [
              ButtonSegment(
                value: YappaThemeMode.dark,
                icon: Icon(Icons.dark_mode_rounded, size: 18),
                label: Text('Dark'),
                tooltip: 'Your color with black',
              ),
              ButtonSegment(
                value: YappaThemeMode.light,
                icon: Icon(Icons.light_mode_rounded, size: 18),
                label: Text('Light'),
                tooltip: 'Your color with white',
              ),
            ],
            selected: {YappaAppearance.themeMode},
            onSelectionChanged: (value) => _setThemeMode(value.first),
          ),
          const SizedBox(height: 10),
          const _FieldLabel('Background'),
          // One compact row, so the page still fits without scrolling.
          Row(
            children: [
              Tooltip(
                message:
                    'How much of your color shows behind the window. '
                    'Slide it up and a light color looks light.',
                child: Text(
                  'Glow',
                  style: TextStyle(
                    color: NewChatColors.textMuted,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Expanded(
                child: Slider(
                  key: const ValueKey('glow-level-slider'),
                  value: YappaAppearance.glowLevel,
                  inactiveColor: NewChatColors.surfaceSoft,
                  semanticFormatterCallback: (value) =>
                      'Background glow ${(value * 100).round()} percent',
                  onChanged: (value) => _setGlowLevel(value, save: false),
                  onChangeEnd: (value) => _setGlowLevel(value, save: true),
                ),
              ),
              Tooltip(
                message:
                    'Your color drifts slowly around the window. Turn it off '
                    'for a still background.',
                child: Text(
                  'Moving',
                  style: TextStyle(
                    color: NewChatColors.textMuted,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Semantics(
                label: 'Moving background',
                child: Switch.adaptive(
                  key: const ValueKey('moving-background-switch'),
                  value: YappaAppearance.movingBackground,
                  onChanged: _setMovingBackground,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildFontCard() {
    final selectedId = YappaAppearance.interfaceFontId;
    return SettingsCard(
      title: 'Font',
      subtitle:
          'Used across Yappa. Your own name and message font is in '
          'User Settings.',
      expandChild: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          GridView.count(
            key: const ValueKey('interface-font-grid'),
            crossAxisCount: 2,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            mainAxisSpacing: 8,
            crossAxisSpacing: 8,
            childAspectRatio: 4.2,
            children: [
              YappaFontTile(
                key: const ValueKey('interface-font-default'),
                label: 'Default',
                family: null,
                selected: selectedId == null,
                onTap: () => _setFont(null),
              ),
              for (final font in YappaFonts.forInterface)
                YappaFontTile(
                  key: ValueKey('interface-font-${font.id}'),
                  label: font.label,
                  family: font.family,
                  selected: selectedId == font.id,
                  onTap: () => _setFont(font.id),
                ),
            ],
          ),
          const SizedBox(height: 14),
          const _FieldLabel('Preview'),
          const SizedBox(height: 8),
          // Clipped rather than overflowing if a large font needs more room.
          const Expanded(
            child: ClipRect(
              child: OverflowBox(
                alignment: Alignment.topCenter,
                maxHeight: double.infinity,
                child: _AppearancePreview(),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A selectable font sample: the font's name drawn in that font.
class YappaFontTile extends StatelessWidget {
  final String label;
  final String? family;
  final String? caption;
  final bool selected;
  final VoidCallback onTap;

  const YappaFontTile({
    super.key,
    required this.label,
    required this.family,
    required this.selected,
    required this.onTap,
    this.caption,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: '$label font',
      child: Material(
        color: selected ? NewChatColors.surfaceSoft : NewChatColors.panelAlt,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(
            color: selected ? NewChatColors.accentGlow : NewChatColors.outline,
            width: selected ? 1.5 : 1,
          ),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontFamily: family,
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          height: 1.2,
                        ),
                      ),
                      if (caption != null)
                        Text(
                          caption!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: NewChatColors.textMuted,
                            fontSize: 11,
                            height: 1.2,
                          ),
                        ),
                    ],
                  ),
                ),
                if (selected)
                  Icon(
                    Icons.check_rounded,
                    size: 16,
                    color: NewChatColors.accentGlow,
                  ),
              ],
            ),
          ),
        ),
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
        SettingsCard(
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
        SettingsCard(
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
              child: SettingsCard(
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
              style: TextStyle(
                color: NewChatColors.foreground,
                fontWeight: FontWeight.w800,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
