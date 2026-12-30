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
  @override
  bool get enabled => true;

  @override
  OlmManager get olmManager => _Olm();

  @override
  Future<Map<String, dynamic>> encryptGroupMessagePayload(
    String roomId,
    Map<String, dynamic> payload, {
    String type = 'm.room.message',
  }) async => {
    'algorithm': 'm.megolm.v1.aes-sha2',
    'ciphertext': '$type ${payload['body']}',
  };

  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

/// What reached the server, whichever client sent it.
class _Server {
  bool online = true;
  final sent = <(String type, String txid, Object? text)>[];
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
  Encryption? get encryption => ready ? _Encryption() : null;

  @override
  Future<void> dispose({bool closeDatabase = true}) async {
    await super.dispose(closeDatabase: closeDatabase);
    ready = false;
  }

  @override
  Future<String> sendMessage(
    String roomId,
    String eventType,
    String txnId,
    Map<String, Object?> body,
  ) async {
    attempts++;
    if (!server.online) throw const SocketException('offline');
    server.sent.add((eventType, txnId, body['ciphertext'] ?? body['body']));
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

  /// A client on the one database, with the chats over it.
  Future<(_Client, MatrixChatRepository)> open({bool ready = true}) async {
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
    room.setState(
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
  }) => NotificationActionHandler(
    repository: repository,
    muteChat: (_, {until}) {},
    dismiss: (_) async {},
    handOver: handOver,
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
    await handled;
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
