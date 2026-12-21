import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/data/matrix_chat_repository.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_store/weft_store.dart';

/// Pins as the Matrix repository reads them off the rooms' `m.favourite`
/// tags: the tag's order, and none for a room the user has left.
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
        '${Directory.systemTemp.createTempSync('pins').path}/sdk.sqlite',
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

  Future<void> start() async {
    repository = MatrixChatRepository(
      _OfflineSession(client),
      settings: settings,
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

  void tag(sdk.Room room, Map<String, Object?> tags) {
    room.roomAccountData['m.tag'] = sdk.BasicEvent(
      type: 'm.tag',
      content: {'tags': tags},
    );
  }

  test('the m.favourite order is the pin order', () async {
    tag(group('!a:example.org', name: 'A'), {
      'm.favourite': {'order': 0.75},
    });
    tag(group('!b:example.org', name: 'B'), {
      'm.favourite': {'order': 0.25},
    });
    tag(group('!c:example.org', name: 'C'), {
      'm.favourite': <String, Object?>{},
    });
    group('!d:example.org', name: 'D');
    await start();

    final a = repository.chatForRoom('!a:example.org')!;
    final b = repository.chatForRoom('!b:example.org')!;
    final c = repository.chatForRoom('!c:example.org')!;
    final d = repository.chatForRoom('!d:example.org')!;
    expect((a.pinned, a.pinOrder), (true, 0.75));
    expect((b.pinned, b.pinOrder), (true, 0.25));
    expect((c.pinned, c.pinOrder), (true, null));
    expect((d.pinned, d.pinOrder), (false, null));
  });

  test('a chat the user has left is not pinned', () async {
    final room = group('!a:example.org');
    tag(room, {
      'm.favourite': {'order': 0.5},
    });
    room.membership = sdk.Membership.leave;
    await start();

    final chat = repository.chatForRoom('!a:example.org')!;
    expect(chat.pinned, isFalse);
    expect(chat.pinOrder, isNull);
  });

  test('a pin shows at once, before the server has it', () async {
    group('!a:example.org');
    await start();

    final pinning = repository.setPinned(
      '!a:example.org',
      pinned: true,
      order: 0.5,
    );
    final chat = repository.chatForRoom('!a:example.org')!;
    expect((chat.pinned, chat.pinOrder), (true, 0.5));
    // Offline: the write fails, and the pin goes back to what the room says.
    await pinning;
    repository.debugRebuild();
    expect(repository.chatForRoom('!a:example.org')!.pinned, isFalse);
  });
}

Future<void> settle() async {
  for (var i = 0; i < 5; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}
