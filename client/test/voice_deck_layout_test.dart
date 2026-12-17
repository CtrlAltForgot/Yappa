import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/app/theme.dart';
import 'package:yappa/data/media_e2ee_coordinator.dart';
import 'package:yappa/features/chat/chat_area.dart';
import 'package:yappa/data/voice_transport_service.dart';
import 'package:yappa/models/channel_model.dart';
import 'package:yappa/models/member_model.dart';
import 'package:yappa/models/voice_models.dart';

Member _member(
  String id,
  String name, {
  bool speaking = false,
  bool micMuted = false,
}) {
  return Member(
    id: id,
    username: name.toLowerCase(),
    name: name,
    avatarUrl: null,
    role: id == '1' ? 'owner' : 'member',
    isOnline: true,
    status: 'voice_connected',
    voiceChannelId: 'lobby',
    voiceJoinedAt: null,
    voiceState: const VoicePresenceState.defaults().copyWith(
      speaking: speaking,
      micMuted: micMuted,
    ),
    createdAt: null,
    lastLoginAt: null,
  );
}

void main() {
  test('the grid picks columns that keep tiles a sensible shape', () {
    expect(voiceGridColumns(0, width: 900, height: 600), 1);
    expect(voiceGridColumns(1, width: 900, height: 600), 1);
    // Two people sit side by side in a wide window, stacked in a tall one.
    expect(voiceGridColumns(2, width: 900, height: 600), 2);
    expect(voiceGridColumns(2, width: 500, height: 900), 1);
    expect(voiceGridColumns(3, width: 900, height: 600), 2);
    expect(voiceGridColumns(4, width: 900, height: 600), 2);
    expect(voiceGridColumns(5, width: 900, height: 600), 3);
    expect(voiceGridColumns(9, width: 900, height: 600), 3);
    expect(voiceGridColumns(10, width: 900, height: 600), 4);
  });

  group('call view', () {
    Future<void> pumpDeck(
      WidgetTester tester,
      List<Member> voiceMembers, {
      Size size = const Size(1000, 700),
      MediaE2eeStatus status = MediaE2eeStatus.encrypted,
      String? failureReason,
      Future<void> Function()? onRejoin,
      Map<String, VoiceTransportPeerState> peers = const {},
    }) async {
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          theme: buildYappaTheme(),
          home: Scaffold(
            body: ChatArea(
              channel: const ChatChannel(
                id: 'lobby',
                serverId: 'server',
                name: 'Lobby',
                type: ChannelType.voice,
              ),
              messages: const [],
              members: voiceMembers,
              voiceMembers: voiceMembers,
              isInSelectedVoiceDeck: true,
              currentUserId: '1',
              mediaE2eeStatus: status,
              mediaE2eeFailureReason: failureReason,
              onRejoinVoiceDeck: onRejoin,
              voiceTransportPeers: peers,
              onSend: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Finder tile(String id) => find.byKey(ValueKey('voice-tile-$id'));
    final grid = find.byKey(const ValueKey('voice-grid'));
    final spotlight = find.byKey(const ValueKey('voice-spotlight'));

    testWidgets('two people share the space equally, side by side', (
      tester,
    ) async {
      await pumpDeck(tester, [_member('1', 'mishka'), _member('2', 'Ajax')]);

      expect(grid, findsOneWidget);
      expect(spotlight, findsNothing);
      final first = tester.getRect(tile('1'));
      final second = tester.getRect(tile('2'));
      expect(first.size, second.size);
      expect(first.top, second.top);
      expect(second.left, greaterThan(first.right));
      expect(first.width, greaterThan(300));
      expect(find.text('mishka'), findsOneWidget);
      expect(find.text('Ajax'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a tall window stacks two people instead', (tester) async {
      await pumpDeck(tester, [
        _member('1', 'mishka'),
        _member('2', 'Ajax'),
      ], size: const Size(520, 900));

      final first = tester.getRect(tile('1'));
      final second = tester.getRect(tile('2'));
      expect(first.left, second.left);
      expect(second.top, greaterThan(first.bottom));
      expect(tester.takeException(), isNull);
    });

    testWidgets('up to ten people fit without overflowing', (tester) async {
      for (final count in [1, 3, 4, 5, 7, 10]) {
        await pumpDeck(tester, [
          for (var index = 1; index <= count; index += 1)
            _member('$index', 'Person $index'),
        ], size: const Size(760, 520));
        expect(grid, findsOneWidget, reason: '$count people');
        for (var index = 1; index <= count; index += 1) {
          expect(tile('$index'), findsOneWidget, reason: '$count people');
        }
        expect(tester.takeException(), isNull, reason: '$count people');
      }
    });

    testWidgets(
      'clicking someone makes them large and clicking again undoes it',
      (tester) async {
        await pumpDeck(tester, [
          _member('1', 'mishka'),
          _member('2', 'Ajax'),
          _member('3', 'Lexi'),
        ]);
        expect(grid, findsOneWidget);

        await tester.tap(tile('2'));
        await tester.pumpAndSettle();
        expect(spotlight, findsOneWidget);
        expect(grid, findsNothing);
        final big = tester.getRect(tile('2'));
        final small = tester.getRect(tile('1'));
        expect(big.height, greaterThan(small.height * 3));
        expect(small.top, greaterThan(big.bottom));

        // Clicking someone in the strip swaps them in.
        await tester.tap(tile('3'));
        await tester.pumpAndSettle();
        expect(
          tester.getRect(tile('3')).height,
          greaterThan(tester.getRect(tile('2')).height * 3),
        );

        await tester.tap(tile('3'));
        await tester.pumpAndSettle();
        expect(grid, findsOneWidget);
        expect(spotlight, findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('someone alone in a deck cannot be pinned', (tester) async {
      await pumpDeck(tester, [_member('1', 'mishka')]);
      await tester.tap(tile('1'));
      await tester.pumpAndSettle();
      expect(grid, findsOneWidget);
      expect(spotlight, findsNothing);
    });

    testWidgets('a pinned person leaving returns everyone to the grid', (
      tester,
    ) async {
      final everyone = [
        _member('1', 'mishka'),
        _member('2', 'Ajax'),
        _member('3', 'Lexi'),
      ];
      await pumpDeck(tester, everyone);
      await tester.tap(tile('2'));
      await tester.pumpAndSettle();
      expect(spotlight, findsOneWidget);

      await pumpDeck(tester, [everyone[0], everyone[2]]);
      expect(grid, findsOneWidget);
      expect(tile('2'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('an empty deck says so without extra explanation', (
      tester,
    ) async {
      await pumpDeck(tester, const []);
      expect(find.text('Nobody else is in Lobby yet'), findsOneWidget);
      expect(grid, findsNothing);
    });

    testWidgets('a working call shows only the lock', (tester) async {
      await pumpDeck(tester, [_member('1', 'mishka'), _member('2', 'Ajax')]);
      expect(find.byIcon(Icons.lock_rounded), findsOneWidget);
      expect(find.text('End-to-end encrypted'), findsNothing);
      expect(
        find.byKey(const ValueKey('media-encryption-rejoin')),
        findsNothing,
      );
    });

    testWidgets('failed encryption offers a rejoin', (tester) async {
      var rejoins = 0;
      await pumpDeck(
        tester,
        [_member('1', 'mishka'), _member('2', 'Ajax')],
        status: MediaE2eeStatus.failed,
        failureReason: 'Timed out establishing end-to-end media encryption.',
        onRejoin: () async => rejoins += 1,
      );
      expect(find.text('Encryption failed · Rejoin'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('media-encryption-rejoin')));
      await tester.pumpAndSettle();
      expect(rejoins, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('someone who cannot be decrypted is called out with a rejoin', (
      tester,
    ) async {
      var rejoins = 0;
      await pumpDeck(
        tester,
        [_member('1', 'mishka'), _member('2', 'Ajax')],
        peers: const {
          '2': VoiceTransportPeerState(
            peerId: '2',
            hasRemoteAudio: true,
            connected: true,
            connectionState: 'active',
            iceState: 'good',
            error: cannotDecryptPeerError,
          ),
        },
        onRejoin: () async => rejoins += 1,
      );
      expect(find.text("Can't decrypt 1 person · Rejoin"), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('media-encryption-rejoin')));
      await tester.pumpAndSettle();
      expect(rejoins, 1);
    });
  });
}
