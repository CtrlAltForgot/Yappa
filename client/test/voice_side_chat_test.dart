import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/app/theme.dart';
import 'package:yappa/data/media_e2ee_coordinator.dart';
import 'package:yappa/data/mls_channel_runtime.dart';
import 'package:yappa/features/chat/chat_area.dart';
import 'package:yappa/features/chat/history_recovery_notice.dart';
import 'package:yappa/models/channel_model.dart';
import 'package:yappa/models/member_model.dart';
import 'package:yappa/models/message_model.dart';
import 'package:yappa/models/voice_models.dart';

const _lobby = ChatChannel(
  id: 'lobby',
  serverId: 'server',
  name: 'Lobby',
  type: ChannelType.voice,
  encryptionMode: ChannelEncryptionMode.e2ee,
  encryptionVersion: 1,
);

Member _member(String id, String name) {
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
    voiceState: const VoicePresenceState.defaults(),
    createdAt: null,
    lastLoginAt: null,
  );
}

ChatMessage _message(String id, String content) {
  return ChatMessage(
    id: id,
    channelId: 'lobby',
    author: 'Ajax',
    authorId: '2',
    authorRole: 'member',
    content: content,
    sentAt: DateTime.utc(2026, 12, 9, 10, 30),
    updatedAt: null,
  );
}

void main() {
  test('text and encrypted voice channels carry a text feed', () {
    expect(_lobby.hasTextFeed, isTrue);
    // A voice channel on a server without schema 10 has no chat.
    expect(
      const ChatChannel(
        id: 'old',
        serverId: 'server',
        name: 'Old',
        type: ChannelType.voice,
      ).hasTextFeed,
      isFalse,
    );
    expect(
      const ChatChannel(
        id: 'general',
        serverId: 'server',
        name: 'general',
        type: ChannelType.text,
      ).hasTextFeed,
      isTrue,
    );
  });

  Widget deck(
    ChatChannel channel, {
    List<ChatMessage> messages = const [],
    List<Member> members = const [],
    double? chatWidth = 360,
    ValueChanged<double>? onResize,
    ValueChanged<String>? onSend,
  }) {
    return MaterialApp(
      theme: buildYappaTheme(),
      home: Scaffold(
        body: ChatArea(
          channel: channel,
          messages: messages,
          members: members,
          voiceMembers: members,
          isInSelectedVoiceDeck: true,
          currentUserId: '1',
          mediaE2eeStatus: MediaE2eeStatus.encrypted,
          textE2eeStartup: const MlsChannelStartup(
            readiness: MlsChannelReadiness.ready,
          ),
          onSend: onSend ?? (_) {},
          voiceChatWidth: chatWidth,
          onResizeVoiceChat: onResize,
        ),
      ),
    );
  }

  Future<void> pump(WidgetTester tester, Widget widget) async {
    await tester.binding.setSurfaceSize(const Size(1200, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(widget);
    await tester.pumpAndSettle();
  }

  final panel = find.byKey(const ValueKey('voice-chat-panel'));

  testWidgets('a legacy voice channel offers no chat', (tester) async {
    await pump(
      tester,
      deck(
        const ChatChannel(
          id: 'old',
          serverId: 'server',
          name: 'Old',
          type: ChannelType.voice,
        ),
      ),
    );
    expect(panel, findsNothing);
  });

  testWidgets('without a width the call stays full width', (tester) async {
    await pump(tester, deck(_lobby, chatWidth: null));
    expect(panel, findsNothing);
  });

  testWidgets('a ready encrypted chat shows no status banners', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    Widget build(MlsChannelReadiness readiness) => MaterialApp(
      theme: buildYappaTheme(),
      home: Scaffold(
        body: ChatArea(
          channel: _lobby,
          messages: const [],
          members: const [],
          voiceMembers: const [],
          currentUserId: '1',
          textE2eeStartup: MlsChannelStartup(readiness: readiness),
          historyRecovery: const HistoryRecoveryUiState(
            phase: HistoryRecoveryUiPhase.beginsOnThisDevice,
          ),
          onSend: (_) {},
          voiceChatWidth: 360,
        ),
      ),
    );

    await tester.pumpWidget(build(MlsChannelReadiness.ready));
    await tester.pumpAndSettle();
    expect(find.textContaining('synchronized for this device'), findsNothing);
    expect(find.textContaining('History begins'), findsNothing);
    expect(find.byType(EditableText), findsOneWidget);

    await tester.pumpWidget(build(MlsChannelReadiness.waitingForWelcome));
    await tester.pumpAndSettle();
    expect(find.textContaining('waiting for this device'), findsOneWidget);
  });

  group('voice channel chat', () {
    final members = [_member('1', 'mishka'), _member('2', 'Ajax')];

    testWidgets('fills the right edge at the given width beside the call', (
      tester,
    ) async {
      await pump(
        tester,
        deck(
          _lobby,
          members: members,
          messages: [_message('m1', 'hello from the call')],
          chatWidth: 420,
        ),
      );

      final rect = tester.getRect(panel);
      expect(rect.width, 420);
      expect(rect.right, 1200);
      expect(
        find.textContaining('hello from the call', findRichText: true),
        findsOneWidget,
      );
      final tile = tester.getRect(find.byKey(const ValueKey('voice-tile-1')));
      expect(rect.left, greaterThanOrEqualTo(tile.right));
      expect(tester.takeException(), isNull);
    });

    testWidgets('its left edge drags to resize', (tester) async {
      final deltas = <double>[];
      await pump(tester, deck(_lobby, members: members, onResize: deltas.add));
      await tester.drag(
        find.byKey(const ValueKey('voice-chat-resize')),
        const Offset(-120, 0),
      );
      await tester.pumpAndSettle();
      expect(deltas, isNotEmpty);
      expect(deltas.reduce((a, b) => a + b), lessThan(-60));
    });

    testWidgets('typing keeps focus in the chat and sends', (tester) async {
      final sent = <String>[];
      await pump(tester, deck(_lobby, members: members, onSend: sent.add));

      final field = find.byType(EditableText);
      expect(field, findsOneWidget);
      await tester.tap(field);
      await tester.pumpAndSettle();
      await tester.enterText(field, 'gg');

      // A rebuild (new presence, a new message) must not hand keyboard
      // focus back to push-to-talk while someone is typing.
      await tester.pumpWidget(
        deck(
          _lobby,
          members: members,
          messages: [_message('m1', 'nice')],
          onSend: sent.add,
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.widget<EditableText>(field).focusNode.hasFocus, isTrue);
      expect(tester.widget<EditableText>(field).controller.text, 'gg');

      await tester.tap(find.byKey(const ValueKey('composer-send')));
      await tester.pumpAndSettle();
      expect(sent, ['gg']);
    });
  });
}
