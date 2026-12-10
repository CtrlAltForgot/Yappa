import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yappa/app/app_state.dart';
import 'package:yappa/app/theme.dart';
import 'package:yappa/app/yappa_fonts.dart';
import 'package:yappa/data/api_client.dart';
import 'package:yappa/features/admin/server_admin_dialog.dart';
import 'package:yappa/features/settings/settings_shell.dart';
import 'package:yappa/models/file_library_model.dart';
import 'package:yappa/models/member_model.dart';
import 'package:yappa/models/server_permissions.dart';
import 'package:yappa/models/voice_models.dart';
import 'package:yappa/models/server_model.dart';

const _settings = ServerSettings(
  attachmentRetentionDays: 0,
  attachmentMaxBytes: 26214400,
  attachmentAllowedTypes: [],
  fileStorageEnabled: true,
  fileStorageMaxTotalBytes: 10737418240,
  fileStorageMaxFileBytes: 524288000,
  fileStorageAllowedTypes: [],
  inlineMediaPreviewsEnabled: true,
  displayNameMinLength: 2,
  createdAt: null,
  updatedAt: null,
);

/// Just enough of AppState for the pages that need no live server.
class _FakeAppState extends Fake implements AppState {
  @override
  ChatServer get selectedServer => const ChatServer(
    id: 'server-1',
    name: 'Night Wire',
    shortName: 'NW',
    tagline: '',
    description: 'A quiet place for friends, music and late calls.',
    address: '',
  );

  @override
  void addListener(VoidCallback listener) {}

  @override
  void removeListener(VoidCallback listener) {}

  @override
  Future<ServerSettings> refreshSelectedServerSettings() async => _settings;

  @override
  Future<ServerSettings?> ensureSelectedServerSettingsLoaded() async =>
      _settings;

  @override
  Future<ServerStorageStatus> fetchSelectedServerStorage() async =>
      const ServerStorageStatus(
        status: 'healthy',
        acceptsDurableWrites: true,
        availableBytes: 412316860416,
        totalBytes: 1000204886016,
        warningFreeBytes: 10737418240,
        criticalFreeBytes: 2147483648,
        databaseBytes: 48234496,
        ordinaryAttachmentBytes: 1288490188,
        imageAttachmentBytes: 734003200,
        encryptedAttachmentBytes: 2684354560,
        backupBytes: 5368709120,
        backupMonitoringEnabled: true,
        sharedFileBytes: 3221225472,
      );

  @override
  ServerFileLibrary get selectedServerFileLibrary => const ServerFileLibrary(
    enabled: true,
    canManage: true,
    canView: true,
    canUpload: true,
    viewRoles: ['owner', 'member'],
    uploadRoles: ['owner', 'member'],
    availableRoles: ['owner', 'member'],
    usedBytes: 3221225472,
    maxTotalBytes: 10737418240,
    maxFileBytes: 524288000,
    fileCount: 42,
  );

  @override
  Future<void> refreshSelectedServerFileLibrary() async {}

  _FakeAppState({this.owner = true, this.serverKeepsFont = true});

  final bool owner;

  /// False stands in for a server from before name fonts.
  final bool serverKeepsFont;
  final savedFonts = <String?>[];

  @override
  Future<ChatServer> updateSelectedServerProfile({
    required String name,
    required String description,
    String? accentColor,
    String? iconUrl,
    String? bannerUrl,
    String? brandFont,
    bool setBrandFont = false,
  }) async {
    savedFonts.add(setBrandFont ? brandFont : 'not sent');
    return selectedServer.copyWith(
      name: name,
      brandFont: serverKeepsFont ? (brandFont ?? '') : '',
    );
  }

  final roleChanges = <String>[];

  @override
  ServerPermissions get selectedServerPermissions => ServerPermissions(
    role: owner ? 'owner' : 'admin',
    isOwner: owner,
    canManageServer: true,
    canManageMembers: true,
    canManageRoles: owner,
    canManageUpdates: owner,
  );

  @override
  List<Member> selectedMembers = [
    _member('1', 'Mishka', 'owner'),
    _member('2', 'Lexi', 'member'),
    _member('3', 'Ajax', 'admin'),
  ];

  @override
  Future<void> setMemberRoleOnSelectedServer(Member member, String role) async {
    roleChanges.add('${member.id}:$role');
    selectedMembers = [
      for (final item in selectedMembers)
        item.id == member.id ? item.copyWith(role: role) : item,
    ];
  }
}

