import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/chat/rich_text_view.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import 'support/recording_repository.dart';

/// In a merged chat, replying moves the send chip to the quoted message's
/// network, and leaving the reply puts it back.
///
/// The demo's Anna is on WhatsApp, Signal and Telegram; her last message came
/// in on Signal, so that is where the chip starts. The line replied to here is
/// on Telegram.
void main() {
  const mergedChat = 'merged:anna';
  const peerLine = 'Quick update from my side.';

  late DemoChatRepository demo;
  late RecordingChatRepository repository;

  setUp(() {
    clearMessageDocumentCache();
    demo = DemoChatRepository(uploadTick: Duration.zero);
    repository = RecordingChatRepository(demo);
  });
  tearDown(() => demo.dispose());

  Future<void> pump(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [chatRepositoryProvider.overrideWithValue(repository)],
        child: MaterialApp(
          localizationsDelegates: weftLocalizationsDelegates,
          theme: WeftTheme.build(),
          home: const ChatView(chatId: mergedChat),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> replyTo(WidgetTester tester, String text) async {
    await tester.longPress(
      find.text(text, findRichText: true).first,
      warnIfMissed: false,
    );
    await tester.pumpAndSettle();
    final reply = find.descendant(
      of: find.byType(BottomSheet),
      matching: find.text('Reply'),
    );
    await tester.ensureVisible(reply);
    await tester.pumpAndSettle();
    await tester.tap(reply);
    await tester.pumpAndSettle();
  }

  Finder chip(ChatNetwork network) =>
      find.byTooltip('Send via ${network.label}');

  Future<void> typeAndSend(WidgetTester tester, String text) async {
    await tester.enterText(find.byType(TextField), text);
    await tester.pump();
    await tester.tap(find.byTooltip('Send'));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'reply switches the chip to the quoted network; cancel restores',
    (tester) async {
      await pump(tester);
      expect(chip(ChatNetwork.signal), findsOneWidget);

      await replyTo(tester, peerLine);
      expect(chip(ChatNetwork.telegram), findsOneWidget);
      expect(chip(ChatNetwork.signal), findsNothing);

      await tester.tap(find.byTooltip('Cancel reply'));
      await tester.pumpAndSettle();
      expect(chip(ChatNetwork.signal), findsOneWidget);
      expect(chip(ChatNetwork.telegram), findsNothing);
      // Only held, never stored: the chat's own choice was not touched.
      expect(
        (await demo.watchChats().first)
            .firstWhere((c) => c.id == mergedChat)
            .hasExplicitSendNetwork,
        isFalse,
      );
    },
  );

  testWidgets('the reply goes out quoted, on the quoted network', (
    tester,
  ) async {
    await pump(tester);
    await replyTo(tester, peerLine);
    await typeAndSend(tester, 'yes, 14:00');

    final call = repository.lastCallTo('sendReply');
    expect(call?.via, ChatNetwork.telegram);
    expect(repository.lastCallTo('send'), isNull);
    // Sent, so the hold is gone and the chip is the chat's own again.
    final own = (await demo.watchChats().first)
        .firstWhere((c) => c.id == mergedChat)
        .sendNetwork!;
    expect(chip(own), findsOneWidget);
  });

  testWidgets('a network picked while replying wins, and drops the quote', (
    tester,
  ) async {
    await pump(tester);
    await replyTo(tester, peerLine);
    expect(
      find.text('Sent without the quote: it is on Telegram'),
      findsNothing,
    );

    await tester.tap(chip(ChatNetwork.telegram));
    await tester.pumpAndSettle();
    await tester.tap(find.text('WhatsApp').last);
    await tester.pumpAndSettle();

    expect(chip(ChatNetwork.whatsapp), findsOneWidget);
    expect(
      find.text('Sent without the quote: it is on Telegram'),
      findsOneWidget,
    );

    await typeAndSend(tester, 'on my way');
    expect(repository.lastCallTo('sendReply')?.via, ChatNetwork.whatsapp);
    // The demo repository applies the same rule as the Matrix one: no quote
    // pointing at a Telegram message from a WhatsApp room.
    final chat = (await demo.watchChats().first).firstWhere(
      (c) => c.id == mergedChat,
    );
    expect(chat.lastMessage?.network, ChatNetwork.whatsapp);
    expect(chat.lastMessage?.replyToEventId, isNull);
    // The pick was the user's, so it stays after the reply is gone.
    expect(chip(ChatNetwork.whatsapp), findsOneWidget);
  });
}
