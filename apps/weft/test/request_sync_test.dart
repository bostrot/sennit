/// Message requests answered on one device and seen on another.
///
/// Two real Matrix clients of one account, each with the app's own repository
/// and settings, against a homeserver that is a map: it takes what they write
/// and hands it to both the way `/sync` does.
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/app/stores.dart';
import 'package:weft/data/matrix_chat_repository.dart';
import 'package:weft/services/sync/accepted_requests.dart';
import 'package:weft/services/sync/store_sync_local.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_store/weft_store.dart';
import 'package:weft_sync/weft_sync.dart';

const _me = '@me:example.org';

/// One account on a homeserver.
class _Homeserver {
  final Map<String, Map<String, Object?>> accountData = {};

  /// What every device is yet to be told.
  final List<sdk.SyncUpdate> news = [];

  /// Everything that was asked of it, as `device METHOD path`.
  final List<String> log = [];
  int _events = 0;

  /// The rooms not joined yet. What is written about one is taken, and told
  /// to nobody, not with the join either: so does Synapse.
  final Set<String> _invitations = {};

  http.Client connect(_Device device) => MockClient((request) async {
    if (device.offline) throw http.ClientException('no connection');
    final path = Uri.decodeComponent(request.url.path);
    final write = request.method != 'GET';
    if (write) log.add('${device.name} ${request.method} $path');
    Object? answer = const <String, Object?>{};
    final body = request.body.isEmpty ? null : jsonDecode(request.body);
    if (RegExp(r'/rooms/([^/]+)/(\w+)').firstMatch(path) case final match?) {
      final room = match[1]!;
      switch (match[2]) {
        case 'join':
          if (device.refuseJoin) {
            return http.Response('{"errcode":"M_FORBIDDEN","error":""}', 403);
          }
          _tell({
            'join': {room: _joined(room)},
          });
          answer = {'room_id': room};
        case 'leave':
          _tell({
            'leave': {room: _member('leave')},
          });
        case 'account_data' when _invitations.contains(room):
          break;
        case 'account_data':
          _tell({
            'join': {
              room: {
                'account_data': {
                  'events': [
                    {'type': path.split('/').last, 'content': body},
                  ],
                },
              },
            },
          });
        case 'send':
          final id = '\$sent${_events++}';
          _tell({
            'join': {
              room: {
                'timeline': {
                  'events': [_message(id, _me, 'Hello!')],
                },
              },
            },
          });
          answer = {'event_id': id};
      }
    } else if (path.contains('/join/')) {
      if (device.refuseJoin) {
        return http.Response('{"errcode":"M_FORBIDDEN","error":""}', 403);
      }
      final room = path.split('/').last;
      _tell({
        'join': {room: _joined(room)},
      });
      answer = {'room_id': room};
    } else if (path.contains('/account_data/')) {
      final type = path.split('/').last;
      if (!write) {
        final held = accountData[type];
        return http.Response(
          jsonEncode(held ?? {'errcode': 'M_NOT_FOUND', 'error': ''}),
          held == null ? 404 : 200,
        );
      }
      accountData[type] = (body as Map).cast();
      news.add(
        sdk.SyncUpdate.fromJson({
          'next_batch': 'n',
          'account_data': {
            'events': [
              {'type': type, 'content': body},
            ],
          },
        }),
      );
    }
    return http.Response(
      jsonEncode(answer),
      200,
      headers: {'content-type': 'application/json'},
    );
  });

  void _tell(Map<String, Object?> rooms) =>
      news.add(sdk.SyncUpdate.fromJson({'next_batch': 'n', 'rooms': rooms}));

  Map<String, Object?> _joined(String room) {
    _invitations.remove(room);
    return _member('join');
  }

  Map<String, Object?> _member(String membership) => {
    'timeline': {
      'events': [
        {
          'type': 'm.room.member',
          'state_key': _me,
          'sender': _me,
          'event_id': '\$member${_events++}',
          'origin_server_ts': DateTime(2026, 5, 3).millisecondsSinceEpoch,
          'content': {'membership': membership},
        },
      ],
    },
  };

