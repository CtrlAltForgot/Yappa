import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yappa/app/theme.dart';
import 'package:yappa/features/chat/message_input.dart';
import 'package:yappa/models/channel_model.dart';

const _channel = ChatChannel(
  id: '7',
  serverId: 's1',
  name: 'general',
  type: ChannelType.text,
);

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await YappaAppearance.load();
  });

  final searchKey = GlobalKey();
  final searchFocus = FocusNode();
  final otherFocus = FocusNode();

  Widget host() => MaterialApp(
    theme: buildYappaTheme(),
    home: Scaffold(
      body: Column(
        children: [
          SizedBox(
            width: 200,
            child: TextField(key: searchKey, focusNode: searchFocus),
          ),
          Focus(focusNode: otherFocus, child: const SizedBox(height: 10)),
          const Spacer(),
          MessageInput(channel: _channel, onSend: (_) {}),
        ],
      ),
    ),
  );

  Future<void> leaveAndComeBack(WidgetTester tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump();
  }

  EditableTextState composer(WidgetTester tester) => tester
      .stateList<EditableTextState>(find.byType(EditableText))
      .firstWhere((s) => s.widget.focusNode != searchFocus);

  testWidgets('tabbing back puts the cursor in the message box', (
    tester,
  ) async {
    await tester.pumpWidget(host());
    otherFocus.requestFocus();
    await tester.pump();
    expect(composer(tester).widget.focusNode.hasFocus, isFalse);

    await leaveAndComeBack(tester);

    expect(composer(tester).widget.focusNode.hasFocus, isTrue);
  });

  testWidgets('tabbing back leaves another text box focused', (tester) async {
    await tester.pumpWidget(host());
    searchFocus.requestFocus();
    await tester.pump();

    await leaveAndComeBack(tester);

    expect(searchFocus.hasFocus, isTrue);
    expect(composer(tester).widget.focusNode.hasFocus, isFalse);
  });

  testWidgets('tabbing back with a dialog open leaves focus alone', (
    tester,
  ) async {
    await tester.pumpWidget(host());
    final context = tester.element(find.byType(MessageInput));
    showDialog<void>(
      context: context,
      builder: (_) => const AlertDialog(content: Text('Settings')),
    );
    await tester.pumpAndSettle();

    await leaveAndComeBack(tester);

    expect(composer(tester).widget.focusNode.hasFocus, isFalse);
  });
}
