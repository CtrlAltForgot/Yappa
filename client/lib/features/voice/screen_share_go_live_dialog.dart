import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../../app/theme.dart';
import '../../data/video_preferences.dart';
import 'screen_share_quality_picker.dart';

/// What the member chose in the go-live dialog. The quality and sound
/// choices are already saved to [YappaVideoPreferences] when this is
/// returned.
class ScreenShareStartChoice {
  /// The screen or window to capture. Null when the desktop's own chooser
  /// picks it (Linux Wayland).
  final String? sourceId;

  const ScreenShareStartChoice({this.sourceId});
}

typedef ScreenShareSourceLoader =
    Future<List<DesktopCapturerSource>> Function(List<SourceType> types);

Future<List<DesktopCapturerSource>> _loadDesktopSources(
  List<SourceType> types,
) => desktopCapturer.getSources(
  types: types,
  thumbnailSize: ThumbnailSize(320, 180),
);

/// Asks what to share and how, every time a share starts.
///
/// With [sourceTypes] Yappa lists screens and windows itself. Without them
/// the desktop shows its own chooser after this dialog (Linux Wayland), so
/// only quality and sound are asked here.
Future<ScreenShareStartChoice?> showScreenShareGoLiveDialog({
  required BuildContext context,
  required List<SourceType>? sourceTypes,
  YappaScreenShareQuality ceiling = YappaScreenShareQuality.high1440p60,
  String? deckName,
}) {
  return showDialog<ScreenShareStartChoice>(
    context: context,
    builder: (context) => ScreenShareGoLiveDialog(
      sourceTypes: sourceTypes,
      ceiling: ceiling,
      deckName: deckName,
      audioSupported: YappaVideoPreferences.screenShareAudioSupported,
    ),
  );
}

class ScreenShareGoLiveDialog extends StatefulWidget {
  final List<SourceType>? sourceTypes;
  final YappaScreenShareQuality ceiling;
  final String? deckName;
  final bool audioSupported;
  final ScreenShareSourceLoader loadSources;

  const ScreenShareGoLiveDialog({
    super.key,
    required this.sourceTypes,
    required this.audioSupported,
    this.ceiling = YappaScreenShareQuality.high1440p60,
    this.deckName,
    this.loadSources = _loadDesktopSources,
  });

  @override
  State<ScreenShareGoLiveDialog> createState() =>
      _ScreenShareGoLiveDialogState();
}

class _ScreenShareGoLiveDialogState extends State<ScreenShareGoLiveDialog> {
  List<DesktopCapturerSource>? _sources;
  String? _loadError;
  String? _selectedSourceId;
  SourceType _tab = SourceType.Screen;
  late YappaScreenShareQuality _quality;
  late bool _audio;
  bool _starting = false;

  bool get _listsSources => widget.sourceTypes != null;

  @override
  void initState() {
    super.initState();
    final saved = YappaVideoPreferences.screenShareQuality;
    _quality = saved.index > widget.ceiling.index ? widget.ceiling : saved;
    _audio = YappaVideoPreferences.screenShareAudio;
    if (_listsSources) _refreshSources();
  }

  Future<void> _refreshSources() async {
    setState(() {
      _sources = null;
      _loadError = null;
    });
    try {
      final sources = await widget.loadSources(widget.sourceTypes!);
      if (!mounted) return;
      setState(() {
        _sources = sources;
        if (!sources.any((source) => source.id == _selectedSourceId)) {
          _selectedSourceId = null;
        }
        // With one screen and nothing else to pick, it is the answer.
        final screens = sources
            .where((source) => source.type == SourceType.Screen)
            .toList();
        if (_selectedSourceId == null && screens.length == 1) {
          _selectedSourceId = screens.first.id;
        }
        if (screens.isEmpty && sources.isNotEmpty) _tab = SourceType.Window;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _sources = const [];
        _loadError = 'Yappa could not list your screens: $error';
      });
    }
  }

