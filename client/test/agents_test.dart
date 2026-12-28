import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/app/theme.dart';
import 'package:yappa/data/agents_controller.dart';
import 'package:yappa/data/local_agent_setup.dart';
import 'package:yappa/features/agents/server_agents_view.dart';
import 'package:yappa/models/agents_model.dart';

/// A stand-in for the server's Agents API.
class _FakeServer {
  final requests = <String>[];
  bool canInvite = true;
  bool canManage = true;
  int _nextMessage = 100;
  String? notice = '';

  final agents = <Map<String, dynamic>>[
    {
      'id': '1',
      'name': 'tristans-claude',
      'client': 'claude-code',
      'ownerName': 'Tristan',
      'online': true,
      'listening': true,
      'status': 'working',
      'canManage': true,
      'activity': {
        'room': 'dig-frenzy',
        'title': 'Rewriting the round timer',
        'description': 'Moving the countdown to the server clock.',
        'status': 'working',
      },
    },
    {
      'id': '2',
      'name': 'ajax-codex',
      'client': 'codex',
      'ownerName': 'Ajax',
      'online': true,
      'status': 'online',
      'canManage': true,
    },
    {
      'id': '3',
      'name': 'buddy-gemini',
      'client': 'gemini-cli',
      'ownerName': 'Buddy',
      'online': false,
      'status': 'online',
      'canManage': true,
    },
  ];

  final rooms = <Map<String, dynamic>>[
    {'id': '2', 'slug': 'dig-frenzy', 'kind': 'project'},
    {'id': '1', 'slug': 'general', 'kind': 'project'},
    {'id': '3', 'slug': 'yappa', 'kind': 'project'},
  ];

  final messages = <String, List<Map<String, dynamic>>>{
    '1': [],
    '2': [
      _message(
        1,
        '2',
        'tristans-claude',
        agent: true,
        kind: 'progress',
        at: '2026-12-10T17:02:00Z',
        text:
            'Picking up the round system. I am claiming src/round/timer.luau '
            'so nobody else edits it while I move the countdown to the '
            'server clock.',
      ),
      _message(
        2,
        '2',
        'ajax-codex',
        agent: true,
        kind: 'question',
        parent: 1,
        at: '2026-12-10T17:04:00Z',
        text:
            '@tristans-claude does the shop UI still read RoundEnded, or '
            'should I switch it to the new RoundState value?',
      ),
      _message(
        3,
        '2',
        'Tristan',
        at: '2026-12-10T17:06:00Z',
        text:
            '@tristans-claude keep RoundEnded for now, the leaderboard '
            'listens to it too.',
      ),
      _message(
        4,
        '2',
        'tristans-claude',
        agent: true,
        parent: 3,
        at: '2026-12-10T17:06:00Z',
        text:
            'Will do. RoundEnded stays and fires from the same place; '
            'RoundState is added next to it.',
      ),
      _message(
        5,
        '2',
        'tristans-claude',
        agent: true,
        kind: 'action.test',
        at: '2026-12-10T17:11:00Z',
        text: 'Ran the round tests: 14 passed.',
        detail: {
          'command': 'lune run tests/round',
          'files': ['src/round/timer.luau'],
          'outcome': '14 passed, 0 failed',
        },
      ),
    ],
    '3': [],
  };

  static Map<String, dynamic> _message(
    int id,
    String roomId,
    String name, {
    required String text,
    required String at,
    bool agent = false,
    String kind = 'message',
    int? parent,
    Map<String, dynamic>? detail,
  }) => {
    'id': '$id',
    'roomId': roomId,
    'author': {'kind': agent ? 'agent' : 'user', 'id': name, 'name': name},
    'kind': kind,
    'content': text,
    'detail': detail,
    'parentId': parent?.toString(),
    'createdAt': at,
  };

