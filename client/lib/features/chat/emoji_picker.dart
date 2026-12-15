import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/theme.dart';
import 'emoji_catalog.dart';

/// Called with the emoji that was picked. [keepOpen] is true when Shift was
/// held, so several can be picked in a row.
typedef EmojiPicked = void Function(String emoji, {required bool keepOpen});

/// A searchable grid of every emoji, grouped like a phone keyboard, with the
/// ones picked lately on top.
class EmojiPicker extends StatefulWidget {
  final EmojiPicked onPicked;

  /// Called when Escape is pressed in the search box.
  final VoidCallback? onClose;

  final double width;
  final double height;

  const EmojiPicker({
    super.key,
    required this.onPicked,
    this.onClose,
    this.width = 360,
    this.height = 420,
  });

  @override
  State<EmojiPicker> createState() => _EmojiPickerState();
}

class _CategoryTab {
  final String label;
  final IconData icon;
  final List<EmojiEntry> entries;

  const _CategoryTab(this.label, this.icon, this.entries);
}

const Map<EmojiCategory, IconData> _categoryIcons = {
  EmojiCategory.smileys: Icons.emoji_emotions_outlined,
  EmojiCategory.people: Icons.emoji_people_rounded,
  EmojiCategory.nature: Icons.pets_rounded,
  EmojiCategory.food: Icons.fastfood_outlined,
  EmojiCategory.activities: Icons.sports_esports_outlined,
  EmojiCategory.travel: Icons.directions_car_outlined,
  EmojiCategory.objects: Icons.lightbulb_outline_rounded,
  EmojiCategory.symbols: Icons.favorite_border_rounded,
  EmojiCategory.flags: Icons.flag_outlined,
};

const double _tileSize = 40;
const double _headerHeight = 30;
const double _gridPadding = 8;

class _EmojiPickerState extends State<EmojiPicker> {
  final TextEditingController _search = TextEditingController();
  final ScrollController _scroll = ScrollController();
  final FocusNode _searchFocus = FocusNode();
  late List<_CategoryTab> _tabs;
  List<EmojiEntry>? _results;
  EmojiEntry? _hovered;
  int _activeTab = 0;

  @override
  void initState() {
    super.initState();
    _tabs = _buildTabs(EmojiRecents.current);
    EmojiRecents.load().then((recents) {
      if (!mounted) return;
      setState(() => _tabs = _buildTabs(recents));
    });
    _search.addListener(_onSearch);
    _scroll.addListener(_onScroll);
  }

  List<_CategoryTab> _buildTabs(List<String> recents) {
    final byCategory = <EmojiCategory, List<EmojiEntry>>{};
    for (final entry in emojiCatalog) {
      (byCategory[entry.category] ??= []).add(entry);
    }
    final recentEntries = [for (final emoji in recents) ?emojiEntryFor(emoji)];
    return [
      if (recentEntries.isNotEmpty)
        _CategoryTab('Recently Used', Icons.history_rounded, recentEntries),
      for (final category in EmojiCategory.values)
        if (byCategory[category] != null)
          _CategoryTab(
            category.label,
            _categoryIcons[category]!,
            byCategory[category]!,
          ),
    ];
  }

