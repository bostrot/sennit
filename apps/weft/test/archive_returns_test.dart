import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/data/archive_returns.dart';
import 'package:weft/data/matrix_chat_repository.dart';
import 'package:weft/data/sms_chat_repository.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_notify/weft_notify.dart';
import 'package:weft_store/weft_store.dart';

/// The archive, as the Matrix repository keeps it: a tag on the account, and
/// a chat that comes back to the inbox when somebody writes in it.
class _OfflineSession extends WeftMatrixSession {
  _OfflineSession(this._client);

  final sdk.Client _client;

  @override
  sdk.Client get client => _client;

  @override
  bool get isInitialized => true;
}

/// A client whose tag writes land on [server] instead of a homeserver.
class _Client extends sdk.Client {
  _Client(super.clientName, {required super.database, required this.server});

  final _Server server;

  @override
  String? get userID => me;

  @override
  Future<void> setRoomTag(
    String userId,
    String roomId,
    String tag,
    sdk.Tag body,
  ) async {
    server.writes.add('set $roomId');
    server.tags[roomId] = body.toJson();
    if (server.echo) server.syncTags(this, roomId);
  }

  @override
  Future<void> deleteRoomTag(String userId, String roomId, String tag) async {
    server.writes.add('delete $roomId');
    if (server.refuse) throw Exception('offline');
    server.tags.remove(roomId);
    if (server.echo) server.syncTags(this, roomId);
  }
}

/// The account's tags, shared by every device in a test.
class _Server {
  final tags = <String, Map<String, Object?>>{};
  final writes = <String>[];

  /// Whether a write is back in the client's own state at once.
  bool echo = true;
  bool refuse = false;

  void syncTags(sdk.Client client, String roomId) {
    client.getRoomById(roomId)!.roomAccountData['m.tag'] = sdk.BasicEvent(
      type: 'm.tag',
      content: {
        'tags': {sdk.TagType.lowPriority: ?tags[roomId]},
      },
    );
  }
}

/// The phone's SMS threads, as the merged inbox reads them.
class _Sms extends Fake implements SmsChatRepository {
  final _updates = StreamController<void>.broadcast();

  @override
  List<Chat> chats = const [];

  @override
  List<NetworkHandle> handles = const [];

  @override
  SmsMessageIndexer? indexer;

  @override
  Stream<void> get updates => _updates.stream;

  @override
  Future<void> start() async {}

  void changed() => _updates.add(null);
}

const me = '@me:example.org';
const anna = '@anna:example.org';
const ben = '@ben:example.org';
const roomId = '!club:example.org';

DateTime at(int hour, [int minute = 0]) => DateTime(2026, 12, 10, hour, minute);

