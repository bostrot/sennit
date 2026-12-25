import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/data/thread_reader.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/inbox/unread_threads_screen.dart';
import 'package:weft_domain/weft_domain.dart';

import 'support/attachment_fixtures.dart';
import 'support/golden_harness.dart';

/// The inbox's "Unread threads": the row that leads to it, the list, and
/// opening a thread from it.
///
/// The bookkeeping behind the list — which replies are unread, threaded
/// receipts, the room's badge — is asserted against the Matrix repository in
/// `unread_threads_matrix_test`. What is under test here is the half that
/// only exists on screen.
void main() {
  /// The demo inbox's Matrix group, so the chat, its title and the composer
  /// are real.
  const chatId = '!design_room:example.org';

  final sentAt = DateTime(2026, 12, 10, 18);

  WeftMessage message({
    required String eventId,
    required String body,
    required int minutesAgo,
    bool isOwn = false,
    String senderName = 'Priya',
    String? threadRootId,
    String? threadName,
  }) => WeftMessage(
    eventId: eventId,
    roomId: chatId,
    network: ChatNetwork.matrix,
    senderId: isOwn
        ? '@me:example.org'
        : '@${senderName.toLowerCase()}:example.org',
    senderName: isOwn ? 'You' : senderName,
    timestamp: sentAt.subtract(Duration(minutes: minutesAgo)),
    kind: MessageKind.text,
    isOwn: isOwn,
    body: body,
    threadRootId: threadRootId,
    threadName: threadName,
  );

  final root = message(
    eventId: r'$root',
    body: 'anyone else seeing the flaky test?',
    minutesAgo: 30,
  );
  final reply = message(
    eventId: r'$reply',
    body: 'looking at it now',
    senderName: 'Sam',
    minutesAgo: 10,
    threadRootId: r'$root',
  );

  UnreadThread unread({
    String rootEventId = r'$root',
    String? title,
    WeftMessage? latest,
    int count = 2,
    WeftMessage? rootMessage,
  }) => UnreadThread(
    chatId: chatId,
    chatTitle: 'ignored: the provider titles it from the inbox',
    root: rootMessage,
    summary: ThreadSummary(
      rootEventId: rootEventId,
      roomId: chatId,
      replyCount: count,
      unreadCount: count,
      title: title,
      latestReply: latest ?? reply,
    ),
  );

  group('the inbox row', () {
    testWidgets('is not there while every thread is read', (tester) async {
      final repository = _ThreadsRepository();
      addTearDown(repository.dispose);

      await pumpWeft(
        tester,
        const Scaffold(body: UnreadThreadsEntry()),
        repository: repository,
      );

      expect(find.text('Unread threads'), findsNothing);
    });

    testWidgets('says how many threads have new replies', (tester) async {
      final repository = _ThreadsRepository(
        threads: [
          unread(),
          unread(rootEventId: r'$other', title: 'Release'),
        ],
      );
      addTearDown(repository.dispose);

      await pumpWeft(
        tester,
        const Scaffold(body: UnreadThreadsEntry()),
        repository: repository,
      );

      expect(find.text('Unread threads'), findsOneWidget);
      expect(find.text('2 threads have new replies'), findsOneWidget);

      await tester.tap(find.text('Unread threads'));
      await tester.pumpAndSettle();
      expect(find.byType(UnreadThreadsScreen), findsOneWidget);
    });
  });

  group('the list', () {
    testWidgets('names the chat, the thread, the last reply and the count', (
      tester,
    ) async {
      final repository = _ThreadsRepository(
        threads: [unread(title: 'Bugs', count: 3)],
      );
      addTearDown(repository.dispose);

      await pumpWeft(
        tester,
        const UnreadThreadsScreen(),
        repository: repository,
      );

      expect(find.byType(UnreadThreadTile), findsOneWidget);
      // Titled from the inbox, so a nickname is what the row says.
      expect(find.text('Design Team'), findsOneWidget);
      expect(find.text('Bugs'), findsOneWidget);
      expect(find.text('Sam: looking at it now'), findsOneWidget);
      expect(find.text('3'), findsOneWidget);
    });

    testWidgets('falls back to the root, then to the word for a thread', (
      tester,
    ) async {
      final repository = _ThreadsRepository(
        threads: [
          unread(rootMessage: root),
          unread(rootEventId: r'$bare'),
        ],
      );
      addTearDown(repository.dispose);

      await pumpWeft(
        tester,
        const UnreadThreadsScreen(),
        repository: repository,
      );

      expect(find.text('anyone else seeing the flaky test?'), findsOneWidget);
      expect(find.text('Thread'), findsOneWidget);
    });

    testWidgets('keeps the order it is given: newest activity first', (
      tester,
    ) async {
      final repository = _ThreadsRepository(
        threads: [
          unread(rootEventId: r'$new', title: 'Newest'),
          unread(rootEventId: r'$old', title: 'Oldest'),
        ],
      );
      addTearDown(repository.dispose);

      await pumpWeft(
        tester,
        const UnreadThreadsScreen(),
        repository: repository,
      );

      final newest = tester.getTopLeft(find.text('Newest')).dy;
      final oldest = tester.getTopLeft(find.text('Oldest')).dy;
      expect(newest, lessThan(oldest));
    });

    testWidgets('follows replies as they arrive', (tester) async {
      final repository = _ThreadsRepository();
      addTearDown(repository.dispose);

      await pumpWeft(
        tester,
        const UnreadThreadsScreen(),
        repository: repository,
      );
      expect(find.text('You’re all caught up on threads.'), findsOneWidget);

      repository.replace([unread(title: 'Bugs')]);
      await tester.pumpAndSettle();

      expect(find.text('Bugs'), findsOneWidget);
      expect(find.text('You’re all caught up on threads.'), findsNothing);
    });

    testWidgets('opens the thread itself, and reading it clears the row', (
      tester,
    ) async {
      final repository = _ThreadsRepository(
        threads: [unread(title: 'Bugs')],
        history: [reply, root],
      );
      addTearDown(repository.dispose);

      await pumpWeft(
        tester,
        const UnreadThreadsScreen(),
        repository: repository,
      );

      await tester.tap(find.text('Bugs'));
      await tester.pumpAndSettle();

      final view = tester.widget<ChatView>(find.byType(ChatView));
      expect(view.chatId, chatId);
      expect(view.threadRootId, r'$root');
      // That thread, up to its newest reply — and not the whole room, which
      // would clear every other topic in it.
      expect(repository.threadReads, [(chatId, chatId, r'$root', r'$reply')]);
      expect(repository.mainTimelineReads, isEmpty);

      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(find.byType(UnreadThreadTile), findsNothing);
      expect(find.text('You’re all caught up on threads.'), findsOneWidget);
    });
  });

  group('the room around the threads', () {
    testWidgets('opening it reads its own timeline, not its threads', (
      tester,
    ) async {
      final repository = _ThreadsRepository(history: [reply, root]);
      addTearDown(repository.dispose);

      await pumpWeft(
        tester,
        const ChatView(chatId: chatId),
        repository: repository,
      );

      expect(repository.mainTimelineReads, [chatId]);
      expect(repository.threadReads, isEmpty);
    });

    testWidgets('a reply in a thread keeps "Seen" under my last message', (
      tester,
    ) async {
      final mine = message(
        eventId: r'$mine',
        body: 'pushed a fix',
        minutesAgo: 20,
        isOwn: true,
      );
      final myThreadReply = message(
        eventId: r'$mine-in-thread',
        body: 'retrying the job',
        minutesAgo: 5,
        isOwn: true,
        threadRootId: r'$root',
      );
      final repository = _ThreadsRepository(
        history: [myThreadReply, reply, mine, root],
        peerReceipt: (
          roomId: chatId,
          userId: '@priya:example.org',
          eventId: r'$mine',
          at: sentAt.subtract(const Duration(minutes: 15)),
        ),
      );
      addTearDown(repository.dispose);

      await pumpWeft(
        tester,
        const ChatView(chatId: chatId),
        repository: repository,
      );

      expect(find.text('pushed a fix'), findsOneWidget);
      expect(find.textContaining('Seen'), findsOneWidget);
    });
  });
}

