import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/app/theme.dart';
import 'package:yappa/features/members/member_sidebar.dart';
import 'package:yappa/models/member_model.dart';
import 'package:yappa/models/server_permissions.dart';
import 'package:yappa/models/voice_models.dart';

Member _member(String id, String name, {String role = 'member'}) {
  return Member(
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
}

void main() {
  group('ServerPermissions', () {
    test('reads an admin from a server with roles', () {
      final permissions = ServerPermissions.fromJson({
        'role': 'admin',
        'isOwner': false,
        'canManageServer': true,
        'canManageChannels': true,
        'canManageInvites': true,
        'canManageBranding': true,
        'canManageMedia': true,
        'canManageMembers': true,
        'canManageMessages': true,
        'canManageCalendar': true,
        'canManageDj': true,
        'canManageFiles': true,
        'canManageRoles': false,
        'canManageUpdates': false,
      });
      expect(permissions.isAdmin, isTrue);
      expect(permissions.isOwner, isFalse);
      expect(permissions.canOpenAdminPanel, isTrue);
      expect(permissions.canManageMembers, isTrue);
      expect(permissions.canManageRoles, isFalse);
      expect(permissions.canManageUpdates, isFalse);
      expect(
        ServerPermissions.fromJson(permissions.toJson()).toJson(),
        permissions.toJson(),
      );
    });

    test('an owner on a server from before roles keeps every power', () {
      final permissions = ServerPermissions.fromJson({
        'isOwner': true,
        'canManageServer': true,
        'canManageChannels': true,
        'canManageInvites': true,
        'canManageBranding': true,
        'canManageMedia': true,
      });
      expect(permissions.role, 'owner');
      expect(permissions.canManageMembers, isTrue);
      expect(permissions.canManageMessages, isTrue);
      expect(permissions.canManageRoles, isTrue);
      expect(permissions.canManageUpdates, isTrue);
    });

    test('a member gets nothing', () {
      final permissions = ServerPermissions.fromJson({'isOwner': false});
      expect(permissions.role, 'member');
      expect(permissions.canOpenAdminPanel, isFalse);
      expect(permissions.canManageMembers, isFalse);
      expect(permissions.canManageRoles, isFalse);
    });
  });

  test('members name their role', () {
    expect(_member('1', 'A', role: 'owner').roleLabel, 'Owner');
    expect(_member('1', 'A', role: 'admin').roleLabel, 'Admin');
    expect(_member('1', 'A', role: 'admin').isAdmin, isTrue);
    expect(_member('1', 'A').roleLabel, 'Member');
    expect(_member('1', 'A', role: 'something-new').roleLabel, 'Member');
  });

  group('member list', () {
    final members = [
      _member('1', 'Mishka', role: 'owner'),
      _member('2', 'Lexi', role: 'admin'),
      _member('3', 'Ajax', role: 'admin'),
      _member('4', 'Pip'),
    ];

    Future<void> pump(
      WidgetTester tester, {
      required String me,
      required bool canModerateAdmins,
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
                  currentUserId: me,
                  canModerateAdmins: canModerateAdmins,
                  onKickMember: (member) async {},
                  onBanMember: (member, reason) async {},
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
    }

    Future<void> rightClick(WidgetTester tester, String id) async {
      await tester.tap(
        find.byKey(ValueKey('member-menu-$id')),
        buttons: kSecondaryButton,
      );
      await tester.pumpAndSettle();
    }

    testWidgets('shows who is an admin', (tester) async {
      await pump(tester, me: '4', canModerateAdmins: false);
      expect(find.byKey(const ValueKey('admin-badge-2')), findsOneWidget);
      expect(find.byKey(const ValueKey('admin-badge-3')), findsOneWidget);
      expect(find.byKey(const ValueKey('admin-badge-1')), findsNothing);
      expect(find.byKey(const ValueKey('admin-badge-4')), findsNothing);
      expect(find.text('Admin'), findsNWidgets(2));
      expect(find.text('Owner'), findsOneWidget);
    });

    testWidgets('an admin can kick members but not admins or the owner', (
      tester,
    ) async {
      await pump(tester, me: '2', canModerateAdmins: false);
      await rightClick(tester, '4');
      expect(find.text('Kick Pip'), findsOneWidget);
      expect(find.byKey(const ValueKey('member-menu-3')), findsNothing);
      expect(find.byKey(const ValueKey('member-menu-1')), findsNothing);
      expect(find.byKey(const ValueKey('member-menu-2')), findsNothing);
    });

    testWidgets('the owner can kick an admin', (tester) async {
      await pump(tester, me: '1', canModerateAdmins: true);
      await rightClick(tester, '3');
      expect(find.text('Kick Ajax'), findsOneWidget);
    });
  });
}
