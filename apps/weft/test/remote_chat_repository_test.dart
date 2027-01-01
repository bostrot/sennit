import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/data/note_to_self.dart';
import 'package:weft/data/formatted_text_sender.dart';
import 'package:weft/data/remote_chat_repository.dart';
import 'package:weft/data/send_queue_source.dart';
import 'package:weft/services/remote/remote_chat_host.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart';
import 'package:weft_remote/weft_remote.dart';
import 'package:weft_richtext/weft_richtext.dart' show FormattedText;

import 'support/paged_chat.dart';
import 'support/recording_repository.dart';

/// The demo repository with a send queue the test fills.
class _QueueRepository extends RecordingChatRepository
    implements SendQueueSource {
  _QueueRepository() : super(DemoChatRepository(uploadTick: Duration.zero));

  final _changes = StreamController<Map<String, SendFailure>>.broadcast();

  @override
  Map<String, SendFailure> sendFailures = const {};

  @override
  Stream<Map<String, SendFailure>> get sendFailureChanges => _changes.stream;

  void fail(Map<String, SendFailure> failures) =>
      _changes.add(sendFailures = failures);
}

/// The demo repository, remembering what came in formatted.
class _FormattedRepository extends DemoChatRepository
    implements FormattedTextSender {
  _FormattedRepository() : super(uploadTick: Duration.zero);

  final List<(String, FormattedText, ChatNetwork?)> formatted = [];

  @override
  Future<void> sendFormatted(
    String chatId,
    FormattedText text, {
    ChatNetwork? via,
  }) async => formatted.add((chatId, text, via));
}