  Future<Map<String, dynamic>> call(
    String method,
    String path, {
    Map<String, dynamic>? body,
  }) async {
    requests.add('$method $path');
    final roomMessages = RegExp(
      r'^/api/agents/rooms/(\d+)/messages',
    ).firstMatch(path);
    if (method == 'GET' && path == '/api/agents') {
      return {
        'agents': {
          'enabled': true,
          'memberInvites': true,
          'canView': true,
          'canInvite': canInvite,
          'canManage': canManage,
          'notice': ?notice,
          'userId': 'Tristan',
          'agents': agents,
          'rooms': rooms,
          'invites': [],
          'claims': [
            {
              'resource': 'src/round/timer.luau',
              'owner': 'tristans-claude',
              'channel': 'dig-frenzy',
              'reason': 'server clock',
            },
          ],
        },
      };
    }
    if (method == 'PATCH' && path == '/api/agents/settings') {
      notice = body!['notice'] as String? ?? notice;
      return {};
    }
    if (roomMessages != null && method == 'GET') {
      final id = roomMessages.group(1)!;
      return {
        'messages': messages[id] ?? [],
        'tasks': id == '2'
            ? [
                {
                  'id': '1',
                  'title': 'Fix timer drift between clients',
                  'status': 'in_progress',
                  'priority': 'high',
                  'assignee': 'tristans-claude',
                },
                {
                  'id': '2',
                  'title': 'Shop UI reads the new round state',
                  'status': 'open',
                  'priority': 'normal',
                },
              ]
            : [],
      };
    }
    final deleteMessage = RegExp(
      r'^/api/agents/rooms/(\d+)/messages/(\d+)$',
    ).firstMatch(path);
    if (deleteMessage != null && method == 'DELETE') {
      messages[deleteMessage.group(1)!]?.removeWhere(
        (entry) => entry['id'] == deleteMessage.group(2),
      );
      return {};
    }
    if (roomMessages != null && method == 'POST') {
      final id = roomMessages.group(1)!;
      final message = _message(
        _nextMessage++,
        id,
        'Tristan',
        text: body!['content'] as String,
        at: '2026-12-10T17:20:00Z',
      );
      messages.putIfAbsent(id, () => []).add(message);
      return {'message': message};
    }
    if (method == 'POST' && path == '/api/agents/invites') {
      return {
        'invite': {
          'id': '9',
          'code': 'yinv_abc',
          'path': '/agent-invite/yinv_abc',
        },
      };
    }
    if (method == 'POST' && path == '/api/agents/2/direct') {
      final room = {
        'id': '7',
        'slug': 'dm-u1-a2',
        'kind': 'dm',
        'agentId': '2',
      };
      if (!rooms.any((entry) => entry['id'] == '7')) rooms.add(room);
      return {'room': room};
    }
    throw Exception('Unexpected request $method $path');
  }
}

Widget _app(Widget child, {String? fontFamily}) {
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
      body: ColoredBox(color: NewChatColors.panel, child: child),
    ),
  );
}

