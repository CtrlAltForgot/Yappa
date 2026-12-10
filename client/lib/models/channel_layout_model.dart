import 'channel_model.dart';

/// Server apps that can be placed in the channel sidebar. The ids match the
/// backend's `server_app_placements.app_id`.
class ServerAppIds {
  static const calendar = 'calendar';
  static const files = 'files';
  static const dj = 'dj';
  static const voices = 'voices';
  static const agents = 'agents';
  static const watch = 'watch';

  static const all = <String>[calendar, files, dj, voices, agents, watch];

  static String title(String appId) => switch (appId) {
    calendar => 'Calendar',
    files => 'Files',
    dj => 'DJ',
    voices => 'Voices',
    agents => 'Agents',
    watch => 'Watch',
    _ => appId,
  };
}

class ChannelCategory {
  final String id;
  final String name;
  final int position;

  const ChannelCategory({
    required this.id,
    required this.name,
    this.position = 0,
  });

  ChannelCategory copyWith({String? name, int? position}) => ChannelCategory(
    id: id,
    name: name ?? this.name,
    position: position ?? this.position,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'position': position,
  };

  factory ChannelCategory.fromJson(Map<String, dynamic> json) =>
      ChannelCategory(
        id: json['id'].toString(),
        name: (json['name'] ?? '').toString(),
        position: (json['position'] as num?)?.toInt() ?? 0,
      );
}

class AppPlacement {
  final String appId;
  final String? categoryId;
  final int position;

  const AppPlacement({required this.appId, this.categoryId, this.position = 0});

  Map<String, dynamic> toJson() => {
    'id': appId,
    'categoryId': categoryId,
    'position': position,
  };

  factory AppPlacement.fromJson(Map<String, dynamic> json) => AppPlacement(
    appId: json['id'].toString(),
    categoryId: json['categoryId']?.toString(),
    position: (json['position'] as num?)?.toInt() ?? 0,
  );
}

/// The server's categories and where its apps sit, as sent with the channel
/// list. A server older than schema 9 sends none, and the client then shows
/// the old fixed Text Feeds / Voice Decks grouping.
class ChannelLayout {
  final List<ChannelCategory> categories;
  final List<AppPlacement> apps;

  const ChannelLayout({required this.categories, required this.apps});

  Map<String, dynamic> toJson() => {
    'categories': categories.map((c) => c.toJson()).toList(),
    'apps': apps.map((a) => a.toJson()).toList(),
  };

  static ChannelLayout? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final categories = raw['categories'];
    final apps = raw['apps'];
    if (categories is! List || apps is! List) return null;
    return ChannelLayout(
      categories: categories
          .whereType<Map>()
          .map(
            (item) => ChannelCategory.fromJson(Map<String, dynamic>.from(item)),
          )
          .toList(growable: false),
      apps: apps
          .whereType<Map>()
          .map((item) => AppPlacement.fromJson(Map<String, dynamic>.from(item)))
          .toList(growable: false),
    );
  }
}

/// One entry in the channel sidebar: a channel or a server app.
sealed class SidebarItem {
  const SidebarItem();

  /// Stable across rebuilds, used for drag and drop.
  String get key;
}

class SidebarChannelItem extends SidebarItem {
  final ChatChannel channel;

  const SidebarChannelItem(this.channel);

  @override
  String get key => 'channel:${channel.id}';
}

class SidebarAppItem extends SidebarItem {
  final String appId;

  /// False when this account cannot open the app (for example the calendar is
  /// switched off). Hidden apps keep their place so saving a new order does
  /// not lose them.
  final bool visible;

  const SidebarAppItem(this.appId, {this.visible = true});

  @override
  String get key => 'app:$appId';
}

/// A group of sidebar entries. The first section of a [SidebarLayout] always
/// has no category and holds the entries placed above every category.
class SidebarSection {
  final ChannelCategory? category;

  /// Heading for the fixed groups shown when the server has no categories.
  final String? fallbackLabel;
  final List<SidebarItem> items;

