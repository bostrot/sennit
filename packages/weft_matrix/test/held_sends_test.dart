import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/encryption.dart';
import 'package:matrix/encryption/olm_manager.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft_matrix/weft_matrix.dart';

const _roomId = '!club:example.org';

class _Olm extends Fake implements OlmManager {
  @override
  int get maxNumberOfOneTimeKeys => 100;
}

class _Encryption extends Fake implements Encryption {
  @override
  OlmManager get olmManager => _Olm();

  @override
  bool get enabled => true;

  @override
  Future<Map<String, dynamic>> encryptGroupMessagePayload(
    String roomId,
    Map<String, dynamic> payload, {
    String type = 'm.room.message',
  }) async {
    // As the SDK does it: a relation alone stays as it is.
    if (payload.keys.every((key) => key == 'm.relates_to')) return payload;
    return {'algorithm': 'm.megolm.v1.aes-sha2', 'ciphertext': 'xxx'};
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

class _Wire extends sdk.Client {
  _Wire(sdk.DatabaseApi database)
    : super(
        'held',
        database: database,
        sendTimelineEventTimeout: const Duration(milliseconds: 1500),
      );

  bool ready = true;
  bool online = true;
  final sent = <String>[];

  /// What the server says of the room's encryption, and how often it was asked.
  Map<String, Object?> Function() onServer = _notEncrypted;
  int asked = 0;

  static Map<String, Object?> _notEncrypted() => throw _refusal('M_NOT_FOUND');

  @override
  Future<Map<String, Object?>> getRoomStateWithKey(
    String roomId,
    String eventType,
    String stateKey, {
    sdk.Format? format,
  }) async {
    asked++;
    expect(eventType, 'm.room.encryption');
    return onServer();
  }

  @override
  String? get userID => '@me:example.org';

  @override
  Encryption? get encryption => ready ? _Encryption() : null;

  @override
  Future<String> sendMessage(
    String roomId,
    String eventType,
    String txnId,
    Map<String, Object?> body,
  ) async {
    if (!online) throw const SocketException('offline');
    sent.add(eventType);
    return '\$sent${sent.length}';
  }

  @override
  Future<void> dispose({bool closeDatabase = true}) async => ready = false;
}

class _Client extends _Wire with HeldSends {
  _Client(super.database);

  Duration wait = const Duration(minutes: 5);

  @override
  Duration get roomSyncWait => wait;

  Duration plain = const Duration(minutes: 1);

  @override
  Duration get plainFor => plain;
}

sdk.MatrixException _refusal(String code) =>
    sdk.MatrixException.fromJson({'errcode': code, 'error': 'no'});

void _encrypt(sdk.Room room) => room.setState(
  sdk.Event(
    type: 'm.room.encryption',
    stateKey: '',
    content: {'algorithm': 'm.megolm.v1.aes-sha2'},
    eventId: r'$encryption',
    senderId: '@me:example.org',
    originServerTs: DateTime(2026),
    room: room,
  ),
);

void main() {
  late _Client client;
  late sdk.Room room;

  Future<sdk.Room> addRoom({required bool encrypted}) async {
    client = _Client(
      await sdk.MatrixSdkDatabase.init(
        'held',
        database: await openWeftSqfliteDatabase(inMemoryDatabasePath),
      ),
    );
    final room = sdk.Room(id: _roomId, client: client);
    if (encrypted) _encrypt(room);
    client.rooms.add(room);
    return room;
  }

  group('in an encrypted room', () {
    setUp(() async => room = await addRoom(encrypted: true));

    final sends = <String, Future<String?> Function(sdk.Room)>{
      'a message': (room) => room.sendTextEvent('hello'),
      'an edit': (room) => room.sendTextEvent('hello', editEventId: r'$old'),
      'a reaction': (room) => room.sendReaction(r'$old', '👍'),
      'a file': (room) => room.sendEvent({
        'msgtype': 'm.file',
        'body': 'a.txt',
        'file': {'url': 'mxc://example.org/a'},
      }),
      'a poll': (room) => room.sendEvent(
        pollStartContent(question: 'When?', options: ['Now', 'Later']),
        type: kPollStartUnstable,
      ),
    };
    for (final MapEntry(key: name, value: send) in sends.entries) {
      test('$name waits while encryption is missing', () async {
        client.ready = false;
        expect(await send(room), isNull);
        expect(client.sent, isEmpty);
        expect(holdsSends(room), isTrue);
      });

      test('$name is not taken once the client closes', () async {
        unawaited(client.dispose());
        client.ready = true;
        expect(await send(room), isNull);
        expect(client.sent, isEmpty);
        expect(isClosing(client), isTrue);
      });

      test('$name goes out when encryption is there', () async {
        expect(await send(room), isNotNull);
        expect(client.sent, [
          name == 'a reaction' ? 'm.reaction' : 'm.room.encrypted',
        ]);
      });
    }

    test('a message goes out by itself when encryption is ready', () async {
      client.ready = false;
      final sending = room.sendTextEvent('hello');
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(client.sent, isEmpty);
      client.ready = true;
      expect(await sending, isNotNull);
      expect(client.sent, ['m.room.encrypted']);
    });

    test('a call event waits while encryption is missing', () async {
      client.ready = false;
      await expectLater(
        MatrixCallEventSink.forClient(client).send(
          roomId: _roomId,
          type: 'm.call.hangup',
          content: {'call_id': 'c'},
        ),
        throwsA(isA<CallSignallingException>()),
      );
      expect(client.sent, isEmpty);
    });

    test('files are encrypted whatever the client can do', () {
      client.ready = false;
      expect(client.fileEncryptionEnabled, isTrue);
    });
  });

  test('a room not known here holds messages', () async {
    room = await addRoom(encrypted: false);
    client.rooms.clear();
    await expectLater(
      client.sendMessage(_roomId, 'm.room.message', 't', {'body': 'hello'}),
      throwsA(isA<EncryptionNotReadyException>()),
    );
    expect(client.sent, isEmpty);
  });

  test('a room without encryption is as before', () async {
    room = await addRoom(encrypted: false);
    client.ready = false;
    expect(await room.sendTextEvent('hello'), isNotNull);
    expect(await room.sendReaction(r'$old', '👍'), isNotNull);
    expect(client.sent, ['m.room.message', 'm.reaction']);
    expect(holdsSends(room), isFalse);
    expect(client.asked, 1);
  });

  group('a room that is not synced yet', () {
    setUp(() async {
      room = await addRoom(encrypted: false);
      client.onServer = () => {'algorithm': 'm.megolm.v1.aes-sha2'};
    });

    test('holds a message until its state is there', () async {
      final sending = room.sendTextEvent('hello');
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(client.sent, isEmpty);
      expect(holdsSends(room), isTrue);
      _encrypt(room);
      expect(await sending, isNotNull);
      expect(client.sent, ['m.room.encrypted']);
      expect(holdsSends(room), isFalse);
    });

    test('holds a message whatever the state says', () async {
      client.onServer = () => {};
      final sending = room.sendTextEvent('hello');
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(client.sent, isEmpty);
      await expectLater(
        encryptsFiles(room),
        throwsA(isA<EncryptionNotReadyException>()),
      );
      _encrypt(room);
      expect(await sending, isNotNull);
      expect(client.sent, ['m.room.encrypted']);
    });

    test('holds messages anew once it is joined', () async {
      client
        ..wait = const Duration(milliseconds: 100)
        ..onServer = () => throw _refusal('M_FORBIDDEN');
      Future<void> ask() => expectLater(
        encryptsFiles(room),
        throwsA(isA<EncryptionNotReadyException>()),
      );
      await ask();
      await Future<void>.delayed(const Duration(milliseconds: 150));
      await ask();
      expect(holdsSends(room), isFalse);
      client.onServer = () => {'algorithm': 'm.megolm.v1.aes-sha2'};
      await ask();
      expect(holdsSends(room), isTrue);
    });

    test('holds a message when its state comes with the answer', () async {
      client.onServer = () {
        _encrypt(room);
        throw _refusal('M_NOT_FOUND');
      };
      expect(await room.sendTextEvent('hello'), isNotNull);
      expect(client.sent, ['m.room.encrypted']);
    });

    test('holds a message in an invitation until it is joined', () async {
      room.membership = sdk.Membership.invite;
      client.onServer = () => throw _refusal('M_FORBIDDEN');
      final sending = room.sendTextEvent('hello');
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(client.sent, isEmpty);
      expect(await stillHoldsSends(room), isTrue);

      // Joined, and it is not encrypted.
      client.onServer = _Wire._notEncrypted;
      expect(await stillHoldsSends(room), isFalse);
      expect(await sending, isNotNull);
      expect(client.sent, ['m.room.message']);
    });

    test('does not hold messages for ever', () async {
      client.wait = Duration.zero;
      expect(await room.sendTextEvent('hello'), isNull);
      expect(client.sent, isEmpty);
      expect(holdsSends(room), isFalse);
    });

    test('takes nothing when the client closes meanwhile', () async {
      client.onServer = () {
        unawaited(client.dispose());
        throw _refusal('M_NOT_FOUND');
      };
      expect(await room.sendTextEvent('hello'), isNull);
      expect(client.sent, isEmpty);
    });
  });

  group('a room that was not encrypted is asked about again', () {
    setUp(() async {
      room = await addRoom(encrypted: false);
      expect(await room.sendTextEvent('hello'), isNotNull);
      expect(client.asked, 1);
      client.onServer = () => {'algorithm': 'm.megolm.v1.aes-sha2'};
    });

    test('when a message met no connection', () async {
      client.online = false;
      final sending = room.sendTextEvent('hello');
      await Future<void>.delayed(const Duration(milliseconds: 100));
      client.online = true;
      expect(await sending, isNull);
      expect(client.sent, ['m.room.message']);
    });

    test('when a sync met no connection', () async {
      client.onSyncStatus
        ..add(const sdk.SyncStatusUpdate(sdk.SyncStatus.error))
        ..add(const sdk.SyncStatusUpdate(sdk.SyncStatus.waitingForResponse));
      await pumpEventQueue();
      expect(await room.sendTextEvent('hello'), isNull);
      expect(client.sent, ['m.room.message']);
    });

    test('when there was no sync for a while', () async {
      client.plain = const Duration(milliseconds: 200);
      client.onSyncStatus.add(
        const sdk.SyncStatusUpdate(sdk.SyncStatus.finished),
      );
      await pumpEventQueue();
      expect(await room.sendTextEvent('hello'), isNotNull);
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(await room.sendTextEvent('hello'), isNull);
      expect(client.sent, ['m.room.message', 'm.room.message']);
    });
  });

  test('a message held back is only written down', () async {
    room = await addRoom(encrypted: false);
    holdBack(client, 'later');
    expect(await room.sendTextEvent('hello', txid: 'later'), isNull);
    expect(client.sent, isEmpty);
    expect(hasTaken(client, 'later'), isTrue);
    release(client, 'later');
    expect(await room.sendTextEvent('hello', txid: 'later'), isNotNull);
  });

  test("the session's own client holds messages", () async {
    final server = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(() => server.close(force: true));
    final sent = <String>[];
    server.listen((request) async {
      final path = request.uri.path;
      if (path.contains('/send/')) sent.add(path);
      if (path.endsWith('/sync')) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      if (path.contains('/state/m.room.encryption')) {
        request.response.statusCode = 404;
      }
      request.response.headers.contentType = ContentType.json;
      request.response.write(
        jsonEncode(
          path.contains('/send/') ? {'event_id': r'$sent'} : _answer(path),
        ),
      );
      await request.response.close();
    });
    final session = WeftMatrixSession(
      withEncryption: false,
      accountCheckTimeout: const Duration(milliseconds: 200),
      databaseOverride: () async => sdk.MatrixSdkDatabase.init(
        'session',
        database: await openWeftSqfliteDatabase(inMemoryDatabasePath),
      ),
    );
    addTearDown(session.dispose);
    await session.initialize();
    await session.checkHomeserver('http://127.0.0.1:${server.port}');
    await session.loginWithPassword(username: 'ada', password: 'invented');
    final client = session.client;
    expect(client.rooms, hasLength(2));

    await expectLater(
      client.sendMessage('!locked:hs.example', 'm.room.message', 't1', {
        'msgtype': 'm.text',
        'body': 'hello',
      }),
      throwsA(isA<EncryptionNotReadyException>()),
    );
    expect(sent, isEmpty);
    Future<String> open(String txid) => client.sendMessage(
      '!open:hs.example',
      'm.room.message',
      txid,
      {'msgtype': 'm.text', 'body': 'hello'},
    );
    await open('t2');
    expect(sent, hasLength(1));

    final closing = client.dispose();
    await expectLater(open('t3'), throwsA(isA<sdk.MatrixException>()));
    await closing;
    expect(sent, hasLength(1));
  });

  test(
    "the session's own client looks at the time after asking the server",
    () async {
      final server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => server.close(force: true));
      final sent = <String>[];
      var asked = 0;
      // The answer whether the room is encrypted, when it takes long.
      Completer<void>? answering;
      server.listen((request) async {
        final path = request.uri.path;
        if (path.contains('/send/')) sent.add(path.split('/').last);
        if (path.endsWith('/sync')) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        if (path.contains('/state/m.room.encryption')) {
          asked++;
          await answering?.future;
          request.response.statusCode = 404;
        }
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode(
            path.contains('/send/') ? {'event_id': r'$sent'} : _answer(path),
          ),
        );
        await request.response.close();
      });
      final session = WeftMatrixSession(
        withEncryption: false,
        accountCheckTimeout: const Duration(milliseconds: 200),
        databaseOverride: () async => sdk.MatrixSdkDatabase.init(
          'session',
          database: await openWeftSqfliteDatabase(inMemoryDatabasePath),
        ),
      );
      addTearDown(session.dispose);
      await session.initialize();
      await session.checkHomeserver('http://127.0.0.1:${server.port}');
      await session.loginWithPassword(username: 'ada', password: 'invented');
      final client = session.client;

      Future<String?> greet(String txid, Duration time) => sendUntil(
        client,
        txid,
        DateTime.now().add(time),
        () => client.sendMessage('!open:hs.example', 'm.room.message', txid, {
          'msgtype': 'm.text',
          'body': 'Happy birthday',
        }),
      );
      answering = Completer();
      const time = Duration(milliseconds: 500);
      final late = expectLater(
        greet('late', time),
        throwsA(isA<sdk.MatrixException>()),
      );
      // Still in time when it asks, and too late when it hears.
      while (asked == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      await Future<void>.delayed(time * 1.2);
      answering.complete();
      await late;
      expect(sent, isEmpty);
      expect(await greet('in-time', const Duration(minutes: 1)), isNotNull);
      expect(sent, ['in-time']);
    },
  );
}

Map<String, Object?> _answer(String path) {
  if (path.endsWith('/versions')) {
    return {
      'versions': ['v1.11'],
    };
  }
  if (path.endsWith('/login')) {
    return {
      'flows': [
        {'type': 'm.login.password'},
      ],
      'user_id': '@ada:hs.example',
      'access_token': 'token',
      'device_id': 'DEVICE',
    };
  }
  if (path.contains('/state/m.room.encryption')) {
    return {'errcode': 'M_NOT_FOUND', 'error': 'none'};
  }
  if (path.endsWith('/filter')) return {'filter_id': 'f'};
  if (path.endsWith('/sync')) {
    Map<String, Object?> room({required bool encrypted}) => {
      'state': {
        'events': [
          if (encrypted)
            {
              'type': 'm.room.encryption',
              'state_key': '',
              'content': {'algorithm': 'm.megolm.v1.aes-sha2'},
              'event_id': r'$encryption',
              'sender': '@ada:hs.example',
              'origin_server_ts': 1,
            },
        ],
      },
      'timeline': {'events': <Object?>[]},
    };
    return {
      'next_batch': 'b',
      'rooms': {
        'join': {
          '!locked:hs.example': room(encrypted: true),
          '!open:hs.example': room(encrypted: false),
        },
      },
    };
  }
  return {};
}
