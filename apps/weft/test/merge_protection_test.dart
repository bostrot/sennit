import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/chat_state_carrier.dart';
import 'package:weft/app/draft_providers.dart';
import 'package:weft/app/merge_actions.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/app/taken_out.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/data/matrix_chat_repository.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/inbox/inbox_menu_badges.dart';
import 'package:weft/features/inbox/inbox_shell.dart';
import 'package:weft/features/merge/merge_screen.dart';
import 'package:weft/features/merge/merged_person_screen.dart';
import 'package:weft/services/contacts/separated_chats.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart';
import 'package:weft_notify/weft_notify.dart';
import 'package:weft_store/weft_store.dart';

import 'support/bridged_group.dart';
import 'support/golden_harness.dart';
import 'support/name_merges.dart';

/// Somebody who takes on a contact's name is never called the same person, on
/// any way to a merge, and gets nothing of the contact's.
///
/// Mia is on WhatsApp and on Signal with one number. On Telegram somebody goes
/// by the same name, with no number to go by. Everybody is invented.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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
  String room(String id) => '!$id:example.org';

  const number = '+4915100012345';
  final mia = person('mia_wa', ChatNetwork.whatsapp, 'Mia Sample', number);
  final miaToo = person('mia_sg', ChatNetwork.signal, 'Mia', number);
  final namesake = person('someone_tg', ChatNetwork.telegram, 'Mia Sample');
  final ben = person('ben_dc', ChatNetwork.discord, 'Ben Muster');

  const caution =
      'Anyone can use this name. Check that both are the same person.';
  const claim = 'Probably the same person';

  late WeftStores stores;
  late DemoChatRepository repository;
  setUp(() {
    stores = WeftStores.inMemory();
    repository = NameMergeRepository.of([mia, miaToo, namesake, ben]);
  });
  tearDown(() => stores.dispose());

  Future<void> pump(
    WidgetTester tester,
    Widget screen, {
    Size size = const Size(360, 780),
  }) => pumpWeft(
    tester,
    screen,
    size: size,
    repository: repository,
    stores: stores,
  );
  ProviderContainer containerOf(WidgetTester tester) =>
      ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));
  Finder row(String title) => find.widgetWithText(ListTile, title);

  Future<void> startFromChat(WidgetTester tester) async {
    final button = find.byTooltip('Merge with another chat');
    if (button.evaluate().isEmpty) {
      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Merge with another chat'));
    } else {
      await tester.tap(button);
    }
    await tester.pumpAndSettle();
  }

  group('a name alone', () {
    testWidgets('is a similar name in the picker, with the address', (
      tester,
    ) async {
      await pump(tester, ChatView(chatId: room('mia_wa')));
      await startFromChat(tester);
      // The one with the number is; the namesake stands under another title.
      double top(Finder finder) => tester.getTopLeft(finder).dy;
      final impostor = row('Mia Sample').last;
      expect(top(find.text(claim)), lessThan(top(row('Mia'))));
      expect(top(row('Mia')), lessThan(top(find.text('Similar name'))));
      expect(top(find.text('Similar name')), lessThan(top(impostor)));
      expect(
        find.descendant(
          of: impostor,
          matching: find.textContaining('someone_tg'),
        ),
        findsOneWidget,
      );

      await tester.tap(impostor);
      await tester.pumpAndSettle();
      expect(find.text(caution), findsOneWidget);
      expect(find.textContaining('someone_tg'), findsOneWidget);
      expect(find.textContaining('WhatsApp · '), findsOneWidget);
      expect(
        repository.identityGraph.contactIdOf('mia_wa'),
        isNot(repository.identityGraph.contactIdOf('someone_tg')),
      );
    });

    testWidgets('is none of the likely ones when it is all there is', (
      tester,
    ) async {
      repository = NameMergeRepository.of([mia, namesake]);
      await pump(tester, ChatView(chatId: room('mia_wa')));
      await startFromChat(tester);
      expect(find.text(claim), findsNothing);
      expect(find.text('Similar name'), findsOneWidget);
    });

    testWidgets('of a third network is no better', (tester) async {
      await repository.mergeHandles('mia_wa', 'mia_sg');
      final merged = (await repository.watchChats().first).firstWhere(
        (c) => c.isMerged,
      );
      await pump(tester, ChatView(chatId: merged.id));
      await startFromChat(tester);
      expect(find.text(claim), findsNothing);
      expect(find.text('Similar name'), findsOneWidget);
      await tester.tap(row('Mia Sample').last);
      await tester.pumpAndSettle();
      expect(find.text(caution), findsOneWidget);
    });

    testWidgets('of two selected in the list shows the caution', (
      tester,
    ) async {
      await pump(tester, const InboxShell());
      containerOf(tester).read(chatSelectionProvider.notifier).selectAll([
        room('mia_wa'),
        room('someone_tg'),
      ]);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Merge two chats'));
      await tester.pumpAndSettle();
      expect(find.text(caution), findsOneWidget);
    });

    testWidgets('makes no suggestion on the page, and no number in the menu', (
      tester,
    ) async {
      repository = NameMergeRepository.of([mia, namesake]);
      expect(repository.identityGraph.suggestions(), hasLength(1));
      await pump(tester, const MergeScreen());
      expect(find.text('Suggestions'), findsNothing);
      expect(
        containerOf(tester).read(mergeSuggestionCountProvider),
        0,
        reason: 'the page would not show it',
      );
    });

    testWidgets('on a merged person’s page is asked about as well', (
      tester,
    ) async {
      await repository.mergeHandles('mia_wa', 'mia_sg');
      await pump(
        tester,
        MergedPersonScreen(
          contactId: repository.identityGraph.contactIdOf('mia_wa')!,
        ),
      );
      await tester.tap(find.byKey(const ValueKey('person-add-network')));
      await tester.pumpAndSettle();
      expect(find.text(claim), findsNothing);
      await tester.tap(row('Mia Sample').last);
      await tester.pumpAndSettle();
      expect(find.text(caution), findsOneWidget);
    });

    test('does not become more by the nickname both chats were given', () {
      final chats = [
        for (final handle in [mia, namesake])
          Chat(
            id: handle.roomId!,
            title: 'Mimi',
            sources: [
              ChatSource(roomId: handle.roomId!, network: handle.network),
            ],
          ),
      ];
      repository = NameMergeRepository.of([mia, namesake]);
      expect(mergeSuggestions(repository, chats), isEmpty);
      final offers = mergeOffers(
        repository,
        chats,
        anchor: mergeSideOf(repository, chats.first),
      );
      expect(offers.likely, isEmpty);
    });
  });

  group('more than a name', () {
    testWidgets('is said, without the caution', (tester) async {
      repository = NameMergeRepository.of([mia, miaToo]);
      await pump(tester, const MergeScreen());
      expect(find.text('Suggestions'), findsOneWidget);
      expect(find.text('Same number'), findsOneWidget);
      expect(containerOf(tester).read(mergeSuggestionCountProvider), 1);
      await tester.tap(find.text('Merge'));
      await tester.pumpAndSettle();
      expect(find.text('This becomes one chat'), findsOneWidget);
      expect(find.text(caution), findsNothing);
    });

    test('is one entry of the address book', () {
      final source = NameMergeRepository.of([mia, namesake]);
      expect(mergeSuggestions(source, const []), isEmpty);
      source.addressBook.add({'mia_wa', 'someone_tg'});
      expect(mergeSuggestions(source, const []), hasLength(1));
    });
  });

  testWidgets('the preview says who was renamed or never answered', (
    tester,
  ) async {
    repository = NameMergeRepository.of([mia, namesake])
      ..doubts['someone_tg'] = (renamedFrom: 'Other Person', unanswered: true);
    await pump(tester, ChatView(chatId: room('mia_wa')));
    await startFromChat(tester);
    await tester.tap(row('Mia Sample').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('“Other Person”'), findsOneWidget);
    expect(find.text('You never answered this chat.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  group('a request', () {
    final request = Chat(
      id: room('asking'),
      title: 'Mia Asking',
      request: ChatRequestState.pending,
      sources: [
        ChatSource(roomId: room('asking'), network: ChatNetwork.signal),
      ],
    );
    setUp(() {
      repository = NameMergeRepository.of([mia, ben], others: [request]);
      repository.identityGraph.upsertHandle(
        person('asking', ChatNetwork.signal, 'Mia Asking', number),
      );
    });

    testWidgets('is not offered, and says why when looked for', (tester) async {
      await pump(tester, ChatView(chatId: room('mia_wa')));
      await startFromChat(tester);
      expect(find.text('Mia Asking'), findsNothing);
      await tester.enterText(find.byType(TextField).last, 'asking');
      await tester.pumpAndSettle();
      expect(find.text('Answer the request first'), findsOneWidget);
      expect(tester.widget<ListTile>(row('Mia Asking')).onTap, isNull);
    });

    testWidgets('of a group member opens no merge either', (tester) async {
      final handle = repository.identityGraph.handles.firstWhere(
        (h) => h.id == 'asking',
      );
      await pump(
        tester,
        Consumer(
          builder: (context, ref, _) {
            ref.watch(chatsProvider);
            return Scaffold(
              body: TextButton(
                onPressed: () => openMergeSheet(
                  context,
                  anchor: MergeSide(
                    handle: handle,
                    title: 'Mia Asking',
                    networks: [handle.network],
                  ),
                ),
                child: const Text('open'),
              ),
            );
          },
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Answer the request first'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
    });

    test('is no side of a merge and no suggestion', () {
      expect(mergeSideOf(repository, request), isNull);
      expect(obstacleOf(repository, request), MergeObstacle.request);
      expect(mergeSuggestions(repository, [request]), isEmpty);
    });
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
    String idOf(String handle) => container
        .read(chatsProvider)
        .value!
        .firstWhere((c) => c.roomIds.contains(room(handle)))
        .id;
    const kept = ChatState(
      draft: 'see you at',
      labels: {'Family'},
      notifications: ChatNotificationOverride(
        bypassQuietHours: true,
        sound: 'harp',
      ),
      calendarPin: 'family',
    );

    for (final leaves in ['someone_tg', 'mia_wa']) {
      test('is not handed to $leaves when Sennit takes it out', () async {
        final stays = leaves == 'mia_wa' ? 'someone_tg' : 'mia_wa';
        await repository.mergeHandles('mia_wa', 'someone_tg');
        await settle();
        final merged = idOf('mia_wa');
        container.read(chatStateCarrierProvider)
          ..write(merged, kept)
          ..write(room(leaves), const ChatState());
        container.read(takenOutProvider).add([
          (
            rooms: {room(leaves)},
            contactRooms: {room(stays)},
            contactNetworks: const {},
            mergedId: merged,
            onlyChat: room(stays),
          ),
        ]);
        await repository.unmergeHandle(leaves);
        await settle();
        expect(of(room(leaves)), const ChatState());
        expect(of(room(stays)), kept);
        expect(of(merged), const ChatState());
      });
    }

    test('stays where the draft was moved with the contact', () async {
      await repository.mergeHandles('mia_wa', 'someone_tg');
      await settle();
      container.read(takenOutProvider).add([
        (
          rooms: {room('someone_tg')},
          contactRooms: {room('mia_wa')},
          contactNetworks: const {},
          mergedId: idOf('mia_wa'),
          onlyChat: room('mia_wa'),
        ),
      ]);
      // As `holdBackFromSeparated` does before the inbox hears of it.
      stores.settings.setString(
        '${DraftsNotifier.prefix}${room('mia_wa')}',
        'see you at',
      );
      await repository.unmergeHandle('someone_tg');
      await settle();
      expect(of(room('mia_wa')).draft, 'see you at');
      expect(of(room('someone_tg')).draft, isNull);
    });

    test('is shared again once the user merges them', () async {
      container.read(takenOutProvider).add([
        (
          rooms: {room('someone_tg')},
          contactRooms: {room('mia_wa')},
          contactNetworks: const {},
          mergedId: 'merged:gone',
          onlyChat: room('mia_wa'),
        ),
      ]);
      final chats = container.read(chatsProvider).value!;
      MergeSide side(String id) =>
          mergeSideOf(repository, chats.firstWhere((c) => c.id == room(id)))!;
      await container
          .read(mergeActionsProvider)
          .merge(side('mia_wa'), side('someone_tg'));
      expect(
        container.read(takenOutProvider).contains(room('someone_tg')),
        isFalse,
      );
    });

    test('nobody is taken out when nobody knows who the contact is', () {
      Separation apart(String who, String from) => (
        rooms: {room(who)},
        contactRooms: {room(from)},
        contactNetworks: const {},
        mergedId: 'merged:gone',
        onlyChat: null,
      );
      final takenOut = container.read(takenOutProvider)
        ..add([apart('mia_wa', 'someone_tg'), apart('someone_tg', 'mia_wa')]);
      expect(takenOut.contains(room('mia_wa')), isFalse);
      expect(takenOut.contains(room('someone_tg')), isFalse);
    });

    for (final leaves in ['mia_wa', 'mia_sg']) {
      test('the draft stays when $leaves is separated by hand', () async {
        await repository.mergeHandles('mia_wa', 'mia_sg');
        await settle();
        container
            .read(chatStateCarrierProvider)
            .write(idOf('mia_wa'), const ChatState(draft: 'see you at'));
        final handle = repository.identityGraph.handles.firstWhere(
          (h) => h.id == leaves,
        );
        await container.read(mergeActionsProvider).separate(handle);
        final stays = leaves == 'mia_wa' ? 'mia_sg' : 'mia_wa';
        expect(of(room(stays)).draft, 'see you at');
        expect(of(room(leaves)).draft, isNull);
      });
    }
  });

  group('on a homeserver', () {
    const name = 'Mia Sample';
    late BridgedGroup account;
    late WeftDatabase db;
    late MatrixChatRepository matrix;

    setUp(() async {
      account = await BridgedGroup.open();
      db = WeftDatabase.openAt(':memory:');
      final store = IdentityStore(db);
      for (final (id, network, roomId) in const [
        (maraSignal, ChatNetwork.signal, maraSignalRoom),
        (maraWhatsApp, ChatNetwork.whatsapp, maraWhatsAppRoom),
      ]) {
        final chat = account.bridged(
          roomId,
          id,
          id == maraWhatsApp ? 'Somebody Else' : name,
        );
        await account.say(chat, '\$own$roomId', me, 'Hello');
        account.member(chat, id, name);
        store.upsertHandle(
          NetworkHandle(
            id: id,
            network: network,
            remoteId: id,
            matrixUserId: id,
            roomId: roomId,
            displayName: name,
            unifiedContactId: 'contact_mia',
          ),
        );
      }
      store.saveDecision((
        pair: pairKey(maraSignal, maraWhatsApp),
        verdict: MergeVerdict.merged.name,
        source: MergeDecisionSource.auto.name,
        decidedAt: DateTime.utc(2026, 12),
      ));
      matrix = await account.repository(
        store: store,
        settings: SettingsStore(db),
      );
      for (var i = 0; i < 2; i++) {
        matrix.debugRebuild();
        await BridgedGroup.settle();
      }
      matrix.debugRebuild();
    });
    tearDown(() async {
      await matrix.dispose();
      db.dispose();
    });

    NetworkHandle handle(String id) => matrix.identityGraph.handleFor(id)!;

    test('two of one name have only that, and the new name is known', () {
      expect(
        matrix.isMoreThanName(handle(maraSignal), handle(maraWhatsApp)),
        isFalse,
      );
      expect(
        matrix.doubtsAbout(handle(maraWhatsApp)).renamedFrom,
        'Somebody Else',
      );
      expect(matrix.doubtsAbout(handle(maraSignal)), (
        renamedFrom: null,
        unanswered: false,
      ));
    });

    test(
      'Undo of a separation does not vouch for a merge nobody asked for',
      () async {
        expect(matrix.nameMerges.merges, hasLength(1));
        final container = ProviderContainer(
          overrides: [
            chatRepositoryProvider.overrideWithValue(matrix),
            storesProvider.overrideWithValue(stores),
          ],
        );
        addTearDown(container.dispose);
        container.listen(chatsProvider, (_, _) {});
        await BridgedGroup.settle();
        final undo = await container
            .read(mergeActionsProvider)
            .separate(handle(maraWhatsApp));
        expect(matrix.chatForRoom(maraWhatsAppRoom)!.roomIds, hasLength(1));
        await undo();
        expect(matrix.chatForRoom(maraWhatsAppRoom)!.roomIds, hasLength(2));
        expect(
          matrix.identityGraph.decisions.single.source,
          MergeDecisionSource.auto,
        );
        expect(matrix.nameMerges.merges, hasLength(1), reason: 'still asked');
      },
    );
  });
}