  const SidebarSection({
    required this.category,
    required this.items,
    this.fallbackLabel,
  });

  String? get label => category?.name ?? fallbackLabel;

  List<SidebarItem> get visibleItems => items
      .where((item) => item is! SidebarAppItem || item.visible)
      .toList(growable: false);
}

class SidebarLayout {
  final List<SidebarSection> sections;

  /// Whether categories exist on the server, so they can be edited and the
  /// order saved.
  final bool editable;

  const SidebarLayout({required this.sections, required this.editable});

  static SidebarLayout build({
    required List<ChatChannel> channels,
    required ChannelLayout? layout,
    required Set<String> visibleApps,
  }) {
    if (layout == null) {
      final ordered = [...channels]..sort(_byPosition);
      return SidebarLayout(
        editable: false,
        sections: [
          SidebarSection(
            category: null,
            items: [
              for (final appId in ServerAppIds.all)
                if (visibleApps.contains(appId)) SidebarAppItem(appId),
            ],
          ),
          SidebarSection(
            category: null,
            fallbackLabel: 'Text Feeds',
            items: [
              for (final channel in ordered)
                if (channel.type != ChannelType.voice)
                  SidebarChannelItem(channel),
            ],
          ),
          SidebarSection(
            category: null,
            fallbackLabel: 'Voice Decks',
            items: [
              for (final channel in ordered)
                if (channel.type == ChannelType.voice)
                  SidebarChannelItem(channel),
            ],
          ),
        ],
      );
    }

    final categories = [...layout.categories]
      ..sort((a, b) {
        final byPosition = a.position.compareTo(b.position);
        return byPosition != 0 ? byPosition : a.id.compareTo(b.id);
      });
    final known = {for (final category in categories) category.id};
    String? placeIn(String? categoryId) =>
        categoryId != null && known.contains(categoryId) ? categoryId : null;

    final entries =
        <({String? categoryId, int position, int kind, SidebarItem item})>[
          for (final channel in channels)
            (
              categoryId: placeIn(channel.categoryId),
              position: channel.position,
              kind: 0,
              item: SidebarChannelItem(channel),
            ),
          for (final app in layout.apps)
            if (ServerAppIds.all.contains(app.appId))
              (
                categoryId: placeIn(app.categoryId),
                position: app.position,
                kind: 1,
                item: SidebarAppItem(
                  app.appId,
                  visible: visibleApps.contains(app.appId),
                ),
              ),
        ]..sort((a, b) {
          final byPosition = a.position.compareTo(b.position);
          return byPosition != 0 ? byPosition : a.kind.compareTo(b.kind);
        });

    List<SidebarItem> itemsIn(String? categoryId) => [
      for (final entry in entries)
        if (entry.categoryId == categoryId) entry.item,
    ];

    return SidebarLayout(
      editable: true,
      sections: [
        SidebarSection(category: null, items: itemsIn(null)),
        for (final category in categories)
          SidebarSection(category: category, items: itemsIn(category.id)),
      ],
    );
  }

  static int _byPosition(ChatChannel a, ChatChannel b) {
    final byPosition = a.position.compareTo(b.position);
    return byPosition != 0 ? byPosition : a.name.compareTo(b.name);
  }

  /// Every entry in sidebar order, hidden apps left out.
  List<SidebarItem> get visibleItems => [
    for (final section in sections) ...section.visibleItems,
  ];

  /// Moves the entry with [itemKey] into section [toSection], before the
  /// visible entry [beforeKey], or to the end of the section when
  /// [beforeKey] is null. Returns null when nothing would change.
  SidebarLayout? moveItem({
    required String itemKey,
    required int toSection,
    String? beforeKey,
  }) {
    if (toSection < 0 || toSection >= sections.length) return null;
    if (itemKey == beforeKey) return null;
    SidebarItem? moving;
    final next = <List<SidebarItem>>[];
    for (final section in sections) {
      final items = <SidebarItem>[];
      for (final item in section.items) {
        if (item.key == itemKey) {
          moving = item;
        } else {
          items.add(item);
        }
      }
      next.add(items);
    }
    if (moving == null) return null;
    final target = next[toSection];
    final index = beforeKey == null
        ? target.length
        : target.indexWhere((item) => item.key == beforeKey);
    target.insert(index < 0 ? target.length : index, moving);
    final result = _withItems(next);
    return result._sameAs(this) ? null : result;
  }

