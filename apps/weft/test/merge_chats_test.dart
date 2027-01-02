import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/chat_state_carrier.dart';
import 'package:weft/app/draft_providers.dart';
import 'package:weft/app/labels.dart';
import 'package:weft/app/merge_actions.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/contact/contact_profile.dart';
import 'package:weft/features/inbox/inbox_shell.dart';
import 'package:weft/features/merge/merge_screen.dart';
import 'package:weft/features/merge/merged_person_screen.dart';
import 'package:weft/services/contacts/device_contacts.dart'
    show kContactNamesCacheKey;
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_notify/weft_notify.dart';
import 'package:weft_store/weft_store.dart';

import 'support/golden_harness.dart';

/// The way from one conversation to a merged one and back, on every screen it
/// starts from.
///
/// Mara is on WhatsApp and on Signal with one number, and on Telegram under
/// another name. Jonas is somebody else.
void main() {
  const phone = Size(360, 780);

  NetworkHandle person(
    String id,
    ChatNetwork network,
    String name, [
    String? number,
  ]) => NetworkHandle(
    id: id,
    network: network,
    remoteId: number ?? id,
    matrixUserId: '@$id:example.org',
    roomId: '!$id:example.org',
    displayName: name,
    phoneE164: number,
  );

  final mara = [
    person('mara_wa', ChatNetwork.whatsapp, 'Mara Lindt', '+4917139200'),
    person('mara_sg', ChatNetwork.signal, 'Mara L.', '+4917139200'),
    person('mara_tg', ChatNetwork.telegram, 'Kletterfee'),
  ];
  final jonas = person('jonas_wa', ChatNetwork.whatsapp, 'Jonas Beispiel');
  String room(String id) => '!$id:example.org';

  final climbing = Chat(
    id: room('climbing'),
    title: 'Climbing on Friday',
    isGroup: true,
    sources: [
      ChatSource(roomId: room('climbing'), network: ChatNetwork.whatsapp),
    ],
  );
  final bot = Chat(
    id: room('bot'),
    title: 'Signal bridge bot',
    sources: [ChatSource(roomId: room('bot'), network: ChatNetwork.signal)],
  );

  late WeftStores stores;
  late DemoChatRepository repository;
  setUp(() {
    stores = WeftStores.inMemory();
    repository = DemoChatRepository.of(
      [...mara, jonas],
      others: [climbing, bot],
      service: {bot.id},
    );
  });
  tearDown(() => stores.dispose());

  Future<void> pump(
    WidgetTester tester,
    Widget screen, {
    Size size = phone,
    WeftGoldenVariant variant = weftGoldenBaseline,
  }) => pumpWeft(
    tester,
    screen,
    size: size,
    repository: repository,
    stores: stores,
    variant: variant,
  );

  ProviderContainer containerOf(WidgetTester tester) =>
      ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));

  Future<List<Chat>> inbox() => repository.watchChats().first;
  Future<Set<String>> roomsWith(String id) async => {
    ...(await inbox()).firstWhere((c) => c.roomIds.contains(room(id))).roomIds,
  };

  final confirm = find.byKey(const ValueKey('merge-confirm'));
  Finder row(String title) => find.widgetWithText(ListTile, title);

  Future<void> startFromChat(WidgetTester tester) async {
    final button = find.byTooltip('Merge with another chat');
    if (button.evaluate().isNotEmpty) {
      await tester.tap(button);
    } else {
      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Merge with another chat'));
    }
    await tester.pumpAndSettle();
  }

  TextField composer(WidgetTester tester) => tester.widget<TextField>(
    find
        .descendant(of: find.byType(ChatView), matching: find.byType(TextField))
        .last,
  );

  group('from an open chat', () {
    testWidgets('pick, look, confirm, and it is the merged chat', (
      tester,
    ) async {
      await pump(tester, ChatView(chatId: room('mara_wa')));
      await startFromChat(tester);

      // The open chat is one side already and is not offered.
      expect(find.text('Merge Mara Lindt with…'), findsOneWidget);
      expect(row('Mara Lindt'), findsNothing);
      // The likely one is on top and says why.
      expect(find.text('Probably the same person'), findsOneWidget);
      expect(find.text('Signal · Same number'), findsOneWidget);
      expect(
        tester.getTopLeft(row('Mara L.')).dy,
        lessThan(tester.getTopLeft(row('Jonas Beispiel')).dy),
      );

      await tester.tap(row('Mara L.'));
      await tester.pumpAndSettle();
      expect(find.text('This becomes one chat'), findsOneWidget);
      expect(await roomsWith('mara_wa'), hasLength(1), reason: 'only shown');

      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(await roomsWith('mara_wa'), {room('mara_wa'), room('mara_sg')});
      expect(find.byType(ChatView), findsOneWidget);
      expect(find.text('Mara Lindt is one chat now'), findsOneWidget);
      expect(find.text('Undo'), findsOneWidget);
      expect(
        tester.getRect(find.text('Undo')).bottom,
        lessThan(
          tester
              .getRect(
                find
                    .descendant(
                      of: find.byType(ChatView),
                      matching: find.byType(TextField),
                    )
                    .last,
              )
              .top,
        ),
        reason: 'the composer stays free',
      );
    });

    testWidgets('undo gives both chats back', (tester) async {
      await pump(tester, ChatView(chatId: room('mara_wa')));
      await startFromChat(tester);
      await tester.tap(row('Mara L.'));
      await tester.pumpAndSettle();
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(await roomsWith('mara_wa'), {room('mara_wa')});
      expect(await roomsWith('mara_sg'), {room('mara_sg')});
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });

    testWidgets('a third network joins the same way', (tester) async {
      await repository.mergeHandles('mara_wa', 'mara_sg');
      final merged = (await inbox()).firstWhere((c) => c.isMerged);
      await pump(tester, ChatView(chatId: merged.id));
      await startFromChat(tester);
      await tester.tap(row('Kletterfee'));
      await tester.pumpAndSettle();
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(await roomsWith('mara_wa'), hasLength(3));
      expect(
        (await inbox()).firstWhere((c) => c.isMerged).id,
        merged.id,
        reason: 'the open chat keeps its id',
      );
    });

    testWidgets('a single chat joins somebody already merged', (tester) async {
      await repository.mergeHandles('mara_wa', 'mara_sg');
      final merged = (await inbox()).firstWhere((c) => c.isMerged);
      await pump(tester, ChatView(chatId: room('mara_tg')));
      await startFromChat(tester);
      await tester.tap(row(merged.title));
      await tester.pumpAndSettle();
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(await roomsWith('mara_tg'), hasLength(3));
      expect((await inbox()).firstWhere((c) => c.isMerged).id, merged.id);
    });

    testWidgets('Back in the preview goes to the list, not out', (
      tester,
    ) async {
      await pump(tester, ChatView(chatId: room('mara_wa')));
      await startFromChat(tester);
      await tester.tap(row('Jonas Beispiel'));
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(row('Jonas Beispiel'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(row('Jonas Beispiel'), findsNothing);
      expect(await roomsWith('jonas_wa'), hasLength(1));
    });

    testWidgets('unsent text of both comes along, and undo sorts it again', (
      tester,
    ) async {
      stores.settings.setString(
        '${DraftsNotifier.prefix}${room('mara_sg')}',
        'about the rope',
      );
      await pump(tester, ChatView(chatId: room('mara_wa')));
      await tester.enterText(
        find.descendant(
          of: find.byType(ChatView),
          matching: find.byType(TextField),
        ),
        'see you at',
      );
      await startFromChat(tester);
      await tester.tap(row('Mara L.'));
      await tester.pumpAndSettle();
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(
        composer(tester).controller!.text,
        allOf(contains('see you at'), contains('about the rope')),
      );

      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(composer(tester).controller!.text, 'see you at');
      expect(
        containerOf(
          tester,
        ).read(draftsProvider.notifier).draftFor([room('mara_sg')]),
        'about the rope',
      );
    });
  });

  testWidgets('the preview has the address book name, once there is one', (
    tester,
  ) async {
    Text name() =>
        tester.widget(find.byKey(const ValueKey('merge-preview-name')));
    Future<void> preview() async {
      await pump(tester, ChatView(chatId: room('jonas_wa')));
      await startFromChat(tester);
      await tester.tap(row('Mara Lindt'));
      await tester.pumpAndSettle();
    }

    await preview();
    expect(name().data, 'Jonas Beispiel', reason: 'the longer profile name');

    stores.settings
      ..setBool(WeftSettings.useDeviceContactNames, value: true)
      ..setJson(kContactNamesCacheKey, {'4917139200': 'Mara Lindt'});
    await tester.pumpWidget(const SizedBox());
    await preview();
    expect(name().data, 'Mara Lindt');
  });

  group('what cannot be merged', () {
    testWidgets('is left out, and says why when looked for', (tester) async {
      await pump(tester, ChatView(chatId: room('mara_wa')));
      await startFromChat(tester);
      expect(find.text(climbing.title), findsNothing);
      expect(find.text(bot.title), findsNothing);

      await tester.enterText(find.byType(TextField).last, 'climbing');
      await tester.pumpAndSettle();
      expect(find.text('Groups can’t be merged'), findsOneWidget);
      expect(tester.widget<ListTile>(row(climbing.title)).onTap, isNull);

      await tester.enterText(find.byType(TextField).last, 'bridge bot');
      await tester.pumpAndSettle();
      expect(find.text('Not a person’s chat'), findsOneWidget);
    });

    testWidgets('two merged people are not one more merge', (tester) async {
      repository = DemoChatRepository.of([
        ...mara,
        jonas,
        person('jonas_sg', ChatNetwork.signal, 'Jonas B.'),
      ]);
      await repository.mergeHandles('mara_wa', 'mara_sg');
      await repository.mergeHandles('jonas_wa', 'jonas_sg');
      final merged = (await inbox()).firstWhere(
        (c) => c.roomIds.contains(room('mara_wa')),
      );
      await pump(tester, ChatView(chatId: merged.id));
      await startFromChat(tester);
      expect(find.textContaining('Jonas'), findsNothing);
      await tester.enterText(find.byType(TextField).last, 'jonas');
      await tester.pumpAndSettle();
      expect(find.text('Already merged. Separate it first.'), findsOneWidget);
    });

    testWidgets('has no merging in its own menu', (tester) async {
      for (final id in [climbing.id, bot.id]) {
        await pump(tester, ChatView(chatId: id));
        expect(find.byTooltip('Merge with another chat'), findsNothing);
        await tester.tap(find.byTooltip('More'));
        await tester.pumpAndSettle();
        expect(find.text('Merge with another chat'), findsNothing);
        await tester.pumpWidget(const SizedBox());
      }
    });
  });

  testWidgets('on a wide window the merged chat stays the marked row', (
    tester,
  ) async {
    await pump(tester, const InboxShell(), size: const Size(1200, 800));
    containerOf(
      tester,
    ).read(selectedChatProvider.notifier).select(room('mara_wa'));
    await tester.pumpAndSettle();
    await startFromChat(tester);
    await tester.tap(row('Mara L.').last);
    await tester.pumpAndSettle();
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    final marked = tester
        .widgetList<ChatTile>(find.byType(ChatTile))
        .where((t) => t.selected);
    expect(marked.single.chat.isMerged, isTrue);
  });

  group('from the list, with two selected', () {
    Future<void> select(WidgetTester tester, List<String> ids) async {
      await pump(tester, const InboxShell());
      containerOf(tester).read(chatSelectionProvider.notifier).selectAll(ids);
      await tester.pumpAndSettle();
      final button = find.byTooltip('Merge two chats');
      // On screen without scrolling the bar.
      expect(button.hitTestable(), findsOneWidget);
      await tester.tap(button);
      await tester.pumpAndSettle();
    }

    testWidgets('shows the preview at once and ends the selection', (
      tester,
    ) async {
      await select(tester, [room('mara_wa'), room('mara_sg')]);
      expect(find.text('This becomes one chat'), findsOneWidget);
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(await roomsWith('mara_wa'), hasLength(2));
      expect(containerOf(tester).read(chatSelectionProvider), isEmpty);
    });

    testWidgets('says why a group does not go', (tester) async {
      await select(tester, [room('mara_wa'), climbing.id]);
      expect(find.text('Groups can’t be merged'), findsOneWidget);
      expect(confirm, findsNothing);
    });
  });

  group('the page', () {
    testWidgets('is friendly when nothing is merged', (tester) async {
      repository = DemoChatRepository.of([jonas]);
      await pump(tester, const MergeScreen());
      expect(find.text('Nothing merged yet'), findsOneWidget);
      expect(find.text('Suggestions'), findsNothing);
      expect(find.text('Merge two chats'), findsOneWidget);
    });

    testWidgets('merges two that are picked one after the other', (
      tester,
    ) async {
      repository = DemoChatRepository.of([jonas, mara.last]);
      await pump(tester, const MergeScreen());
      await tester.tap(find.text('Merge two chats'));
      await tester.pumpAndSettle();
      await tester.tap(row('Kletterfee'));
      await tester.pumpAndSettle();
      expect(row('Kletterfee'), findsNothing);
      await tester.tap(row('Jonas Beispiel'));
      await tester.pumpAndSettle();
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(await roomsWith('jonas_wa'), hasLength(2));
    });

    testWidgets('a long list can be searched, a short one has no field', (
      tester,
    ) async {
      final many = [
        for (var i = 0; i < 30; i++) ...[
          person('p${i}_wa', ChatNetwork.whatsapp, 'Person $i'),
          person('p${i}_sg', ChatNetwork.signal, 'Nr. $i'),
        ],
      ];
      repository = DemoChatRepository.of(many);
      for (var i = 0; i < 30; i++) {
        await repository.mergeHandles('p${i}_wa', 'p${i}_sg');
      }
      await pump(tester, const MergeScreen());
      await tester.enterText(find.byType(TextField), 'person 27');
      await tester.pumpAndSettle();
      expect(find.widgetWithText(InkWell, 'Person 27'), findsOneWidget);
      expect(find.textContaining('Person '), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'nobody');
      await tester.pumpAndSettle();
      expect(find.text('No chat matches'), findsOneWidget);

      repository = DemoChatRepository.of(many.take(4).toList());
      await repository.mergeHandles('p0_wa', 'p0_sg');
      await tester.pumpWidget(const SizedBox());
      await pump(tester, const MergeScreen());
      expect(find.text('Person 0'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
    });

    testWidgets('a person is separated on their page, and undone', (
      tester,
    ) async {
      await repository.mergeHandles('mara_wa', 'mara_sg');
      await pump(tester, const MergeScreen());
      await tester.tap(find.text('Mara Lindt').last);
      await tester.pumpAndSettle();
      expect(find.byType(MergedPersonScreen), findsOneWidget);
      expect(find.text('Separate'), findsNWidgets(2));
      await tester.tap(find.text('Separate').last);
      await tester.pumpAndSettle();
      expect(await roomsWith('mara_wa'), hasLength(1));
      expect(
        find.byType(MergedPersonScreen),
        findsNothing,
        reason: 'nobody merged is left to show',
      );
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(await roomsWith('mara_wa'), hasLength(2));
    });
  });

  testWidgets('the contact details have the same rows', (tester) async {
    await repository.mergeHandles('mara_wa', 'mara_sg');
    final merged = (await inbox()).firstWhere((c) => c.isMerged);
    await pump(tester, ContactProfileScreen(chatId: merged.id));
    final networks = find.byType(PersonNetworks);
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('person-add-network')),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(
      find.descendant(of: networks, matching: find.text('Separate')),
      findsNWidgets(2),
    );
    await tester.tap(find.byKey(const ValueKey('person-add-network')));
    await tester.pumpAndSettle();
    await tester.tap(row('Kletterfee').last);
    await tester.pumpAndSettle();
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(await roomsWith('mara_wa'), hasLength(3));
  });

  testWidgets('the contact details stay with the person, merged or separated', (
    tester,
  ) async {
    await pump(tester, ContactProfileScreen(chatId: room('mara_wa')));
    final add = find.byKey(const ValueKey('person-add-network'));
    final scrollable = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(add, 200, scrollable: scrollable);
    expect(find.text('Separate'), findsNothing, reason: 'one network');
    await tester.tap(add);
    await tester.pumpAndSettle();
    await tester.tap(row('Mara L.').last);
    await tester.pumpAndSettle();
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(find.text('Separate'), findsNWidgets(2));

    await tester.tap(find.text('Separate').last);
    await tester.pumpAndSettle();
    expect(await roomsWith('mara_wa'), hasLength(1));
    expect(find.byType(PersonNetworks), findsOneWidget);
    expect(find.text('Separate'), findsNothing);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(find.text('Separate'), findsNWidgets(2));
  });

  testWidgets('one muted side mutes the whole, and undo only that side', (
    tester,
  ) async {
    await repository.setMuted(room('mara_sg'), muted: true);
    await pump(tester, ChatView(chatId: room('mara_wa')));
    await startFromChat(tester);
    await tester.tap(row('Mara L.'));
    await tester.pumpAndSettle();
    expect(find.text('The shared chat will be muted'), findsOneWidget);
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect((await inbox()).firstWhere((c) => c.isMerged).muted, isTrue);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    final after = {for (final c in await inbox()) c.id: c.muted};
    expect(after[room('mara_wa')], isFalse);
    expect(after[room('mara_sg')], isTrue);
  });

  group('fits', () {
    for (final (name, variant) in [
      ('large text', const WeftGoldenVariant(name: 'large', textScale: 2)),
      (
        'Arabic',
        const WeftGoldenVariant(name: 'ar', locale: Locale('ar'), textScale: 1),
      ),
      (
        'German, large text',
        const WeftGoldenVariant(
          name: 'de',
          locale: Locale('de'),
          textScale: 1.6,
        ),
      ),
    ]) {
      testWidgets('on 360 px with $name', (tester) async {
        final semantics = tester.ensureSemantics();
        await repository.mergeHandles('mara_wa', 'mara_tg');
        Future<void> check() async {
          expect(tester.takeException(), isNull);
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        }

        await pump(tester, const MergeScreen(), variant: variant);
        await check();
        // The suggestion leads straight to the preview.
        await tester.tap(find.byType(FilledButton).first);
        await tester.pumpAndSettle();
        await check();
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        await tester.tap(find.byIcon(Icons.add_rounded));
        await tester.pumpAndSettle();
        await check();
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.text('Mara Lindt'),
          200,
          scrollable: find.byType(Scrollable).last,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Mara Lindt'));
        await tester.pumpAndSettle();
        await check();
        semantics.dispose();
      });
    }
  });

  group('what Sennit keeps about a chat', () {
    late ProviderContainer container;
    Future<void> settle() => pumpEventQueue();

    setUp(() async {
      container = ProviderContainer(
        overrides: [
          chatRepositoryProvider.overrideWithValue(repository),
          storesProvider.overrideWithValue(stores),
        ],
      );
      container.listen(chatsProvider, (_, _) {});
      container.read(chatStateCarrierProvider);
      await settle();
    });
    tearDown(() => container.dispose());

    ChatState of(String id) =>
        container.read(chatStateCarrierProvider).read(id);
    void put(String id, ChatState state) =>
        container.read(chatStateCarrierProvider).write(id, state);
    String idOf(String handle) => container
        .read(chatsProvider)
        .value!
        .firstWhere((c) => c.roomIds.contains(room(handle)))
        .id;

    test('goes into a merge, wherever it was made', () async {
      final until = DateTime.now().add(const Duration(hours: 3));
      put(
        room('mara_wa'),
        const ChatState(draft: 'rope', labels: {'Friends'}, todoExcluded: true),
      );
      put(
        room('mara_sg'),
        ChatState(
          labels: const {'Climbing'},
          reminderExcluded: true,
          snoozedUntil: until,
        ),
      );
      await repository.mergeHandles('mara_wa', 'mara_sg');
      await settle();

      final merged = of(idOf('mara_wa'));
      expect(merged.draft, 'rope');
      expect(merged.labels, {'Friends', 'Climbing'});
      expect(merged.todoExcluded, isTrue);
      expect(merged.reminderExcluded, isTrue);
      expect(merged.snoozedUntil, isNull, reason: 'one half is in use');
    });

    test('stays with the contact on separating', () async {
      await repository.mergeHandles('mara_wa', 'mara_sg');
      await settle();
      final merged = idOf('mara_wa');
      const given = ChatState(
        draft: 'later',
        labels: {'Friends'},
        notifications: ChatNotificationOverride(
          bypassQuietHours: true,
          sound: 'harp',
        ),
        calendarPin: 'family',
      );
      put(merged, given);
      await container
          .read(mergeActionsProvider)
          .separate(
            repository.identityGraph.handles.firstWhere(
              (h) => h.id == 'mara_sg',
            ),
          );
      await settle();
      expect(of(room('mara_wa')), given);
      expect(of(room('mara_sg')), const ChatState());
      expect(of(merged), const ChatState());
    });

    test('goes to nobody while it is not clear who left', () async {
      await repository.mergeHandles('mara_wa', 'mara_sg');
      await settle();
      final merged = idOf('mara_wa');
      const given = ChatState(draft: 'later', labels: {'Friends'});
      put(merged, given);
      await repository.unmergeHandle('mara_sg');
      await settle();
      expect(of(room('mara_wa')), const ChatState());
      expect(of(room('mara_sg')), const ChatState());
      expect(of(merged), given);
    });

    test('a self-deletion reaches no chat it was not set for', () async {
      const day = RetentionPolicy(after: Duration(days: 1));
      put(room('mara_wa'), const ChatState(retention: day));
      await repository.mergeHandles('mara_wa', 'mara_sg');
      await settle();
      expect(of(idOf('mara_wa')).retention, RetentionPolicy.off);
      await repository.unmergeHandle('mara_sg');
      await settle();
      expect(of(room('mara_wa')).retention, day);
      expect(of(room('mara_sg')).retention, RetentionPolicy.off);
    });

    test('undoing puts back exactly what each had', () async {
      const a = ChatState(draft: 'rope', labels: {'Friends'});
      const b = ChatState(labels: {'Climbing'}, reminderExcluded: true);
      put(room('mara_wa'), a);
      put(room('mara_sg'), b);
      final chats = container.read(chatsProvider).value!;
      MergeSide side(String id) =>
          mergeSideOf(repository, chats.firstWhere((c) => c.id == room(id)))!;
      final undo = await container
          .read(mergeActionsProvider)
          .merge(side('mara_wa'), side('mara_sg'));
      expect(container.read(chatLabelsProvider)[idOf('mara_wa')], {
        'Friends',
        'Climbing',
      });
      await undo();
      expect(of(room('mara_wa')), a);
      expect(of(room('mara_sg')), b);
    });
  });
}
