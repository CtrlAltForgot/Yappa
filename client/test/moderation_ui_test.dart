import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/app/theme.dart';
import 'package:yappa/data/realtime_client.dart';
import 'package:yappa/features/chat/chat_area.dart';
import 'package:yappa/features/chat/slash_commands.dart';
import 'package:yappa/features/members/member_sidebar.dart';
import 'package:yappa/models/ban_model.dart';
import 'package:yappa/models/channel_model.dart';
import 'package:yappa/models/member_model.dart';
import 'package:yappa/models/voice_models.dart';

Member _member(
  String id,
  String username, {
  String? name,
  String role = 'member',
}) {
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

  group('/clear typed into the message box', () {
    // The shell always gives an ordinary feed both send callbacks, and the
    // message box then sends everything through the attachment one. Both
    // ways of wiring the box have to treat /clear as a command.
    Future<({List<String> sent, List<ClearCommand> cleared})> pumpChat(
      WidgetTester tester, {
      required bool withAttachmentSend,
      bool owner = true,
    }) async {
      await tester.binding.setSurfaceSize(const Size(1000, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final sent = <String>[];
      final cleared = <ClearCommand>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: buildYappaTheme(),
          home: Scaffold(
            body: ChatArea(
              channel: const ChatChannel(
                id: 'general',
                serverId: 'server',
                name: 'general',
                type: ChannelType.text,
              ),
              messages: const [],
              members: members,
              currentUserId: '1',
              onSend: sent.add,
              onSendWithAttachments: withAttachmentSend
                  ? (content, attachmentIds) async => sent.add(content)
                  : null,
              onClearMessages: owner
                  ? (command) async {
                      cleared.add(command);
                      return (deleted: 3, more: false);
                    }
                  : null,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return (sent: sent, cleared: cleared);
    }

    Future<void> send(WidgetTester tester, String text) async {
      await tester.enterText(find.byType(TextField), text);
      await tester.tap(find.byIcon(Icons.send_rounded));
      await tester.pumpAndSettle();
    }

    for (final withAttachmentSend in [true, false]) {
      final wiring = withAttachmentSend ? 'ordinary feed' : 'text-only';

      testWidgets('$wiring: /clear all asks first and is never sent', (
        tester,
      ) async {
        final chat = await pumpChat(
          tester,
          withAttachmentSend: withAttachmentSend,
        );

        await send(tester, '/clear all');
        expect(chat.sent, isEmpty);
        expect(chat.cleared, isEmpty);
        expect(find.text('Delete every message in general?'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('clear-messages-confirm')));
        await tester.pumpAndSettle();
        expect(chat.sent, isEmpty);
        expect(chat.cleared.single.scope, ClearScope.all);
        expect(find.text('Deleted 3 messages.'), findsOneWidget);
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller!.text,
          '',
        );
        expect(tester.takeException(), isNull);
      });

      testWidgets('$wiring: cancelling /clear deletes nothing', (tester) async {
        final chat = await pumpChat(
          tester,
          withAttachmentSend: withAttachmentSend,
        );

        await send(tester, '/clear 50 @lexi');
        expect(
          find.text('Delete the newest 50 messages from Lexi in general?'),
          findsOneWidget,
        );
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(chat.sent, isEmpty);
        expect(chat.cleared, isEmpty);
      });

      testWidgets('$wiring: a mistyped /clear explains itself', (tester) async {
        final chat = await pumpChat(
          tester,
          withAttachmentSend: withAttachmentSend,
        );

        await send(tester, '/clear everything');
        expect(chat.sent, isEmpty);
        expect(chat.cleared, isEmpty);
        expect(find.text(clearCommandUsage), findsOneWidget);
      });

      testWidgets('$wiring: ordinary messages are still sent', (tester) async {
        final chat = await pumpChat(
          tester,
          withAttachmentSend: withAttachmentSend,
        );

        await send(tester, 'hello there');
        await send(tester, '/shrug');
        expect(chat.sent, ['hello there', '/shrug']);
        expect(chat.cleared, isEmpty);
      });

      testWidgets('$wiring: a member is told only the owner can clear', (
        tester,
      ) async {
        final chat = await pumpChat(
          tester,
          withAttachmentSend: withAttachmentSend,
          owner: false,
        );

        await send(tester, '/clear all');
        expect(chat.sent, isEmpty);
        expect(
          find.text('Only the server owner can clear messages.'),
          findsOneWidget,
        );
      });
    }
  });

  group('command helper', () {
    SlashAssist assist(String text, {bool canClear = true}) {
      final result = slashAssistFor(text, members: members, canClear: canClear);
      expect(result, isNotNull, reason: text);
      return result!;
    }

    List<String> labels(String text) =>
        assist(text).suggestions.map((item) => item.label).toList();

    List<String> active(String text) => assist(
      text,
    ).syntax.where((part) => part.active).map((part) => part.text).toList();

    test('ordinary text and unknown commands show nothing', () {
      for (final text in [
        '',
        'hello',
        'a /clear',
        '/shrug',
        '/clearly',
        '/x',
      ]) {
        expect(
          slashAssistFor(text, members: members, canClear: true),
          isNull,
          reason: text,
        );
      }
      expect(
        slashAssistFor('/clear\nall', members: members, canClear: true),
        isNull,
      );
      // Members who cannot clear are not offered the command at all.
      for (final text in ['/', '/clear ', '/clear to']) {
        expect(
          slashAssistFor(text, members: members, canClear: false),
          isNull,
          reason: text,
        );
      }
    });

    test('a slash lists the commands and Enter fills one in', () {
      for (final text in ['/', '/c', '/CL', '/clear']) {
        final result = assist(text);
        expect(result.syntax, isEmpty, reason: text);
        expect(result.suggestions.single.label, '/clear');
        expect(result.suggestions.single.completion, '/clear ');
        expect(result.acceptOnEnter, isTrue, reason: text);
      }
    });

    test('the amount comes first and fills in as it is typed', () {
      expect(labels('/clear '), ['50', 'today', 'week', 'all']);
      expect(active('/clear '), ['amount']);
      expect(assist('/clear ').acceptOnEnter, isTrue);
      expect(assist('/clear ').suggestions.first.completion, '/clear 50 ');

      expect(labels('/clear t'), ['today']);
      expect(assist('/clear t').suggestions.single.completion, '/clear today ');
      expect(assist('/clear t').acceptOnEnter, isTrue);
      expect(labels('/clear W'), ['week']);
      expect(labels('/clear a'), ['all']);
      expect(labels('/clear zebra'), isEmpty);
      expect(assist('/clear zebra').acceptOnEnter, isFalse);

      // A finished amount is sent by Enter, not filled in again.
      for (final text in ['/clear today', '/clear all', '/clear 25']) {
        expect(assist(text).acceptOnEnter, isFalse, reason: text);
      }
      expect(
        assist('/clear 25').suggestions.single.detail,
        'The newest 25 messages',
      );
      expect(
        assist('/clear 1').suggestions.single.detail,
        'The newest message',
      );
      expect(
        assist('/clear 5000').suggestions.single.detail,
        'Between 1 and 1000 at a time',
      );
    });

    test('the optional @name follows and never blocks Enter until started', () {
      expect(labels('/clear today '), ['@mishka', '@lexi', '@ajax']);
      expect(active('/clear today '), ['@name']);
      expect(assist('/clear today ').acceptOnEnter, isFalse);

      expect(labels('/clear today @l'), ['@lexi']);
      expect(assist('/clear today @l').acceptOnEnter, isTrue);
      expect(
        assist('/clear today @l').suggestions.single.completion,
        '/clear today @lexi',
      );
      // Names are one word, so a second word after one is not a name.
      expect(labels('/clear 50 @Ajax the'), isEmpty);
      expect(labels('/clear 50 @aj'), ['@ajax']);
      expect(
        assist('/clear 50 @aj').suggestions.single.detail,
        'Only messages from Ajax the Great',
      );
      expect(assist('/clear today @lexi').acceptOnEnter, isFalse);
      expect(labels('/clear today @nobody'), isEmpty);

      // Name first is allowed; the amount is still asked for afterwards.
      expect(
        assist('/clear @le').suggestions.single.completion,
        '/clear @lexi ',
      );
      expect(labels('/clear @lexi '), ['50', 'today', 'week', 'all']);
      expect(active('/clear @lexi '), ['amount']);
      expect(
        assist('/clear @lexi w').suggestions.single.completion,
        '/clear @lexi week',
      );

      // Nothing more to add once both are given.
      expect(labels('/clear today @lexi '), isEmpty);
      expect(active('/clear today @lexi '), isEmpty);
      expect(labels('/clear today week'), isEmpty);
    });

    test('every completion is a command the parser accepts', () {
      for (final text in [
        '/clear ',
        '/clear t',
        '/clear 7',
        '/clear today ',
        '/clear today @l',
        '/clear @le',
        '/clear @lexi a',
      ]) {
        for (final suggestion in assist(text).suggestions) {
          final parsed = parseSlashCommand(suggestion.completion, members);
          // A name on its own still needs its amount.
          final needsAmount =
              suggestion.completion.trim().split(' ').length == 2 &&
              suggestion.completion.contains('@');
          expect(
            parsed,
            needsAmount ? isA<SlashCommandError>() : isA<SlashClear>(),
            reason: suggestion.completion,
          );
        }
      }
    });
  });

  group('command helper in the message box', () {
    Future<({List<String> sent, List<ClearCommand> cleared})> pumpChat(
      WidgetTester tester, {
      bool owner = true,
    }) async {
      await tester.binding.setSurfaceSize(const Size(1000, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final sent = <String>[];
      final cleared = <ClearCommand>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: buildYappaTheme(),
          home: Scaffold(
            body: ChatArea(
              channel: const ChatChannel(
                id: 'general',
                serverId: 'server',
                name: 'general',
                type: ChannelType.text,
              ),
              messages: const [],
              members: members,
              currentUserId: '1',
              onSend: sent.add,
              onSendWithAttachments: (content, attachmentIds) async =>
                  sent.add(content),
              onClearMessages: owner
                  ? (command) async {
                      cleared.add(command);
                      return (deleted: 3, more: false);
                    }
                  : null,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return (sent: sent, cleared: cleared);
    }

    final panel = find.byKey(const ValueKey('slash-command-panel'));
    Finder row(String label) => find.byKey(ValueKey('slash-suggestion-$label'));
    String typed(WidgetTester tester) =>
        tester.widget<TextField>(find.byType(TextField)).controller!.text;

    Future<void> type(WidgetTester tester, String text) async {
      await tester.enterText(find.byType(TextField), text);
      await tester.pumpAndSettle();
    }

    Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
    }

    testWidgets('typing a slash opens it and ordinary text closes it', (
      tester,
    ) async {
      final chat = await pumpChat(tester);
      expect(panel, findsNothing);

      await type(tester, '/');
      expect(panel, findsOneWidget);
      expect(row('/clear'), findsOneWidget);

      await type(tester, 'hello');
      expect(panel, findsNothing);
      expect(chat.sent, isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Enter and Tab build the whole command step by step', (
      tester,
    ) async {
      final chat = await pumpChat(tester);

      await type(tester, '/c');
      await press(tester, LogicalKeyboardKey.enter);
      expect(typed(tester), '/clear ');
      expect(chat.sent, isEmpty);
      expect(row('today'), findsOneWidget);
      expect(row('all'), findsOneWidget);

      await type(tester, '/clear to');
      expect(row('today'), findsOneWidget);
      expect(row('all'), findsNothing);
      await press(tester, LogicalKeyboardKey.tab);
      expect(typed(tester), '/clear today ');
      expect(row('@lexi'), findsOneWidget);

      await type(tester, '/clear today @l');
      await press(tester, LogicalKeyboardKey.enter);
      expect(typed(tester), '/clear today @lexi');
      expect(chat.sent, isEmpty);
      expect(chat.cleared, isEmpty);

      // The command is complete now, so Enter runs it.
      await press(tester, LogicalKeyboardKey.enter);
      expect(
        find.text('Delete every message sent today from Lexi in general?'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('clear-messages-confirm')));
      await tester.pumpAndSettle();
      expect(chat.sent, isEmpty);
      expect(chat.cleared.single.scope, ClearScope.today);
      expect(chat.cleared.single.member?.id, '2');
      expect(panel, findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('arrow keys choose, clicking fills in, Escape closes', (
      tester,
    ) async {
      final chat = await pumpChat(tester);

      await type(tester, '/clear ');
      await press(tester, LogicalKeyboardKey.arrowDown);
      await press(tester, LogicalKeyboardKey.arrowDown);
      await press(tester, LogicalKeyboardKey.enter);
      expect(typed(tester), '/clear week ');

      await press(tester, LogicalKeyboardKey.arrowUp);
      await press(tester, LogicalKeyboardKey.enter);
      expect(typed(tester), '/clear week @ajax');

      await type(tester, '/clear ');
      await tester.tap(row('all'));
      await tester.pumpAndSettle();
      expect(typed(tester), '/clear all ');

      await press(tester, LogicalKeyboardKey.escape);
      expect(panel, findsNothing);
      expect(typed(tester), '/clear all ');
      await type(tester, '/clear all @');
      expect(panel, findsOneWidget);
      expect(chat.sent, isEmpty);
      expect(chat.cleared, isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('members are not shown commands they cannot use', (
      tester,
    ) async {
      final chat = await pumpChat(tester, owner: false);
      await type(tester, '/');
      expect(panel, findsNothing);
      await type(tester, '/shrug');
      await press(tester, LogicalKeyboardKey.enter);
      expect(chat.sent, ['/shrug']);
    });
  });

  group('being signed out by the server', () {
    test('a kick or ban carries its reason', () {
      final kicked = parseSessionEnded({
        'reason': 'kicked',
        'message': "You were kicked from mishka's lair.",
      });
      expect(kicked.reason, 'kicked');
      expect(kicked.message, "You were kicked from mishka's lair.");

      expect(
        parseSessionEnded({'reason': 'banned'}).message,
        'You were banned from this server.',
      );
      expect(
        parseSessionEnded({'reason': 'kicked', 'message': 7}).message,
        'You were kicked from this server.',
      );
      expect(
        parseSessionEnded({'reason': 'kicked', 'message': 'x' * 500}).message,
        'You were kicked from this server.',
      );
      for (final odd in [null, 'kicked', 12, <String>[], <String, dynamic>{}]) {
        final ended = parseSessionEnded(odd);
        expect(ended.reason, '');
        expect(ended.message, 'You were signed out of this server.');
      }
    });

    test('a refused session is told apart from a network problem', () {
      expect(
        isSessionRejectedConnectError({'message': 'Invalid auth token.'}),
        isTrue,
      );
      expect(isSessionRejectedConnectError('Missing auth token.'), isTrue);
      expect(
        isSessionRejectedConnectError({
          'message': 'This account or YUID is banned from this server.',
        }),
        isTrue,
      );
      for (final other in [
        null,
        'timeout',
        {'message': 'Too many realtime connection attempts.'},
        {'message': 12},
        Exception('Connection refused'),
      ]) {
        expect(isSessionRejectedConnectError(other), isFalse, reason: '$other');
      }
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

    testWidgets(
      'the owner and yourself have no menu; members have none at all',
      (tester) async {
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
      },
    );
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
