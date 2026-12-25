import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/notification_providers.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/app/thread_attention.dart';
import 'package:weft/data/counted_unread.dart';
import 'package:weft/data/thread_reader.dart';
import 'package:weft/features/inbox/inbox_menu_badges.dart';
import 'package:weft/features/inbox/inbox_shell.dart';
import 'package:weft/features/inbox/unread_threads_screen.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_notify/weft_notify.dart';

import 'support/attachment_fixtures.dart';
import 'support/golden_harness.dart';

/// Threads the user turned notifications off for are neither counted nor
/// announced: not on the inbox card, not in the list behind it.
void main() {
  const chatId = '!forum:example.org';

  Chat forum({bool muted = false}) => Chat(
    id: chatId,
    title: 'Forum',
    isGroup: true,
    muted: muted,
    sources: [
      ChatSource(
        roomId: chatId,
        network: ChatNetwork.telegram,
        unread: 2,
        muted: muted,
      ),
    ],
    unreadCount: 2,
  );

  const thread = UnreadThread(
    chatId: chatId,
    chatTitle: 'Forum',
    summary: ThreadSummary(
      rootEventId: r'$root',
      roomId: chatId,
      replyCount: 2,
      unreadCount: 2,
      title: 'Topic',
    ),
  );

  final card = find.text('Unread threads');

  Future<(_Repository, ProviderContainer)> pumpCard(
    WidgetTester tester, {
    bool muted = false,
  }) async {
    final repository = _Repository([forum(muted: muted)], [thread]);
    addTearDown(repository.dispose);
    await pumpWeft(
      tester,
      const Scaffold(body: UnreadThreadsEntry()),
      repository: repository,
    );
    return (
      repository,
      ProviderScope.containerOf(tester.element(find.byType(Scaffold))),
    );
  }

  testWidgets('a chat muted by a push rule has no unread threads', (
    tester,
  ) async {
    final (repository, _) = await pumpCard(tester, muted: true);
    expect(card, findsNothing);

    // Unmuted on another device, without a restart.
    repository.emit([forum()]);
    await tester.pumpAndSettle();
    expect(card, findsOneWidget);

    repository.emit([forum(muted: true)]);
    await tester.pumpAndSettle();
    expect(card, findsNothing);
  });

  testWidgets('a chat muted for an hour is back when the hour is up', (
    tester,
  ) async {
    final (_, container) = await pumpCard(tester);
    expect(card, findsOneWidget);

    container
        .read(notificationPolicyProvider.notifier)
        .muteChat(chatId, until: clock.now().add(const Duration(hours: 1)));
    await tester.pumpAndSettle();
    expect(card, findsNothing);

    await tester.pump(const Duration(minutes: 59));
    expect(card, findsNothing);
    await tester.pump(const Duration(minutes: 1));
    await tester.pump();
    expect(card, findsOneWidget);
  });

  group('one rule for every count', () {
    const quietId = '!quiet:example.org';

    Chat chat(
      String id, {
      bool muted = false,
      int unread = 2,
      bool archived = false,
    }) => Chat(
      id: id,
      title: id,
      isGroup: true,
      muted: muted,
      archived: archived,
      sources: [
        ChatSource(
          roomId: id,
          network: ChatNetwork.telegram,
          unread: unread,
          muted: muted,
        ),
      ],
      unreadCount: unread,
    );

    UnreadThread threadIn(
      String id, {
      String root = r'$root',
      int unread = 2,
      bool mentioned = false,
      bool mainUnread = false,
    }) => UnreadThread(
      chatId: id,
      chatTitle: id,
      mentioned: mentioned,
      mainUnread: mainUnread,
      summary: ThreadSummary(
        rootEventId: root,
        roomId: id,
        replyCount: unread,
        unreadCount: unread,
      ),
    );

    Future<(_Repository, ProviderContainer)> start(
      List<Chat> chats,
      List<UnreadThread> threads,
    ) async {
      final stores = WeftStores.inMemory();
      final repository = _Repository(chats, threads);
      final container = ProviderContainer(
        overrides: [
          storesProvider.overrideWithValue(stores),
          chatRepositoryProvider.overrideWithValue(repository),
        ],
      );
      addTearDown(() {
        container.dispose();
        repository.dispose();
        stores.dispose();
      });
      container
        ..listen(unreadThreadsProvider, (_, _) {})
        ..listen(visibleChatsProvider, (_, _) {})
        ..listen(archivedUnreadCountProvider, (_, _) {})
        ..listen(unreadByNetworkProvider, (_, _) {});
      await pumpEventQueue();
      return (repository, container);
    }

    void setPolicy(
      ProviderContainer container,
      NotificationPolicy Function(NotificationPolicy policy) change,
    ) => container
        .read(notificationPolicyProvider.notifier)
        .update(change(container.read(notificationPolicyProvider)));

    List<String> listed(ProviderContainer c) => [
      for (final thread in c.read(unreadThreadsProvider)) thread.chatId,
    ];
    int badge(ProviderContainer c) =>
        c.read(unreadByNetworkProvider).values.fold(0, (a, b) => a + b);
    List<String> visible(ProviderContainer c) => [
      for (final chat in c.read(visibleChatsProvider)) chat.id,
    ];

    test('a chat muted here leaves the badge and the unread filter', () async {
      final (_, container) = await start(
        [chat(chatId), chat(quietId, unread: 3)],
        [threadIn(chatId), threadIn(quietId, unread: 3)],
      );
      container
          .read(inboxQuickFilterProvider.notifier)
          .toggle(InboxQuickFilter.unread);
      expect(listed(container), [chatId, quietId]);
      expect(badge(container), 5);
      expect(visible(container), unorderedEquals([chatId, quietId]));

      container.read(notificationPolicyProvider.notifier).muteChat(quietId);
      await pumpEventQueue();
      expect(listed(container), [chatId]);
      expect(badge(container), 2);
      expect(visible(container), [chatId]);

      // Its own row keeps its mark.
      container
          .read(inboxQuickFilterProvider.notifier)
          .toggle(InboxQuickFilter.unread);
      expect(
        container
            .read(visibleChatsProvider)
            .firstWhere((c) => c.id == quietId)
            .unreadCount,
        3,
      );

      container.read(notificationPolicyProvider.notifier).unmuteChat(quietId);
      await pumpEventQueue();
      expect(listed(container), [chatId, quietId]);
      expect(badge(container), 5);
    });

    test('messages outside the threads of a muted chat still count', () async {
      final (_, container) = await start(
        [chat(chatId, unread: 5)],
        [threadIn(chatId, mainUnread: true)],
      );
      container.read(notificationPolicyProvider.notifier).muteChat(chatId);
      await pumpEventQueue();
      expect(listed(container), isEmpty);
      expect(badge(container), 3);
    });

    test('what a push rule left counted is not taken off twice', () async {
      // One mention outside the threads: all the server counts in this room.
      final (_, container) = await start(
        [chat(chatId, muted: true, unread: 1)],
        [threadIn(chatId, unread: 4, mainUnread: true)],
      );
      expect(listed(container), isEmpty);
      expect(badge(container), 1);
    });

    test('mentions only counts a thread with a mention', () async {
      final (_, container) = await start(
        [chat(chatId, unread: 5)],
        [
          threadIn(chatId, mentioned: true),
          threadIn(chatId, root: r'$other', unread: 3),
        ],
      );
      setPolicy(
        container,
        (p) => p.withChatOverride(
          chatId,
          const ChatNotificationOverride(mentionsOnly: true),
        ),
      );
      await pumpEventQueue();
      expect(
        container.read(unreadThreadsProvider).single.rootEventId,
        r'$root',
      );
      expect(badge(container), 2);

      // Muted is muted, mention or not.
      container.read(notificationPolicyProvider.notifier).muteChat(chatId);
      await pumpEventQueue();
      expect(listed(container), isEmpty);
      expect(badge(container), 0);
    });

    test('mentions only for every chat covers its threads', () async {
      final (_, container) = await start([chat(chatId)], [threadIn(chatId)]);
      setPolicy(container, (p) => p.copyWith(mentionsOnly: true));
      await pumpEventQueue();
      expect(listed(container), isEmpty);

      setPolicy(container, (p) => p.copyWith(mentionsOnly: false));
      await pumpEventQueue();
      expect(listed(container), [chatId]);
    });

    test('a muted network has no unread threads', () async {
      final (_, container) = await start([chat(chatId)], [threadIn(chatId)]);
      setPolicy(
        container,
        (p) => p.copyWith(mutedNetworks: {ChatNetwork.telegram}),
      );
      await pumpEventQueue();
      expect(listed(container), isEmpty);
      expect(badge(container), 0);
    });

    test('one muted leg of a merged chat silences only its threads', () async {
      final merged = Chat(
        id: 'merged:one',
        title: 'One',
        sources: const [
          ChatSource(
            roomId: '!tg',
            network: ChatNetwork.telegram,
            unread: 2,
            muted: true,
          ),
          ChatSource(roomId: '!dc', network: ChatNetwork.discord, unread: 4),
        ],
        unreadCount: 6,
      );
      UnreadThread leg(String roomId, int unread) => UnreadThread(
        chatId: merged.id,
        chatTitle: merged.title,
        summary: ThreadSummary(
          rootEventId: r'$root',
          roomId: roomId,
          replyCount: unread,
          unreadCount: unread,
        ),
      );
      final (_, container) = await start(
        [merged],
        [leg('!tg', 2), leg('!dc', 4)],
      );
      expect(container.read(unreadThreadsProvider).single.roomId, '!dc');
      expect(badge(container), 4);
    });

    test('the archive badge leaves out a muted chat with threads', () async {
      final (_, container) = await start(
        [chat(chatId, archived: true)],
        [threadIn(chatId)],
      );
      expect(container.read(archivedUnreadCountProvider), 1);
      container.read(notificationPolicyProvider.notifier).muteChat(chatId);
      await pumpEventQueue();
      expect(container.read(archivedUnreadCountProvider), 0);
    });

    test('a reply in a thread of a muted chat is not announced', () {
      final reply = WeftMessage(
        eventId: r'$reply',
        roomId: chatId,
        network: ChatNetwork.telegram,
        senderId: '@them:example.org',
        senderName: 'Them',
        timestamp: DateTime(2026, 12, 21, 12),
        kind: MessageKind.text,
        isOwn: false,
        body: 'done',
        threadRootId: r'$root',
      );
      NotificationDecision decide(Chat chat, NotificationPolicy policy) =>
          evaluateNotification(
            message: reply,
            chat: chat,
            policy: policy,
            now: DateTime(2026, 12, 21, 12),
            lastReadAt: null,
            ownUserIds: const {'@me:example.org'},
          );
      final policy = NotificationPolicy();
      expect(decide(chat(chatId), policy).delivers, isTrue);
      expect(decide(chat(chatId, muted: true), policy).delivers, isFalse);
      expect(decide(chat(chatId), policy.muteChat(chatId)).delivers, isFalse);
      expect(
        decide(chat(chatId), policy.copyWith(mentionsOnly: true)).delivers,
        isFalse,
      );
    });

    test('Sennit Web counts what the phone counts', () async {
      final chats = [chat(chatId), chat(quietId, unread: 3)];
      final (_, phone) = await start(chats, [threadIn(quietId, unread: 3)]);
      phone.read(notificationPolicyProvider.notifier).muteChat(quietId);
      await pumpEventQueue();
      final counted = countedUnreadOf(
        phone.read(chatsProvider).value!,
        phone.read(attentionChatsProvider)!,
      );
      expect(counted, {quietId: 0});

      final stores = WeftStores.inMemory();
      final browser = _Browser(chats)..countedUnread = counted;
      final container = ProviderContainer(
        overrides: [
          storesProvider.overrideWithValue(stores),
          chatRepositoryProvider.overrideWithValue(browser),
        ],
      );
      addTearDown(() {
        container.dispose();
        browser.dispose();
        stores.dispose();
      });
      container
        ..listen(unreadByNetworkProvider, (_, _) {})
        ..listen(visibleChatsProvider, (_, _) {});
      await pumpEventQueue();
      container
          .read(inboxQuickFilterProvider.notifier)
          .toggle(InboxQuickFilter.unread);
      expect(badge(container), badge(phone));
      expect(badge(container), 2);
      expect(visible(container), [chatId]);

      // Unmuted on the phone.
      browser
        ..countedUnread = const {}
        ..emit([...chats]);
      await pumpEventQueue();
      expect(badge(container), 5);
    });

    test('labels off duty silence their chats\' threads', () {
      final now = DateTime(2026, 12, 19, 12);
      final labels = LabelSchedules(
        labelsByChat: const {
          chatId: {'Work'},
        },
        schedules: {
          'Work': LabelSchedule(
            days: const {DateTime.monday},
            startMinute: 9 * 60,
            endMinute: 17 * 60,
            offsetMinutes: now.timeZoneOffset.inMinutes,
            muteOutside: true,
          ),
        },
      );
      bool counts(DateTime at) => threadNotifies(
        threadIn(chatId),
        chat(chatId),
        policy: NotificationPolicy(),
        now: at,
        labels: labels,
      );
      expect(counts(now), isFalse);
      expect(counts(DateTime(2026, 12, 21, 12)), isTrue);
    });
  });

  testWidgets('the list agrees with the card while it is open', (tester) async {
    final repository = _Repository([forum()], [thread]);
    addTearDown(repository.dispose);
    await pumpWeft(tester, const UnreadThreadsScreen(), repository: repository);
    expect(find.byType(UnreadThreadTile), findsOneWidget);

    repository.emit([forum(muted: true)]);
    await tester.pumpAndSettle();
    expect(find.byType(UnreadThreadTile), findsNothing);
  });

  testWidgets('text in the Mac search field leaves the inbox as it is', (
    tester,
  ) async {
    // The field hands its words to the search screen; until then nothing in
    // the list is filtered, the card included.
    final repository = _Repository([forum()], [thread]);
    addTearDown(repository.dispose);
    await pumpWeft(
      tester,
      const InboxShell(),
      surface: WeftSurface.mac,
      repository: repository,
    );
    await tester.enterText(find.byType(MacSearchField), 'nobody');
    await tester.pumpAndSettle();
    expect(card, findsOneWidget);
    expect(find.byType(LiveChatTile), findsOneWidget);
  });
}