  /// Moves category [categoryId] so it sits before category [beforeId], or
  /// last when [beforeId] is null.
  SidebarLayout? moveCategory({required String categoryId, String? beforeId}) {
    if (categoryId == beforeId) return null;
    final rest = sections.skip(1).toList();
    final index = rest.indexWhere((s) => s.category?.id == categoryId);
    if (index < 0) return null;
    final moving = rest.removeAt(index);
    final target = beforeId == null
        ? rest.length
        : rest.indexWhere((s) => s.category?.id == beforeId);
    rest.insert(target < 0 ? rest.length : target, moving);
    final result = SidebarLayout(
      editable: editable,
      sections: [sections.first, ...rest],
    );
    return result._sameAs(this) ? null : result;
  }

  SidebarLayout _withItems(List<List<SidebarItem>> items) => SidebarLayout(
    editable: editable,
    sections: [
      for (var i = 0; i < sections.length; i++)
        SidebarSection(
          category: sections[i].category,
          fallbackLabel: sections[i].fallbackLabel,
          items: items[i],
        ),
    ],
  );

  bool _sameAs(SidebarLayout other) {
    if (other.sections.length != sections.length) return false;
    for (var i = 0; i < sections.length; i++) {
      final a = sections[i];
      final b = other.sections[i];
      if (a.category?.id != b.category?.id) return false;
      if (a.items.length != b.items.length) return false;
      for (var j = 0; j < a.items.length; j++) {
        if (a.items[j].key != b.items[j].key) return false;
      }
    }
    return true;
  }

  /// The body for `PUT /api/admin/channel-layout`.
  Map<String, dynamic> toRequestBody() {
    List<Map<String, String>> encode(List<SidebarItem> items) => [
      for (final item in items)
        switch (item) {
          SidebarChannelItem(:final channel) => {
            'type': 'channel',
            'id': channel.id,
          },
          SidebarAppItem(:final appId) => {'type': 'app', 'id': appId},
        },
    ];
    return {
      'uncategorized': encode(sections.first.items),
      'categories': [
        for (final section in sections.skip(1))
          if (section.category != null)
            {'id': section.category!.id, 'items': encode(section.items)},
      ],
    };
  }

  /// The layout and channel list this order produces, for showing a move
  /// before the server confirms it.
  ({ChannelLayout layout, List<ChatChannel> channels}) applyTo(
    List<ChatChannel> channels,
  ) {
    final byId = {for (final channel in channels) channel.id: channel};
    final nextChannels = <ChatChannel>[];
    final apps = <AppPlacement>[];
    final categories = <ChannelCategory>[];
    var position = 0;
    var categoryPosition = 0;
    for (final section in sections) {
      final categoryId = section.category?.id;
      if (section.category != null) {
        categoryPosition += 1;
        categories.add(section.category!.copyWith(position: categoryPosition));
      }
      for (final item in section.items) {
        position += 1;
        switch (item) {
          case SidebarChannelItem(:final channel):
            final current = byId.remove(channel.id) ?? channel;
            nextChannels.add(
              current.withPlacement(position: position, categoryId: categoryId),
            );
          case SidebarAppItem(:final appId):
            apps.add(
              AppPlacement(
                appId: appId,
                categoryId: categoryId,
                position: position,
              ),
            );
        }
      }
    }
    nextChannels.addAll(byId.values);
    return (
      layout: ChannelLayout(categories: categories, apps: apps),
      channels: nextChannels,
    );
  }
}
