import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yappa/app/app_state.dart';
import 'package:yappa/app/theme.dart';
import 'package:yappa/app/yappa_fonts.dart';
import 'package:yappa/features/settings/user_settings_dialog.dart';
import 'package:yappa/models/member_model.dart';
import 'package:yappa/models/server_model.dart';

void main() {
  group('YappaFonts', () {
    test('matches the server allowlists', () {
      final source = File('../server/src/profile-fonts.js').readAsStringSync();
      List<String?> idsIn(String list) {
        final start = source.indexOf('$list = Object.freeze([');
        final end = source.indexOf(']);', start);
        return RegExp(r"'([a-z0-9-]+)'")
            .allMatches(source.substring(start, end))
            .map((m) => m.group(1))
            .toList();
      }

      final profile = idsIn('PROFILE_FONT_IDS');
      expect(profile, YappaFonts.forProfiles.map((f) => f.id).toList());
      // Server names may also use the display faces listed after them.
      expect([
        ...profile,
        ...idsIn('BRANDING_FONT_IDS'),
      ], YappaFonts.all.map((f) => f.id).toList());
    });

    test('every font is declared and shipped with a license', () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      for (final font in YappaFonts.all) {
        expect(pubspec, contains('family: ${font.family}'), reason: font.id);
      }
      final assetPattern = RegExp(r'asset: (assets/fonts/\S+\.ttf)');
      final assets = assetPattern.allMatches(pubspec).map((m) => m.group(1)!);
      expect(assets, isNotEmpty);
      for (final asset in assets) {
        expect(File(asset).existsSync(), isTrue, reason: asset);
      }
      expect(YappaFonts.licenseFiles, hasLength(YappaFonts.all.length));
      for (final file in YappaFonts.licenseFiles.values) {
        final license = File('assets/fonts/licenses/$file');
        expect(license.existsSync(), isTrue, reason: file);
        expect(license.readAsStringSync(), contains('SIL Open Font License'));
      }
    });

    test('looks fonts up by id', () {
      expect(YappaFonts.byId(' Lora ')?.family, 'YappaLora');
      expect(YappaFonts.byId('unknown-future-font'), isNull);
      expect(YappaFonts.familyFor(null), isNull);
      expect(YappaFonts.forInterface.any((f) => f.id == 'pacifico'), isFalse);
    });

    test('styles a server name in the server font', () {
      const base = TextStyle(fontSize: 20, fontWeight: FontWeight.w800);
      expect(YappaFonts.brandStyle(base, null), same(base));
      expect(YappaFonts.brandStyle(base, ''), same(base));
      expect(YappaFonts.brandStyle(base, 'from-a-newer-yappa'), same(base));

      final gothic = YappaFonts.brandStyle(base, 'unifraktur');
      expect(gothic.fontFamily, 'YappaUnifraktur');
      expect(gothic.fontWeight, FontWeight.w400);
      expect(gothic.fontSize, greaterThan(20));

      final engraved = YappaFonts.brandStyle(base, 'cinzel');
      expect(engraved.fontFamily, 'YappaCinzel');
      expect(engraved.fontWeight, FontWeight.w800);
      // Bold is only kept where a Bold file ships.
      final pubspec = File('pubspec.yaml').readAsStringSync();
      for (final font in YappaFonts.all) {
        final block = pubspec
            .split('family: ${font.family}\n')[1]
            .split('- family:')[0];
        expect(block.contains('weight: 700'), font.hasBold, reason: font.id);
      }
    });

    test('a server record keeps, clears or does not know its name font', () {
      Map<String, dynamic> json(Object? branding) => {
        'id': 's',
        'name': 'mishka\'s lair',
        'branding': ?branding,
      };
      expect(
        ChatServer.fromJson(json({'font': 'Unifraktur'})).brandFont,
        'unifraktur',
      );
      expect(ChatServer.fromJson(json({'font': null})).brandFont, '');
      expect(ChatServer.fromJson(json(<String, dynamic>{})).brandFont, '');
      expect(ChatServer.fromJson(json(null)).brandFont, isNull);
      final saved = ChatServer.fromJson(json({'font': 'cinzel'}));
      expect(ChatServer.fromJson(saved.toJson()).brandFont, 'cinzel');
      // A cleared font replaces the old one; an unknown one does not.
      expect(saved.copyWith(brandFont: '').brandFont, '');
      expect(saved.copyWith().brandFont, 'cinzel');
    });
  });

  group('interface font preference', () {
    test('carries over the old Serif and Monospace choices', () async {
      SharedPreferences.setMockInitialValues({'yappa_font_preset': 'serif'});
      await YappaAppearance.load();
      expect(YappaAppearance.interfaceFontId, 'lora');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('yappa_interface_font'), 'lora');
      expect(prefs.containsKey('yappa_font_preset'), isFalse);
    });

    test('drops an installed system font from the previous release', () async {
      SharedPreferences.setMockInitialValues({
        'yappa_font_family': 'BigBlueTerm437 Nerd Font',
      });
      await YappaAppearance.load();
      expect(YappaAppearance.interfaceFontId, isNull);
      expect(YappaAppearance.currentFontFamily, isNull);
    });

    test('ignores a display font saved as the interface font', () async {
      SharedPreferences.setMockInitialValues({
        'yappa_interface_font': 'press-start',
      });
      await YappaAppearance.load();
      expect(YappaAppearance.interfaceFontId, isNull);
    });
  });

  test('members carry their profile fonts', () {
    final member = Member.fromJson({
      'id': '7',
      'username': 'fontfan',
      'name': 'Font Fan',
      'nameFont': 'Pacifico',
      'messageFont': 'lora',
    });
    expect(member.nameFont, 'pacifico');
    expect(member.messageFont, 'lora');
    expect(Member.fromJson(member.toJson()).messageFont, 'lora');
    final cleared = member.copyWith(clearNameFont: true);
    expect(cleared.nameFont, isNull);
    expect(cleared.messageFont, 'lora');
    expect(Member.fromJson({'id': '1', 'username': 'old'}).nameFont, isNull);
  });

  testWidgets('profile preview draws the chosen fonts', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: ProfileMessagePreview(
            name: 'Font Fan',
            avatarUrl: null,
            nameFont: 'pacifico',
            messageFont: 'jetbrains-mono',
          ),
        ),
      ),
    );
    final name = tester.widget<Text>(
      find.byKey(const ValueKey('preview-name')),
    );
    final message = tester.widget<Text>(
      find.byKey(const ValueKey('preview-message')),
    );
    expect(name.style?.fontFamily, 'YappaPacifico');
    expect(message.style?.fontFamily, 'YappaJetBrainsMono');
  });

  testWidgets('user settings opens every page without layout errors', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    await YappaAppearance.load();
    tester.view.physicalSize = const Size(1280, 820);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final appState = AppState.empty();

    await tester.pumpWidget(
      MaterialApp(
        theme: buildYappaTheme(),
        home: Scaffold(
          body: YappaUserSettings(appState: appState, onClose: () {}),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('display-name-field')), findsOneWidget);
    expect(
      find.textContaining('Names on this server are 2 to 32 characters.'),
      findsOneWidget,
    );

    for (final page in UserSettingsPage.values) {
      await tester.tap(find.byKey(ValueKey('settings-nav-${page.name}')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: page.name);
    }

    await tester.tap(find.byKey(const ValueKey('settings-nav-fonts')));
    await tester.pumpAndSettle();
    for (final font in YappaFonts.forProfiles) {
      expect(find.byKey(ValueKey('name-font-${font.id}')), findsOneWidget);
      expect(find.byKey(ValueKey('message-font-${font.id}')), findsOneWidget);
    }
    // Both font grids and the preview fit without scrolling.
    final last = tester.getRect(
      find.byKey(const ValueKey('message-font-press-start')),
    );
    final preview = tester.getRect(
      find.byKey(const ValueKey('preview-message')),
    );
    final page = tester.getRect(
      find.byKey(const ValueKey('settings-page-fonts')),
    );
    expect(page.contains(last.bottomRight - const Offset(1, 1)), isTrue);
    expect(page.contains(preview.bottomRight - const Offset(1, 1)), isTrue);

    // Picking without a session reports the problem instead of failing.
    await tester.tap(find.byKey(const ValueKey('name-font-lora')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('user-settings-status')), findsOneWidget);
    expect(find.text('Sign in before editing your profile.'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });
}
