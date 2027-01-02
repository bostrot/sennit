import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/data/matrix_chat_repository.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';

/// Steam chats on a homeserver that runs matrix-steam-bridge, against an
/// invented homeserver that records what it is sent.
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

  /// Past the first sync, before which nobody is merged automatically.
  @override
  String? get prevBatch => 's1';
}

const _wa = '@whatsapp_4915155500100:example.org';
const _waRoom = '!wa:example.org';
const _dc = '@discord_4200000000:example.org';
const _dcRoom = '!dc:example.org';
const _steam = '@steam_76561190000000001:example.org';
const _steamRoom = '!steam:example.org';
const _copy = '@steam_76561190000000002:example.org';
const _copyRoom = '!copy:example.org';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<({String path, Map<String, Object?> body})> sends;
  late sdk.Client client;
  late Map<String, Map<String, Object?>> events;

  void addDm(
    String roomId,
    String peer, {
    required String name,
    required int day,
    Map<String, Object?>? bridge,
  }) {
    final room = sdk.Room(
      id: roomId,
      client: client,
      summary: sdk.RoomSummary.fromJson({
        'm.joined_member_count': 2,
        'm.invited_member_count': 0,
        'm.heroes': [peer],
      }),
    );
    void state(String type, String key, Map<String, Object?> content) =>
        room.setState(
          sdk.Event(
            type: type,
            stateKey: key,
            content: content,
            eventId: '\$$type$roomId',
            senderId: peer,
            originServerTs: DateTime(2026, 12, 1),
            room: room,
          ),
        );
    state(sdk.EventTypes.RoomMember, peer, {
      'membership': 'join',
      'displayname': name,
    });
    if (bridge != null) state('m.bridge', 'steam', bridge);

    final at = DateTime(2026, 12, day);
    const content = {'msgtype': 'm.text', 'body': 'Up for a round?'};
    final eventId = '\$last$roomId';
    room.lastEvent = sdk.Event(
      type: sdk.EventTypes.Message,
      content: content,
      eventId: eventId,
      senderId: peer,
      originServerTs: at,
      room: room,
    );
    events[eventId] = {
      'type': 'm.room.message',
      'room_id': roomId,
      'event_id': eventId,
      'sender': peer,
      'origin_server_ts': at.millisecondsSinceEpoch,
      'content': content,
    };
    client.accountData['m.direct'] = sdk.BasicEvent(
      type: 'm.direct',
      content: {
        ...?client.accountData['m.direct']?.content,
        peer: [roomId],
      },
    );
    client.rooms.add(room);
  }

  // What matrix-steam-bridge 1.5.0 stamps on its rooms.
  const stamp = {
    'bridgebot': '@steambot:example.org',
    'protocol': {'id': 'go.shadowdrake.org/steam', 'displayname': 'Steam'},
  };

  setUp(() async {
    sends = [];
    events = {};
    final name = 'steam-${DateTime.now().microsecondsSinceEpoch}';
    client = _SignedInClient(
      name,
      database: await sdk.MatrixSdkDatabase.init(
        name,
        database: await openWeftSqfliteDatabase(inMemoryDatabasePath),
      ),
      httpClient: MockClient((request) async {
        final path = Uri.decodeFull(request.url.path);
        if (path.contains('/send/')) {
          sends.add((
            path: path,
            body: jsonDecode(request.body) as Map<String, Object?>,
          ));
          return http.Response(jsonEncode({'event_id': r'$sent'}), 200);
        }
        for (final MapEntry(:key, :value) in events.entries) {
          if (path.endsWith('/rooms/${value['room_id']}/event/$key')) {
            return http.Response(jsonEncode(value), 200);
          }
        }
        if (path.contains('/event/')) {
          return http.Response('{"errcode":"M_NOT_FOUND"}', 404);
        }
        return http.Response('{}', 200);
      }),
    );
    client.homeserver = Uri.parse('https://example.org');
    client.accessToken = 'token';
  });

  MatrixChatRepository repositoryFor() {
    final repository = MatrixChatRepository(_OfflineSession(client));
    addTearDown(repository.dispose);
    return repository;
  }

  /// The WhatsApp, Discord and Steam chats with one friend, linked by hand.
  Future<(MatrixChatRepository, Chat)> merged({int steamDay = 9}) async {
    addDm(_waRoom, _wa, name: 'Mira Falk', day: 7);
    addDm(_dcRoom, _dc, name: 'mira.falk', day: 8);
    addDm(_steamRoom, _steam, name: 'xX_Fox_Xx', day: steamDay, bridge: stamp);
    final repository = repositoryFor();
    await repository.mergeHandles(_wa, _dc);
    await repository.mergeHandles(_wa, _steam);
    final chat = repository.chatForRoom(_steamRoom)!;
    expect(chat.sources.map((s) => s.network).toSet(), {
      ChatNetwork.whatsapp,
      ChatNetwork.discord,
      ChatNetwork.steam,
    });
    return (repository, chat);
  }

  test('a connected Steam chat is known as Steam', () {
    addDm(_steamRoom, _steam, name: 'xX_Fox_Xx', day: 9, bridge: stamp);
    final chat = repositoryFor().chatForRoom(_steamRoom)!;
    expect(chat.sources.single.network, ChatNetwork.steam);
    expect(chat.sources.single.bridge, isNull);

    final found = detectBridges(client).single;
    expect(found.network, ChatNetwork.steam);
    expect(found.botUserId, '@steambot:example.org');
  });

  test('a reply in a chat of three networks reaches only Steam', () async {
    // The last message came in on Discord, so Steam is not where a plain
    // message would go.
    final (repository, chat) = await merged(steamDay: 6);
    expect(chat.sendNetwork, isNot(ChatNetwork.steam));

    await repository.sendReply(
      chat.id,
      'On my way',
      replyToEventId: '\$last$_steamRoom',
      via: ChatNetwork.steam,
    );

    expect(sends, hasLength(1));
    expect(sends.single.path, contains('/rooms/$_steamRoom/send/'));
    expect(sends.single.body['m.relates_to'], {
      'm.in_reply_to': {'event_id': '\$last$_steamRoom'},
    });
  });

  test('a message after one from Steam goes to Steam by itself', () async {
    final (repository, chat) = await merged();
    expect(chat.sendNetwork, ChatNetwork.steam);
    await repository.send(chat.id, 'Starting now');
    expect(sends.single.path, contains('/rooms/$_steamRoom/send/'));
  });

  test('Steam picked for a new message reaches only Steam', () async {
    final (repository, chat) = await merged(steamDay: 6);
    await repository.send(chat.id, 'New round?', via: ChatNetwork.steam);
    expect(sends.single.path, contains('/rooms/$_steamRoom/send/'));
  });

  test('a nickname like another contact is not merged by itself', () async {
    addDm(_waRoom, _wa, name: 'Mira Falk', day: 7);
    addDm(_dcRoom, _dc, name: 'Mira Falk', day: 8);
    addDm(_copyRoom, _copy, name: 'Mira Falk', day: 9, bridge: stamp);
    final repository = repositoryFor();

    // A name alone merges nobody; the same name is only suggested.
    expect(repository.identityGraph.suggestions(), hasLength(3));
    expect(repository.chatForRoom(_waRoom)!.sources, hasLength(1));
    final steam = repository.chatForRoom(_copyRoom)!;
    expect(steam.sources.single.network, ChatNetwork.steam);
  });
}