Member _member(String id, String name, String role) => Member(
  id: id,
  username: name.toLowerCase(),
  name: name,
  avatarUrl: null,
  role: role,
  isOnline: true,
  status: 'online',
  voiceChannelId: null,
  voiceJoinedAt: null,
  voiceState: const VoicePresenceState.defaults(),
  createdAt: null,
  lastLoginAt: null,
);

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
    home: Scaffold(body: child),
  );
}

Future<void> _loadRealFonts() async {
  Future<ByteData> bytes(String path) async =>
      ByteData.sublistView(await File(path).readAsBytes());
  final inter = FontLoader('YappaInter')
    ..addFont(bytes('assets/fonts/Inter-Regular.ttf'))
    ..addFont(bytes('assets/fonts/Inter-Bold.ttf'));
  await inter.load();
  // Every other bundled font, as pubspec.yaml declares it.
  final pubspec = File('pubspec.yaml').readAsStringSync();
  for (final block in pubspec.split('- family: ').skip(1)) {
    final family = block.split('\n').first.trim();
    if (family == 'YappaInter') continue;
    final loader = FontLoader(family);
    for (final asset in RegExp(r'asset: (\S+\.ttf)').allMatches(block)) {
      loader.addFont(bytes(asset.group(1)!));
    }
    await loader.load();
  }
  final flutterRoot = Platform.environment['FLUTTER_ROOT'];
  if (flutterRoot != null) {
    final icons = File(
      '$flutterRoot/bin/cache/artifacts/material_fonts/'
      'MaterialIcons-Regular.otf',
    );
    if (icons.existsSync()) {
      final loader = FontLoader('MaterialIcons')..addFont(bytes(icons.path));
      await loader.load();
    }
  }
}

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await YappaAppearance.load();
  });

  Future<void> useDesktopWindow(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  test('pages are grouped and have short names and hints', () {
    expect(ServerAdminPage.values.map((p) => p.label), [
      'Branding',
      'Storage',
      'Server Updates',
      'Members',
      'Roles',
      'Bans',
      'All apps',
      'Calendar',
      'DJ',
      'Watch',
      'TTS',
    ]);
    expect(ServerAdminPage.values.map((p) => p.group).toSet().toList(), [
      'Server',
      'People',
      'Apps',
    ]);
    for (final page in ServerAdminPage.values) {
      expect(page.hint, isNotEmpty, reason: page.name);
      expect(page.description, isNotEmpty, reason: page.name);
    }
  });

  testWidgets('uses the App Settings frame with group headings', (
    tester,
  ) async {
    await useDesktopWindow(tester);
    await tester.pumpWidget(
      _host(ServerAdminDialog(appState: _FakeAppState())),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byType(SettingsShell), findsOneWidget);
    expect(find.text('Server Admin'), findsOneWidget);
    expect(find.text('Night Wire'), findsWidgets);
    for (final heading in ['SERVER', 'PEOPLE', 'APPS']) {
      expect(find.text(heading), findsOneWidget);
    }
    // The list of pages is taller than the dialog, so it scrolls.
<<<<<<< HEAD
    // Found once: the first entry leaves the tree when the list scrolls.
    final navList = find.byWidget(
      tester.widget(
        find
            .ancestor(
              of: find.byKey(const ValueKey('settings-nav-branding')),
              matching: find.byType(Scrollable),
            )
            .first,
      ),
    );
=======
    final navList = find
        .ancestor(
          of: find.byKey(const ValueKey('settings-nav-branding')),
          matching: find.byType(Scrollable),
        )
        .first;
>>>>>>> 32b5ba0037e740b4825439ef129bcb121a23a18c
    for (final page in ServerAdminPage.values) {
      final entry = find.byKey(ValueKey('settings-nav-${page.name}'));
      await tester.scrollUntilVisible(entry, 80, scrollable: navList);
      expect(entry, findsOneWidget);
    }
    expect(
      find.byKey(const ValueKey('settings-page-branding')),
      findsOneWidget,
    );
  });

  testWidgets('the branding page picks and saves a name font', (tester) async {
    await useDesktopWindow(tester);
    final appState = _FakeAppState();
    await tester.pumpWidget(_host(ServerAdminDialog(appState: appState)));
    await tester.pumpAndSettle();

    Text previewName() => tester.widget<Text>(
      find.byKey(const ValueKey('branding-preview-name')),
    );
    expect(previewName().style?.fontFamily, isNull);
    for (final font in YappaFonts.all) {
      expect(find.byKey(ValueKey('brand-font-${font.id}')), findsOneWidget);
    }

    final gothic = find.byKey(const ValueKey('brand-font-unifraktur'));
    await tester.ensureVisible(gothic);
    await tester.tap(gothic);
    await tester.pumpAndSettle();
    expect(previewName().style?.fontFamily, 'YappaUnifraktur');
    // No Bold file ships with it, so it is not faked.
    expect(previewName().style?.fontWeight, FontWeight.w400);

    final save = find.text('Save server branding');
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(appState.savedFonts, ['unifraktur']);
    expect(find.text('Server branding saved.'), findsOneWidget);

    final none = find.byKey(const ValueKey('brand-font-default'));
    await tester.ensureVisible(none);
    await tester.tap(none);
    await tester.pumpAndSettle();
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(appState.savedFonts, ['unifraktur', null]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('says so when the server is too old for a name font', (
    tester,
  ) async {
    await useDesktopWindow(tester);
    final appState = _FakeAppState(serverKeepsFont: false);
    await tester.pumpWidget(_host(ServerAdminDialog(appState: appState)));
    await tester.pumpAndSettle();

    final gothic = find.byKey(const ValueKey('brand-font-pirata-one'));
    await tester.ensureVisible(gothic);
    await tester.tap(gothic);
    final save = find.text('Save server branding');
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(find.textContaining('needs an update'), findsOneWidget);
  });

  testWidgets('the sidebar opens each page that needs no live server', (
    tester,
  ) async {
    await useDesktopWindow(tester);
    await tester.pumpWidget(
      _host(ServerAdminDialog(appState: _FakeAppState())),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('settings-nav-members')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings-page-members')), findsOneWidget);
    expect(find.text('Display names'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('display-name-min-length')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('settings-nav-roles')));
    await tester.pumpAndSettle();
    expect(find.text('What each role can do'), findsOneWidget);
    expect(find.byKey(const ValueKey('role-label-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('role-picker-2')), findsOneWidget);
    expect(find.byKey(const ValueKey('role-picker-3')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('settings-nav-storage')));
    await tester.pumpAndSettle();
    expect(find.text('Chat file retention'), findsOneWidget);
    expect(find.text('Shared files'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  // Renders preview images for design review. Only runs when asked:
  //   YAPPA_PREVIEW_DIR=/some/dir flutter test test/server_admin_dialog_test.dart
  final previewDir = Platform.environment['YAPPA_PREVIEW_DIR'];
  testWidgets('renders preview images', (tester) async {
    await tester.runAsync(_loadRealFonts);
    tester.view.physicalSize = const Size(2360, 1560);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    autoUpdateGoldenFiles = true;
    try {
      await tester.pumpWidget(
        _host(
          ColoredBox(
            color: const Color(0xFF0B0B0E),
            child: ServerAdminDialog(appState: _FakeAppState()),
          ),
          fontFamily: 'YappaInter',
        ),
      );
      await tester.pumpAndSettle();
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('$previewDir/server-admin-branding.png'),
      );

      await tester.enterText(
        find.widgetWithText(TextField, 'Night Wire'),
        "mishka's lair",
      );
      await tester.drag(
        find.text('Server branding'),
        const Offset(0, -170),
        warnIfMissed: false,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('brand-font-unifraktur')));
      await tester.pumpAndSettle();
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('$previewDir/server-admin-branding-font.png'),
      );

      await tester.tap(find.byKey(const ValueKey('settings-nav-storage')));
      await tester.pumpAndSettle();
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('$previewDir/server-admin-storage.png'),
      );
    } finally {
      autoUpdateGoldenFiles = false;
    }
  }, skip: previewDir == null);

  testWidgets('the owner makes a member an admin on the Roles page', (
    tester,
  ) async {
    await useDesktopWindow(tester);
    final app = _FakeAppState();
    await tester.pumpWidget(
      _host(
        ServerAdminDialog(appState: app, initialPage: ServerAdminPage.roles),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('role-picker-2')),
        matching: find.text('Admin'),
      ),
    );
    await tester.pumpAndSettle();
    expect(app.roleChanges, ['2:admin']);
    expect(find.text('Lexi is now an admin.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an admin sees roles but cannot change them or update', (
    tester,
  ) async {
    await useDesktopWindow(tester);
    await tester.pumpWidget(
      _host(
        ServerAdminDialog(
          appState: _FakeAppState(owner: false),
          initialPage: ServerAdminPage.roles,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('settings-nav-updates')), findsNothing);
    expect(find.byKey(const ValueKey('settings-nav-roles')), findsOneWidget);
    expect(
      find.text('Only the server owner can change roles.'),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('role-picker-2')), findsNothing);
    expect(find.byKey(const ValueKey('role-label-2')), findsOneWidget);
    expect(find.byKey(const ValueKey('role-label-3')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
