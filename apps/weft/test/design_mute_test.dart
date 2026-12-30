import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/notification_providers.dart';
import 'package:weft/app/now_ai_providers.dart';
import 'package:weft/app/now_providers.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/data/thread_reader.dart';
import 'package:weft/features/inbox/layouts/bold_unread_cards.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_notify/weft_notify.dart';

import 'support/attachment_fixtures.dart';
import 'support/golden_harness.dart';
import 'support/now_fixtures.dart';

/// What the designs count and whom they say is waiting goes by the one rule
/// for "are notifications off?" that the inbox goes by.
void main() {
  late WeftStores stores;
  setUp(() => stores = WeftStores.inMemory());
  tearDown(() => stores.dispose());

  final nora = nowChat('nora', 'Nora Lind', 'Can you send me the address?');
  final asked = nowChat(
    'theo',
    'Theo Brandt',
    'Are you coming on Sunday?',
    own: true,
    unread: 0,
    ago: const Duration(days: 3),
  );
  final choir = _withUnread(
    nowChat('choir', 'Choir', 'See you', group: true, unread: 24),
  );

  Future<ProviderContainer> start(
    List<Chat> chats, {
    List<UnreadThread> threads = const [],
  }) async {
    final repository = _Repository(chats, threads);
    final container = ProviderContainer(
      overrides: [
        storesProvider.overrideWithValue(stores),
        chatRepositoryProvider.overrideWithValue(repository),
        clockProvider.overrideWithValue(() => nowClock),
      ],
    );
    addTearDown(() {
      container.dispose();
      unawaited(repository.dispose());
    });
    container
      ..listen(nowRoundProvider, (_, _) {})
      ..listen(nowForgottenProvider, (_, _) {})
      ..listen(nowBusyGroupsProvider, (_, _) {})
      ..listen(nowOpenQuestionProvider(nora.id), (_, _) {});
    await pumpEventQueue();
    return container;
  }

  Future<void> set(
    ProviderContainer container,
    NotificationPolicy Function(NotificationPolicy policy) change,
  ) async {
    container
        .read(notificationPolicyProvider.notifier)
        .update(change(container.read(notificationPolicyProvider)));
    await pumpEventQueue();
  }

  List<String> waiting(ProviderContainer c) => [
    for (final chat in c.read(nowRoundProvider)!.queue.waiting) chat.title,
  ];
  List<String> owed(ProviderContainer c) => [
    for (final row in c.read(nowForgottenProvider)) row.chat.title,
  ];
  List<String> busy(ProviderContainer c) => [
    for (final chat in c.read(nowBusyGroupsProvider)) chat.title,
  ];

  test('Now asks about nobody whose notifications are off', () async {
    final container = await start([nora, asked, choir]);
    void all() {
      expect(waiting(container), ['Nora Lind']);
      expect(owed(container), ['Theo Brandt']);
      expect(busy(container), ['Choir']);
      expect(container.read(nowOpenQuestionProvider(nora.id)), isNotNull);
    }

    void none() {
      expect(waiting(container), isEmpty);
      expect(owed(container), isEmpty);
      expect(busy(container), isEmpty);
      expect(container.read(nowOpenQuestionProvider(nora.id)), isNull);
    }

    all();
    await set(
      container,
      (p) => p.copyWith(mutedNetworks: {ChatNetwork.signal}),
    );
    none();
    await set(container, (p) => p.copyWith(mutedNetworks: {}));
    all();

    final policy = container.read(notificationPolicyProvider.notifier);
    for (final chat in [nora, asked, choir]) {
      policy.muteChat(chat.id);
    }
    await pumpEventQueue();
    none();
  });

  test('mentions only leaves out groups, not people', () async {
    final container = await start([nora, asked, choir]);
    await set(container, (p) => p.copyWith(mentionsOnly: true));
    expect(waiting(container), ['Nora Lind']);
    expect(owed(container), ['Theo Brandt']);
    expect(busy(container), isEmpty);
  });

  test(
    'a merged contact is asked about by the network they wrote on',
    () async {
      Chat merged({required bool signalMuted}) => nora.copyWith(
        sources: [
          ChatSource(
            roomId: '!nora:example.org',
            network: ChatNetwork.signal,
            unread: 1,
            muted: signalMuted,
          ),
          ChatSource(
            roomId: '!nora-tg:example.org',
            network: ChatNetwork.telegram,
            muted: !signalMuted,
          ),
        ],
      );
      expect(waiting(await start([merged(signalMuted: true)])), isEmpty);
      expect(waiting(await start([merged(signalMuted: false)])), ['Nora Lind']);
    },
  );

  test('replies in a silenced thread do not make a group busy', () async {
    // Mentioned in the group itself; its topics are turned off.
    final group = choir.copyWith(unreadMention: true);
    final container = await start(
      [group],
      threads: [
        UnreadThread(
          chatId: group.id,
          chatTitle: group.title,
          mainUnread: true,
          summary: ThreadSummary(
            rootEventId: r'$topic',
            roomId: group.id,
            replyCount: 20,
            unreadCount: 20,
          ),
        ),
      ],
    );
    await set(container, (p) => p.copyWith(mentionsOnly: true));
    expect(busy(container), isEmpty);
    expect(container.read(unreadByNetworkProvider).values, [4]);
  });

  testWidgets('Bold has no card for a mute, until it ends by itself', (
    tester,
  ) async {
    const size = Size(390, 844);
    final live = _withUnread(nora);
    final repository = _Repository([live], const []);
    addTearDown(repository.dispose);
    await pumpWeft(
      tester,
      Scaffold(
        body: BoldUnreadCards(chats: [live], open: (_) {}, peek: (_) {}),
      ),
      repository: repository,
      size: size,
    );
    final card = find.textContaining('Can you send me');
    expect(card, findsOneWidget);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(Scaffold)),
    );
    container
        .read(notificationPolicyProvider.notifier)
        .muteChat(live.id, until: clock.now().add(const Duration(minutes: 5)));
    await tester.pumpAndSettle();
    expect(card, findsNothing);

    await tester.pump(const Duration(minutes: 5));
    await tester.pumpAndSettle();
    expect(card, findsOneWidget);

    container
        .read(notificationPolicyProvider.notifier)
        .update(
          NotificationPolicy().copyWith(mutedNetworks: {ChatNetwork.signal}),
        );
    await tester.pumpAndSettle();
    expect(card, findsNothing);
  });
}

/// [chat] with its unread messages on its one leg, as the app has them.
Chat _withUnread(Chat chat) => chat.copyWith(
  sources: [
    for (final source in chat.sources) source.withUnread(chat.unreadCount),
  ],
);

class _Repository extends StubChatRepository implements ThreadReader {
  _Repository(this._chats, this._threads);

  final List<Chat> _chats;
  final List<UnreadThread> _threads;

  @override
  Stream<List<Chat>> watchChats() => Stream.value(_chats);

  @override
  List<UnreadThread> unreadThreads() => _threads;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