  bool get _canStart =>
      !_starting && (!_listsSources || _selectedSourceId != null);

  Future<void> _start() async {
    if (!_canStart) return;
    setState(() => _starting = true);
    // The saved choice is only changed when it was really the member's:
    // a deck's lower ceiling must not overwrite a higher preference.
    final saved = YappaVideoPreferences.screenShareQuality;
    final heldDown =
        saved.index > widget.ceiling.index && _quality == widget.ceiling;
    if (!heldDown && _quality != saved) {
      await YappaVideoPreferences.setScreenShareQuality(_quality);
    }
    if (widget.audioSupported &&
        _audio != YappaVideoPreferences.screenShareAudio) {
      await YappaVideoPreferences.setScreenShareAudio(_audio);
    }
    if (!mounted) return;
    Navigator.of(
      context,
    ).pop(ScreenShareStartChoice(sourceId: _selectedSourceId));
  }

  @override
  Widget build(BuildContext context) {
    final deck = widget.deckName?.trim() ?? '';
    return Dialog(
      backgroundColor: NewChatColors.panel,
      insetPadding: const EdgeInsets.all(24),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(22),
        side: BorderSide(color: NewChatColors.outline),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760, maxHeight: 760),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 22, 24, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.screen_share_rounded,
                    color: NewChatColors.accentGlow,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Share your screen',
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                        if (deck.isNotEmpty)
                          Text(
                            'Going live in $deck',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: NewChatColors.textMuted,
                              fontSize: 13,
                            ),
                          ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Cancel (Esc)',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              if (_listsSources)
                Flexible(child: _buildSources())
              else
                _buildSystemChooserNote(),
              const SizedBox(height: 18),
              Flexible(
                flex: 0,
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const _SectionLabel('STREAM QUALITY'),
                      const SizedBox(height: 8),
                      ScreenShareQualityPicker(
                        value: _quality,
                        ceiling: widget.ceiling,
                        onChanged: (value) => setState(() => _quality = value),
                      ),
                      const SizedBox(height: 14),
                      Divider(height: 1, color: NewChatColors.outline),
                      const SizedBox(height: 12),
                      ScreenShareSoundRow(
                        value: _audio,
                        supported: widget.audioSupported,
                        onChanged: (value) => setState(() => _audio = value),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 18),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('Cancel'),
                  ),
                  const SizedBox(width: 10),
                  FilledButton.icon(
                    key: const ValueKey('go-live'),
                    onPressed: _canStart ? _start : null,
                    icon: const Icon(Icons.podcasts_rounded, size: 18),
                    label: Text(_listsSources ? 'Go live' : 'Choose screen'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSystemChooserNote() {
    return Container(
      key: const ValueKey('share-system-chooser-note'),
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: NewChatColors.panelAlt,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: NewChatColors.outline),
      ),
      child: Row(
        children: [
          Icon(Icons.desktop_windows_rounded, color: NewChatColors.textMuted),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              'Next, your desktop asks which screen or window to share. '
              'Nothing is shared until you pick one there.',
              style: TextStyle(color: NewChatColors.textMuted, height: 1.4),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSources() {
    final sources = _sources;
    final types = widget.sourceTypes!;
    final showTabs =
        types.contains(SourceType.Screen) && types.contains(SourceType.Window);
    final visible = sources == null
        ? const <DesktopCapturerSource>[]
        : showTabs
        ? sources.where((source) => source.type == _tab).toList()
        : sources;

    Widget body;
    if (sources == null) {
      body = const Center(child: CircularProgressIndicator());
    } else if (visible.isEmpty) {
      body = Center(
        child: Text(
          _loadError ??
              (_tab == SourceType.Window && showTabs
                  ? 'No open windows to share.'
                  : 'No screens found.'),
          textAlign: TextAlign.center,
          style: TextStyle(color: NewChatColors.textMuted),
        ),
      );
    } else {
      body = GridView.builder(
        shrinkWrap: true,
        itemCount: visible.length,
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 240,
          mainAxisExtent: 168,
          crossAxisSpacing: 12,
          mainAxisSpacing: 12,
        ),
        itemBuilder: (context, index) {
          final source = visible[index];
          return _SourceTile(
            key: ValueKey('share-source-${source.id}'),
            source: source,
            label: _labelFor(source, index),
            selected: source.id == _selectedSourceId,
            onTap: () => setState(() => _selectedSourceId = source.id),
            onDoubleTap: () {
              setState(() => _selectedSourceId = source.id);
              _start();
            },
          );
        },
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            if (showTabs)
              SegmentedButton<SourceType>(
                key: const ValueKey('share-source-tabs'),
                showSelectedIcon: false,
                style: const ButtonStyle(visualDensity: VisualDensity.compact),
                segments: const [
                  ButtonSegment(
                    value: SourceType.Screen,
                    icon: Icon(Icons.desktop_windows_rounded, size: 18),
                    label: Text('Screens'),
                  ),
                  ButtonSegment(
                    value: SourceType.Window,
                    icon: Icon(Icons.web_asset_rounded, size: 18),
                    label: Text('Windows'),
                  ),
                ],
                selected: {_tab},
                onSelectionChanged: (selection) =>
                    setState(() => _tab = selection.first),
              )
            else
              const _SectionLabel('WHAT TO SHARE'),
            const Spacer(),
            IconButton(
              tooltip: 'Refresh the list',
              onPressed: sources == null ? null : _refreshSources,
              icon: const Icon(Icons.refresh_rounded, size: 20),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Flexible(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 348),
            child: sources == null || visible.isEmpty
                ? SizedBox(height: 168, child: body)
                : body,
          ),
        ),
      ],
    );
  }

  String _labelFor(DesktopCapturerSource source, int index) {
    final trimmed = source.name.trim();
    if (trimmed.isNotEmpty) return trimmed;
    return source.type == SourceType.Window
        ? 'Window ${index + 1}'
        : 'Screen ${index + 1}';
  }
}

class _SectionLabel extends StatelessWidget {
  final String text;

  const _SectionLabel(this.text);

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: TextStyle(
      color: NewChatColors.textMuted,
      fontSize: 11.5,
      fontWeight: FontWeight.w800,
      letterSpacing: 0.8,
    ),
  );
}

class _SourceTile extends StatelessWidget {
  final DesktopCapturerSource source;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onDoubleTap;

  const _SourceTile({
    super.key,
    required this.source,
    required this.label,
    required this.selected,
    required this.onTap,
    required this.onDoubleTap,
  });

  @override
  Widget build(BuildContext context) {
    final fallback = Icon(
      source.type == SourceType.Window
          ? Icons.web_asset_rounded
          : Icons.desktop_windows_rounded,
      color: Colors.white54,
      size: 34,
    );
    final thumbnail = source.thumbnail;
    return Material(
      color: selected
          ? NewChatColors.accent.withValues(alpha: 0.28)
          : NewChatColors.panelAlt,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: selected ? NewChatColors.accentGlow : NewChatColors.outline,
          width: selected ? 2 : 1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        onDoubleTap: onDoubleTap,
        mouseCursor: SystemMouseCursors.click,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Container(
                  width: double.infinity,
                  clipBehavior: Clip.antiAlias,
                  decoration: BoxDecoration(
                    color: Colors.black,
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: thumbnail == null || thumbnail.isEmpty
                      ? fallback
                      : Image.memory(
                          thumbnail,
                          fit: BoxFit.contain,
                          gaplessPlayback: true,
                          errorBuilder: (_, _, _) => fallback,
                        ),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  if (selected)
                    Icon(
                      Icons.check_circle_rounded,
                      size: 16,
                      color: NewChatColors.accentGlow,
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
