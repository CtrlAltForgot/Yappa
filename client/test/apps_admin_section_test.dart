import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/app/theme.dart';
import 'package:yappa/features/admin/apps_admin_section.dart';
import 'package:yappa/features/admin/server_admin_dialog.dart';
import 'package:yappa/features/admin/server_app_switches.dart';
import 'package:yappa/models/channel_layout_model.dart';

/// Stands in for the server: remembers which apps are on.
class _Apps extends ChangeNotifier {
  final enabled = <String, bool>{
    ServerAppIds.calendar: true,
    ServerAppIds.files: false,
    ServerAppIds.dj: true,
    ServerAppIds.voices: true,
    ServerAppIds.agents: false,
<<<<<<< HEAD
    ServerAppIds.watch: true,
=======
>>>>>>> 32b5ba0037e740b4825439ef129bcb121a23a18c
  };
  String? refuse;

  List<ServerAppSwitch> switches() => [
    for (final id in ServerAppIds.all)
      ServerAppSwitch(
        appId: id,
        description: 'What $id is for.',
        enabled: enabled[id]!,
        hiddenReason: id == ServerAppIds.voices
            ? 'On, but hidden while TTS is off'
            : null,
        settingsPage: id == ServerAppIds.dj ? ServerAdminPage.dj : null,
        setEnabled: (value) async {
          if (refuse == id) throw Exception('The server said no.');
          enabled[id] = value;
          notifyListeners();
        },
      ),
  ];
}

Widget _host(Widget child, {String? fontFamily}) {
  var theme = buildYappaTheme();
  if (fontFamily != null) {
    theme = theme.copyWith(
      textTheme: theme.textTheme.apply(fontFamily: fontFamily),
    );
  }
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: theme,
    home: Scaffold(
      body: Padding(padding: const EdgeInsets.all(24), child: child),
    ),
  );
}

Switch _switch(WidgetTester tester, String id) =>
    tester.widget<Switch>(find.byKey(ValueKey('app-switch-$id')));

void main() {
  test('every app tab has a title', () {
    for (final id in ServerAppIds.all) {
      expect(ServerAppIds.title(id), isNot(id));
    }
  });

  testWidgets('lists every app with its state and turns one on and off', (
    tester,
  ) async {
    final apps = _Apps();
    var refreshed = 0;
    ServerAdminPage? opened;
    await tester.pumpWidget(
      _host(
        AppsAdminSection(
          switches: apps.switches,
          changes: apps,
          refresh: () async => refreshed += 1,
          onOpenPage: (page) => opened = page,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(refreshed, 1);
    for (final id in ServerAppIds.all) {
      expect(find.byKey(ValueKey('app-row-$id')), findsOneWidget);
      expect(find.text(ServerAppIds.title(id)), findsOneWidget);
    }
    expect(_switch(tester, ServerAppIds.calendar).value, isTrue);
    expect(_switch(tester, ServerAppIds.files).value, isFalse);
    expect(find.text('On, but hidden while TTS is off'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('app-switch-files')));
    await tester.pumpAndSettle();
    expect(apps.enabled[ServerAppIds.files], isTrue);
    expect(_switch(tester, ServerAppIds.files).value, isTrue);

    await tester.tap(find.byKey(const ValueKey('app-switch-calendar')));
    await tester.pumpAndSettle();
    expect(apps.enabled[ServerAppIds.calendar], isFalse);
    expect(_switch(tester, ServerAppIds.calendar).value, isFalse);

    // Only apps with a settings page of their own link to it.
    expect(find.text('More settings'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('app-settings-dj')));
    expect(opened, ServerAdminPage.dj);
  });

  testWidgets('a refused change puts the switch back and says why', (
    tester,
  ) async {
    final apps = _Apps()..refuse = ServerAppIds.agents;
    await tester.pumpWidget(
      _host(
        AppsAdminSection(
          switches: apps.switches,
          changes: apps,
          refresh: () async {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('app-switch-agents')));
    await tester.pumpAndSettle();
    expect(_switch(tester, ServerAppIds.agents).value, isFalse);
    expect(find.text('The server said no.'), findsOneWidget);
  });

  testWidgets('says so when there is nothing to change', (tester) async {
    await tester.pumpWidget(
      _host(
        AppsAdminSection(
          switches: () => const [],
          changes: ChangeNotifier(),
          refresh: () async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.text('There are no app tabs you can change on this server.'),
      findsOneWidget,
    );
  });

  // Renders a preview image for design review. Only runs when asked:
  //   YAPPA_PREVIEW_DIR=/some/dir flutter test test/apps_admin_section_test.dart
  final previewDir = Platform.environment['YAPPA_PREVIEW_DIR'];
  testWidgets('renders a preview image', (tester) async {
    await tester.runAsync(() async {
      Future<ByteData> bytes(String path) async =>
          ByteData.sublistView(await File(path).readAsBytes());
      final inter = FontLoader('YappaInter')
        ..addFont(bytes('assets/fonts/Inter-Regular.ttf'))
        ..addFont(bytes('assets/fonts/Inter-Bold.ttf'));
      await inter.load();
      final icons = File(
        '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/'
        'material_fonts/MaterialIcons-Regular.otf',
      );
      if (icons.existsSync()) {
        final loader = FontLoader('MaterialIcons')..addFont(bytes(icons.path));
        await loader.load();
      }
    });
    tester.view.physicalSize = const Size(1640, 1180);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final apps = _Apps();
    autoUpdateGoldenFiles = true;
    try {
      await tester.pumpWidget(
        _host(
          AppsAdminSection(
            switches: apps.switches,
            changes: apps,
            refresh: () async {},
            onOpenPage: (_) {},
          ),
          fontFamily: 'YappaInter',
        ),
      );
      await tester.pumpAndSettle();
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('$previewDir/apps-page.png'),
      );
    } finally {
      autoUpdateGoldenFiles = false;
    }
  }, skip: previewDir == null);
}
