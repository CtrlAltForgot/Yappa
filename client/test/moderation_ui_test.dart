import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/app/theme.dart';
import 'package:yappa/features/chat/slash_commands.dart';
import 'package:yappa/features/members/member_sidebar.dart';
import 'package:yappa/models/ban_model.dart';
import 'package:yappa/models/member_model.dart';
import 'package:yappa/models/voice_models.dart';

Member _member(String id, String username, {String? name, String role = 'member'}) {
  return Member(
    id: id,
    username: username,
    name: name ?? username,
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
}

void main() {
  final mishka = _member('1', 'mishka', role: 'owner');
  final lexi = _member('2', 'lexi', name: 'Lexi');
  final ajax = _member('3', 'ajax', name: 'Ajax the Great');
  final members = [mishka, lexi, ajax];

  ClearCommand clear(String text) {
    final result = parseSlashCommand(text, members);
    expect(result, isA<SlashClear>(), reason: text);
    return (result as SlashClear).command;
  }

  String error(String text) {
    final result = parseSlashCommand(text, members);
    expect(result, isA<SlashCommandError>(), reason: text);
    return (result as SlashCommandError).message;
  }

  group('/clear parsing', () {
    test('ordinary messages are not commands', () {
      for (final text in [
        'hello',
        '',
        '   ',
        '/shrug',
        '/clearly not a command',
        'please /clear 5',
        '/ clear 5',
      ]) {
        expect(
          parseSlashCommand(text, members),
          isA<SlashNotACommand>(),
          reason: text,
        );
      }
    });

    test('reads every documented form', () {
      expect(clear('/clear 50').scope, ClearScope.count);
      expect(clear('/clear 50').count, 50);
      expect(clear('/clear 50').member, isNull);
      expect(clear('/clear today').scope, ClearScope.today);
      expect(clear('/clear week').scope, ClearScope.week);
      expect(clear('/clear all').scope, ClearScope.all);
      expect(clear('  /CLEAR   Today  ').scope, ClearScope.today);

      final counted = clear('/clear 50 @lexi');
      expect(counted.count, 50);
      expect(counted.member!.id, '2');
      final today = clear('/clear today @LEXI');
      expect(today.scope, ClearScope.today);
      expect(today.member!.id, '2');
      // The name may come first, and a display name works when it is one word.
      expect(clear('/clear @lexi all').member!.id, '2');
      expect(clear('/clear all @ajax').member!.id, '3');
    });

    test('explains mistakes instead of sending them as messages', () {
      expect(error('/clear'), clearCommandUsage);
      expect(error('/clear everything'), clearCommandUsage);
      expect(error('/clear 5 10'), clearCommandUsage);
      expect(error('/clear @lexi'), clearCommandUsage);
      expect(error('/clear 0'), contains('between 1 and 1000'));
      expect(error('/clear 1001'), contains('between 1 and 1000'));
      expect(error('/clear -5'), contains('between 1 and 1000'));
      expect(error('/clear 5 @nobody'), 'No member is called nobody.');
      expect(error('/clear 5 @lexi @ajax'), 'Name one person at a time.');
    });

    test('builds the request and the confirmation question', () {
      final now = DateTime(2026, 12, 9, 1, 15);
      expect(clear('/clear 50').toRequest(now), {'count': 50});
      expect(clear('/clear all @lexi').toRequest(now), {
        'all': true,
        'userId': '2',
      });
      expect(clear('/clear today').toRequest(now), {
        'since': DateTime(2026, 12, 9).toUtc().toIso8601String(),
      });
      expect(clear('/clear week').toRequest(now), {
        'since': DateTime(2026, 12, 2, 1, 15).toUtc().toIso8601String(),
      });

      expect(
        clear('/clear 50').confirmationFor('general'),
        'Delete the newest 50 messages in general?',
      );
      expect(
        clear('/clear 1').confirmationFor('general'),
        'Delete the newest message in general?',
      );
      expect(
        clear('/clear today @lexi').confirmationFor('general'),
        'Delete every message sent today from Lexi in general?',
      );
      expect(
        clear('/clear all').confirmationFor('ideas'),
        'Delete every message in ideas?',
      );
    });
  });

  group('member list moderation', () {
    Future<void> pumpSidebar(
      WidgetTester tester, {
      Future<void> Function(Member member)? onKick,
      Future<void> Function(Member member, String reason)? onBan,
    }) async {
      tester.view.physicalSize = const Size(900, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildYappaTheme(),
          home: Scaffold(
            body: Row(
              children: [
                const Expanded(child: SizedBox()),
                MemberSidebar(
                  members: members,
                  currentUserId: '1',
                  onKickMember: onKick,
                  onBanMember: onBan,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
    }

    Future<void> rightClick(WidgetTester tester, Finder finder) async {
      await tester.tap(finder, buttons: kSecondaryButton);
      await tester.pumpAndSettle();
    }

    testWidgets('the owner can kick a member from the right-click menu', (
      tester,
    ) async {
      final kicked = <String>[];
      await pumpSidebar(
        tester,
        onKick: (member) async => kicked.add(member.id),
        onBan: (member, reason) async {},
      );

      await rightClick(tester, find.byKey(const ValueKey('member-menu-2')));
      expect(find.text('Kick Lexi'), findsOneWidget);
      expect(find.text('Ban Lexi'), findsOneWidget);

      await tester.tap(find.text('Kick Lexi'));
      await tester.pumpAndSettle();
      expect(find.text('Kick Lexi?'), findsOneWidget);
      expect(kicked, isEmpty);

      await tester.tap(find.byKey(const ValueKey('member-kick-confirm')));
      await tester.pumpAndSettle();
      expect(kicked, ['2']);
      expect(find.text('Lexi was kicked.'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('banning asks for confirmation and passes the reason', (
      tester,
    ) async {
      final banned = <String>[];
      await pumpSidebar(
        tester,
        onKick: (member) async {},
        onBan: (member, reason) async => banned.add('${member.id}:$reason'),
      );

      await rightClick(tester, find.byKey(const ValueKey('member-menu-3')));
      await tester.tap(find.text('Ban Ajax the Great'));
      await tester.pumpAndSettle();
      expect(find.text('Ban Ajax the Great?'), findsOneWidget);

      await tester.enterText(find.byType(TextField), '  spam  ');
      await tester.tap(find.byKey(const ValueKey('member-ban-confirm')));
      await tester.pumpAndSettle();
      expect(banned, ['3:spam']);
      expect(find.text('Ajax the Great was banned.'), findsOneWidget);
    });

    testWidgets('cancelling changes nothing and errors are shown', (
      tester,
    ) async {
      var attempts = 0;
      await pumpSidebar(
        tester,
        onKick: (member) async {
          attempts += 1;
          throw Exception('That member could not be found.');
        },
        onBan: (member, reason) async {},
      );

      await rightClick(tester, find.byKey(const ValueKey('member-menu-2')));
      await tester.tap(find.text('Kick Lexi'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(attempts, 0);

      await rightClick(tester, find.byKey(const ValueKey('member-menu-2')));
      await tester.tap(find.text('Kick Lexi'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('member-kick-confirm')));
      await tester.pumpAndSettle();
      expect(attempts, 1);
      expect(find.text('That member could not be found.'), findsOneWidget);
    });

    testWidgets('the owner and yourself have no menu; members have none at all', (
      tester,
    ) async {
      await pumpSidebar(
        tester,
        onKick: (member) async {},
        onBan: (member, reason) async {},
      );
      expect(find.byKey(const ValueKey('member-menu-1')), findsNothing);
      expect(find.byKey(const ValueKey('member-menu-2')), findsOneWidget);

      await pumpSidebar(tester);
      expect(find.byKey(const ValueKey('member-menu-2')), findsNothing);
      expect(find.byKey(const ValueKey('member-menu-3')), findsNothing);
    });
  });

  test('bans read their display fields with fallbacks', () {
    final full = ServerBan.fromJson({
      'id': 4,
      'displayName': 'Lexi',
      'username': 'lexi',
      'reason': ' spam ',
      'createdAt': '2026-12-09T07:00:00.000Z',
    });
    expect(full.id, '4');
    expect(full.name, 'Lexi');
    expect(full.reason, 'spam');
    expect(full.createdAt, DateTime.utc(2026, 12, 9, 7));

    final sparse = ServerBan.fromJson({'id': '5', 'usernameSnapshot': 'gone'});
    expect(sparse.name, 'gone');
    expect(sparse.reason, isNull);
    expect(ServerBan.fromJson({'id': '6'}).name, 'Unknown account');
  });
}