/// A demo inbox with threads in it, whose read calls are recorded.
class _ThreadsRepository extends StubChatRepository implements ThreadReader {
  _ThreadsRepository({
    List<UnreadThread> threads = const [],
    super.history,
    this.peerReceipt,
  }) : _threads = threads;

  List<UnreadThread> _threads;

  final ({String roomId, String userId, String eventId, DateTime at})?
  peerReceipt;

  final threadReads = <(String, String, String, String)>[];
  final mainTimelineReads = <String>[];

  final _bump = StreamController<void>.broadcast();

  /// Stands for sync: the threads change and the inbox emits again.
  void replace(List<UnreadThread> threads) {
    _threads = threads;
    _bump.add(null);
  }

  @override
  Stream<List<Chat>> watchChats() => Stream.multi((out) {
    var last = const <Chat>[];
    final chats = super.watchChats().listen((chats) {
      last = chats;
      out.add(chats);
    });
    final bumps = _bump.stream.listen((_) => out.add([...last]));
    out.onCancel = () async {
      await chats.cancel();
      await bumps.cancel();
    };
  });

  @override
  List<({String roomId, String userId, String eventId, DateTime at})>
  peerReadUpTo(String chatId) => [?peerReceipt];

  @override
  List<UnreadThread> unreadThreads() => _threads;

  @override
  Future<void> markThreadRead(
    String chatId,
    String roomId,
    String rootEventId, {
    required String eventId,
  }) async {
    threadReads.add((chatId, roomId, rootEventId, eventId));
    replace([
      for (final thread in _threads)
        if (thread.rootEventId != rootEventId) thread,
    ]);
  }

  @override
  Future<void> markMainTimelineRead(
    String chatId, {
    bool keepFlagged = false,
  }) async {
    mainTimelineReads.add(chatId);
  }

  @override
  DateTime? threadReadAt(String chatId, String roomId, String rootEventId) =>
      null;

  @override
  int ownReadFingerprint(String chatId) => 0;

  @override
  Future<void> dispose() async {
    await _bump.close();
    await super.dispose();
  }
}