  Map<String, Object?> _message(String id, String sender, String body) => {
    'type': 'm.room.message',
    'sender': sender,
    'event_id': id,
    'origin_server_ts':
        DateTime(2026, 5, 3).millisecondsSinceEpoch + _events++ * 1000,
    'content': {'msgtype': 'm.text', 'body': body},
  };

  /// A stranger's message in a room their network's bridge has joined for the
  /// account, or as an invitation.
  Map<String, Object?> strangerRoom(String room, String peer) => {
    'join': {
      room: {
        'summary': {
          'm.joined_member_count': 2,
          'm.heroes': [peer],
        },
        'state': {
          'events': [
            {
              'type': 'm.room.member',
              'state_key': peer,
              'sender': peer,
              'event_id': '\$peer$room',
              'origin_server_ts': 1,
              'content': {'membership': 'join', 'displayname': 'Unknown'},
            },
          ],
        },
        'timeline': {
          'events': [_message('\$first$room', peer, 'Hello, who is this?')],
        },
      },
    },
  };

  void ask(String room, String peer) => _tell(strangerRoom(room, peer));

  void invite(String room, String peer) {
    _invitations.add(room);
    _tell({
      'invite': {
        room: {
          'invite_state': {
            'events': [
              {
                'type': 'm.room.member',
                'state_key': peer,
                'sender': peer,
                'content': {'membership': 'join', 'displayname': 'Unknown'},
              },
              {
                'type': 'm.room.member',
                'state_key': _me,
                'sender': peer,
                'content': {'membership': 'invite', 'is_direct': true},
              },
            ],
          },
        },
      },
    });
  }

  void write(String room, String peer, String body) => _tell({
    'join': {
      room: {
        'timeline': {
          'events': [_message('\$more${_events++}', peer, body)],
        },
      },
    },
  });
}

class _Client extends sdk.Client {
  _Client(super.clientName, {required super.database, super.httpClient});

  @override
  String? get userID => _me;
}

class _Session extends WeftMatrixSession {
  _Session(this._client);

  final sdk.Client _client;

  @override
  sdk.Client get client => _client;

  @override
  bool get isInitialized => true;
}

/// The sealed document of device sync, in the homeserver's account data.
class _Channel implements SyncChannel {
  _Channel(this.server);
  final _Homeserver server;

  @override
  Future<String?> backupSecret() async =>
      base64.encode(List<int>.generate(32, (i) => i));

  @override
  Map<String, Object?>? read(String type) => server.accountData[type];

  @override
  Future<Map<String, Object?>?> fetch(String type) async => read(type);

  @override
  Future<void> write(String type, Map<String, Object?> content) async =>
      server.accountData[type] = content;
}

class _Device {
  _Device(this.name, this.server);

  final String name;
  final _Homeserver server;
  final WeftStores stores = WeftStores.inMemory();
  bool offline = false;
  bool refuseJoin = false;
  int _heard = 0;
  int _runs = 0;
  late _Client client;
  late MatrixChatRepository repository;
  late DeviceSync deviceSync;

  /// Starts the app: a new process over the settings this device kept.
  /// [heard] is how much of the account the client's own store still has; from
  /// nothing it is told everything again, as after signing in anew.
  Future<void> start() async {
    final id = '$name-${identityHashCode(this)}-${_runs++}';
    client =
        _Client(
            id,
            database: await sdk.MatrixSdkDatabase.init(
              id,
              database: await openWeftSqfliteDatabase(inMemoryDatabasePath),
            ),
            httpClient: server.connect(this),
          )
          ..homeserver = Uri.parse('https://example.org')
          ..accessToken = 'token';
    repository = MatrixChatRepository(
      _Session(client),
      settings: stores.settings,
      store: stores.identity,
    );
    deviceSync = DeviceSync(
      channel: _Channel(server),
      local: StoreSyncLocal(
        stores,
        onSettingsChanged: () {},
        onMergesChanged: repository.reloadSyncedPreferences,
      ),
      deviceId: name,
    );
    _heard = 0;
    await hear();
  }

  /// A sync: everything the account has seen since the last one.
  Future<void> hear() async {
    if (offline) return;
    while (_heard < server.news.length) {
      await client.handleSync(server.news[_heard++]);
    }
    await pumpEventQueue();
    repository.debugRebuild();
  }

