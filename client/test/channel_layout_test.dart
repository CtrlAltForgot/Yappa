import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/app/theme.dart';
import 'package:yappa/features/channels/channel_sidebar.dart';
import 'package:yappa/models/channel_layout_model.dart';
import 'package:yappa/models/channel_model.dart';
import 'package:yappa/models/server_model.dart';

ChatChannel _channel(
  String id,
  String name,
  int position, {
  ChannelType type = ChannelType.text,
  String? categoryId,
}) => ChatChannel(
  id: id,
  serverId: 'srv',
  name: name,
  type: type,
  position: position,
  categoryId: categoryId,
);

final _channels = [
  _channel('1', 'general', 1, categoryId: '10'),
  _channel('2', 'ideas', 2, categoryId: '10'),
  _channel('3', 'Lobby', 3, type: ChannelType.voice, categoryId: '20'),
  _channel('4', 'loose', 5),
];

const _layout = ChannelLayout(
  categories: [
    ChannelCategory(id: '20', name: 'Voice Decks', position: 2),
    ChannelCategory(id: '10', name: 'Text Feeds', position: 1),
  ],
  apps: [AppPlacement(appId: 'calendar', position: 0)],
);

List<List<String>> _keys(SidebarLayout layout) => [
  for (final section in layout.sections)
    [for (final item in section.items) item.key],
];

