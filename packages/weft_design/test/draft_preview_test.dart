import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

/// An inbox row for a conversation with something typed and not sent.
void main() {
  final chat = Chat(
    id: 'chat:anna',
    title: 'Anna Maven',
    sources: const [
      ChatSource(roomId: '!signal:example.org', network: ChatNetwork.signal),
    ],
    lastMessage: WeftMessage(
      eventId: r'$last',
      roomId: '!signal:example.org',
      network: ChatNetwork.signal,
      senderId: '@me:example.org',
      senderName: 'Me',
      timestamp: DateTime(2026, 8, 18, 14, 32),
      kind: MessageKind.text,
      isOwn: true,
      body: 'the last thing sent',
      deliveryState: DeliveryState.read,
    ),
  );

  Future<void> pump(
    WidgetTester tester, {
    String? draft,
    bool typing = false,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: WeftTheme.build(),
        home: Scaffold(
          body: ChatTile(
            chat: chat,
            onTap: () {},
            draft: draft,
            typing: typing,
          ),
        ),
      ),
    );
  }

  testWidgets('a picture message that is not loaded has a preview', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: WeftTheme.build(),
        home: Scaffold(
          body: ChatTile(
            chat: Chat(
              id: chat.id,
              title: chat.title,
              sources: chat.sources,
              lastMessage: WeftMessage(
                eventId: 'sms:msg:mms-1',
                roomId: 'sms:thread:1',
                network: ChatNetwork.sms,
                senderId: '+15550100001',
                senderName: 'Anna Maven',
                timestamp: DateTime(2026, 8, 18, 14, 32),
                kind: MessageKind.text,
                isOwn: false,
                mms: const MmsPlaceholder(MmsState.waiting),
              ),
            ),
            onTap: () {},
          ),
        ),
      ),
    );
    expect(find.text('Picture message, not loaded yet'), findsOneWidget);
  });

  testWidgets('a note to self has no ticks', (tester) async {
    Future<void> show({required bool self}) => tester.pumpWidget(
      MaterialApp(
        theme: WeftTheme.build(),
        home: Scaffold(
          body: ChatTile(
            chat: Chat(
              id: chat.id,
              title: chat.title,
              sources: chat.sources,
              lastMessage: chat.lastMessage,
              isNoteToSelf: self,
            ),
            onTap: () {},
          ),
        ),
      ),
    );
    await show(self: false);
    expect(find.byIcon(Icons.done_all_rounded), findsOneWidget);
    await show(self: true);
    expect(find.byIcon(Icons.done_all_rounded), findsNothing);
  });

  testWidgets('the draft takes the preview line, labelled', (tester) async {
    await pump(tester, draft: 'see you\nat six');
    expect(find.text('Draft: see you at six'), findsOneWidget);
    expect(find.text('the last thing sent'), findsNothing);
    // A tick next to words that have not been sent would say they were.
    expect(find.byIcon(Icons.done_all_rounded), findsNothing);
  });

  testWidgets('a blank draft is no draft', (tester) async {
    await pump(tester, draft: '  \n ');
    expect(find.text('the last thing sent'), findsOneWidget);
    expect(find.textContaining('Draft:'), findsNothing);
  });

  testWidgets('someone typing still wins', (tester) async {
    await pump(tester, draft: 'see you', typing: true);
    expect(find.text('typing…'), findsOneWidget);
    expect(find.textContaining('Draft:'), findsNothing);
  });

  testWidgets('a screen reader hears the draft too', (tester) async {
    final semantics = tester.ensureSemantics();
    await pump(tester, draft: 'see you');
    expect(
      tester.getSemantics(find.byType(ChatTile)).label,
      contains('Draft: see you'),
    );
    semantics.dispose();
  });
}