  Future<void> restart() async {
    await repository.dispose();
    await start();
  }

  Future<void> dispose() async {
    await repository.dispose();
    stores.dispose();
  }

  List<String> get requests => [
    for (final room in client.rooms)
      if (repository.chatForRoom(room.id)?.isPendingRequest ?? false) room.id,
  ];

  bool has(String room) => repository.chatForRoom(room) != null;

  Future<ChatRequestState?> answer(String room, ChatRequestAction action) =>
      repository.answerChatRequest(room, action);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const anna = '!anna:example.org';
  const annaPeer = '@whatsapp_4915100000001:example.org';
  const ben = '!ben:example.org';
  const benPeer = '@whatsapp_4915100000002:example.org';
  const invited = '!cleo:example.org';
  const cleo = '@cleo:example.net';

  late _Homeserver server;
  late _Device phone;
  late _Device desk;

  setUp(() async {
    server = _Homeserver()
      ..ask(anna, annaPeer)
      ..ask(ben, benPeer)
      ..invite(invited, cleo);
    phone = _Device('phone', server);
    desk = _Device('desk', server);
    await phone.start();
    await desk.start();
    expect(phone.requests, unorderedEquals([anna, ben, invited]));
    expect(desk.requests, unorderedEquals([anna, ben, invited]));
  });

  tearDown(() async {
    await phone.dispose();
    await desk.dispose();
  });

  Future<void> settle() async {
    for (var i = 0; i < 3; i++) {
      await phone.hear();
      await desk.hear();
    }
  }

  Iterable<String> by(_Device device, String what) =>
      server.log.where((l) => l.startsWith(device.name) && l.contains(what));

  test('accepted on the phone, a chat on both, also after a restart', () async {
    await phone.answer(anna, ChatRequestAction.accept);
    await settle();
    expect(phone.requests, unorderedEquals([ben, invited]));
    expect(desk.requests, unorderedEquals([ben, invited]));
    expect(desk.has(anna), isTrue);

    await desk.restart();
    expect(desk.requests, unorderedEquals([ben, invited]));
    // Only the phone did anything.
    expect(by(desk, anna), isEmpty);
    expect(by(phone, anna), hasLength(1));
  });

  test('an accepted invitation is no request again on the other', () async {
    final seen = <int>[];
    final sub = desk.repository.watchChats().listen(
      (chats) => seen.add(chats.where((c) => c.isPendingRequest).length),
    );
    await phone.answer(invited, ChatRequestAction.accept);
    while (desk._heard < server.news.length) {
      await desk.client.handleSync(server.news[desk._heard++]);
      desk.repository.debugRebuild();
    }
    await settle();
    await sub.cancel();
    expect(desk.requests, unorderedEquals([anna, ben]));
    expect(desk.has(invited), isTrue);
    // From three to two, and never back.
    expect(seen.last, 2);
    expect(seen.skipWhile((n) => n == 3).toSet(), {2});
    expect(by(desk, '/join'), isEmpty);
  });

  test('declined, deleted and blocked are gone on the other', () async {
    await phone.answer(anna, ChatRequestAction.decline);
    await phone.answer(invited, ChatRequestAction.block);
    await desk.repository.deleteChat(ben);
    await settle();
    for (final device in [phone, desk]) {
      expect(device.requests, isEmpty, reason: device.name);
      expect(
        [anna, ben, invited].where(device.has),
        isEmpty,
        reason: device.name,
      );
      expect(device.repository.blocked.map((p) => p.userId), [cleo]);
    }
    // Each once, where it was tapped.
    expect(server.log.where((l) => l.endsWith('/leave')), hasLength(3));
    expect(by(desk, '/leave'), hasLength(1));
    // They could ask again.
    server.ask(anna, annaPeer);
    await settle();
    expect(phone.requests, [anna]);
    expect(desk.requests, [anna]);
  });

  test('blocking on both at once blocks both', () async {
    await phone.answer(anna, ChatRequestAction.block);
    await desk.answer(ben, ChatRequestAction.block);
    await settle();
    for (final device in [phone, desk]) {
      expect(
        ignoredUsersOf(device.client.accountData[kIgnoredUsersType]?.content),
        {annaPeer, benPeer},
      );
    }
  });