class _Repository extends StubChatRepository implements ThreadReader {
  _Repository(this._chats, this._threads);

  List<Chat> _chats;
  final List<UnreadThread> _threads;
  final _changes = StreamController<List<Chat>>.broadcast();

  void emit(List<Chat> chats) => _changes.add(_chats = chats);

  @override
  Stream<List<Chat>> watchChats() => Stream.multi((out) {
    out.add(_chats);
    final sub = _changes.stream.listen(out.add);
    out.onCancel = sub.cancel;
  });

  @override
  List<UnreadThread> unreadThreads() => _threads;

  @override
  int ownReadFingerprint(String chatId) => 0;

  @override
  DateTime? threadReadAt(String chatId, String roomId, String rootEventId) =>
      null;

  @override
  Future<void> markThreadRead(
    String chatId,
    String roomId,
    String rootEventId, {
    required String eventId,
  }) async {}

  @override
  Future<void> markMainTimelineRead(
    String chatId, {
    bool keepFlagged = false,
  }) async {}

  @override
  Future<void> dispose() async {
    await _changes.close();
    await super.dispose();
  }
}

/// Sennit Web's repository as far as the counts go: chats without threads.
class _Browser extends _Repository implements CountedUnread {
  _Browser(List<Chat> chats) : super(chats, const []);

  @override
  Map<String, int> countedUnread = const {};
}
