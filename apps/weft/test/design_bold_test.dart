import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/chat_target.dart';
import 'package:weft/app/companion_providers.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/chat/ai_reply_button.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/chat/target_chat_view.dart';
import 'package:weft/features/companion/companion_chat_screen.dart';
import 'package:weft/features/inbox/inbox_layout.dart';
import 'package:weft/features/inbox/inbox_shell.dart';
import 'package:weft/features/inbox/layouts/bold_unread_cards.dart';
import 'package:weft/features/inbox/layouts/layouts.dart';
import 'package:weft/services/companion/companion.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import 'support/attachment_fixtures.dart';
import 'support/companion_fixtures.dart';
import 'support/golden_harness.dart';

/// What the large type, the cards and the messages without a bubble must
/// still say and do. How they look is in `goldens/design_bold_golden_test`.
void main() {
  setUpAll(loadGoldenFonts);
  final en = lookupAppL10n(const Locale('en'));

  Chat chat(
    String title, {
    int unread = 0,
    bool muted = false,
    String says = 'Hello there',
    ChatNetwork network = ChatNetwork.whatsapp,
    int minutesAgo = 5,
  }) {
    final room = '!${title.toLowerCase()}:example.org';
    return Chat(
      id: room,
      title: title,
      sources: [ChatSource(roomId: room, network: network)],
      unreadCount: unread,
      muted: muted,
      lastMessage: WeftMessage(
        eventId: '\$$title',
        roomId: room,
        network: network,
        senderId: '@$title:example.org',
        senderName: title,
        timestamp: DateTime.now().subtract(Duration(minutes: minutesAgo)),
        kind: MessageKind.text,
        isOwn: false,
        body: says,
      ),
    );
  }

  Future<void> inbox(
    WidgetTester tester, {
    List<Chat>? chats,
    WeftStores? stores,
    WeftGoldenVariant variant = weftGoldenBaseline,
  }) async {
    final store = stores ?? WeftStores.inMemory();
    addTearDown(store.dispose);
    await pumpWeft(
      tester,
      ProviderScope(
        overrides: [
          inboxLayoutProvider.overrideWithValue(inboxLayoutOf(WeftDesign.bold)),
        ],
        child: const InboxShell(),
      ),
      size: const Size(390, 844),
      design: WeftDesign.bold,
      repository: chats == null ? null : _Chats(chats),
      stores: store,
      variant: variant,
    );
  }

  final cards = find.byType(BoldUnreadCards);
  Finder onCard(String text) =>
      find.descendant(of: cards, matching: find.textContaining(text));

  group('the chat list', () {
    testWidgets('says how much is new in large type', (tester) async {
      await inbox(
        tester,
        chats: [chat('Ada', unread: 3), chat('Ben', unread: 6), chat('Cleo')],
      );
      expect(find.text('9 new'), findsOneWidget);
      expect(find.text('in 2 chats'), findsOneWidget);
    });

    testWidgets('and when nothing is', (tester) async {
      await inbox(tester, chats: [chat('Ada')]);
      expect(find.text(en.inboxHeaderNothingNew), findsOneWidget);
      expect(onCard('Ada'), findsNothing);
    });

    testWidgets('a card per unread chat, and every chat in the list', (
      tester,
    ) async {
      await inbox(
        tester,
        chats: [
          chat('Ada', unread: 3, says: 'Lunch at noon?'),
          chat('Muted', unread: 8, muted: true),
          chat('Cleo'),
        ],
      );
      expect(onCard('Lunch at noon?'), findsOneWidget);
      expect(onCard('3 new'), findsOneWidget);
      expect(onCard('Muted'), findsNothing);
      expect(onCard('Cleo'), findsNothing);
      for (final title in ['Ada', 'Muted', 'Cleo']) {
        expect(
          find.descendant(
            of: find.byType(ChatTile),
            matching: find.text(title),
          ),
          findsOneWidget,
          reason: title,
        );
      }
    });

    testWidgets('a card opens its chat and is read out whole', (tester) async {
      final semantics = tester.ensureSemantics();
      await inbox(
        tester,
        chats: [chat('Ada', unread: 3, says: 'Lunch at noon?')],
      );
      expect(
        find.descendant(
          of: cards,
          matching: find.bySemanticsLabel(
            RegExp('Ada.*WhatsApp.*Lunch at noon.*3 unread'),
          ),
        ),
        findsOneWidget,
      );
      await tester.tap(onCard('Lunch at noon?'));
      await tester.pumpAndSettle();
      expect(find.byType(ChatView), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('a filter leaves the list alone, and All ends it', (
      tester,
    ) async {
      await inbox(tester, chats: [chat('Ada', unread: 3), chat('Ben')]);
      FilterChip pill(String label) => tester.widget<FilterChip>(
        find.ancestor(of: find.text(label), matching: find.byType(FilterChip)),
      );
      expect(pill(en.inboxFilterAll).selected, isTrue);

      await tester.tap(find.text('Unread'));
      await tester.pumpAndSettle();
      expect(onCard('Ada'), findsNothing);
      expect(find.text('Ben'), findsNothing);
      expect(pill(en.inboxFilterAll).selected, isFalse);

      await tester.tap(find.text(en.inboxFilterAll));
      await tester.pumpAndSettle();
      expect(onCard('Ada'), findsOneWidget);
      expect(find.text('Ben'), findsWidgets);
    });

    testWidgets('the networks open from their pill, which names the chosen', (
      tester,
    ) async {
      await inbox(
        tester,
        chats: [
          chat('Ada'),
          chat('Ben', network: ChatNetwork.signal),
        ],
      );
      expect(find.byType(InboxNetworkChips), findsNothing);
      await tester.tap(find.text(en.inboxFilterNetworks));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(InboxNetworkChips),
          matching: find.widgetWithText(FilterChip, 'Signal'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Ada'), findsNothing);

      final pill = find.widgetWithText(FilterChip, 'Signal');
      await tester.tap(pill.first);
      await tester.pumpAndSettle();
      expect(find.byType(InboxNetworkChips), findsNothing);
      // Closed, and it still shows that there is a filter.
      expect(pill, findsOneWidget);
      expect(find.text(en.inboxFilterNetworks), findsNothing);
    });

    testWidgets('large text keeps a sentence on a card', (tester) async {
      const says = 'Can you send me the address of the hut?';
      await inbox(
        tester,
        chats: [chat('Ada', unread: 1, says: says)],
        variant: weftAccessibilityVariants[1],
      );
      expect(tester.takeException(), isNull);
      final text = tester.renderObject<RenderBox>(onCard(says));
      expect(text.size.width, greaterThan(200));
      expect(text.size.height, greaterThan(19 * 2 * 1.15 * 3));
    });
  });

  group('the AI chat in the bar', () {
    testWidgets('only while it is on', (tester) async {
      for (final on in [false, true]) {
        final stores = WeftStores.inMemory();
        addTearDown(stores.dispose);
        await tester.pumpWidget(const SizedBox.shrink());
        await pumpWeft(
          tester,
          ProviderScope(
            overrides: [
              inboxLayoutProvider.overrideWithValue(
                inboxLayoutOf(WeftDesign.bold),
              ),
              companionOnProvider.overrideWithValue(on),
            ],
            child: const InboxShell(),
          ),
          size: const Size(390, 844),
          design: WeftDesign.bold,
          stores: stores,
        );
        final bar = tester.widget<WeftNavBar>(find.byType(WeftNavBar));
        expect(bar.items, hasLength(on ? 4 : 3));
      }
    });

    testWidgets('a message that comes in behind another place stays unread', (
      tester,
    ) async {
      final stores = WeftStores.inMemory();
      addTearDown(stores.dispose);
      storeCompanionConversation(stores, [
        CompanionMessage(
          id: 'one',
          fromCompanion: true,
          text: 'How was the hike?',
          at: DateTime.utc(2026, 12, 18, 17),
        ),
      ]);
      final service = companionService(
        stores,
        l10n: en,
        write: (_, {task, background = false}) async => companionSaid('ok'),
        active: false,
      );
      addTearDown(service.dispose);
      expect(service.snapshot.unread, isTrue);

      Future<void> pump({required bool inView}) => tester.pumpWidget(
        ProviderScope(
          overrides: [
            storesProvider.overrideWithValue(stores),
            companionServiceProvider.overrideWithValue(service),
            companionOnProvider.overrideWithValue(true),
            chatTargetViewProvider.overrideWithValue(
              (target) => TargetChatView(target: target),
            ),
          ],
          child: MaterialApp(
            localizationsDelegates: weftLocalizationsDelegates,
            theme: WeftTheme.build(design: WeftDesign.bold),
            home: TickerMode(
              enabled: inView,
              child: const CompanionChatScreen(),
            ),
          ),
        ),
      );
      await pump(inView: false);
      await tester.pump(const Duration(seconds: 1));
      expect(service.snapshot.unread, isTrue);
      await pump(inView: true);
      await tester.pump(const Duration(seconds: 1));
      expect(service.snapshot.unread, isFalse);
    });
  });

  group('messages without a bubble', () {
    final start = DateTime(2026, 8, 11, 18);
    WeftMessage message(int n, String body, {int minute = 0}) => WeftMessage(
      eventId: '\$m$n',
      roomId: '!design_room:example.org',
      network: ChatNetwork.matrix,
      senderId: '@lena:example.org',
      senderName: 'Lena',
      timestamp: start.add(Duration(minutes: minute, seconds: n)),
      kind: MessageKind.text,
      isOwn: false,
      body: body,
    );

    testWidgets('one name and time for a run, and a later minute its own', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await pumpWeft(
        tester,
        const ChatView(chatId: '!design_room:example.org'),
        size: const Size(390, 844),
        design: WeftDesign.bold,
        repository: StubChatRepository(
          history: [
            message(1, 'first'),
            message(2, 'second'),
            message(3, 'third', minute: 2),
          ],
        ),
      );
      expect(find.text('Lena'), findsOneWidget);
      expect(find.text('18:00'), findsOneWidget);
      expect(find.text('18:02'), findsOneWidget);
      // Read out, every message still says when it was sent.
      expect(find.bySemanticsLabel(RegExp('Lena.*18:00')), findsNWidgets(2));
      semantics.dispose();
    });
  });

  group('quick replies', () {
    Future<List<String>> pump(
      WidgetTester tester, {
      WeftDesign design = WeftDesign.bold,
      bool drafts = true,
    }) async {
      final done = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: weftLocalizationsDelegates,
          theme: WeftTheme.build(design: design),
          home: Scaffold(
            body: AiReplyChips(
              suggestions: const ['On its way!'],
              onPick: done.add,
              onDismiss: () => done.add('dismiss'),
              onDraft: drafts ? () => done.add('draft') : null,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return done;
    }

    testWidgets('are pills a finger can hit, with one for a draft', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      final done = await pump(tester);
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      await tester.tap(find.widgetWithText(ActionChip, 'On its way!'));
      await tester.tap(find.widgetWithText(ActionChip, en.aiReplyDraftPill));
      expect(done, ['On its way!', 'draft']);
      semantics.dispose();
    });

    testWidgets('no draft where nothing can write one, or in another look', (
      tester,
    ) async {
      await pump(tester, drafts: false);
      expect(find.text(en.aiReplyDraftPill), findsNothing);
      await pump(tester, design: WeftDesign.current);
      expect(find.text(en.aiReplyDraftPill), findsNothing);
    });
  });
}

/// An inbox of just these.
class _Chats extends StubChatRepository {
  _Chats(this.chats);

  final List<Chat> chats;

  @override
  Stream<List<Chat>> watchChats() async* {
    yield chats;
  }
}
