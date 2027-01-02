import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/data/matrix_chat_repository.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_store/weft_store.dart';

/// Messages typed without a connection go out by themselves when it returns,
/// and a message the server refused says why instead of only "Not sent".
class _Session extends WeftMatrixSession {
  _Session(this._client);

  final sdk.Client _client;

  @override
  sdk.Client get client => _client;

  @override
  bool get isInitialized => true;
}

class _SignedInClient extends sdk.Client with ExpiringSends {
  _SignedInClient(
    super.clientName, {
    required super.database,
    super.httpClient,
    super.sendTimelineEventTimeout,
  });

  @override
  String? get userID => '@me:example.org';
}

/// A homeserver that can be unplugged, or made to refuse.
class _Server {
  bool online = false;

  /// Takes messages, but its answers do not arrive.
  bool mute = false;
  Map<String, Object?>? refusal;
  final sent = <String>[];
  final transactions = <String>[];
  final read = <String>[];

  http.Client get client => MockClient((request) async {
    if (!online) throw http.ClientException('Network is unreachable');
    if (request.method == 'PUT' && request.url.path.contains('/send/')) {
      final refused = refusal;
      if (refused != null) {
        return http.Response(jsonEncode(refused), 403);
      }
      sent.add((jsonDecode(request.body) as Map)['body'] as String);
      transactions.add(request.url.pathSegments.last);
      if (mute) throw http.ClientException('Connection closed');
      return http.Response(
        jsonEncode({'event_id': r'$sent${sent.length}'}),
        200,
      );
    }
    if (request.url.path.endsWith('/read_markers')) {
      read.add((jsonDecode(request.body) as Map)['m.fully_read'] as String);
    }
    return http.Response('{}', 200);
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const roomId = '!friend:example.org';

  Future<sdk.Client> account(
    String name,
    _Server server, {
    Duration timeout = const Duration(milliseconds: 300),
  }) async {
    final client =
        _SignedInClient(
            name,
            database: await sdk.MatrixSdkDatabase.init(
              name,
              database: await openWeftSqfliteDatabase(inMemoryDatabasePath),
            ),
            httpClient: server.client,
            sendTimelineEventTimeout: timeout,
          )
          ..homeserver = Uri.parse('https://example.org')
          ..accessToken = 'token';
    client.rooms.add(
      sdk.Room(
        id: roomId,
        client: client,
        summary: sdk.RoomSummary.fromJson({
          'm.joined_member_count': 2,
          'm.invited_member_count': 0,
          'm.heroes': ['@friend:example.org'],
        }),
      ),
    );
    return client;
  }

  void syncStatus(sdk.Client client, sdk.SyncStatus status) =>
      client.onSyncStatus.add(sdk.SyncStatusUpdate(status));

  test('a message sent offline waits, then goes out on reconnect', () async {
    final db = WeftDatabase.openAt(':memory:');
    addTearDown(db.dispose);
    final settings = SettingsStore(db);
    final server = _Server();
    final client = await account('queue-offline', server);
    final repository = MatrixChatRepository(
      _Session(client),
      settings: settings,
    );
    addTearDown(repository.dispose);
    final chatId = repository.chatForRoom(roomId)!.id;

    syncStatus(client, sdk.SyncStatus.error);
    await repository.send(chatId, 'see you at six');

    expect(repository.sendFailures.values, [SendFailure.offline]);
    expect(settings.getJson(WeftSettings.sendQueue), isNotEmpty);
    expect(server.sent, isEmpty);

    server.online = true;
    syncStatus(client, sdk.SyncStatus.finished);
    await expectLater(repository.sendFailureChanges, emitsThrough(isEmpty));

    expect(server.sent, ['see you at six']);
    expect(settings.getJson(WeftSettings.sendQueue), isNull);
  });

  test('a refused message says why and is not retried', () async {
    final server = _Server()
      ..online = true
      ..refusal = {'errcode': 'M_FORBIDDEN', 'error': 'Not allowed'};
    final client = await account('queue-forbidden', server);
    final repository = MatrixChatRepository(_Session(client));
    addTearDown(repository.dispose);
    final chatId = repository.chatForRoom(roomId)!.id;

    syncStatus(client, sdk.SyncStatus.finished);
    await expectLater(
      repository.send(chatId, 'hello'),
      throwsA(isA<sdk.MatrixException>()),
    );

    expect(repository.sendFailures.values, [SendFailure.notAllowed]);

    server.refusal = null;
    syncStatus(client, sdk.SyncStatus.finished);
    await pumpEventQueue();
    expect(server.sent, isEmpty, reason: 'a refusal is not retried by itself');
  });

  test('the queue outlives a restart', () async {
    final db = WeftDatabase.openAt(':memory:');
    addTearDown(db.dispose);
    final settings = SettingsStore(db);
    final server = _Server();
    final client = await account('queue-restart', server);

    final first = MatrixChatRepository(_Session(client), settings: settings);
    syncStatus(client, sdk.SyncStatus.error);
    await first.send(first.chatForRoom(roomId)!.id, 'still there?');
    final failures = first.sendFailures;
    await first.dispose();

    final second = MatrixChatRepository(_Session(client), settings: settings);
    addTearDown(second.dispose);
    expect(second.sendFailures, failures);

    server.online = true;
    syncStatus(client, sdk.SyncStatus.finished);
    await expectLater(second.sendFailureChanges, emitsThrough(isEmpty));
    expect(server.sent, ['still there?']);
  });

  test('discarding a failed message takes it out of the queue', () async {
    final server = _Server();
    final client = await account('queue-discard', server);
    final repository = MatrixChatRepository(_Session(client));
    addTearDown(repository.dispose);

    syncStatus(client, sdk.SyncStatus.error);
    await repository.send(repository.chatForRoom(roomId)!.id, 'never mind');
    final eventId = repository.sendFailures.keys.single;

    await repository.discardFailedSend(roomId, eventId);

    expect(repository.sendFailures, isEmpty);
  });

  group('what is worth nothing later', () {
    Future<void> echo(sdk.Client client, String id, sdk.EventStatus status) =>
        client.database.storeEventUpdate(
          roomId,
          sdk.MatrixEvent(
            type: 'm.room.message',
            content: {'msgtype': 'm.text', 'body': 'all the best'},
            eventId: status.isSent ? r'$out' : id,
            senderId: '@me:example.org',
            originServerTs: DateTime.now(),
            unsigned: {
              sdk.messageSendingStatusKey: status.intValue,
              'transaction_id': id,
            },
          ),
          sdk.EventUpdateType.timeline,
          client,
        );
    late Duration patience;
    setUp(() {
      patience = MatrixChatRepository.answerPatience;
      MatrixChatRepository.answerPatience = const Duration(milliseconds: 400);
    });
    tearDown(() => MatrixChatRepository.answerPatience = patience);
    DateTime soon() => DateTime.now().add(const Duration(minutes: 5));

    test('offline is given up, while what was typed still waits', () async {
      final db = WeftDatabase.openAt(':memory:');
      addTearDown(db.dispose);
      final server = _Server();
      final client = await account('timely-offline', server);
      final repository = MatrixChatRepository(
        _Session(client),
        settings: SettingsStore(db),
      );
      addTearDown(repository.dispose);
      final chatId = repository.chatForRoom(roomId)!.id;

      syncStatus(client, sdk.SyncStatus.error);
      expect(
        await repository.sendBefore(
          chatId,
          'all the best',
          id: 'g1',
          until: soon(),
        ),
        isFalse,
      );
      expect(repository.sendFailures, isEmpty);
      await repository.send(chatId, 'see you at six');

      server.online = true;
      syncStatus(client, sdk.SyncStatus.finished);
      await expectLater(repository.sendFailureChanges, emitsThrough(isEmpty));
      expect(server.sent, ['see you at six']);
      final room = client.getRoomById(roomId)!;
      expect(await client.database.getEventById('g1', room), isNull);
    });

    test('goes out in time, once', () async {
      final server = _Server()..online = true;
      final client = await account('timely-online', server);
      final repository = MatrixChatRepository(_Session(client));
      addTearDown(repository.dispose);
      final chatId = repository.chatForRoom(roomId)!.id;
      expect(
        await repository.sendBefore(
          chatId,
          'all the best',
          id: 'g1',
          until: soon(),
        ),
        isTrue,
      );
      expect(
        await repository.settleSend(
          chatId,
          'all the best',
          id: 'g1',
          since: DateTime(2026),
        ),
        isTrue,
      );
      expect(server.transactions, ['g1']);
    });

    test('is not sent once its time is over, by the SDK either', () async {
      final server = _Server();
      final client = await account(
        'timely-late',
        server,
        timeout: const Duration(seconds: 20),
      );
      final repository = MatrixChatRepository(_Session(client));
      addTearDown(repository.dispose);
      final chatId = repository.chatForRoom(roomId)!.id;
      // As when the app was asleep: the SDK is still trying when the
      // connection is back, but too late.
      final sent = repository.sendBefore(
        chatId,
        'all the best',
        id: 'g1',
        until: DateTime.now().add(const Duration(milliseconds: 500)),
      );
      await Future<void>.delayed(const Duration(milliseconds: 600));
      server.online = true;
      expect(await sent, isFalse);
      expect(server.sent, isEmpty);
      expect(repository.sendFailures, isEmpty);
      final room = client.getRoomById(roomId)!;
      expect(await client.database.getEventById('g1', room), isNull);
    });

    for (final (status, out) in [
      (sdk.EventStatus.sending, false),
      (sdk.EventStatus.error, false),
      (sdk.EventStatus.synced, true),
    ]) {
      test('left by a stopped app as ${status.name}', () async {
        final server = _Server()..online = true;
        final client = await account('timely-${status.name}', server);
        final repository = MatrixChatRepository(_Session(client));
        addTearDown(repository.dispose);
        final chatId = repository.chatForRoom(roomId)!.id;
        await echo(client, 'g1', status);
        expect(
          await repository.settleSend(
            chatId,
            'all the best',
            id: 'g1',
            since: DateTime(2026),
          ),
          out,
        );
        syncStatus(client, sdk.SyncStatus.finished);
        await pumpEventQueue();
        expect(server.sent, isEmpty);
        final room = client.getRoomById(roomId)!;
        expect(await client.database.getEventById('g1', room), isNull);
      });
    }

    for (final arrived in [true, false]) {
      test('without an answer the next sync says: $arrived', () async {
        // Only the syncs end the waiting.
        MatrixChatRepository.answerPatience = const Duration(seconds: 20);
        final server = _Server()
          ..online = true
          ..mute = true;
        final client = await account('timely-mute-$arrived', server);
        final repository = MatrixChatRepository(_Session(client));
        addTearDown(repository.dispose);
        final room = client.getRoomById(roomId)!;
        bool? said;
        final sent = repository
            .sendBefore(
              repository.chatForRoom(roomId)!.id,
              'all the best',
              id: 'g1',
              until: soon(),
            )
            .then((out) => said = out);
        for (
          var i = 0;
          i < 100 &&
              !((await client.database.getEventById(
                    'g1',
                    room,
                  ))?.status.isError ??
                  false);
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
        // One that was asked for before is not the last word.
        syncStatus(client, sdk.SyncStatus.finished);
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(said, isNull);

        syncStatus(client, sdk.SyncStatus.waitingForResponse);
        if (arrived) await echo(client, 'g1', sdk.EventStatus.synced);
        syncStatus(client, sdk.SyncStatus.finished);
        expect(await sent, arrived);
        expect(server.transactions.toSet(), {'g1'});
        expect(await client.database.getEventById('g1', room), isNull);
      });
    }

    test('closed while waiting, the next one finds out', () async {
      final server = _Server()
        ..online = true
        ..mute = true;
      final client = await account('timely-closed', server);
      final repository = MatrixChatRepository(_Session(client));
      final chatId = repository.chatForRoom(roomId)!.id;
      final sent = repository.sendBefore(
        chatId,
        'all the best',
        id: 'g1',
        until: soon(),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await repository.dispose();
      expect(await sent, isNull);

      await echo(client, 'g1', sdk.EventStatus.synced);
      final next = MatrixChatRepository(_Session(client));
      addTearDown(next.dispose);
      expect(
        await next.settleSend(
          chatId,
          'all the best',
          id: 'g1',
          since: DateTime(2026),
        ),
        isTrue,
      );
    });

    test('is refused', () async {
      final server = _Server()
        ..online = true
        ..refusal = {'errcode': 'M_FORBIDDEN', 'error': 'Not allowed'};
      final client = await account('timely-refused', server);
      final repository = MatrixChatRepository(_Session(client));
      addTearDown(repository.dispose);
      expect(
        await repository.sendBefore(
          repository.chatForRoom(roomId)!.id,
          'all the best',
          id: 'g1',
          until: soon(),
        ),
        isFalse,
      );
      expect(repository.sendFailures, isEmpty);
    });
  });

  group('a reply typed on a push', () {
    test('asked for twice is sent once', () async {
      final server = _Server()..online = true;
      final client = await account('once-twice', server);
      final repository = MatrixChatRepository(_Session(client));
      addTearDown(repository.dispose);
      final chatId = repository.chatForRoom(roomId)!.id;

      expect(await repository.sendOnce(chatId, 'on my way', id: 'p1'), isTrue);
      expect(await repository.sendOnce(chatId, 'on my way', id: 'p1'), isTrue);
      expect(server.sent, ['on my way']);

      // The same words again, typed on another push, are another message.
      expect(await repository.sendOnce(chatId, 'on my way', id: 'p2'), isTrue);
      expect(server.sent, hasLength(2));
    });

    test('offline is left to the send queue, also after a restart', () async {
      final db = WeftDatabase.openAt(':memory:');
      addTearDown(db.dispose);
      final settings = SettingsStore(db);
      final server = _Server();
      final client = await account('once-offline', server);
      final first = MatrixChatRepository(_Session(client), settings: settings);
      final chatId = first.chatForRoom(roomId)!.id;

      syncStatus(client, sdk.SyncStatus.error);
      expect(await first.sendOnce(chatId, 'on my way', id: 'p1'), isFalse);
      expect(first.sendFailures, {'p1': SendFailure.offline});
      await first.dispose();

      final second = MatrixChatRepository(_Session(client), settings: settings);
      addTearDown(second.dispose);
      expect(await second.sendOnce(chatId, 'on my way', id: 'p1'), isFalse);

      server.online = true;
      syncStatus(client, sdk.SyncStatus.finished);
      await expectLater(second.sendFailureChanges, emitsThrough(isEmpty));
      expect(await second.sendOnce(chatId, 'on my way', id: 'p1'), isTrue);
      expect(server.sent, ['on my way']);
    });

    test('that was going out when the app was stopped goes out now', () async {
      final server = _Server()..online = true;
      final client = await account('once-stopped', server);
      final repository = MatrixChatRepository(_Session(client));
      addTearDown(repository.dispose);
      // What the SDK writes before the request, and nothing after it.
      await client.database.storeEventUpdate(
        roomId,
        sdk.MatrixEvent(
          type: 'm.room.message',
          content: {'msgtype': 'm.text', 'body': 'on my way'},
          eventId: 'p1',
          senderId: '@me:example.org',
          originServerTs: DateTime.now(),
          unsigned: {
            sdk.messageSendingStatusKey: sdk.EventStatus.sending.intValue,
            'transaction_id': 'p1',
          },
        ),
        sdk.EventUpdateType.timeline,
        client,
      );

      final chatId = repository.chatForRoom(roomId)!.id;
      expect(await repository.sendOnce(chatId, 'on my way', id: 'p1'), isTrue);
      expect(server.sent, ['on my way']);
      expect(server.transactions, ['p1']);
    });

    test('refused is in the chat as not sent, and not tried again', () async {
      final server = _Server()
        ..online = true
        ..refusal = {'errcode': 'M_FORBIDDEN', 'error': 'Not allowed'};
      final client = await account('once-refused', server);
      final repository = MatrixChatRepository(_Session(client));
      addTearDown(repository.dispose);
      final chatId = repository.chatForRoom(roomId)!.id;

      expect(await repository.sendOnce(chatId, 'on my way', id: 'p1'), isFalse);
      expect(repository.sendFailures, {'p1': SendFailure.notAllowed});
    });

    test('marks read exactly the message on the push', () async {
      final server = _Server()..online = true;
      final client = await account('once-read', server);
      final repository = MatrixChatRepository(_Session(client));
      addTearDown(repository.dispose);

      // Somebody never answered is told nothing, whatever is pressed.
      await repository.markReadUpTo(roomId, r'$pushed');
      expect(server.read, isEmpty);

      final chatId = repository.chatForRoom(roomId)!.id;
      await repository.sendOnce(chatId, 'on my way', id: 'p1');
      await repository.markReadUpTo(roomId, r'$pushed');
      expect(server.read, [r'$pushed']);

      server.online = false;
      await expectLater(
        repository.markReadUpTo(roomId, r'$later'),
        throwsA(anything),
      );
    });
  });
}