  void _onSearch() {
    final query = _search.text.trim();
    setState(() {
      _results = query.isEmpty ? null : searchEmojis(query);
      _hovered = null;
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  int get _columns =>
      ((widget.width - _gridPadding * 2) / _tileSize).floor().clamp(4, 14);

  /// Where each group starts in the scrolled list.
  List<double> get _sectionOffsets {
    final offsets = <double>[];
    var offset = 0.0;
    for (final tab in _tabs) {
      offsets.add(offset);
      final rows = (tab.entries.length / _columns).ceil();
      offset += _headerHeight + rows * _tileSize;
    }
    return offsets;
  }

  void _onScroll() {
    if (_results != null) return;
    final offsets = _sectionOffsets;
    final position = _scroll.offset + 1;
    var active = 0;
    for (var i = 0; i < offsets.length; i += 1) {
      if (offsets[i] <= position) active = i;
    }
    if (active != _activeTab) setState(() => _activeTab = active);
  }

  void _jumpTo(int tab) {
    if (_search.text.isNotEmpty) _search.clear();
    final offsets = _sectionOffsets;
    if (!_scroll.hasClients || tab >= offsets.length) return;
    final target = offsets[tab].clamp(0.0, _scroll.position.maxScrollExtent);
    _scroll.jumpTo(target);
    setState(() => _activeTab = tab);
  }

  void _pick(EmojiEntry entry) {
    EmojiRecents.record(entry.emoji);
    widget.onPicked(
      entry.emoji,
      keepOpen: HardwareKeyboard.instance.isShiftPressed,
    );
  }

  /// Enter in the search box takes the best match.
  void _pickFirstResult() {
    final results = _results;
    if (results == null || results.isEmpty) return;
    _pick(results.first);
  }

  @override
  void dispose() {
    _search.dispose();
    _scroll.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final preview =
        _hovered ?? (_results?.isNotEmpty == true ? _results!.first : null);

    return Material(
      key: const ValueKey('emoji-picker'),
      color: NewChatColors.panel,
      elevation: 8,
      shadowColor: Colors.black38,
      borderRadius: BorderRadius.circular(18),
      clipBehavior: Clip.antiAlias,
      child: Container(
        width: widget.width,
        height: widget.height,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: NewChatColors.outline),
        ),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 10, 10, 6),
              child: CallbackShortcuts(
                bindings: {
                  const SingleActivator(LogicalKeyboardKey.escape): () =>
                      widget.onClose?.call(),
                  const SingleActivator(LogicalKeyboardKey.enter):
                      _pickFirstResult,
                  const SingleActivator(LogicalKeyboardKey.numpadEnter):
                      _pickFirstResult,
                },
                child: TextField(
                  key: const ValueKey('emoji-picker-search'),
                  controller: _search,
                  focusNode: _searchFocus,
                  autofocus: true,
                  decoration: InputDecoration(
                    hintText: 'Find the perfect emoji',
                    isDense: true,
                    prefixIcon: const Icon(Icons.search_rounded, size: 18),
                    prefixIconConstraints: const BoxConstraints(
                      minWidth: 34,
                      minHeight: 34,
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 9,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide.none,
                    ),
                    filled: true,
                    fillColor: NewChatColors.surface,
                  ),
                ),
              ),
            ),
            SizedBox(
              height: 34,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 6),
                children: [
                  for (var i = 0; i < _tabs.length; i += 1)
                    Tooltip(
                      message: _tabs[i].label,
                      child: InkWell(
                        key: ValueKey('emoji-tab-${_tabs[i].label}'),
                        borderRadius: BorderRadius.circular(8),
                        onTap: () => _jumpTo(i),
                        child: Container(
                          width: 34,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(8),
                            color: _results == null && i == _activeTab
                                ? NewChatColors.surfaceSoft
                                : Colors.transparent,
                          ),
                          child: Icon(
                            _tabs[i].icon,
                            size: 18,
                            color: _results == null && i == _activeTab
                                ? NewChatColors.accentGlow
                                : NewChatColors.textMuted,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Divider(height: 1, color: NewChatColors.outline),
            Expanded(child: _buildGrid()),
            Divider(height: 1, color: NewChatColors.outline),
            _PreviewBar(entry: preview),
          ],
        ),
      ),
    );
  }

  Widget _buildGrid() {
    final results = _results;
    if (results != null && results.isEmpty) {
      return Center(
        child: Text(
          'No emoji matches that.',
          style: TextStyle(
            color: NewChatColors.textMuted,
            fontWeight: FontWeight.w600,
          ),
        ),
      );
    }

    final gridDelegate = SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: _columns,
      mainAxisExtent: _tileSize,
    );

    Widget grid(List<EmojiEntry> entries) => SliverGrid(
      gridDelegate: gridDelegate,
      delegate: SliverChildBuilderDelegate(
        (context, index) => _EmojiTile(
          entry: entries[index],
          onTap: () => _pick(entries[index]),
          onHover: () => setState(() => _hovered = entries[index]),
        ),
        childCount: entries.length,
      ),
    );

    return CustomScrollView(
      controller: _scroll,
      slivers: [
        if (results != null)
          SliverPadding(
            padding: const EdgeInsets.all(_gridPadding),
            sliver: grid(results),
          )
        else
          for (final tab in _tabs)
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: _gridPadding),
              sliver: SliverMainAxisGroup(
                slivers: [
                  SliverToBoxAdapter(
                    child: SizedBox(
                      height: _headerHeight,
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          tab.label.toUpperCase(),
                          style: TextStyle(
                            fontSize: 11,
                            letterSpacing: 0.6,
                            fontWeight: FontWeight.w800,
                            color: NewChatColors.textMuted,
                          ),
                        ),
                      ),
                    ),
                  ),
                  grid(tab.entries),
                ],
              ),
            ),
      ],
    );
  }
}

class _EmojiTile extends StatelessWidget {
  final EmojiEntry entry;
  final VoidCallback onTap;
  final VoidCallback onHover;

  const _EmojiTile({
    required this.entry,
    required this.onTap,
    required this.onHover,
  });

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => onHover(),
      child: InkWell(
        key: ValueKey('emoji-${entry.shortcode}'),
        borderRadius: BorderRadius.circular(10),
        hoverColor: NewChatColors.surfaceSoft,
        onTap: onTap,
        child: Center(
          child: Text(entry.emoji, style: yappaEmojiTextStyle(24, height: 1.1)),
        ),
      ),
    );
  }
}

class _PreviewBar extends StatelessWidget {
  final EmojiEntry? entry;

  const _PreviewBar({required this.entry});

  @override
  Widget build(BuildContext context) {
    final current = entry;
    return Container(
      height: 46,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      color: NewChatColors.surface.withValues(alpha: 0.5),
      child: current == null
          ? Align(
              alignment: Alignment.centerLeft,
              child: Text(
                'Tip: type :name: in a message, like :sob:',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: NewChatColors.textMuted,
                ),
              ),
            )
          : Row(
              children: [
                Text(current.emoji, style: yappaEmojiTextStyle(26, height: 1)),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    ':${current.shortcode}:',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}
