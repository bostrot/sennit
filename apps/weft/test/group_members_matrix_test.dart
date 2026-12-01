import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/data/matrix_chat_repository.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';

/// A bridged WhatsApp group whose members are lazy-loaded, against a
/// homeserver that answers `/members`.
///
/// Sync only brings the member events of people who spoke recently, so the
/// group's info has to ask for the rest — and has to show them by the names
/// their network uses, not by the ghosts' Matrix ids.
class _OfflineSession extends WeftMatrixSession {
  _OfflineSession(this._client);

  final sdk.Client _client;

  @override
  sdk.Client get client => _client;

  @override
  bool get isInitialized => true;
}

class _SignedInClient extends sdk.Client {
  _SignedInClient(
    super.clientName, {
    required super.database,
    super.httpClient,
  });

  @override
  String? get userID => '@me:example.org';
}

const _room = '!family:example.org';
const _bot = '@whatsappbot:example.org';
const _anna = '@whatsapp_4915100012345:example.org';
const _ben = '@whatsapp_4915100067890:example.org';
const _unnamed = '@whatsapp_4917600011111:example.org';
const _me = '@me:example.org';

Map<String, Object?> _member(String userId, {String? name}) => {
  'type': 'm.room.member',
  'state_key': userId,
  'sender': userId,
  'event_id': '\$m-$userId',
  'origin_server_ts': 1764000000000,
  'content': {'membership': 'join', 'displayname': ?name},
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late sdk.Client client;
  late int memberFetches;

  setUp(() async {
    memberFetches = 0;
    final name = 'members-${DateTime.now().microsecondsSinceEpoch}';
    client = _SignedInClient(
      name,
      database: await sdk.MatrixSdkDatabase.init(
        name,
        database: await openWeftSqfliteDatabase(inMemoryDatabasePath),
      ),
      httpClient: MockClient((request) async {
        if (request.url.path.endsWith('/rooms/$_room/members') ||
            request.url.path.endsWith(
              '/rooms/${Uri.encodeComponent(_room)}/members',
            )) {
          memberFetches++;
          return http.Response(
            jsonEncode({
              'chunk': [
                _member(_me, name: 'Me'),
                _member(_bot, name: 'WhatsApp bridge bot'),
                _member(_anna, name: 'Anna (WA)'),
                _member(_ben, name: 'Ben (WA)'),
                _member(_unnamed),
              ],
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response('{}', 200);
      }),
    );
    client.homeserver = Uri.parse('https://example.org');
    client.accessToken = 'token';

    final room = sdk.Room(
      id: _room,
      client: client,
      summary: sdk.RoomSummary.fromJson({
        'm.joined_member_count': 5,
        'm.invited_member_count': 0,
        'm.heroes': [_anna, _ben, _unnamed],
      }),
    );
    sdk.Event state(String type, String key, Map<String, Object?> content) =>
        sdk.Event(
          type: type,
          stateKey: key,
          content: content,
          eventId: '\$$type$key',
          senderId: _bot,
          originServerTs: DateTime(2026, 11, 1),
          room: room,
        );
    room
      ..setState(state(sdk.EventTypes.RoomName, '', {'name': 'Family'}))
      ..setState(
        state('m.bridge', 'whatsapp', {
          'bridgebot': _bot,
          'protocol': {'id': 'whatsapp', 'displayname': 'WhatsApp'},
        }),
      )
      ..setState(
        state(sdk.EventTypes.RoomPowerLevels, '', {
          'users': {_bot: 100, _anna: 75},
        }),
      )
      // Lazy-loaded: only the bot's member event came with the sync.
      ..setState(
        state(sdk.EventTypes.RoomMember, _bot, {
          'membership': 'join',
          'displayname': 'WhatsApp bridge bot',
        }),
      );
    room.lastEvent = sdk.Event(
      type: sdk.EventTypes.Message,
      content: const {'msgtype': 'm.text', 'body': 'Dinner on Sunday?'},
      eventId: r'$last',
      senderId: _anna,
      originServerTs: DateTime(2026, 11, 30),
      room: room,
    );
    client.rooms.add(room);
  });

  MatrixChatRepository repositoryFor() {
    final repository = MatrixChatRepository(_OfflineSession(client));
    addTearDown(repository.dispose);
    repository.debugRebuild();
    return repository;
  }

  test('fetches the whole list, by network names, without the bot', () async {
    final repository = repositoryFor();
    final chat = repository.chatForRoom(_room)!;
    expect(chat.isGroup, isTrue);

    final members = await repository.membersOf(chat.id);

    expect(memberFetches, 1);
    expect(
      [for (final m in members) m.displayName],
      ['Me', 'Anna', '+4917600011111', 'Ben'],
    );
    expect(members.first.isSelf, isTrue);
    expect(members[1].isAdmin, isTrue);
    expect(members.where((m) => m.isAdmin), hasLength(1));
    expect(members.every((m) => m.network == ChatNetwork.whatsapp), isTrue);
    expect(members.map((m) => m.userId), isNot(contains(_bot)));
  });

  test(
    'a second look is answered from the cache; a refresh asks again',
    () async {
      final repository = repositoryFor();
      final chatId = repository.chatForRoom(_room)!.id;

      await repository.membersOf(chatId);
      // The in-memory database is shared by the tests here, so the list may
      // be stored already; what matters is that a second look adds nothing.
      final fetched = memberFetches;
      await repository.membersOf(chatId);
      expect(memberFetches, fetched);

      await repository.membersOf(chatId, refresh: true);
      expect(memberFetches, fetched + 1);
    },
  );
}
