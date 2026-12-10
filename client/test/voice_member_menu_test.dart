import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/features/voice/voice_member_menu.dart';
import 'package:yappa/models/member_model.dart';
import 'package:yappa/models/server_permissions.dart';
import 'package:yappa/models/voice_models.dart';

Member _member({bool serverMuted = false, bool serverDeafened = false}) {
  return Member(
    id: '7',
    username: 'ajax',
    name: 'Ajax',
    avatarUrl: null,
    role: 'member',
    isOnline: true,
    status: 'voice_connected',
    voiceChannelId: '3',
    voiceJoinedAt: null,
    voiceState: VoicePresenceState(
      micMuted: serverMuted || serverDeafened,
      audioMuted: serverDeafened,
      cameraEnabled: false,
      screenShareEnabled: false,
      speaking: false,
      serverMuted: serverMuted,
      serverDeafened: serverDeafened,
    ),
    createdAt: null,
    lastLoginAt: null,
  );
}

Future<void> _open(
  WidgetTester tester, {
  required Member member,
  double volume = 1.0,
  required List<double> volumes,
  VoiceMemberModeration? moderation,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showVoiceMemberMenu(
              context: context,
              position: const Offset(200, 200),
              member: member,
              volume: volume,
              onVolumeChanged: (value) async => volumes.add(value),
              moderation: moderation,
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

void main() {
  test('voice state reads the server mute and deafen flags', () {
    final state = VoicePresenceState.fromJson({
      'micMuted': true,
      'serverMuted': true,
    });
    expect(state.serverMuted, isTrue);
    expect(state.serverDeafened, isFalse);
    expect(state.toJson()['serverMuted'], isTrue);
    expect(state.copyWith(serverDeafened: true).serverDeafened, isTrue);
    // An older server sends neither.
    expect(VoicePresenceState.fromJson({}).serverMuted, isFalse);
  });

  test('voice moderation needs the permission from the server', () {
    expect(
      ServerPermissions.fromJson({'isOwner': true}).canModerateVoice,
      isFalse,
    );
    expect(
      ServerPermissions.fromJson({
        'role': 'admin',
        'canModerateVoice': true,
      }).canModerateVoice,
      isTrue,
    );
  });

  testWidgets('the menu is a volume slider, not a list of levels', (
    tester,
  ) async {
    final volumes = <double>[];
    await _open(tester, member: _member(), volumes: volumes);

    expect(find.text('Ajax'), findsOneWidget);
    expect(find.text('100%'), findsOneWidget);
    expect(find.text('Very quiet • 25%'), findsNothing);
    // Without the permission there are no moderation actions.
    expect(find.text('Server mute'), findsNothing);
    expect(find.text('Disconnect from call'), findsNothing);

    final slider = find.byKey(const ValueKey('voice-member-volume-slider'));
    final box = tester.getRect(slider);
    await tester.tapAt(Offset(box.left + box.width * 0.25, box.center.dy));
    await tester.pump();
    expect(volumes, isNotEmpty);
    expect(volumes.last, lessThan(0.6));
    expect(volumes.last, greaterThan(0.1));
    expect(find.text('${(volumes.last * 100).round()}%'), findsOneWidget);

    await tester.tap(find.byTooltip('Back to 100%'));
    await tester.pump();
    expect(volumes.last, 1.0);
    expect(find.text('100%'), findsOneWidget);
  });

  testWidgets('moderators can server mute, deafen and disconnect', (
    tester,
  ) async {
    final calls = <String>[];
    final moderation = VoiceMemberModeration(
      canModerate: (_) => true,
      act: (member, action, enabled) async =>
          calls.add('${member.id}:$action:$enabled'),
    );

    await _open(tester, member: _member(), volumes: [], moderation: moderation);
    expect(find.text('Server deafen'), findsOneWidget);
    expect(find.text('Disconnect from call'), findsOneWidget);
    await tester.tap(find.text('Server mute'));
    await tester.pumpAndSettle();
    expect(calls, ['7:mute:true']);
    expect(find.text('Ajax is server muted.'), findsOneWidget);

    await _open(
      tester,
      member: _member(serverMuted: true),
      volumes: [],
      moderation: moderation,
    );
    await tester.tap(find.text('Remove server mute'));
    await tester.pumpAndSettle();
    expect(calls.last, '7:mute:false');

    await _open(tester, member: _member(), volumes: [], moderation: moderation);
    await tester.tap(find.text('Disconnect from call'));
    await tester.pumpAndSettle();
    expect(calls.last, '7:disconnect:null');
  });

  testWidgets('no moderation actions on someone of equal or higher role', (
    tester,
  ) async {
    await _open(
      tester,
      member: _member(),
      volumes: [],
      moderation: VoiceMemberModeration(
        canModerate: (_) => false,
        act: (_, _, _) async {},
      ),
    );
    expect(
      find.byKey(const ValueKey('voice-member-volume-slider')),
      findsOneWidget,
    );
    expect(find.text('Server mute'), findsNothing);
  });
}
