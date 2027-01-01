import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/data/matrix_chat_repository.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_store/weft_store.dart';

/// A repository closed while it still reads: the message index is closed
/// right after it, so what the read finds must not be saved any more.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('nothing is written once it is closed', () async {
    final folder = Directory.systemTemp.createTempSync('repository-close');
    addTearDown(() => folder.deleteSync(recursive: true));
    final database = _SlowDatabase(
      database: await openWeftSqfliteDatabase('${folder.path}/sdk.sqlite'),
    );
    await database.open();
    final client = _Client(database);
    client.rooms.add(sdk.Room(id: '!club:example.org', client: client));
    final index = WeftDatabase.openAt(':memory:');

    final late = <Object>[];
    await runZonedGuarded(() async {
      final repository = MatrixChatRepository(
        _Session(client),
        store: IdentityStore(index),
        settings: SettingsStore(index),
      );
      await database.reading.future;
      await repository.dispose();
      index.dispose();

      // The client goes on for a moment: a chat nobody has heard of yet.
      client.rooms.add(_direct(client));
      database.go.complete();
      // Longer than anything waits before it saves: three seconds.
      await Future<void>.delayed(const Duration(milliseconds: 3500));
    }, (error, _) => late.add(error));
    expect(late, isEmpty);
  });
}

sdk.Room _direct(sdk.Client client) {
  const ben = '@whatsapp_1:example.org';
  final room = sdk.Room(
    id: '!ben:example.org',
    client: client,
    summary: sdk.RoomSummary.fromJson({
      'm.joined_member_count': 2,
      'm.invited_member_count': 0,
      'm.heroes': [ben],
    }),
  );
  for (final user in ['@me:example.org', ben]) {
    room.setState(
      sdk.Event(
        type: sdk.EventTypes.RoomMember,
        stateKey: user,
        content: {'membership': 'join', 'displayname': user.substring(1, 3)},
        eventId: '\$member_$user',
        senderId: user,
        originServerTs: DateTime(2026, 12, 10, 7),
        room: room,
      ),
    );
  }
  return room;
}

class _Session extends WeftMatrixSession {
  _Session(this._client);

  final sdk.Client _client;

  @override
  sdk.Client get client => _client;

  @override
  bool get isInitialized => true;
}

class _Client extends sdk.Client {
  _Client(sdk.DatabaseApi database) : super('close', database: database);

  @override
  String? get userID => '@me:example.org';
}

/// Holds the first look into a chat's messages until [go], and finds one.
class _SlowDatabase extends sdk.MatrixSdkDatabase {
  _SlowDatabase({super.database}) : super.buildWithoutOpen('close');

  final reading = Completer<void>();
  final go = Completer<void>();

  @override
  Future<List<sdk.Event>> getEventList(
    sdk.Room room, {
    int start = 0,
    bool onlySending = false,
    int? limit,
  }) async {
    if (!reading.isCompleted) reading.complete();
    await go.future;
    return [
      sdk.Event(
        type: sdk.EventTypes.Message,
        content: {'msgtype': 'm.text', 'body': 'hello'},
        eventId: r'$late',
        senderId: '@anna:example.org',
        originServerTs: DateTime(2026, 12, 10, 9),
        room: room,
      ),
    ];
  }
}
