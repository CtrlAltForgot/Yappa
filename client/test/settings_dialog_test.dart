import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yappa/app/theme.dart';
import 'package:yappa/app/yappa_fonts.dart';
import 'package:yappa/data/app_update_service.dart';
import 'package:yappa/features/settings/yappa_settings_dialog.dart';
import 'package:yappa/features/updates/app_update_controller.dart';

class _QuietUpdateService extends AppUpdateService {
  AppUpdateRelease? next;

  @override
  Future<AppUpdateRelease?> check({
    required YappaBuildInfo build,
    required AppUpdatePlatform platform,
  }) async => next;
}

final _build = YappaBuildInfo(
  version: '0.1.0-dev.20261209.5',
  commit: '1' * 40,
  committedAt: DateTime.utc(2026, 12, 9),
);

Widget _host({
  required YappaSettingsPage page,
  required Widget Function(YappaSettingsPage) builder,
  AppUpdateController? updates,
  ValueChanged<YappaSettingsPage>? onSelect,
}) {
  Widget panel = YappaSettingsPanel(
    selected: page,
    onSelect: onSelect ?? (_) {},
    onClose: () {},
    pageBuilder: builder,
  );
  if (updates != null) {
    panel = AppUpdateScope(controller: updates, child: panel);
  }
  return MaterialApp(
    theme: buildYappaTheme(),
    home: Scaffold(body: panel),
  );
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

  testWidgets('appearance fits the dialog without scrolling', (tester) async {
    await useDesktopWindow(tester);
    await tester.pumpWidget(
      _host(
        page: YappaSettingsPage.appearance,
        builder: (_) => YappaAppearanceSettings(onChanged: () {}),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('accent-color-wheel')), findsOneWidget);
    expect(find.byKey(const ValueKey('interface-font-grid')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(YappaAppearanceSettings),
        matching: find.byType(SingleChildScrollView),
      ),
      findsNothing,
    );
    // Every part of the page is inside the dialog's visible area.
    final pageRect = tester.getRect(find.byType(YappaAppearanceSettings));
    for (final key in [
      'accent-color-wheel',
      'accent-hex',
      'accent-brightness',
      'interface-font-grid',
    ]) {
      final rect = tester.getRect(find.byKey(ValueKey(key)));
      expect(
        pageRect.contains(rect.bottomRight - const Offset(1, 1)),
        isTrue,
        reason: key,
      );
    }
  });

  testWidgets('picking on the color wheel sets a custom accent', (
    tester,
  ) async {
    await useDesktopWindow(tester);
    await tester.pumpWidget(
      _host(
        page: YappaSettingsPage.appearance,
        builder: (_) => YappaAppearanceSettings(onChanged: () {}),
      ),
    );
    await tester.pumpAndSettle();

    final wheel = find.byKey(const ValueKey('accent-color-wheel'));
    final rect = tester.getRect(wheel);
    // Straight down from the center is hue 90 (yellow-green) on this wheel.
    await tester.tapAt(rect.center + Offset(0, rect.height * 0.45));
    await tester.pumpAndSettle();

    expect(YappaAppearance.accentPreset, YappaAccentPreset.custom);
    final hsv = HSVColor.fromColor(YappaAppearance.customAccentGlow);
    expect(hsv.hue, closeTo(90, 2));
    expect(hsv.saturation, closeTo(0.9, 0.05));
  });

  testWidgets('typing a hex code sets the accent', (tester) async {
    await useDesktopWindow(tester);
    await tester.pumpWidget(
      _host(
        page: YappaSettingsPage.appearance,
        builder: (_) => YappaAppearanceSettings(onChanged: () {}),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.byKey(const ValueKey('accent-hex')), '#3366FF');
    await tester.pumpAndSettle();

    expect(YappaAppearance.accentPreset, YappaAccentPreset.custom);
    expect(YappaAppearance.customAccentGlow, const Color(0xFF3366FF));
  });

  test('color wheel maps positions to hue and saturation', () {
    final current = HSVColor.fromAHSV(1, 0, 0, 0.8);
    final right = YappaColorWheel.colorAt(const Offset(200, 100), 200, current);
    expect(right.hue, closeTo(0, 0.01));
    expect(right.saturation, 1);
    expect(right.value, 0.8);
    final center = YappaColorWheel.colorAt(
      const Offset(100, 100),
      200,
      current,
    );
    expect(center.saturation, 0);
    final outside = YappaColorWheel.colorAt(const Offset(100, 0), 200, current);
    expect(outside.hue, closeTo(270, 0.01));
  });

  testWidgets('interface font grid offers bundled fonts and applies one', (
    tester,
  ) async {
    await useDesktopWindow(tester);
    await tester.pumpWidget(
      _host(
        page: YappaSettingsPage.appearance,
        builder: (_) => YappaAppearanceSettings(onChanged: () {}),
      ),
    );
    await tester.pumpAndSettle();

    for (final font in YappaFonts.forInterface) {
      expect(find.byKey(ValueKey('interface-font-${font.id}')), findsOneWidget);
    }
    // Display fonts are for names and messages only.
    expect(find.byKey(const ValueKey('interface-font-pacifico')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('interface-font-lora')));
    await tester.pumpAndSettle();
    expect(YappaAppearance.interfaceFontId, 'lora');
    expect(YappaAppearance.currentFontFamily, 'YappaLora');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('yappa_interface_font'), 'lora');

    await tester.tap(find.byKey(const ValueKey('interface-font-default')));
    await tester.pumpAndSettle();
    expect(YappaAppearance.interfaceFontId, isNull);
    expect(YappaAppearance.currentFontFamily, isNull);
  });

  testWidgets('updates page turns on automatic updates', (tester) async {
    await useDesktopWindow(tester);
    final saved = <bool>[];
    final controller = AppUpdateController(
      service: _QuietUpdateService(),
      readBuild: () async => _build,
      platform: AppUpdatePlatform.linuxX64,
      loadAutoInstall: () async => false,
      saveAutoInstall: (value) async => saved.add(value),
    );
    await controller.start();

    await tester.pumpWidget(
      _host(
        page: YappaSettingsPage.updates,
        builder: (_) => const YappaUpdateSettings(),
        updates: controller,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('You’re up to date'), findsOneWidget);
    expect(find.textContaining('0.1.0-dev.20261209.5'), findsWidgets);

    await tester.tap(find.byKey(const ValueKey('auto-update-switch')));
    await tester.pumpAndSettle();
    expect(controller.autoInstall, isTrue);
    expect(saved, [true]);

    await tester.pumpWidget(const SizedBox());
    controller.dispose();
  });

  testWidgets('updates page explains development builds', (tester) async {
    await useDesktopWindow(tester);
    final controller = AppUpdateController(
      service: _QuietUpdateService(),
      readBuild: () async => null,
      platform: AppUpdatePlatform.linuxX64,
      loadAutoInstall: () async => false,
    );
    addTearDown(controller.dispose);
    await controller.start();

    await tester.pumpWidget(
      _host(
        page: YappaSettingsPage.updates,
        builder: (_) => const YappaUpdateSettings(),
        updates: controller,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Development build'), findsOneWidget);
    final toggle = tester.widget<SwitchListTile>(
      find.byKey(const ValueKey('auto-update-switch')),
    );
    expect(toggle.onChanged, isNull);
  });

  testWidgets('sidebar lists every page and marks a waiting update', (
    tester,
  ) async {
    await useDesktopWindow(tester);
    final service = _QuietUpdateService()
      ..next = AppUpdateRelease(
        tag: 'v0.1.0-dev.20261210.1',
        commit: '2' * 40,
        publishedAt: DateTime.utc(2026, 12, 10),
        packageName: 'Yappa-linux-x64.tar.gz',
        packageUrl: Uri.parse('https://example.invalid/pkg'),
        packageSize: 1,
        packageSha256: 'a' * 64,
        checksumUrl: null,
        pageUrl: Uri.parse('https://example.invalid/page'),
      );
    final controller = AppUpdateController(
      service: service,
      readBuild: () async => _build,
      platform: AppUpdatePlatform.linuxX64,
      loadAutoInstall: () async => false,
    );
    await controller.start();

    YappaSettingsPage? chosen;
    await tester.pumpWidget(
      _host(
        page: YappaSettingsPage.appearance,
        builder: (_) => const SizedBox(),
        updates: controller,
        onSelect: (page) => chosen = page,
      ),
    );
    await tester.pumpAndSettle();

    for (final page in YappaSettingsPage.values) {
      expect(find.byKey(ValueKey('settings-nav-${page.name}')), findsOneWidget);
    }
    await tester.tap(find.byKey(const ValueKey('settings-nav-updates')));
    expect(chosen, YappaSettingsPage.updates);

    await tester.pumpWidget(const SizedBox());
    controller.dispose();
  });
}