  test('unblocking leaves whom the other just blocked', () async {
    await phone.answer(anna, ChatRequestAction.block);
    await settle();
    await phone.answer(ben, ChatRequestAction.block);
    await desk.repository.unblock(annaPeer);
    await settle();
    for (final device in [phone, desk]) {
      expect(device.repository.blocked.map((p) => p.userId), [benPeer]);
    }
  });

  test('an answer by writing back stays one when they write again', () async {
    await phone.repository.send(anna, 'Hello!');
    await settle();
    expect(desk.requests, unorderedEquals([ben, invited]));
    server.write(anna, annaPeer, 'Great, and when?');
    await settle();
    await desk.restart();
    await phone.restart();
    expect(desk.requests, unorderedEquals([ben, invited]));
    expect(phone.requests, unorderedEquals([ben, invited]));
  });

  test('accepted without a connection, told once there is one', () async {
    phone.offline = true;
    await phone.answer(anna, ChatRequestAction.accept);
    expect(phone.requests, isNot(contains(anna)));
    await phone.restart();
    phone.offline = false;
    await phone.restart();
    await settle();
    // Any sync brings it along.
    server.write(ben, benPeer, 'Are you there?');
    await settle();
    expect(phone.requests, isNot(contains(anna)));
    expect(desk.requests, unorderedEquals([ben, invited]));
    expect(by(phone, anna), hasLength(1));
  });

  test('what could not be done is still a request, on both', () async {
    phone.offline = true;
    await expectLater(
      phone.answer(anna, ChatRequestAction.decline),
      throwsA(anything),
    );
    expect(phone.requests, contains(anna));
    phone
      ..offline = false
      ..refuseJoin = true;
    await expectLater(
      phone.answer(invited, ChatRequestAction.accept),
      throwsA(anything),
    );
    await settle();
    expect(phone.requests, unorderedEquals([anna, ben, invited]));
    expect(desk.requests, unorderedEquals([anna, ben, invited]));
  });

  test('accepted here and deleted there at once, it is gone', () async {
    await phone.answer(anna, ChatRequestAction.accept);
    await desk.repository.deleteChat(anna);
    await settle();
    expect(phone.has(anna), isFalse);
    expect(desk.has(anna), isFalse);
  });

  group('the synced list', () {
    Set<String> stored(_Device device) => readAcceptedRequests(
      device.stores.settings.getString(WeftSettings.acceptedRequests) ?? '',
    );

    test('of two devices that never met is put together', () async {
      // Without the account data of a room, as a homeserver may refuse it.
      phone.offline = desk.offline = true;
      await phone.answer(anna, ChatRequestAction.accept);
      await desk.answer(ben, ChatRequestAction.accept);
      for (var i = 0; i < 3; i++) {
        expect(await phone.deviceSync.run(), SyncOutcome.synced);
        expect(await desk.deviceSync.run(), SyncOutcome.synced);
      }
      expect(stored(phone), {anna, ben});
      expect(stored(desk), {anna, ben});
      expect(phone.requests, [invited]);
      expect(desk.requests, [invited]);

      // And then rests.
      final before = jsonEncode(server.accountData);
      await phone.deviceSync.run();
      await desk.deviceSync.run();
      expect(jsonEncode(server.accountData), before);
    });

    test('drops rooms long left, without a quarrel about them', () async {
      await phone.answer(anna, ChatRequestAction.accept);
      await phone.deviceSync.run();
      await desk.deviceSync.run();
      await settle();
      await phone.repository.deleteChat(anna);
      await settle();
      await phone.answer(ben, ChatRequestAction.accept);
      expect(stored(phone), {ben});
      for (var i = 0; i < 3; i++) {
        await phone.deviceSync.run();
        await desk.deviceSync.run();
      }
      final before = jsonEncode(server.accountData);
      await phone.deviceSync.run();
      await desk.deviceSync.run();
      expect(jsonEncode(server.accountData), before);
      expect(stored(desk), {ben});
    });
  });
}