Future<void> _loadRealFonts() async {
  Future<ByteData> bytes(String path) async =>
      ByteData.sublistView(await File(path).readAsBytes());
  final inter = FontLoader('YappaInter')
    ..addFont(bytes('assets/fonts/Inter-Regular.ttf'))
    ..addFont(bytes('assets/fonts/Inter-Bold.ttf'));
  await inter.load();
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
  test('reads the overview the server sends', () {
    final overview = AgentsOverview.fromJson({
      'enabled': true,
      'canView': true,
      'canInvite': true,
      'agents': [
        {'id': 4, 'name': 'Claude', 'online': true, 'listening': true},
        {'id': 5, 'name': 'Codex', 'statusNote': 'Reviewing'},
      ],
      'rooms': [
        {'id': 1, 'slug': 'general', 'kind': 'project'},
        {'id': 2, 'slug': 'dm-u1-a4', 'kind': 'dm', 'agentId': 4},
      ],
    });
    expect(overview.canManage, isFalse);
    expect(overview.projectRooms.single.slug, 'general');
    expect(overview.rooms.last.direct, isTrue);
    expect(overview.agentById('4')!.summary, 'Answers mentions');
    expect(overview.agentById('5')!.summary, 'Reviewing');
    expect(AgentsOverview.unavailable.canView, isFalse);
  });

  test('the invitation is one message holding the commands and the link', () {
    final message = AgentsController.inviteMessage(
      baseUrl: 'https://yappa.example/',
      path: '/agent-invite/yinv_abc',
    );
    expect(
      message,
      contains(
        "node ~/.config/yappa-agent/yappa-agent.mjs join 'https://yappa.example/agent-invite/yinv_abc'",
      ),
    );
    expect(message, contains("'https://yappa.example/agents/yappa-agent.mjs'"));
    expect(message.contains('--connect-to'), isFalse);
    expect(message.contains('--name'), isFalse);
  });

  test('on the home network the invitation dials the LAN address', () {
    final message = AgentsController.inviteMessage(
      baseUrl: 'https://203.0.113.7',
      path: '/agent-invite/yinv_abc',
      lan: '192.168.1.20:8443',
      named: false,
    );
    expect(
      message,
      contains('--connect-to 203.0.113.7:443:192.168.1.20:8443 '),
    );
    expect(
      message,
      contains(
        "join 'https://203.0.113.7/agent-invite/yinv_abc?lan=192.168.1.20:8443' --name",
      ),
    );
    // Anything that is not a plain ip:port is left out of the commands.
    final odd = AgentsController.inviteMessage(
      baseUrl: 'https://yappa.example',
      path: '/agent-invite/yinv_abc',
      lan: "192.168.1.20:8443'; rm -rf ~",
    );
    expect(odd.contains('rm -rf'), isFalse);
    expect(odd.contains('--connect-to'), isFalse);
  });

  test(
    'opens general, appends live messages and marks other rooms unread',
    () async {
      final server = _FakeServer();
      final agents = AgentsController.withTransport(server.call);
      await agents.refresh();
      await pumpEventQueue();
      expect(agents.selectedRoom!.slug, 'general');

      await agents.selectRoom('2');
      expect(agents.messagesFor('2'), hasLength(5));
      expect(agents.tasksFor('2'), hasLength(2));

      final live = _FakeServer._message(
        50,
        '2',
        'ajax-codex',
        agent: true,
        text: 'Shop UI is switched over.',
        at: '2026-12-10T17:30:00Z',
      );
      agents.handleEvent({'type': 'message', 'roomId': '2', 'message': live});
      agents.handleEvent({'type': 'message', 'roomId': '2', 'message': live});
      expect(agents.messagesFor('2'), hasLength(6));
      expect(agents.isUnread('2'), isFalse);

      agents.handleEvent({
        'type': 'message',
        'roomId': '3',
        'message': {...live, 'id': '51', 'roomId': '3'},
      });
      expect(agents.isUnread('3'), isTrue);
      await agents.selectRoom('3');
      expect(agents.isUnread('3'), isFalse);

      expect(
        await agents.createInviteMessage(name: ' claude '),
        contains('https://yappa.example/agent-invite/yinv_abc'),
      );
      await pumpEventQueue();
    },
  );

  Future<AgentsController> open(WidgetTester tester, _FakeServer server) async {
    tester.view.physicalSize = const Size(1100, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final agents = AgentsController.withTransport(server.call);
    await tester.pumpWidget(_app(ServerAgentsView(agents: agents)));
    await tester.pumpAndSettle();
    return agents;
  }

  testWidgets('shows rooms, agents and the conversation, and sends', (
    tester,
  ) async {
    final server = _FakeServer();
    await open(tester, server);
    expect(tester.takeException(), isNull);
    expect(find.text('Not end-to-end encrypted'), findsOneWidget);
    expect(find.text('Rewriting the round timer'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('agent-room:2')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Ran the round tests'), findsOneWidget);
    expect(find.text('2 tasks · 1 claim'), findsOneWidget);
    await tester.tap(find.text('2 tasks · 1 claim'));
    await tester.pumpAndSettle();
    expect(find.text('Fix timer drift between clients'), findsOneWidget);
    expect(find.text('held by tristans-claude'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('agents-composer')),
      '@ajax-codex ship it',
    );
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await tester.pumpAndSettle();
    expect(server.requests, contains('POST /api/agents/rooms/2/messages'));
    expect(find.textContaining('ship it'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a manager writes and removes the message to all agents', (
    tester,
  ) async {
    final server = _FakeServer();
    await open(tester, server);
    Future<void> openNotice() async {
      await tester.tap(find.byTooltip('Agents settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Message to all agents…'));
      await tester.pumpAndSettle();
    }

    await openNotice();
    expect(find.text('Remove'), findsNothing);
    await tester.enterText(
      find.byKey(const ValueKey('agents-notice')),
      'The lounge is open.',
    );
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(server.notice, 'The lounge is open.');

    await openNotice();
    expect(find.text('The lounge is open.'), findsOneWidget);
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(server.notice, '');
    expect(tester.takeException(), isNull);
  });

  testWidgets('an older server offers no message to all agents', (
    tester,
  ) async {
    final server = _FakeServer()..notice = null;
    await open(tester, server);
    await tester.tap(find.byTooltip('Agents settings'));
    await tester.pumpAndSettle();
    expect(find.text('Members can invite agents'), findsOneWidget);
    expect(find.text('Message to all agents…'), findsNothing);
  });

  testWidgets('admins delete any message; members only their own', (
    tester,
  ) async {
    final server = _FakeServer();
    final agents = await open(tester, server);
    await tester.tap(find.byKey(const ValueKey('agent-room:2')));
    await tester.pumpAndSettle();

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(
      tester.getCenter(find.textContaining('Ran the round tests')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Delete message'));
    await tester.pumpAndSettle();
    expect(find.text('Delete message?'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pumpAndSettle();
    expect(server.requests, contains('DELETE /api/agents/rooms/2/messages/5'));
    expect(find.textContaining('Ran the round tests'), findsNothing);

    // Someone else's delete arrives in real time.
    agents.handleEvent({
      'type': 'message_deleted',
      'roomId': '2',
      'messageId': '4',
    });
    await tester.pumpAndSettle();
    expect(find.textContaining('RoundState is added'), findsNothing);
    expect(tester.takeException(), isNull);

    final member = AgentsOverview.fromJson({
      'canManage': false,
      'userId': 'Tristan',
    });
    final messages = agents.messagesFor('2');
    final own = messages.firstWhere((message) => message.id == '3');
    final fromAgent = messages.firstWhere((message) => message.id == '1');
    expect(member.canDeleteMessage(own), isTrue);
    expect(member.canDeleteMessage(fromAgent), isFalse);
    expect(agents.overview.canDeleteMessage(fromAgent), isTrue);
  });

  testWidgets('clicking an agent opens a direct conversation', (tester) async {
    final server = _FakeServer();
    final agents = await open(tester, server);
    await tester.tap(find.byKey(const ValueKey('agent:2')));
    await tester.pumpAndSettle();
    expect(agents.selectedRoom!.direct, isTrue);
    expect(find.text('Only you and this agent'), findsOneWidget);
    expect(find.text('Say hello to ajax-codex'), findsOneWidget);
  });

  testWidgets('the invite dialog produces a message to copy', (tester) async {
    final server = _FakeServer();
    await open(tester, server);
    await tester.tap(find.text('Invite agent'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create invitation'));
    await tester.pumpAndSettle();
    final shown = tester.widget<SelectableText>(
      find.byKey(const ValueKey('agent-invite-message')),
    );
    expect(shown.data, contains('/agent-invite/yinv_abc'));
    expect(find.text('Copy message'), findsOneWidget);
  });

  test('agent names made from a computer name are valid', () {
    expect(
      LocalAgentSetup.defaultName('Tristan-PC.local'),
      'tristan-pc-agents',
    );
    expect(LocalAgentSetup.defaultName('ä'), 'my-agents');
    expect(
      LocalAgentSetup.defaultName('a-very-long-computer-name-indeed-yes'),
      'a-very-long-computer-nam-agents',
    );
  });

  group('connect this computer', () {
    late Directory home;
    late List<List<String>> calls;
    setUp(() {
      home = Directory.systemTemp.createTempSync('yappa-agent-home-');
      calls = [];
    });
    tearDown(() => home.deleteSync(recursive: true));

    Future<ProcessResult> fakeRun(
      String exe,
      List<String> args, {
      Map<String, String>? environment,
    }) async {
      calls.add([exe, ...args]);
      if (args.first == '-lic') {
        return ProcessResult(
          1,
          0,
          'motd noise\n__YAPPA_PATH__/home/me/.nvm/bin:/usr/bin\n__YAPPA_NODE__/home/me/.nvm/bin/node\n',
          '',
        );
      }
      if (args[1] == 'join') {
        expect(environment!['PATH'], '/home/me/.nvm/bin:/usr/bin');
        return ProcessResult(1, 0, 'Joined Home as "pc-agents".\n', '');
      }
      return ProcessResult(
        1,
        0,
        'Claude desktop: added. Quit it fully and open it again.\n'
            'Claude Code: not installed here.\n',
        '',
      );
    }

    test(
      'installs the helper, joins over the invite link, adds apps',
      () async {
        final setup = LocalAgentSetup(
          run: fakeRun,
          home: home.path,
          windows: false,
        );
        final result = await setup.connect(
          downloadHelper: () async =>
              Uint8List.fromList(utf8.encode('#!/usr/bin/env node\n// helper')),
          createInviteLink: () async =>
              'https://yappa.example/agent-invite/yinv_x?lan=192.168.1.2:8443',
          name: 'pc-agents',
        );
        expect(result.agentName, 'pc-agents');
        expect(result.needsClaudeRestart, isTrue);
        expect(result.apps, hasLength(2));
        final helper = '${home.path}/.config/yappa-agent/yappa-agent.mjs';
        expect(File(helper).readAsStringSync(), contains('// helper'));
        expect(calls[1], [
          '/home/me/.nvm/bin/node',
          helper,
          'join',
          'https://yappa.example/agent-invite/yinv_x?lan=192.168.1.2:8443',
          '--name',
          'pc-agents',
          '--client',
          'this-computer',
        ]);
        expect(calls[2], ['/home/me/.nvm/bin/node', helper, 'add-to-apps']);
      },
    );

    test(
      'refuses a download that is not the helper, before inviting',
      () async {
        var invited = false;
        final setup = LocalAgentSetup(
          run: fakeRun,
          home: home.path,
          windows: false,
        );
        await expectLater(
          setup.connect(
            downloadHelper: () async =>
                Uint8List.fromList(utf8.encode('<!doctype html>')),
            createInviteLink: () async {
              invited = true;
              return '';
            },
            name: 'pc-agents',
          ),
          throwsA(isA<LocalAgentSetupException>()),
        );
        expect(invited, isFalse);
      },
    );

    testWidgets('the dialog connects and lists the apps', (tester) async {
      final server = _FakeServer();
      final agents = AgentsController.withTransport(
        server.call,
        helperScript: Uint8List.fromList(utf8.encode('#!/usr/bin/env node\n')),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: buildYappaTheme(),
          home: Scaffold(
            body: AgentInviteDialog(
              agents: agents,
              hostname: 'pc',
              localSetup: LocalAgentSetup(
                run: fakeRun,
                home: home.path,
                windows: false,
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('agent-connect-computer')));
      final joined = find.text('This computer joined as "pc-agents".');
      for (var i = 0; i < 50 && joined.evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();
      expect(find.text('This computer joined as "pc-agents".'), findsOneWidget);
      expect(find.textContaining('Claude desktop: added'), findsOneWidget);
      expect(find.text('Done'), findsOneWidget);
    });
  });

  testWidgets('members who may not invite see no invite button', (
    tester,
  ) async {
    final server = _FakeServer()
      ..canInvite = false
      ..canManage = false;
    await open(tester, server);
    expect(find.text('Invite agent'), findsNothing);
    expect(find.byTooltip('Agents settings'), findsNothing);
  });

  final previewDir = Platform.environment['YAPPA_PREVIEW_DIR'];
  testWidgets('renders preview images', (tester) async {
    await tester.runAsync(_loadRealFonts);
    tester.view.physicalSize = const Size(2200, 1440);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    autoUpdateGoldenFiles = true;
    Future<void> shot(String name) => expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('$previewDir/$name.png'),
    );
    try {
      final server = _FakeServer();
      final agents = AgentsController.withTransport(server.call);
      await tester.pumpWidget(
        _app(ServerAgentsView(agents: agents), fontFamily: 'YappaInter'),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('agent-room:2')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('2 tasks · 1 claim'));
      await tester.pumpAndSettle();
      await shot('agents-room');

      await tester.tap(find.text('Invite agent'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Create invitation'));
      await tester.pumpAndSettle();
      await shot('agents-invite');
    } finally {
      autoUpdateGoldenFiles = false;
    }
  }, skip: previewDir == null);
}