void main() {
  group('SidebarLayout', () {
    test('orders categories and mixes apps with channels by position', () {
      final layout = SidebarLayout.build(
        channels: _channels,
        layout: _layout,
        visibleApps: {'calendar'},
      );
      expect(layout.editable, isTrue);
      expect(layout.sections.map((s) => s.category?.name), [
        null,
        'Text Feeds',
        'Voice Decks',
      ]);
      expect(_keys(layout), [
        ['app:calendar', 'channel:4'],
        ['channel:1', 'channel:2'],
        ['channel:3'],
      ]);
    });

    test('keeps hidden apps in place but leaves them out of view', () {
      final layout = SidebarLayout.build(
        channels: _channels,
        layout: _layout,
        visibleApps: const {},
      );
      expect(layout.sections.first.items.map((i) => i.key), [
        'app:calendar',
        'channel:4',
      ]);
      expect(layout.sections.first.visibleItems.map((i) => i.key), [
        'channel:4',
      ]);
      final body = layout.toRequestBody();
      expect(body['uncategorized'], [
        {'type': 'app', 'id': 'calendar'},
        {'type': 'channel', 'id': '4'},
      ]);
    });

    test('a channel in an unknown category shows without a category', () {
      final layout = SidebarLayout.build(
        channels: [_channel('9', 'orphan', 1, categoryId: '99')],
        layout: _layout,
        visibleApps: const {},
      );
      expect(layout.sections.first.items.map((i) => i.key), [
        'app:calendar',
        'channel:9',
      ]);
    });

    test('an older server gets the fixed text and voice groups', () {
      final layout = SidebarLayout.build(
        channels: _channels,
        layout: null,
        visibleApps: {'calendar'},
      );
      expect(layout.editable, isFalse);
      expect(layout.sections.map((s) => s.label), [
        null,
        'Text Feeds',
        'Voice Decks',
      ]);
      expect(_keys(layout), [
        ['app:calendar'],
        ['channel:1', 'channel:2', 'channel:4'],
        ['channel:3'],
      ]);
    });

    test('moves entries between categories and categories themselves', () {
      final layout = SidebarLayout.build(
        channels: _channels,
        layout: _layout,
        visibleApps: {'calendar'},
      );
      final moved = layout.moveItem(
        itemKey: 'app:calendar',
        toSection: 2,
        beforeKey: 'channel:3',
      )!;
      expect(_keys(moved), [
        ['channel:4'],
        ['channel:1', 'channel:2'],
        ['app:calendar', 'channel:3'],
      ]);
      final last = moved.moveItem(itemKey: 'channel:1', toSection: 1)!;
      expect(_keys(last)[1], ['channel:2', 'channel:1']);
      expect(
        layout.moveItem(itemKey: 'channel:2', toSection: 1),
        isNull,
        reason: 'already last',
      );

      final reordered = moved.moveCategory(categoryId: '20', beforeId: '10')!;
      expect(reordered.sections.map((s) => s.category?.id), [null, '20', '10']);
      expect(reordered.toRequestBody(), {
        'uncategorized': [
          {'type': 'channel', 'id': '4'},
        ],
        'categories': [
          {
            'id': '20',
            'items': [
              {'type': 'app', 'id': 'calendar'},
              {'type': 'channel', 'id': '3'},
            ],
          },
          {
            'id': '10',
            'items': [
              {'type': 'channel', 'id': '1'},
              {'type': 'channel', 'id': '2'},
            ],
          },
        ],
      });

      // Applying the order locally rebuilds the same sidebar.
      final applied = reordered.applyTo(_channels);
      final rebuilt = SidebarLayout.build(
        channels: applied.channels,
        layout: applied.layout,
        visibleApps: {'calendar'},
      );
      expect(_keys(rebuilt), _keys(reordered));
      expect(rebuilt.sections.map((s) => s.category?.id), [null, '20', '10']);
    });

    test('parses the server payload and survives a round trip', () {
      final parsed = ChannelLayout.tryParse({
        'categories': [
          {'id': 10, 'name': 'Text Feeds', 'position': 1},
        ],
        'apps': [
          {'id': 'calendar', 'categoryId': 10, 'position': 3},
        ],
      })!;
      expect(parsed.categories.single.id, '10');
      expect(parsed.apps.single.categoryId, '10');
      final again = ChannelLayout.tryParse(parsed.toJson())!;
      expect(again.apps.single.position, 3);
      expect(ChannelLayout.tryParse(null), isNull);
      expect(ChannelLayout.tryParse({'categories': []}), isNull);
      expect(
        ChatChannel.fromJson({
          'id': 1,
          'serverId': 's',
          'name': 'x',
          'type': 'text',
          'categoryId': 10,
        }).categoryId,
        '10',
      );
    });
  });

  group('ChannelSidebar', () {
    const server = ChatServer(
      id: 'srv',
      name: 'Test server',
      shortName: 'TS',
      tagline: '',
      description: '',
      address: '',
    );

    Future<List<String>> pump(
      WidgetTester tester, {
      required bool owner,
      String? selectedAppId,
      List<SidebarLayout>? saved,
    }) async {
      final log = <String>[];
      tester.view.physicalSize = const Size(400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildYappaTheme(),
          home: Scaffold(
            body: ChannelSidebar(
              server: server,
              channels: _channels,
              members: const [],
              voiceDeckStates: const [],
              selectedChannelId: '1',
              onChannelSelected: (id) => log.add('channel:$id'),
              canOpenAdminPanel: owner,
              layout: SidebarLayout.build(
                channels: _channels,
                layout: _layout,
                visibleApps: {'calendar'},
              ),
              selectedAppId: selectedAppId,
              onAppSelected: (id) => log.add('app:$id'),
              onCreateCategory: (name) async => log.add('create:$name'),
              onRenameCategory: (id, name) async => log.add('rename:$id:$name'),
              onDeleteCategory: (id) async => log.add('delete:$id'),
              onSaveLayout: (layout) async => saved?.add(layout),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return log;
    }

    testWidgets('shows categories and the calendar entry', (tester) async {
      final log = await pump(tester, owner: false);
      expect(find.text('TEXT FEEDS'), findsOneWidget);
      expect(find.text('VOICE DECKS'), findsOneWidget);
      expect(find.text('Calendar'), findsOneWidget);
      await tester.tap(find.text('Calendar'));
      await tester.pump();
      expect(log, ['app:calendar']);

      // Collapsing a category hides its channels except the selected one.
      await tester.tap(find.text('TEXT FEEDS'));
      await tester.pumpAndSettle();
      expect(find.text('general'), findsOneWidget);
      expect(find.text('ideas'), findsNothing);
      await tester.tap(find.text('TEXT FEEDS'));
      await tester.pumpAndSettle();
      expect(find.text('ideas'), findsOneWidget);

      // Members get no category menu.
      await tester.tap(find.text('VOICE DECKS'), buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      expect(find.text('Rename Category'), findsNothing);
    });

    testWidgets('the owner renames and deletes categories', (tester) async {
      final log = await pump(tester, owner: true);
      await tester.tap(find.text('VOICE DECKS'), buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Rename Category'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Hangouts');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(log, ['rename:20:Hangouts']);

      await tester.tap(find.text('VOICE DECKS'), buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete Category'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Delete Category'));
      await tester.pumpAndSettle();
      expect(log, ['rename:20:Hangouts', 'delete:20']);
    });

    testWidgets('an open app replaces the channel highlight', (tester) async {
      await pump(tester, owner: false, selectedAppId: 'calendar');
      // With the calendar open, a collapsed category hides every channel.
      await tester.tap(find.text('TEXT FEEDS'));
      await tester.pumpAndSettle();
      expect(find.text('general'), findsNothing);
    });

    Future<void> drag(WidgetTester tester, Offset from, Offset to) async {
      final gesture = await tester.startGesture(from);
      await tester.pump();
      for (var i = 1; i <= 12; i++) {
        await gesture.moveTo(Offset.lerp(from, to, i / 12)!);
        await tester.pump(const Duration(milliseconds: 16));
      }
      await gesture.up();
      await tester.pumpAndSettle();
    }

    Rect entryRect(WidgetTester tester, String text) => tester.getRect(
      find
          .ancestor(
            of: find.text(text),
            matching: find.byType(Draggable<String>),
          )
          .first,
    );

    testWidgets('dropping on the bottom half of an entry puts it below', (
      tester,
    ) async {
      final saved = <SidebarLayout>[];
      await pump(tester, owner: true, saved: saved);
      // general onto the lower part of ideas: general goes after ideas.
      final ideas = entryRect(tester, 'ideas');
      await drag(
        tester,
        tester.getCenter(find.text('general')),
        Offset(ideas.center.dx, ideas.bottom - 4),
      );
      expect(_keys(saved.single)[1], ['channel:2', 'channel:1']);

      // Upper part of general (now unchanged in the widget): above it.
      saved.clear();
      final general = entryRect(tester, 'general');
      await drag(
        tester,
        tester.getCenter(find.text('ideas')),
        Offset(general.center.dx, general.top + 4),
      );
      expect(_keys(saved.single)[1], ['channel:2', 'channel:1']);

      // Bottom half of the last entry in a category: last in it.
      saved.clear();
      final lobby = entryRect(tester, 'Lobby');
      await drag(
        tester,
        tester.getCenter(find.text('loose')),
        Offset(lobby.center.dx, lobby.bottom - 4),
      );
      expect(_keys(saved.single).last, ['channel:3', 'channel:4']);
    });

    testWidgets('categories drop above or below other categories', (
      tester,
    ) async {
      final saved = <SidebarLayout>[];
      await pump(tester, owner: true, saved: saved);
      final voice = entryRect(tester, 'VOICE DECKS');
      await drag(
        tester,
        tester.getCenter(find.text('TEXT FEEDS')),
        Offset(voice.center.dx, voice.bottom - 3),
      );
      expect(saved.single.sections.map((s) => s.category?.id), [
        null,
        '20',
        '10',
      ]);

      saved.clear();
      final text = entryRect(tester, 'TEXT FEEDS');
      await drag(
        tester,
        tester.getCenter(find.text('VOICE DECKS')),
        Offset(text.center.dx, text.top + 3),
      );
      expect(saved.single.sections.map((s) => s.category?.id), [
        null,
        '20',
        '10',
      ]);

      // A category dropped on a channel goes right after that channel's
      // category.
      saved.clear();
      final general = entryRect(tester, 'general');
      await drag(
        tester,
        tester.getCenter(find.text('VOICE DECKS')),
        general.center,
      );
      expect(saved, isEmpty, reason: 'already right after Text Feeds');
    });

    testWidgets('the owner drags the calendar into a category', (tester) async {
      final saved = <SidebarLayout>[];
      await pump(tester, owner: true, saved: saved);
      final from = tester.getCenter(find.text('Calendar'));
      final to = tester.getTopLeft(find.text('Lobby')) + const Offset(0, 2);
      final gesture = await tester.startGesture(from);
      await tester.pump();
      for (var i = 1; i <= 10; i++) {
        await gesture.moveTo(Offset.lerp(from, to, i / 10)!);
        await tester.pump(const Duration(milliseconds: 16));
      }
      await gesture.up();
      await tester.pumpAndSettle();
      expect(saved, hasLength(1));
      expect(_keys(saved.single).last, ['app:calendar', 'channel:3']);
    });
  });
}
