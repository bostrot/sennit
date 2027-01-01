import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/encryption.dart';
import 'package:matrix/encryption/olm_manager.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:path/path.dart' as p;
import 'package:weft/data/matrix_chat_repository.dart';
import 'package:weft/services/notifications/background_actions.dart';
import 'package:weft/services/notifications/client_lease.dart';
import 'package:weft/services/notifications/notification_actions.dart';
import 'package:weft/services/notifications/notification_channels.dart';
import 'package:weft/services/notifications/notification_presentation.dart';
import 'package:weft/services/notifications/notification_service.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_store/weft_store.dart';

/// Messages wait until their client can encrypt them, or for the next client.
const _roomId = '!club:example.org';

class _Olm extends Fake implements OlmManager {
  @override
  int get maxNumberOfOneTimeKeys => 100;
}

class _Encryption extends Fake implements Encryption {
  _Encryption(this.waits);

  final Completer<void>? waits;

  @override
  bool get enabled => true;

  @override
  OlmManager get olmManager => _Olm();

  @override
  Future<Map<String, dynamic>> encryptGroupMessagePayload(
    String roomId,
    Map<String, dynamic> payload, {
    String type = 'm.room.message',
  }) async {
    await waits?.future;
    return {
      'algorithm': 'm.megolm.v1.aes-sha2',
      'ciphertext': '$type ${payload['body']}',
    };
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

/// What reached the server, whichever client sent it.
class _Server {
  bool online = true;

  /// Holds the answer to a message back.
  Completer<void>? answering;
  final sent = <(String type, String txid, Object? text)>[];

  /// The id of every message request that arrived, the repeated ones too.
  final requests = <String>[];
}

class _Wire extends sdk.Client {
  _Wire(super.name, this.server, sdk.DatabaseApi database, this.ready)
    : super(
        database: database,
        sendTimelineEventTimeout: const Duration(milliseconds: 1500),
      );

  final _Server server;
  bool ready;
  int attempts = 0;

  @override
  String? get userID => '@me:example.org';

  @override
  Encryption? get encryption => ready ? _Encryption(encrypting) : null;

  /// Holds encryption up, as a key request without an answer does.
  Completer<void>? encrypting;

  @override
  Future<void> dispose({bool closeDatabase = true}) async {
    await super.dispose(closeDatabase: closeDatabase);
    ready = false;
  }

  /// What the server says of the room's encryption.
  Map<String, Object?> Function() onServer = notEncrypted;

  static Map<String, Object?> notEncrypted() =>
      throw sdk.MatrixException.fromJson({
        'errcode': 'M_NOT_FOUND',
        'error': 'none',
      });

  @override
  Future<Map<String, Object?>> getRoomStateWithKey(
    String roomId,
    String eventType,
    String stateKey, {
    sdk.Format? format,
  }) async => onServer();

  @override
  Future<String> sendMessage(
    String roomId,
    String eventType,
    String txnId,
    Map<String, Object?> body,
  ) async {
    attempts++;
    if (!server.online) throw const SocketException('offline');
    server.requests.add(txnId);
    // As a server does: one id is one message.
    if (server.sent.every((message) => message.$2 != txnId)) {
      server.sent.add((eventType, txnId, body['ciphertext'] ?? body['body']));
    }
    await server.answering?.future;
    return '\$sent${server.sent.length}';
  }
}

class _Client extends _Wire with HeldSends {
  _Client(super.name, super.server, super.database, super.ready);
}

class _Session extends WeftMatrixSession {
  _Session(this.client);

  @override
  final sdk.Client client;

  @override
  bool get isInitialized => true;
}

final _reply = NotificationActivation(
  payload: NotificationPayload(
    link: 'weft://chat/$_roomId',
    chatId: _roomId,
    roomId: _roomId,
    eventId: r'$asked',
    network: ChatNetwork.matrix,
  ),
  actionId: WeftNotificationActions.reply,
  input: 'on my way',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory folder;
  late _Server server;
  late SettingsStore settings;

  setUp(() {
    folder = Directory.systemTemp.createTempSync('held-reply');
    addTearDown(() => folder.deleteSync(recursive: true));
    server = _Server();
    final db = WeftDatabase.openAt(':memory:');
    addTearDown(db.dispose);
    settings = SettingsStore(db);
  });

  void setState(sdk.Room room, String type, Map<String, Object?> content) =>
      room.setState(
        sdk.Event(
          type: type,
          stateKey: '',
          content: content,
          eventId: '\$$type',
          senderId: '@me:example.org',
          originServerTs: DateTime(2026),
          room: room,
        ),
      );

  void encrypt(sdk.Room room) => setState(room, 'm.room.encryption', {
    'algorithm': 'm.megolm.v1.aes-sha2',
  });

  /// A client on the one database, with the chats over it.
  Future<(_Client, MatrixChatRepository)> open({
    bool ready = true,
    bool encrypted = true,
    String? protocol,
  }) async {
    final client = _Client(
      'held',
      server,
      await sdk.MatrixSdkDatabase.init(
        'held',
        database: await openWeftSqfliteDatabase(p.join(folder.path, 'a.db')),
      ),
      ready,
    );
    final room = sdk.Room(id: _roomId, client: client);
    if (encrypted) encrypt(room);
    if (protocol != null) {
      setState(room, 'm.bridge', {
        'protocol': {'id': protocol},
      });
    }
    client.rooms.add(room);
    final repository = MatrixChatRepository(
      _Session(client),
      settings: settings,
    );
    addTearDown(repository.dispose);
    addTearDown(client.dispose);
    expect(repository.chatForRoom(_roomId), isNotNull);
    return (client, repository);
  }

  NotificationActionHandler handler(
    MatrixChatRepository repository, {
    ActionHandOver? handOver,
    ReplyNotSentTeller? notSent,
  }) => NotificationActionHandler(
    repository: repository,
    muteChat: (_, {until}) {},
    dismiss: (_) async {},
    handOver: handOver,
    notSent: notSent,
  );

  void synced(sdk.Client client) => client.onSyncStatus.add(
    const sdk.SyncStatusUpdate(sdk.SyncStatus.finished),
  );

  Future<void> until(bool Function() done) async {
    for (var i = 0; i < 250 && !done(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(done(), isTrue);
  }

  test('a waiting message is sent by the next client, once', () async {
    server.online = false;
    final (background, chats) = await open();
    final lease = serveHeadlessClient(background.dispose);
    addTearDown(lease.close);
    final handled = handler(chats).handle(_reply);
    await until(() => background.attempts > 0);

    // The app opens, and the connection is back.
    expect(await releaseHeadlessClient(), isTrue);
    server.online = true;
    // Nobody has to type it again.
    expect(await handled, NotificationActionResult.replied);
    expect(server.sent, isEmpty);

    final (app, appChats) = await open();
    expect(appChats.sendFailures.values, [SendFailure.offline]);
    synced(app);
    await until(() => appChats.sendFailures.isEmpty);
    synced(app);
    await pumpEventQueue();
    expect(server.sent, hasLength(1));
    final (type, _, text) = server.sent.single;
    expect((type, text), ('m.room.encrypted', 'm.room.message on my way'));
  });

  test('a reply is passed on to the next client', () async {
    final (background, chats) = await open();
    final claim = claimAppClient();
    addTearDown(claim.close);
    await background.dispose();
    final handled = handler(
      chats,
      handOver: (activation) async =>
          expect(await forwardNotificationAction(activation), isNotNull),
    ).handle(_reply);

    // The app takes a moment to start.
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final (_, appChats) = await open();
    final serving = NotificationActionServer.serve(handler(appChats).handle);
    addTearDown(serving.close);
    expect(await handled, NotificationActionResult.handedOver);
    expect(server.sent, hasLength(1));
    expect(server.sent.single.$1, 'm.room.encrypted');
    expect(server.sent.single.$3, 'm.room.message on my way');
  });

  test('a closed client says what it did not take', () async {
    final (background, chats) = await open();
    await background.dispose();
    await expectLater(
      chats.send(_roomId, 'on my way'),
      throwsA(
        isA<ClientClosedException>().having(
          (e) => e.unsent,
          'unsent',
          'on my way',
        ),
      ),
    );
    expect(chats.sendFailures, isEmpty);
    expect(
      await handler(chats).handle(_reply),
      NotificationActionResult.failed,
    );
  });

  test('a message on its way when the client closes goes out once', () async {
    server.answering = Completer();
    final (background, chats) = await open();
    final handled = handler(chats).handle(_reply);
    await until(() => server.sent.isNotEmpty);
    await background.dispose();
    server.answering!.complete();
    server.answering = null;
    expect(await handled, NotificationActionResult.replied);

    final (app, appChats) = await open();
    synced(app);
    await until(() => appChats.sendFailures.isEmpty);
    expect(server.sent, hasLength(1));
  });

  test('a reply that is still being encrypted goes out once', () async {
    final (background, chats) = await open();
    background.encrypting = Completer();
    final passedOn = <NotificationActivation>[];
    final handled = handler(
      chats,
      handOver: (activation) async => passedOn.add(activation),
    ).handle(_reply);
    await until(() => chats.sendFailures.isNotEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    final closing = background.dispose();
    // Past the time the SDK tries for.
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    background.encrypting!.completeError(TimeoutException('no keys'));
    await closing;
    final result = await handled;

    final (app, appChats) = await open();
    for (final activation in passedOn) {
      await handler(appChats).handle(activation);
    }
    synced(app);
    await until(() => appChats.sendFailures.isEmpty);
    expect(server.sent, hasLength(1));
    expect(result, NotificationActionResult.replied);
    expect(passedOn, isEmpty);
  });

  test('a reply passed on that was written down goes out once', () async {
    server.online = false;
    final (background, chats) = await open();
    final handled = handler(chats).handle(_reply);
    await until(() => background.attempts > 0);
    final id = chats.sendFailures.keys.single;
    await background.dispose();
    await handled;
    server.online = true;

    final (app, appChats) = await open();
    final passedOn = decodeActivation(
      encodeActivation(
        NotificationActivation(
          payload: _reply.payload,
          actionId: _reply.actionId,
          input: _reply.input,
          sendId: id,
        ),
      ),
    )!;
    expect(
      await handler(appChats).handle(passedOn),
      NotificationActionResult.replied,
    );
    synced(app);
    await until(() => appChats.sendFailures.isEmpty);
    expect(server.sent.map((s) => s.$2), [id]);
  });

  for (final written in [true, false]) {
    test('a reply handed over ${written ? 'after' : 'before'} it was written '
        'down is requested once under its id', () async {
      server.online = false;
      final (background, chats) = await open();
      var id = 'handed-over';
      if (written) {
        final handled = handler(chats).handle(_reply);
        await until(() => background.attempts > 0);
        id = chats.sendFailures.keys.single;
        await background.dispose();
        await handled;
      } else {
        await background.dispose();
      }
      expect(server.requests, isEmpty);
      server.online = true;

      // Syncs arrive while the server has not answered yet.
      final answer = server.answering = Completer();
      final (app, appChats) = await open();
      synced(app);
      final handled = handler(appChats).handle(
        NotificationActivation(
          payload: _reply.payload,
          actionId: _reply.actionId,
          input: _reply.input,
          sendId: id,
        ),
      );
      await until(() => server.requests.isNotEmpty);
      synced(app);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      answer.complete();
      expect(await handled, NotificationActionResult.replied);
      await until(() => appChats.sendFailures.isEmpty);
      synced(app);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(server.requests, [id]);
      expect(server.sent.map((s) => s.$2), [id]);
    });
  }

  test('a long reply behind a waiting message is passed on', () async {
    server.online = false;
    final (background, chats) = await open(protocol: 'instagram');
    unawaited(chats.send(_roomId, 'before').catchError((_) {}));
    await until(() => background.attempts > 0);
    final first = 'a' * 900, second = 'b' * 900;
    final passedOn = <NotificationActivation>[];
    final handled =
        handler(
          chats,
          handOver: (activation) async => passedOn.add(activation),
        ).handle(
          NotificationActivation(
            payload: _reply.payload,
            actionId: _reply.actionId,
            input: '$first $second',
          ),
        );
    await until(() => chats.sendFailures.length == 2);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await background.dispose();
    server.online = true;
    expect(
      await handled.timeout(const Duration(seconds: 8)),
      NotificationActionResult.handedOver,
    );
    expect(passedOn.single.input, second);

    final (app, appChats) = await open(protocol: 'instagram');
    final sending = handler(appChats).handle(passedOn.single);
    synced(app);
    await sending;
    await until(() => appChats.sendFailures.isEmpty);
    expect(server.sent.map((s) => s.$3), [
      'm.room.message before',
      'm.room.message $first',
      'm.room.message $second',
    ]);
  });

  test('the rest stays behind a part that waits for long', () async {
    server.online = false;
    final (background, chats) = await open();
    final handled = handler(chats).handle(_reply);
    await until(() => background.attempts > 0);
    final id = chats.sendFailures.keys.single;
    await background.dispose();
    await handled;

    final (app, appChats) = await open();
    app.onSyncStatus.add(const sdk.SyncStatusUpdate(sdk.SyncStatus.error));
    appChats.orderWait = const Duration(milliseconds: 100);
    // The connection is back before a sync says so.
    server.online = true;
    await handler(appChats).handle(
      NotificationActivation(
        payload: _reply.payload,
        actionId: _reply.actionId,
        input: 'and hungry',
        after: id,
      ),
    );
    expect(server.sent, isEmpty);
    expect(appChats.sendFailures.values, [
      SendFailure.offline,
      SendFailure.offline,
    ]);
    synced(app);
    await until(() => appChats.sendFailures.isEmpty);
    expect(server.sent.map((s) => s.$3), [
      'm.room.message on my way',
      'm.room.message and hungry',
    ]);
  });

  test('says so when nobody takes over a reply', () async {
    final (client, chats) = await open();
    await client.dispose();
    final told = <NotificationActivation>[];
    expect(
      await handler(
        chats,
        notSent: (activation) async => told.add(activation),
      ).handle(_reply),
      NotificationActionResult.failed,
    );
    expect(told.single.input, 'on my way');
    expect(told.single.actionId, WeftNotificationActions.reply);
  });

  test('the rest of a long reply is passed on', () async {
    server.online = false;
    final (background, chats) = await open(protocol: 'instagram');
    final first = 'a' * 900, second = 'b' * 900;
    final passedOn = <NotificationActivation>[];
    final handled =
        handler(
          chats,
          handOver: (activation) async => passedOn.add(activation),
        ).handle(
          NotificationActivation(
            payload: _reply.payload,
            actionId: _reply.actionId,
            input: '$first $second',
          ),
        );
    await until(() => background.attempts > 0);
    await background.dispose();
    server.online = true;
    expect(await handled, NotificationActionResult.handedOver);
    expect(passedOn.single.input, second);

    // The first part is in the queue, and the rest goes out behind it.
    final (app, appChats) = await open(protocol: 'instagram');
    final rest = decodeActivation(encodeActivation(passedOn.single))!;
    final sending = handler(appChats).handle(rest);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    synced(app);
    expect(await sending, NotificationActionResult.replied);
    await until(() => appChats.sendFailures.isEmpty);
    expect(server.sent.map((s) => s.$3), [
      'm.room.message $first',
      'm.room.message $second',
    ]);
  });

  test('a message waits for a room that is not synced yet', () async {
    final (client, chats) = await open(encrypted: false);
    client.onServer = () => {'algorithm': 'm.megolm.v1.aes-sha2'};
    await chats.send(_roomId, 'on my way');
    expect(chats.sendFailures.values, [SendFailure.offline]);
    synced(client);
    await pumpEventQueue();
    expect(server.sent, isEmpty);

    encrypt(client.rooms.single);
    synced(client);
    await until(() => chats.sendFailures.isEmpty);
    expect(server.sent.single.$1, 'm.room.encrypted');
  });

  test('a message waits for an invitation to be joined', () async {
    final (client, chats) = await open(encrypted: false);
    client.onServer = () => throw sdk.MatrixException.fromJson({
      'errcode': 'M_FORBIDDEN',
      'error': 'not joined',
    });
    await chats.send(_roomId, 'on my way');
    expect(server.sent, isEmpty);
    expect(chats.sendFailures.values, [SendFailure.offline]);

    client.onServer = _Wire.notEncrypted;
    synced(client);
    await until(() => chats.sendFailures.isEmpty);
    expect(server.sent.single.$1, 'm.room.message');
  });

  test('messages wait for encryption and go out as they were', () async {
    final (client, chats) = await open(ready: false);
    synced(client);
    await Future.wait([
      chats.send(_roomId, 'on my way'),
      chats.createPoll(_roomId, question: 'When?', options: ['Now', 'Later']),
      chats.sendLocation(_roomId, latitude: 1, longitude: 2),
    ]);
    expect(server.sent, isEmpty);
    expect(chats.sendFailures.values, everyElement(SendFailure.offline));
    expect(chats.sendFailures, hasLength(3));

    // Another sync changes nothing until encryption is there.
    synced(client);
    await pumpEventQueue();
    expect(server.sent, isEmpty);

    client.ready = true;
    synced(client);
    await until(() => chats.sendFailures.isEmpty);
    expect(server.sent.map((s) => s.$1).toSet(), {'m.room.encrypted'});
    expect(server.sent.map((s) => '${s.$3}'.split(' ').first).toSet(), {
      'm.room.message',
      kPollStartUnstable,
    });
    expect(server.sent.map((s) => s.$2).toSet(), hasLength(3));
    expect(server.sent, hasLength(3));
  });
}
