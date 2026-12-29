import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/app/thread_attention.dart';
import 'package:weft/data/matrix_chat_repository.dart';
import 'package:weft/data/sms_chat_repository.dart';
import 'package:weft/services/sms/sms_platform.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_notify/weft_notify.dart';
import 'package:weft_sms/weft_sms.dart' show PhoneNumberParser;
import 'package:weft_store/weft_store.dart';

import 'support/sms_fixtures.dart';

/// Unread threads, as the Matrix repository keeps them across every room.
///
/// What is under test is the bookkeeping only a live account has: thread
/// replies collected from sync, the room's own receipt and the threaded ones,
/// and the room's badge, which has to agree with both.
class _OfflineSession extends WeftMatrixSession {
  _OfflineSession(this._client);

  final sdk.Client _client;

  @override
  sdk.Client get client => _client;

  @override
  bool get isInitialized => true;
}

class _SignedInClient extends sdk.Client {
  _SignedInClient(super.clientName, {required super.database});

  @override
  String? get userID => me;
}

const me = '@me:example.org';
const anna = '@anna:example.org';
const ben = '@ben:example.org';
const forumId = '!forum:example.org';

DateTime at(int hour, [int minute = 0]) => DateTime(2026, 12, 10, hour, minute);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late sdk.Client client;
  late MatrixChatRepository repository;
  late WeftDatabase weftDb;
  late SettingsStore settings;

  Future<sdk.Client> account(String name) async => _SignedInClient(
    name,
    database: await sdk.MatrixSdkDatabase.init(
      name,
      database: await openWeftSqfliteDatabase(
        '${Directory.systemTemp.createTempSync('threads').path}/sdk.sqlite',
      ),
    ),
  );

  sdk.Room group(String roomId, {String name = 'Forum'}) {
    final room = sdk.Room(
      id: roomId,
      client: client,
      summary: sdk.RoomSummary.fromJson({
        'm.joined_member_count': 3,
        'm.invited_member_count': 0,
      }),
    );
    room.setState(
      sdk.Event(
        type: sdk.EventTypes.RoomName,
        stateKey: '',
        content: {'name': name},
        eventId: '\$name_$roomId',
        senderId: anna,
        originServerTs: at(8),
        room: room,
      ),
    );
    for (final user in [me, anna, ben]) {
      room.setState(
        sdk.Event(
          type: sdk.EventTypes.RoomMember,
          stateKey: user,
          content: const {'membership': 'join'},
          eventId: '\$member_${roomId}_$user',
          senderId: user,
          originServerTs: at(8),
          room: room,
        ),
      );
    }
    client.rooms.add(room);
    return room;
  }

  sdk.Event message(
    sdk.Room room,
    String id,
    String body,
    DateTime ts, {
    String sender = anna,
    String? thread,
  }) => sdk.Event(
    type: sdk.EventTypes.Message,
    content: {
      'msgtype': 'm.text',
      'body': body,
      if (thread != null)
        'm.relates_to': {
          'rel_type': 'm.thread',
          'event_id': thread,
          'is_falling_back': true,
          'm.in_reply_to': {'event_id': thread},
        },
    },
    eventId: id,
    senderId: sender,
    originServerTs: ts,
    room: room,
  );

  Future<void> arrive(sdk.Event event) async {
    await client.database.storeEventUpdate(
      event.room.id,
      event,
      sdk.EventUpdateType.timeline,
      client,
    );
    event.room.lastEvent = event;
    client.onTimelineEvent.add(event);
    await settle();
  }

  /// The user read [room] up to [eventId], unthreaded, at [when].
  void readRoom(sdk.Room room, String eventId, DateTime when) {
    room.receiptState = sdk.LatestReceiptState(
      global: sdk.LatestReceiptStateForTimeline(
        ownPrivate: null,
        ownPublic: null,
        latestOwnReceipt: sdk.LatestReceiptStateData(
          eventId,
          when.millisecondsSinceEpoch,
        ),
        otherUsers: {},
      ),
      byThread: {...room.receiptState.byThread},
    );
  }

  /// Another device read the thread under [root] up to [eventId].
  void readThreadElsewhere(sdk.Room room, String root, String eventId) {
    room.receiptState = sdk.LatestReceiptState(
      global: room.receiptState.global,
      byThread: {
        ...room.receiptState.byThread,
        root: sdk.LatestReceiptStateForTimeline(
          ownPrivate: null,
          ownPublic: null,
          latestOwnReceipt: sdk.LatestReceiptStateData(
            eventId,
            at(20).millisecondsSinceEpoch,
          ),
          otherUsers: {},
        ),
      },
    );
  }

  Future<void> start({SmsChatRepository? sms}) async {
    repository = MatrixChatRepository(
      _OfflineSession(client),
      settings: settings,
      sms: sms,
    );
    await settle();
    repository.debugRebuild();
  }

  setUp(() async {
    weftDb = WeftDatabase.openAt(':memory:');
    settings = SettingsStore(weftDb);
    client = await account('threads-${DateTime.now().microsecondsSinceEpoch}');
  });

  tearDown(() async {
    await repository.dispose();
    weftDb.dispose();
  });

  /// A forum the user has read up to its topic, and then a reply in it.
  Future<sdk.Room> forumWithReply() async {
    final room = group(forumId);
    await start();
    await arrive(message(room, r'$root', 'release on friday?', at(9)));
    readRoom(room, r'$root', at(9, 30));
    await arrive(
      message(room, r'$r1', 'only if CI is green', at(10), thread: r'$root'),
    );
    await arrive(
      message(room, r'$r2', 'it is now', at(11), sender: ben, thread: r'$root'),
    );
    room.notificationCount = 2;
    await settle();
    repository.debugRebuild();
    return room;
  }

  test('a reply in a thread lists the thread, with what was said', () async {
    await forumWithReply();

    final threads = repository.unreadThreads();
    expect(threads, hasLength(1));
    final thread = threads.single;
    expect(thread.chatId, repository.chatForRoom(forumId)!.id);
    expect(thread.chatTitle, 'Forum');
    expect(thread.rootEventId, r'$root');
    expect(thread.unreadCount, 2);
    expect(thread.latestReply?.eventId, r'$r2');
    expect(thread.latestReply?.body, 'it is now');
    expect(thread.root?.body, 'release on friday?');
    expect(thread.summary.title, 'release on friday?');
    expect(repository.chatForRoom(forumId)!.unreadCount, greaterThan(0));
  });

  test('reading the thread clears it and the chat with it', () async {
    final room = await forumWithReply();
    final chatId = repository.chatForRoom(forumId)!.id;

    await repository.markThreadRead(chatId, forumId, r'$root', eventId: r'$r2');
    repository.debugRebuild();

    expect(repository.unreadThreads(), isEmpty);
    // The server's count is still the old one until a sync; the chat must
    // not stay unread on the strength of it.
    expect(room.notificationCount, 2);
    expect(repository.chatForRoom(forumId)!.unreadCount, 0);
  });

  test('a thread read on another device leaves the list', () async {
    final room = await forumWithReply();

    readThreadElsewhere(room, r'$root', r'$r2');
    repository.debugRebuild();

    expect(repository.unreadThreads(), isEmpty);
    expect(repository.chatForRoom(forumId)!.unreadCount, 0);
  });

  test('a reply after the thread was read brings it back', () async {
    final room = await forumWithReply();
    readThreadElsewhere(room, r'$root', r'$r2');
    await arrive(
      message(room, r'$r3', 'shipping it', at(12), thread: r'$root'),
    );
    repository.debugRebuild();

    expect(repository.unreadThreads().single.unreadCount, 1);
    expect(repository.unreadThreads().single.latestReply?.eventId, r'$r3');
  });

  test('opening the room leaves its threads unread', () async {
    await forumWithReply();
    final chatId = repository.chatForRoom(forumId)!.id;

    await repository.markMainTimelineRead(chatId);
    repository.debugRebuild();

    expect(repository.unreadThreads().single.unreadCount, 2);
  });

  test('an arrival in an open chat reads it, unless it was marked unread by '
      'hand', () async {
    final room = group(forumId);
    await start();
    await arrive(message(room, r'$a', 'hello', at(9)));
    readRoom(room, r'$a', at(9, 30));
    await arrive(message(room, r'$b', 'anyone?', at(10)));
    room.notificationCount = 1;
    repository.debugRebuild();
    final chatId = repository.chatForRoom(forumId)!.id;
    expect(repository.chatForRoom(forumId)!.unreadCount, 1);

    void flag({required bool unread}) =>
        room.roomAccountData['m.marked_unread'] = sdk.BasicEvent(
          type: 'm.marked_unread',
          content: {'unread': unread},
        );
    flag(unread: true);
    await repository.markMainTimelineRead(chatId, keepFlagged: true);
    // The flag is gone and the badge is not: no receipt was written under it.
    flag(unread: false);
    repository.debugRebuild();
    expect(repository.chatForRoom(forumId)!.unreadCount, 1);

    await repository.markMainTimelineRead(chatId, keepFlagged: true);
    repository.debugRebuild();
    expect(repository.chatForRoom(forumId)!.unreadCount, 0);
  });

  test('the read point is the receipt, then what this session read', () async {
    final room = group(forumId);
    await start();
    await arrive(message(room, r'$a', 'hello', at(9)));
    readRoom(room, r'$a', at(9, 30));
    await arrive(message(room, r'$b', 'anyone?', at(10)));
    repository.debugRebuild();
    final chatId = repository.chatForRoom(forumId)!.id;

    // When the message was sent, not when it was read.
    expect(repository.readPoints(chatId), [
      RoomRead(forumId, readTo: [(eventId: r'$a', at: at(9))]),
    ]);

    await repository.markRead(chatId);
    expect(
      repository.readPoints(chatId).single.readTo,
      contains((eventId: r'$b', at: at(10))),
    );
  });

  test('marking unread from a message is remembered, for the line', () async {
    final room = group(forumId);
    await start();
    await arrive(message(room, r'$a', 'hello', at(9)));
    await arrive(message(room, r'$b', 'anyone?', at(10)));
    readRoom(room, r'$b', at(10, 30));
    repository.debugRebuild();
    final chatId = repository.chatForRoom(forumId)!.id;

    await repository.markUnreadFrom(chatId, forumId, r'$b', before: r'$a');
    expect(repository.readPoints(chatId).single.unreadFrom, (
      eventId: r'$b',
      at: at(10),
    ));

    // After a restart too, and for a message nothing here remembers.
    await repository.markUnreadFrom(chatId, forumId, r'$old');
    await repository.dispose();
    await start();
    expect(repository.readPoints(chatId).single.unreadFrom, (
      eventId: r'$old',
      at: null,
    ));

    // Marked again, as a whole: no message of its own any more.
    await repository.markUnread(chatId);
    expect(room.markedUnread, isTrue);
    expect(repository.readPoints(chatId).single.unreadFrom, isNull);
  });

  test(
    'marking unread offline is in the database for the next start',
    () async {
      final room = group(forumId);
      await client.database.storeRoomUpdate(
        forumId,
        sdk.JoinedRoomUpdate(),
        null,
        client,
      );
      await start();
      await arrive(message(room, r'$a', 'hello', at(9)));
      repository.debugRebuild();
      final chatId = repository.chatForRoom(forumId)!.id;
      // This client has no server to reach, so the request fails.
      await repository.markUnreadFrom(chatId, forumId, r'$a');

      final stored = await client.database.getSingleRoom(client, forumId);
      expect(markedUnreadFrom(stored!), r'$a');

      await repository.markUnread(chatId);
      final whole = await client.database.getSingleRoom(client, forumId);
      expect(whole!.markedUnread, isTrue);
      expect(markedUnreadFrom(whole), isNull);
    },
  );

  test('a chat marked unread as a whole goes by the receipt', () async {
    final room = group(forumId);
    await start();
    await arrive(message(room, r'$a', 'hello', at(9)));
    await arrive(message(room, r'$b', 'anyone?', at(10)));
    readRoom(room, r'$b', at(10, 30));
    // Left behind by a client that only sends receipts.
    room.roomAccountData['m.fully_read'] = sdk.BasicEvent(
      type: 'm.fully_read',
      content: {'event_id': r'$a'},
    );
    repository.debugRebuild();
    final chatId = repository.chatForRoom(forumId)!.id;
    await repository.markUnread(chatId);

    expect(room.markedUnread, isTrue);
    expect(repository.readPoints(chatId), [
      RoomRead(forumId, readTo: [(eventId: r'$b', at: at(10))]),
    ]);
  });

  test('a room never read says how many messages wait in it', () async {
    final room = group(forumId);
    await start();
    await arrive(message(room, r'$a', 'hello', at(9)));
    await arrive(message(room, r'$b', 'anyone?', at(10)));
    room.notificationCount = 2;
    repository.debugRebuild();
    final chatId = repository.chatForRoom(forumId)!.id;
    expect(repository.readPoints(chatId), [
      const RoomRead(forumId, waiting: 2),
    ]);
  });

  test('a text message thread says how many messages wait in it', () async {
    final platform = FakeSmsChannel()
      ..threads = [smsThreadRow(id: '7', title: 'Anna', unreadCount: 3)];
    final gateway = SmsPlatform(channel: platform.channel);
    final sms = SmsChatRepository(
      gateway: gateway,
      parser: const PhoneNumberParser(defaultCountryCode: '44'),
    );
    addTearDown(platform.dispose);
    addTearDown(gateway.dispose);
    await sms.start();
    await start(sms: sms);

    final chatId = sms.chats.single.id;
    expect(repository.readPoints(chatId), [RoomRead(chatId, waiting: 3)]);
  });

  test('marking the whole chat read clears its threads too', () async {
    await forumWithReply();
    final chatId = repository.chatForRoom(forumId)!.id;

    await repository.markRead(chatId);
    repository.debugRebuild();

    expect(repository.unreadThreads(), isEmpty);
    expect(repository.chatForRoom(forumId)!.unreadCount, 0);
  });

  test('threads are newest first across chats', () async {
    final other = group('!other:example.org', name: 'Other');
    await forumWithReply();
    await arrive(message(other, r'$o-root', 'lunch?', at(9)));
    readRoom(other, r'$o-root', at(9, 30));
    await arrive(message(other, r'$o1', 'yes', at(13), thread: r'$o-root'));
    repository.debugRebuild();

    expect(repository.unreadThreads().map((t) => t.chatTitle), [
      'Other',
      'Forum',
    ]);
  });

  test('an archived chat\'s threads are listed too', () async {
    final room = await forumWithReply();
    room.membership = sdk.Membership.leave;
    repository.debugRebuild();

    expect(repository.chatForRoom(forumId)!.archived, isTrue);
    expect(repository.unreadThreads().single.rootEventId, r'$root');
  });

  test('says whether a new reply mentions the user', () async {
    final room = await forumWithReply();
    expect(repository.unreadThreads().single.mentioned, isFalse);

    await arrive(
      message(room, r'$r3', '$me can you look?', at(12), thread: r'$root'),
    );
    repository.debugRebuild();
    expect(repository.unreadThreads().single.mentioned, isTrue);

    // A mention already read is not a new one.
    readThreadElsewhere(room, r'$root', r'$r3');
    await arrive(message(room, r'$r4', 'done', at(13), thread: r'$root'));
    repository.debugRebuild();
    expect(repository.unreadThreads().single.mentioned, isFalse);
  });

  test('says whether the room is unread besides its threads', () async {
    final room = await forumWithReply();
    expect(repository.unreadThreads().single.mainUnread, isFalse);

    await arrive(message(room, r'$main', 'hello all', at(12)));
    repository.debugRebuild();
    expect(repository.unreadThreads().single.mainUnread, isTrue);
  });

  test('a push rule from another device mutes the chat, and back', () async {
    await forumWithReply();
    void pushRules({
      List<String> room = const [],
      List<String> all = const [],
    }) {
      Map<String, Object?> rule(String id) => {
        'rule_id': id,
        'default': false,
        'enabled': true,
        'actions': <Object?>[],
      };
      client.accountData['m.push_rules'] = sdk.BasicEvent(
        type: 'm.push_rules',
        content: {
          'global': {
            'override': [for (final id in all) rule(id)],
            'room': [for (final id in room) rule(id)],
            'content': <Object?>[],
            'sender': <Object?>[],
            'underride': <Object?>[],
          },
        },
      );
      repository.debugRebuild();
    }

    bool counted() => threadNotifies(
      repository.unreadThreads().single,
      repository.chatForRoom(forumId)!,
      policy: NotificationPolicy(),
      now: at(12),
    );

    expect(counted(), isTrue);
    // As every client writes a mute, and as a bridge mirrors one.
    pushRules(all: [forumId]);
    expect(counted(), isFalse);
    pushRules(room: [forumId]);
    expect(counted(), isFalse);
    // Still in the chat, as unread as before.
    expect(repository.unreadThreads().single.unreadCount, 2);
    pushRules();
    expect(counted(), isTrue);
  });

  test('my own replies are never unread', () async {
    final room = group(forumId);
    await start();
    await arrive(message(room, r'$root', 'topic', at(9)));
    readRoom(room, r'$root', at(9, 30));
    await arrive(
      message(room, r'$mine', 'answer', at(10), sender: me, thread: r'$root'),
    );
    repository.debugRebuild();

    expect(repository.unreadThreads(), isEmpty);
    expect(repository.chatForRoom(forumId)!.unreadCount, 0);
  });
}

/// Lets the stream listeners and the database reads they start finish.
Future<void> settle() async {
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}
