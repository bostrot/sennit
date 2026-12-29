import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/data/name_merges.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/chat/message_bubble.dart';
import 'package:weft/features/inbox/inbox_shell.dart';
import 'package:weft/features/inbox/name_merges_note.dart';
import 'package:weft/features/merge/merge_screen.dart';
import 'package:weft/features/merge/name_merge_chat.dart';
import 'package:weft/features/merge/name_merge_question.dart';
import 'package:weft/features/merge/name_merges_screen.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import 'support/golden_harness.dart';
import 'support/name_merges.dart';

/// The contacts merged by name alone: the note that asks to look at them once,
/// and the list. Every name, number and address is invented.
void main() {
  setUpAll(loadGoldenFonts);

  late WeftStores stores;
  late NameMergeRepository repository;
  setUp(() {
    stores = WeftStores.inMemory();
    repository = NameMergeRepository(sampleNameMerges());
  });

  Future<void> pump(
    WidgetTester tester,
    Widget child, {
    WeftGoldenVariant variant = weftGoldenBaseline,
  }) => pumpWeft(
    tester,
    child,
    repository: repository,
    stores: stores,
    size: const Size(390, 844),
    ownUserId: '@me:example.org',
    variant: variant,
  );

  group('the note', () {
    testWidgets('asks once and leads to the list', (tester) async {
      await pump(tester, const InboxShell());
      expect(find.text('3 contacts merged by name alone'), findsOneWidget);
      await tester.tap(find.byKey(NameMergesNote.checkKey));
      await tester.pumpAndSettle();
      expect(find.byType(NameMergesScreen), findsOneWidget);

      await tester.tap(find.byKey(NameMergesScreen.laterKey));
      await tester.pumpAndSettle();
      expect(find.byType(NameMergesScreen), findsNothing);
      expect(find.byType(NameMergesNote), findsNothing);
      expect(repository.nameMerges.merges, hasLength(3));
    });

    testWidgets('stays away once it was closed', (tester) async {
      await pump(tester, const InboxShell());
      await tester.tap(find.byKey(NameMergesNote.closeKey));
      await tester.pumpAndSettle();
      expect(find.byType(NameMergesNote), findsNothing);
      await pump(tester, const InboxShell());
      expect(find.byType(NameMergesNote), findsNothing);
    });

    testWidgets('waits until all of them are known', (tester) async {
      repository.complete = false;
      await pump(tester, const InboxShell());
      expect(find.byType(NameMergesNote), findsNothing);
    });

    testWidgets('is not there when there is nothing to show', (tester) async {
      repository = NameMergeRepository(const []);
      await pump(tester, const InboxShell());
      expect(find.byType(NameMergesNote), findsNothing);
      await pump(tester, const MergeScreen());
      expect(find.byKey(MergeScreen.nameMergesKey), findsNothing);
    });
  });

  testWidgets('the merged chats lead to it again', (tester) async {
    await pump(tester, const MergeScreen());
    await tester.tap(find.byKey(MergeScreen.nameMergesKey));
    await tester.pumpAndSettle();
    expect(find.byType(NameMergesScreen), findsOneWidget);
  });

  testWidgets('each chat has its network and number or address', (
    tester,
  ) async {
    await pump(tester, const NameMergesScreen());
    expect(find.text('Signal · \u2066+4915100012345\u2069'), findsOneWidget);
    expect(find.text('Telegram · \u2066424242\u2069'), findsOneWidget);
    expect(
      find.text('Renamed: was “Somebody Else” when you first answered.'),
      findsOneWidget,
    );
    final silent = find.ancestor(
      of: find.text('You never answered this chat.'),
      matching: find.byType(NameMergeChat),
    );
    expect(
      tester.widget<NameMergeChat>(silent).chat.network,
      ChatNetwork.signal,
    );
  });

  group('one chat of a contact', () {
    const room = '!anna_sg_room:example.org';
    const id = '0a1b2c3d-0000-4000-8000-000000000001';
    const other = NetworkHandle(
      id: 'anna_wa',
      network: ChatNetwork.whatsapp,
      remoteId: '4915100067890',
      matrixUserId: '@whatsapp_4915100067890:example.org',
      roomId: '!anna_wa_room:example.org',
      displayName: 'Anna Maven',
      phoneE164: '+4915100067890',
    );

    /// The merged demo chat, whose account on Signal is [chat].
    Future<void> list(
      WidgetTester tester,
      NetworkHandle chat, {
      WeftGoldenVariant variant = weftGoldenBaseline,
    }) async {
      repository = NameMergeRepository([
        NameMerge(
          contactId: 'contact_anna',
          name: 'Anna Maven',
          parts: [
            [chat],
            [other],
          ],
          decisions: const [],
        ),
      ]);
      repository.usernames['anna_sg'] = 'anna.01';
      repository.lastMessages['anna_sg'] = WeftMessage(
        eventId: r'$last',
        roomId: room,
        network: ChatNetwork.signal,
        senderId: '@signal_$id:example.org',
        senderName: 'Snowdrop',
        timestamp: DateTime(2026, 8, 12, 9),
        kind: MessageKind.text,
        body: 'See you at six',
        isOwn: false,
      );
      await pump(tester, const NameMergesScreen(), variant: variant);
      await tester.pumpAndSettle();
    }

    NetworkHandle signal({
      String? name = 'Snowdrop',
      ChatNetwork network = ChatNetwork.signal,
      String remoteId = id,
    }) => NetworkHandle(
      id: 'anna_sg',
      network: network,
      remoteId: remoteId,
      matrixUserId: '@signal_$id:example.org',
      roomId: room,
      displayName: name,
      avatarUrl: 'https://example.org/snowdrop.png',
    );

    WeftAvatar avatarOf(WidgetTester tester, String label) => tester.widget(
      find.byWidgetPredicate((w) => w is WeftAvatar && w.label == label),
    );

    testWidgets('has its own picture and names', (tester) async {
      await list(tester, signal());
      expect(find.text('Snowdrop'), findsOneWidget);
      expect(find.text('\u2066@anna.01\u2069'), findsOneWidget);
      expect(find.text('Signal · \u2066$id\u2069'), findsOneWidget);
      expect(find.text('Aug 12 · See you at six'), findsOneWidget);
      expect(
        avatarOf(tester, 'Snowdrop').imageUrl,
        'https://example.org/snowdrop.png',
      );
    });

    testWidgets('has no name that is only its number or id', (tester) async {
      await list(tester, signal(name: 'Signal $id'));
      expect(find.text('Signal $id'), findsNothing);
      expect(find.text('Signal · \u2066$id\u2069'), findsOneWidget);
    });

    testWidgets('has none from the address book', (tester) async {
      await list(
        tester,
        signal(network: ChatNetwork.sms, remoteId: '+4915100012345'),
      );
      expect(find.text('Snowdrop'), findsNothing);
      expect(avatarOf(tester, 'SMS').imageUrl, isNull);
      expect(find.text('SMS · \u2066+4915100012345\u2069'), findsOneWidget);
    });

    for (final locale in const [Locale('en'), Locale('ar')]) {
      testWidgets('keeps network and id beside any name: $locale', (
        tester,
      ) async {
        final long = 'WhatsApp · +49 151 00012345\n' * 20;
        await list(
          tester,
          signal(name: long),
          variant: WeftGoldenVariant(name: 'x', locale: locale, textScale: 2),
        );
        final line = find.text('Signal · \u2066$id\u2069');
        final screen = Offset.zero & const Size(390, 844);
        void whole() {
          expect(line, findsOneWidget);
          final rect = tester.getRect(line);
          expect(screen.expandToInclude(rect), screen);
          final text = tester.renderObject<RenderParagraph>(
            find.descendant(of: line, matching: find.byType(RichText)),
          );
          expect(text.didExceedMaxLines, isFalse);
        }

        await tester.ensureVisible(line);
        await tester.pumpAndSettle();
        whole();
        await tester.tap(line);
        await tester.pumpAndSettle();
        expect(find.byType(ChatView), findsOneWidget);
        whole();
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('opens to look at, and leads back', (tester) async {
      await list(tester, signal());
      final unread = (await repository.watchChats().first)
          .firstWhere((chat) => chat.id == 'merged:anna')
          .unreadCount;
      expect(unread, isPositive);

      await tester.tap(find.text('Snowdrop'));
      await tester.pumpAndSettle();
      final view = find.byType(ChatView);
      expect(
        find.descendant(of: view, matching: find.text('Snowdrop')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: view, matching: find.text('Anna Maven')),
        findsNothing,
      );
      expect(find.byType(EditableText), findsNothing);
      final shown = tester
          .widgetList<MessageBubble>(find.byType(MessageBubble))
          .map((bubble) => bubble.message.roomId)
          .toSet();
      expect(shown, {room});
      expect(
        (await repository.watchChats().first)
            .firstWhere((chat) => chat.id == 'merged:anna')
            .unreadCount,
        unread,
      );

      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(view, findsNothing);
      expect(find.byType(NameMergesScreen), findsOneWidget);
    });
  });

  testWidgets('Keep and Separate each answer for one contact', (tester) async {
    await pump(tester, const NameMergesScreen());
    await tester.tap(find.text('Keep').first);
    await tester.pumpAndSettle();
    expect(repository.kept.single.name, 'Ben Sample');
    expect(repository.nameMerges.merges, hasLength(2));

    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(repository.nameMerges.merges, hasLength(3));

    await tester.tap(find.text('Separate').first);
    await tester.pumpAndSettle();
    expect(find.text('Which chat does not belong to Ben Sample?'), findsOne);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(repository.nameMerges.merges, hasLength(3));

    await tester.tap(find.text('Separate').first);
    await tester.pumpAndSettle();
    final button = find.byKey(NameMergeQuestion.separateKey);
    bool enabled() => tester.widget<ButtonStyleButton>(button).enabled;
    // Nothing is picked for the user, and one always stays.
    expect(enabled(), isFalse);
    await tester.tap(find.textContaining('Discord · '));
    await tester.pumpAndSettle();
    expect(enabled(), isTrue);
    await tester.tap(find.textContaining('WhatsApp · '));
    await tester.pumpAndSettle();
    expect(enabled(), isFalse);
    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(repository.separated.single.name, 'Ben Sample');
    expect(repository.picked!.single.network, ChatNetwork.discord);
    expect(find.text('1 chat no longer belongs to Ben Sample.'), findsOne);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(repository.nameMerges.merges, hasLength(3));
  });

  testWidgets('who is not sure takes all apart', (tester) async {
    await pump(tester, const NameMergesScreen());
    await tester.tap(find.text('Separate').first);
    await tester.pumpAndSettle();
    final unsure = find.byKey(NameMergeQuestion.unsureKey);
    // Over it, it would read as what Separate does.
    expect(
      tester.getTopLeft(find.textContaining('Takes all of them apart')).dy,
      greaterThan(tester.getBottomLeft(unsure).dy),
    );
    await tester.tap(unsure);
    await tester.pumpAndSettle();
    expect(repository.separated.single.name, 'Ben Sample');
    expect(repository.picked, isEmpty);
  });

  testWidgets('does not say so while some could not be checked', (
    tester,
  ) async {
    repository = NameMergeRepository(sampleNameMerges().take(1).toList())
      ..complete = false;
    await pump(tester, const NameMergesScreen());
    await tester.tap(find.text('Keep'));
    await tester.pumpAndSettle();
    expect(find.text('Some could not be checked yet.'), findsOneWidget);
    expect(find.text('Everything is checked.'), findsNothing);
  });

  testWidgets('says so when nothing is left', (tester) async {
    repository = NameMergeRepository(sampleNameMerges().take(1).toList());
    await pump(tester, const NameMergesScreen());
    await tester.tap(find.text('Keep'));
    await tester.pumpAndSettle();
    expect(find.text('Everything is checked.'), findsOneWidget);
    expect(find.byKey(NameMergesScreen.laterKey), findsNothing);
  });

  for (final locale in AppL10n.supportedLocales) {
    for (final scale in const [1.0, 2.0]) {
      testWidgets('fits a phone: $locale at $scale', (tester) async {
        final errors = <FlutterErrorDetails>[];
        final cut = <String>[];
        final before = FlutterError.onError;
        FlutterError.onError = errors.add;
        addTearDown(() => FlutterError.onError = before);
        await pump(
          tester,
          const MergeScreen(),
          variant: WeftGoldenVariant(
            name: 'fit',
            locale: locale,
            textScale: scale,
          ),
        );
        // Opened as the app does: the way back takes room from the title.
        MergeScreen.openNameMerges(tester.element(find.byType(MergeScreen)));
        errors.clear();
        await tester.pumpAndSettle();
        expect(find.byType(BackButton), findsOneWidget);
        void look(Type screen) => cut.addAll([
          for (final text in tester.renderObjectList<RenderParagraph>(
            find.descendant(
              of: find.byType(screen),
              matching: find.byType(RichText),
            ),
          ))
            if (text.didExceedMaxLines) text.text.toPlainText(),
        ]);
        look(NameMergesScreen);
        unawaited(
          askWhoDoesNotBelong(
            tester.element(find.byType(NameMergesScreen)),
            sampleNameMerges()[1],
            name: 'Mia Sample',
          ),
        );
        await tester.pumpAndSettle();
        look(NameMergeQuestion);
        final end = find.text(
          AppL10n.of(
            tester.element(find.byType(NameMergeQuestion)),
          ).nameMergesUnsureHint,
        );
        await tester.scrollUntilVisible(
          end,
          200,
          scrollable: find.descendant(
            of: find.byType(NameMergeQuestion),
            matching: find.byType(Scrollable),
          ),
        );
        look(NameMergeQuestion);
        FlutterError.onError = before;
        expect(errors.map((e) => '$e'), isEmpty);
        expect(cut, isEmpty);
      });
    }
  }
}
