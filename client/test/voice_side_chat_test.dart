import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yappa/app/theme.dart';
import 'package:yappa/data/media_e2ee_coordinator.dart';
import 'package:yappa/data/mls_channel_runtime.dart';
import 'package:yappa/features/chat/chat_area.dart';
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

  testWidgets('a legacy voice channel offers no chat', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildYappaTheme(),
        home: Scaffold(
          body: ChatArea(
            channel: const ChatChannel(
              id: 'old',
              serverId: 'server',
              name: 'Old',
              type: ChannelType.voice,
            ),
            messages: const [],
            members: const [],
            voiceMembers: const [],
            isInSelectedVoiceDeck: false,
            currentUserId: '1',
            onSend: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byTooltip('Show chat'), findsNothing);
  });

  group('voice channel side chat', () {
    final members = [_member('1', 'mishka'), _member('2', 'Ajax')];

    Widget deck(List<ChatMessage> messages, {ValueChanged<String>? onSend}) {
      return MaterialApp(
        theme: buildYappaTheme(),
        home: Scaffold(
          body: ChatArea(
            channel: _lobby,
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

    testWidgets('starts hidden and opens beside the call', (tester) async {
      await pump(tester, deck([_message('m1', 'hello from the call')]));

      expect(
        find.textContaining('hello from the call', findRichText: true),
        findsNothing,
      );
      expect(find.byTooltip('Show chat'), findsOneWidget);

      await tester.tap(find.byTooltip('Show chat'));
      await tester.pumpAndSettle();

      expect(
        find.textContaining('hello from the call', findRichText: true),
        findsOneWidget,
      );
      expect(find.byTooltip('Hide chat'), findsOneWidget);
      // The call is still on screen next to the chat.
      final tile = tester.getRect(find.byKey(const ValueKey('voice-tile-1')));
      final message = tester.getRect(
        find.textContaining('hello from the call', findRichText: true),
      );
      expect(message.left, greaterThan(tile.right));
      expect(tester.takeException(), isNull);

      await tester.tap(find.byTooltip('Hide chat'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('hello from the call', findRichText: true),
        findsNothing,
      );
      expect(find.byTooltip('Show chat'), findsOneWidget);
    });

    testWidgets('counts messages that arrive while it is hidden', (
      tester,
    ) async {
      await pump(tester, deck(const []));
      await tester.pumpWidget(
        deck([_message('m1', 'one'), _message('m2', 'two')]),
      );
      await tester.pumpAndSettle();

      expect(find.text('2'), findsOneWidget);

      await tester.tap(find.byTooltip('Show chat'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Hide chat'));
      await tester.pumpAndSettle();
      expect(find.text('2'), findsNothing);
    });

    testWidgets('typing keeps focus in the chat and sends', (tester) async {
      final sent = <String>[];
      await pump(tester, deck(const [], onSend: sent.add));
      await tester.tap(find.byTooltip('Show chat'));
      await tester.pumpAndSettle();

      final field = find.byType(EditableText);
      expect(field, findsOneWidget);
      await tester.tap(field);
      await tester.pumpAndSettle();
      await tester.enterText(field, 'gg');

      // A rebuild (new presence, a new message) must not hand keyboard
      // focus back to push-to-talk while someone is typing.
      await tester.pumpWidget(deck([_message('m1', 'nice')], onSend: sent.add));
      await tester.pumpAndSettle();
      expect(tester.widget<EditableText>(field).focusNode.hasFocus, isTrue);

      expect(tester.widget<EditableText>(field).controller.text, 'gg');
      await tester.tap(find.byType(FilledButton));
      await tester.pumpAndSettle();
      expect(sent, ['gg']);
    });
  });
}