/// The browser's repository against the phone's host, serving the demo
/// repository, over an in-memory link — the whole protocol in one process.
void main() {
  late DemoChatRepository phone;
  late RemoteChatHost host;
  late RemoteChatRepository browser;

  setUp(() async {
    phone = DemoChatRepository(uploadTick: Duration.zero);
    final link = linkedPair();
    host = RemoteChatHost(phone, link.a);
    browser = RemoteChatRepository(link.b);
    await browser.connect();
  });

  tearDown(() async {
    await browser.dispose();
    host.dispose();
  });

  Future<void> settle() => Future<void>.delayed(Duration.zero);

  test('the note to self is opened on the phone', () async {
    final notes = _NoteRepository();
    final link = linkedPair();
    final noteHost = RemoteChatHost(notes, link.a);
    final tab = RemoteChatRepository(link.b);
    addTearDown(() async {
      await tab.dispose();
      noteHost.dispose();
    });
    await tab.connect();

    expect(await tab.openNoteToSelf(name: 'Note to self'), '!note:example.org');
    expect(notes.named, 'Note to self');
    expect(await tab.ownNames(), ['Robin Sample']);
  });

  test('the browser inbox is the phone inbox', () async {
    final onPhone = await phone.watchChats().first;
    final inBrowser = await browser.watchChats().first;
    expect(
      [for (final c in inBrowser) (c.id, c.title, c.unreadCount)],
      [for (final c in onPhone) (c.id, c.title, c.unreadCount)],
    );
    expect(browser.availableNetworks, phone.availableNetworks);
    expect(
      browser.chatForRoom(onPhone.first.sources.first.roomId)?.id,
      onPhone.first.id,
    );
  });

  test('what counts as unread comes from the phone, and goes again', () async {
    final chat = (await phone.watchChats().first).firstWhere(
      (c) => c.unreadCount > 0,
    );
    final roomId = chat.sources.first.roomId;
    var counted = {roomId: 0};
    final link = linkedPair();
    final counting = RemoteChatHost(
      phone,
      link.a,
      countedUnread: () => counted,
    );
    final tab = RemoteChatRepository(link.b);
    addTearDown(() async {
      await tab.dispose();
      counting.dispose();
    });
    await tab.connect();
    expect(tab.countedUnread, {roomId: 0});
    // The row keeps its mark.
    expect(tab.chatForRoom(roomId)!.unreadCount, chat.unreadCount);

    counted = {};
    counting.refresh();
    await settle();
    expect(tab.countedUnread, isEmpty);
    // A phone on an older Sennit says nothing.
    expect(browser.countedUnread, isEmpty);
  });

  test('a merged timeline carries every leg and pages older history', () async {
    final chat = (await phone.watchChats().first).firstWhere(
      (c) => c.sources.length > 1,
    );
    final local = await phone.timelineFor(chat.id);
    final remote = await browser.timelineFor(chat.id);
    expect(
      remote.sources.map((s) => s.roomId).toSet(),
      local.sources.map((s) => s.roomId).toSet(),
    );
    expect(
      remote.view().messages.map((m) => m.eventId).toList(),
      local.view().messages.map((m) => m.eventId).toList(),
    );
    final source = remote.sources.firstWhere(
      (s) => s.hasMore,
      orElse: () => remote.sources.first,
    );
    final before = source.loaded.length;
    final added = await source.loadMore(count: 5);
    expect(source.loaded.length, before + added);
  });

  test('the browser hears why older messages did not come', () async {
    final source = PagedSource(ChatNetwork.signal, [
      [pagedMessage(ChatNetwork.signal, 1)],
      [pagedMessage(ChatNetwork.signal, 2)],
    ]);
    final link = linkedPair();
    final paged = RemoteChatHost(PagedChat([source]), link.a);
    final tab = RemoteChatRepository(link.b);
    addTearDown(() async {
      await tab.dispose();
      paged.dispose();
    });
    await tab.connect();
    final remote = (await tab.timelineFor(PagedChat.id)).sources.single;
    for (final error in const [
      HistoryFailed('M_UNKNOWN'),
      HistoryFailed('M_LIMIT_EXCEEDED', everyRoom: true),
    ]) {
      source.error = error;
      await expectLater(
        remote.loadMore(),
        throwsA(
          isA<HistoryFailed>()
              .having((e) => e.reason, 'reason', error.reason)
              .having((e) => e.everyRoom, 'everyRoom', error.everyRoom),
        ),
      );
    }
    source.error = const HistoryRefused('M_FORBIDDEN');
    await expectLater(remote.loadMore(), throwsA(isA<HistoryRefused>()));
    source.error = null;
    expect(await remote.loadMore(), 1);
  });

  test('sending from the browser reaches the phone and comes back', () async {
    final chat = (await browser.watchChats().first).first;
    await browser.send(chat.id, 'sent from a browser');
    await settle();
    final onPhone = (await phone.watchChats().first).firstWhere(
      (c) => c.id == chat.id,
    );
    expect(onPhone.lastMessage?.body, 'sent from a browser');
    final inBrowser = (await browser.watchChats().first).firstWhere(
      (c) => c.id == chat.id,
    );
    expect(inBrowser.lastMessage?.body, 'sent from a browser');
  });

  const forwarded = FormattedText(
    body: 'meet at six',
    formattedBody: 'meet at <b>six</b>',
    userIds: ['@ada:example.org'],
  );

  test('a forward from the browser keeps its formatting', () async {
    final formattedPhone = _FormattedRepository();
    final link = linkedPair();
    final formattedHost = RemoteChatHost(formattedPhone, link.a);
    final remote = RemoteChatRepository(link.b);
    addTearDown(() async {
      await remote.dispose();
      formattedHost.dispose();
    });
    await remote.connect();
    final chat = (await remote.watchChats().first).first;

    await remote.sendFormatted(chat.id, forwarded, via: ChatNetwork.matrix);

    expect(formattedPhone.formatted, [
      (chat.id, forwarded, ChatNetwork.matrix),
    ]);
  });

  test('a phone without formatted sends gets the plain words', () async {
    final chat = (await browser.watchChats().first).first;
    await browser.sendFormatted(chat.id, forwarded);
    await settle();
    final onPhone = (await phone.watchChats().first).firstWhere(
      (c) => c.id == chat.id,
    );
    expect(onPhone.lastMessage?.body, 'meet at six');
  });

  test('a merge made in the browser lands in the phone graph', () async {
    final handles = phone.identityGraph.handles.toList();
    final a = handles.firstWhere(
      (h) => phone.identityGraph.contactIdOf(h.id) != null,
    );
    final b = handles.firstWhere(
      (h) =>
          h.id != a.id &&
          phone.identityGraph.contactIdOf(h.id) !=
              phone.identityGraph.contactIdOf(a.id),
    );
    await browser.mergeHandles(a.id, b.id);
    await settle();
    expect(
      phone.identityGraph.contactIdOf(a.id),
      phone.identityGraph.contactIdOf(b.id),
    );
    expect(
      browser.identityGraph.contactIdOf(a.id),
      browser.identityGraph.contactIdOf(b.id),
    );
  });

  test("a merged contact's picture is their chat's, also in a group", () async {
    final chat = (await browser.watchChats().first).firstWhere(
      (c) => c.id == 'merged:anna',
    );
    final accounts = browser.identityGraph.handlesInContact(chat.contactId!);
    expect(accounts.length, greaterThan(1));
    for (final account in accounts) {
      expect(browser.avatarUrlFor(account.matrixUserId), chat.avatarUrl);
    }
    expect(browser.avatarUrlFor('@nobody:example.org'), isNull);
  });

  test('blocking from the browser blocks on the phone, and the list '
      'comes back', () async {
    final target = (await browser.blockTarget('merged:anna'))!;
    expect(target.legs, hasLength(3));
    final outcome = await browser.block(
      target,
      const BlockOptions(leave: true, blockOnNetwork: true),
    );
    expect(outcome.blockedOnNetwork, hasLength(3));
    await settle();
    expect(phone.blocked, hasLength(3));
    expect(
      {for (final p in browser.blocked) p.userId},
      {for (final p in phone.blocked) p.userId},
    );
    expect(browser.chatForRoom(target.legs.first.roomId!), isNull);

    expect(await browser.unblock(target.legs.first.userId), isTrue);
    await settle();
    expect(browser.blocked, hasLength(2));
  });

  test('an unknown chat is the ArgumentError screens already handle', () {
    expect(browser.timelineFor('no-such-chat'), throwsArgumentError);
  });

  test('a closed phone fails calls instead of hanging', () async {
    host.dispose();
    await settle();
    final chat = (await browser.watchChats().first).first;
    await expectLater(
      browser.markRead(chat.id),
      throwsA(isA<RemoteException>()),
    );
  });

  group('send failures', () {
    late _QueueRepository queue;
    late RemoteChatHost queueHost;

    Future<RemoteChatRepository> connect() async {
      final link = linkedPair();
      queueHost = RemoteChatHost(queue, link.a);
      addTearDown(queueHost.dispose);
      final repository = RemoteChatRepository(link.b);
      await repository.connect();
      return repository;
    }

    setUp(() => queue = _QueueRepository());

    test('reach the browser as the phone records them', () async {
      final repository = await connect();
      addTearDown(repository.dispose);
      expect(repository.sendFailures, isEmpty);

      final seen = repository.sendFailureChanges.first;
      queue.fail({'txn-1': SendFailure.notAllowed});
      expect(await seen, {'txn-1': SendFailure.notAllowed});
      expect(repository.sendFailures, {'txn-1': SendFailure.notAllowed});

      // Sent after all: the failure goes on the browser too.
      final cleared = repository.sendFailureChanges.first;
      queue.fail(const {});
      expect(await cleared, isEmpty);
    });

    test('a browser that reconnects starts from the phone queue', () async {
      final first = await connect();
      queue.fail({'txn-1': SendFailure.offline});
      await settle();
      await first.dispose();
      queueHost.dispose();

      final again = await connect();
      addTearDown(again.dispose);
      expect(again.sendFailures, {'txn-1': SendFailure.offline});
    });
  });
}

class _NoteRepository extends DemoChatRepository implements NoteToSelfOpener {
  String? named;

  @override
  Future<String> openNoteToSelf({required String name}) async {
    named = name;
    return '!note:example.org';
  }

  @override
  Future<List<String>> ownNames() async => ['Robin Sample'];
}