Future<void> settle() async {
  for (var i = 0; i < 6; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

/// One signed-in device: its own client, database and settings.
class _Device {
  _Device(this.client, this._db) : settings = SettingsStore(_db);

  static int _count = 0;

  static Future<_Device> create(_Server server) async {
    final name = 'archive-${DateTime.now().microsecondsSinceEpoch}-${_count++}';
    final dir = Directory.systemTemp.createTempSync('archive');
    addTearDown(() => dir.deleteSync(recursive: true));
    final client = _Client(
      name,
      server: server,
      database: await sdk.MatrixSdkDatabase.init(
        name,
        database: await openWeftSqfliteDatabase('${dir.path}/sdk.sqlite'),
      ),
    );
    final device = _Device(client, WeftDatabase.openAt(':memory:'));
    addTearDown(device.close);
    return device;
  }

  final _Client client;
  final WeftDatabase _db;
  final SettingsStore settings;
  MatrixChatRepository? _repository;

  MatrixChatRepository get repository => _repository!;

  sdk.Room room(String id, {List<String> people = const [anna, ben]}) {
    final room = sdk.Room(
      id: id,
      client: client,
      summary: sdk.RoomSummary.fromJson({
        'm.joined_member_count': people.length + 1,
        'm.invited_member_count': 0,
        if (people.length == 1) 'm.heroes': people,
      }),
    );
    for (final user in [me, ...people]) {
      room.setState(
        sdk.Event(
          type: sdk.EventTypes.RoomMember,
          stateKey: user,
          content: {
            'membership': 'join',
            'displayname': user == me ? 'Mika Sommer' : user.substring(1, 4),
          },
          eventId: '\$member_${id}_$user',
          senderId: user,
          originServerTs: at(7),
          room: room,
        ),
      );
    }
    client.rooms.add(room);
    return room;
  }

  /// The app opens: a repository over what this device has stored, and the
  /// first sync.
  Future<void> open({_Sms? sms}) async {
    _repository = MatrixChatRepository(
      _OfflineSession(client),
      settings: settings,
      sms: sms,
    );
    await settle();
    await sync();
  }

  Future<void> closeApp() async {
    await _repository?.dispose();
    _repository = null;
  }

  Future<void> close() async {
    await closeApp();
    _db.dispose();
  }

  /// [event] comes down with a sync. Not announced while the app is closed:
  /// then it is only in the database, as the next start finds it.
  Future<void> store(sdk.Event event) async {
    await client.database.storeEventUpdate(
      event.room.id,
      event,
      sdk.EventUpdateType.timeline,
      client,
    );
    event.room.lastEvent = event;
    if (_repository != null) client.onTimelineEvent.add(event);
  }

  /// A sync has been applied in full.
  Future<void> sync() async {
    client.onSync.add(sdk.SyncUpdate(nextBatch: 'n'));
    await settle();
    repository.debugRebuild();
  }

  Future<void> arrive(sdk.Event event) async {
    await store(event);
    await sync();
  }

  bool get archived => repository.chatForRoom(roomId)!.archived;
}

sdk.Event message(
  sdk.Room room,
  String id,
  DateTime ts, {
  String sender = anna,
  String body = 'hello',
  String type = sdk.EventTypes.Message,
  Map<String, Object?>? content,
  String? stateKey,
}) => sdk.Event(
  type: type,
  content: content ?? {'msgtype': 'm.text', 'body': body},
  eventId: id,
  senderId: sender,
  originServerTs: ts,
  stateKey: stateKey,
  room: room,
);

void readUpTo(sdk.Room room, String eventId, DateTime when) {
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
    byThread: const {},
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Server server;
  late _Device phone;
  late sdk.Room room;

  setUp(() async {
    server = _Server();
    phone = await _Device.create(server);
    room = phone.room(roomId);
  });

  Future<void> archiveOn(_Device device) => device.repository.setArchived(
    device.repository.chatForRoom(roomId)!.id,
    archived: true,
  );

  /// A chat with one unread message, archived.
  Future<void> archivedChat() async {
    await phone.open();
    await phone.arrive(message(room, r'$old', at(9)));
    await archiveOn(phone);
    await phone.sync();
  }

  void policy(NotificationPolicy policy) =>
      phone.settings.setJson(WeftSettings.notifyPolicy, policy.toJson());

  test(
    'archiving puts the chat in the archive, before the sync says so',
    () async {
      await phone.open();
      server.echo = false;
      await phone.arrive(message(room, r'$old', at(9)));
      await archiveOn(phone);

      expect(phone.archived, isTrue);
      expect(server.writes, ['set $roomId']);
    },
  );

  test('a chat with unread messages stays where it was just put', () async {
    await archivedChat();
    await phone.sync();
    await phone.sync();

    expect(phone.archived, isTrue);
    expect(server.writes, ['set $roomId']);
  });

  test('a new message from someone else brings the chat back, once', () async {
    await archivedChat();
    await phone.arrive(message(room, r'$new', at(10)));

    expect(phone.archived, isFalse);
    await phone.sync();
    await phone.arrive(message(room, r'$newer', at(11)));
    expect(server.writes, ['set $roomId', 'delete $roomId']);
  });

  group('does not come back for', () {
    final quiet = <String, sdk.Event Function(sdk.Room)>{
      'my own message from another device': (r) =>
          message(r, r'$x', at(10), sender: me),
      'a reaction': (r) => message(
        r,
        r'$x',
        at(10),
        type: sdk.EventTypes.Reaction,
        content: {
          'm.relates_to': {
            'rel_type': 'm.annotation',
            'event_id': r'$old',
            'key': '👍',
          },
        },
      ),
      'an edit': (r) => message(
        r,
        r'$x',
        at(10),
        content: {
          'msgtype': 'm.text',
          'body': '* hello',
          'm.new_content': {'msgtype': 'm.text', 'body': 'hello'},
          'm.relates_to': {'rel_type': 'm.replace', 'event_id': r'$old'},
        },
      ),
      'a membership change': (r) => message(
        r,
        r'$x',
        at(10),
        type: sdk.EventTypes.RoomMember,
        stateKey: ben,
        content: {'membership': 'leave'},
      ),
      'a bridge notice': (r) => message(
        r,
        r'$x',
        at(10),
        sender: '@whatsappbot:example.org',
        content: {'msgtype': 'm.notice', 'body': 'CONNECTED'},
      ),
      'a line of the network about the chat': (r) => message(
        r,
        r'$x',
        at(10),
        content: {
          'msgtype': 'm.notice',
          'body': 'Your security code with Anna changed.',
        },
      ),
      'an old message loaded later': (r) => message(r, r'$x', at(8)),
    };
    for (final MapEntry(key: what, value: event) in quiet.entries) {
      test(what, () async {
        await archivedChat();
        await phone.arrive(event(room));
        await phone.sync();

        expect(phone.archived, isTrue);
        expect(server.writes, ['set $roomId']);
      });
    }

    test('a read receipt', () async {
      await archivedChat();
      readUpTo(room, r'$old', at(12));
      await phone.sync();

      expect(phone.archived, isTrue);
    });

    test('a message already read elsewhere', () async {
      await archivedChat();
      await phone.store(message(room, r'$new', at(10)));
      readUpTo(room, r'$new', at(10, 1));
      await phone.sync();

      expect(phone.archived, isTrue);
    });
  });

  test('a message under a later reaction or notice still counts', () async {
    await archivedChat();
    await phone.store(message(room, r'$new', at(10)));
    await phone.arrive(
      message(
        room,
        r'$n',
        at(11),
        sender: '@whatsappbot:example.org',
        content: {'msgtype': 'm.notice', 'body': 'CONNECTED'},
      ),
    );

    expect(phone.archived, isFalse);
  });

  group('muted', () {
    test('a chat muted in Sennit stays, also once it is unmuted', () async {
      await archivedChat();
      policy(NotificationPolicy().muteChat(roomId));
      await phone.arrive(message(room, r'$new', at(10)));
      expect(phone.archived, isTrue);

      // Only what comes after the mute is news.
      policy(NotificationPolicy());
      await phone.sync();
      expect(phone.archived, isTrue);
      await phone.arrive(message(room, r'$newer', at(11)));
      expect(phone.archived, isFalse);
    });

    test('a chat on a muted network stays', () async {
      await archivedChat();
      policy(NotificationPolicy(mutedNetworks: {ChatNetwork.matrix}));
      await phone.arrive(message(room, r'$new', at(10)));

      expect(phone.archived, isTrue);
    });

    test('a chat whose label is off duty stays', () async {
      await archivedChat();
      phone.settings
        ..setJson(WeftSettings.chatLabels, {
          'chats': {
            roomId: ['Work'],
          },
        })
        // No day at all: off duty whenever this runs.
        ..setJson(
          WeftSettings.labelSchedules,
          LabelSchedules.schedulesToJson({
            'Work': LabelSchedule(days: const {}),
          }),
        );
      await phone.arrive(message(room, r'$new', at(10)));

      expect(phone.archived, isTrue);
    });

    test('a chat muted on the server stays', () async {
      await archivedChat();
      phone.client.accountData['m.push_rules'] = sdk.BasicEvent(
        type: 'm.push_rules',
        content: {
          'global': {
            'override': [
              {
                'rule_id': roomId,
                'default': false,
                'enabled': true,
                'actions': <Object?>[],
              },
            ],
          },
        },
      );
      await phone.arrive(message(room, r'$new', at(10)));

      expect(phone.repository.chatForRoom(roomId)!.muted, isTrue);
      expect(phone.archived, isTrue);
    });
  });

  group('on mentions only', () {
    test('an ordinary message leaves it, a mention brings it back', () async {
      await archivedChat();
      policy(NotificationPolicy(mentionsOnly: true));
      await phone.arrive(message(room, r'$new', at(10)));
      expect(phone.archived, isTrue);

      await phone.arrive(
        message(room, r'$ping', at(11), body: 'Mika Sommer, are you in?'),
      );
      expect(phone.archived, isFalse);
    });

    test('a mention under later messages is found', () async {
      await archivedChat();
      policy(NotificationPolicy(mentionsOnly: true));
      await phone.store(
        message(room, r'$ping', at(10), body: 'Mika Sommer, are you in?'),
      );
      await phone.arrive(message(room, r'$new', at(11)));

      expect(phone.archived, isFalse);
    });

    test('the chat alone can be set to mentions', () async {
      await archivedChat();
      policy(
        NotificationPolicy(
          chats: {roomId: const ChatNotificationOverride(mentionsOnly: true)},
        ),
      );
      await phone.arrive(message(room, r'$new', at(10)));

      expect(phone.archived, isTrue);
    });
  });

  test(
    '"Keep chats archived" keeps it, and turning it off is not news',
    () async {
      await archivedChat();
      phone.settings.setBool(WeftSettings.keepArchived, value: true);
      await phone.arrive(message(room, r'$new', at(10)));
      expect(phone.archived, isTrue);

      phone.settings.setBool(WeftSettings.keepArchived, value: false);
      await phone.sync();
      expect(phone.archived, isTrue);
      await phone.arrive(message(room, r'$newer', at(11)));
      expect(phone.archived, isFalse);
    },
  );

  test('a message that came while the app was closed brings it back', () async {
    await archivedChat();
    await phone.closeApp();
    await phone.store(message(room, r'$new', at(10)));
    await phone.open();

    expect(phone.archived, isFalse);
  });

  group('archived by another app or the network', () {
    test(
      'stays with what it holds, and comes back on the next message',
      () async {
        await phone.open();
        await phone.arrive(message(room, r'$old', at(9)));
        server.tags[roomId] = {};
        server.syncTags(phone.client, roomId);
        await phone.sync();
        expect(phone.archived, isTrue);
        expect(server.writes, isEmpty);

        await phone.closeApp();
        await phone.store(message(room, r'$new', at(10)));
        await phone.open();
        expect(phone.archived, isFalse);
        expect(server.writes, ['delete $roomId']);
      },
    );

    test('archiving again after it came back starts afresh', () async {
      await archivedChat();
      await phone.arrive(message(room, r'$new', at(10)));
      server.tags[roomId] = {};
      server.syncTags(phone.client, roomId);
      await phone.sync();
      await phone.sync();

      expect(phone.archived, isTrue);
    });
  });

  group('two devices', () {
    late _Device laptop;
    late sdk.Room laptopRoom;

    setUp(() async {
      laptop = await _Device.create(server);
      laptopRoom = laptop.room(roomId);
    });

    test('agree on when it was archived, and neither puts it back', () async {
      await archivedChat();
      // The laptop was off: it learns of the archive and the new message in
      // one sync, and the message before the archive is still unread there.
      await laptop.store(message(laptopRoom, r'$old', at(9)));
      server.syncTags(laptop.client, roomId);
      await laptop.open();
      expect(laptop.archived, isTrue);

      await laptop.arrive(message(laptopRoom, r'$new', at(10)));
      expect(laptop.archived, isFalse);
      server.syncTags(phone.client, roomId);
      await phone.arrive(message(room, r'$new', at(10)));
      expect(phone.archived, isFalse);
      await laptop.sync();
      await phone.sync();

      expect(server.writes, ['set $roomId', 'delete $roomId']);
      expect(server.tags, isEmpty);
    });

    test('a device that was off does not undo a newer archive', () async {
      await archivedChat();
      server.syncTags(laptop.client, roomId);
      await laptop.open();
      await phone.arrive(message(room, r'$new', at(10)));
      await archiveOn(phone);

      await laptop.store(message(laptopRoom, r'$new', at(10)));
      server.syncTags(laptop.client, roomId);
      await laptop.sync();

      expect(laptop.archived, isTrue);
      expect(server.writes.last, 'set $roomId');
    });
  });

  test(
    'a refused write leaves it archived and is not repeated at once',
    () async {
      await archivedChat();
      server.refuse = true;
      await phone.arrive(message(room, r'$new', at(10)));
      await phone.sync();
      await phone.sync();

      expect(phone.archived, isTrue);
      expect(server.writes, ['set $roomId', 'delete $roomId']);
    },
  );

  test('a person on several networks comes back with any of them', () async {
    const wa = '@whatsapp_1:example.org';
    const signal = '@signal_1:example.org';
    const waRoom = '!wa:example.org';
    const signalRoom = '!signal:example.org';
    final waChat = phone.room(waRoom, people: [wa]);
    final signalChat = phone.room(signalRoom, people: [signal]);
    await phone.open();
    await phone.arrive(message(waChat, r'$w', at(9), sender: wa));
    await phone.arrive(message(signalChat, r'$s', at(8), sender: signal));
    await phone.repository.mergeHandles(wa, signal);
    final merged = phone.repository.chatForRoom(waRoom)!;
    expect(merged.sources, hasLength(2));

    await phone.repository.setArchived(merged.id, archived: true);
    await phone.sync();
    expect(phone.repository.chatForRoom(waRoom)!.archived, isTrue);

    await phone.arrive(message(signalChat, r'$s2', at(10), sender: signal));
    expect(phone.repository.chatForRoom(waRoom)!.archived, isFalse);
    expect(server.writes.where((w) => w.startsWith('delete')), hasLength(1));
  });

  test('a person comes back with a text message too', () async {
    const wa = '@whatsapp_1:example.org';
    const waRoom = '!wa:example.org';
    const thread = 'sms:thread:7';
    Chat text(String id, DateTime ts) => Chat(
      id: thread,
      title: 'Anna',
      sources: const [ChatSource(roomId: thread, network: ChatNetwork.sms)],
      unreadCount: 1,
      lastMessage: WeftMessage(
        eventId: id,
        roomId: thread,
        network: ChatNetwork.sms,
        senderId: 'sms:1',
        senderName: 'Anna',
        timestamp: ts,
        kind: MessageKind.text,
        isOwn: false,
        body: 'hello',
      ),
    );
    final sms = _Sms()
      ..handles = const [
        NetworkHandle(
          matrixUserId: 'sms:1',
          remoteId: '1',
          id: 'sms:1',
          network: ChatNetwork.sms,
          displayName: 'Anna',
          roomId: thread,
        ),
      ]
      ..chats = [text('s1', at(11))];
    final waChat = phone.room(waRoom, people: [wa]);
    await phone.open(sms: sms);
    await phone.arrive(message(waChat, r'$w', at(9), sender: wa));
    await phone.repository.mergeHandles(wa, 'sms:1');
    final merged = phone.repository.chatForRoom(waRoom)!;
    expect(merged.sources, hasLength(2));

    // The text already waiting is no reason to come straight back.
    await phone.repository.setArchived(merged.id, archived: true);
    await phone.sync();
    expect(phone.repository.chatForRoom(thread)!.archived, isTrue);

    sms
      ..chats = [text('s2', at(12))]
      ..changed();
    await settle();
    phone.repository.debugRebuild();
    expect(phone.repository.chatForRoom(thread)!.archived, isFalse);
  });

  group('the moment of archiving in the tag', () {
    test('survives the round trip to the millisecond', () {
      final when = DateTime.fromMillisecondsSinceEpoch(1797000123457);
      final order = archiveOrderFor(when);
      expect(order, inInclusiveRange(0, 1));
      expect(archivedAtFrom(order, now: when), when);
    });

    test('an order another app set is not a time', () {
      for (final order in [null, 0.0, 0.25, 0.5, 1.0]) {
        expect(archivedAtFrom(order, now: at(12)), isNull);
      }
    });
  });
}
