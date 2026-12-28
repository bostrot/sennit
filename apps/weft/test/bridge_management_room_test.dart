import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/features/bridges/matrix_bot_channel.dart';
import 'package:weft_matrix/weft_matrix.dart';

/// Which room counts as the chat with a bridge bot.
///
/// A bridge creates a contact's chat by having its bot invite the user as to
/// a direct chat, and joining that invite records the chat in `m.direct`
/// under the bot. The SDK's own lookup then answered "the chat with the bot"
/// with a contact's chat, and the sign-in flow and the bot chat typed bridge
/// commands there, which the bridge passed on to the contact as messages.
class _SignedInClient extends sdk.Client {
  _SignedInClient(
    super.clientName, {
    required super.database,
    super.httpClient,
  });

  @override
  String? get userID => '@me:example.org';
}

const _me = '@me:example.org';
const _bot = '@whatsappbot:example.org';
const _anna = '@whatsapp_4915100012345:example.org';
const _portal = '!portal:example.org';
const _management = '!management:example.org';

/// One recorded request: method, path below `_matrix`, and JSON body.
typedef _Request = ({String method, String path, Object? body});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<_Request> requests;
  late sdk.Client client;

  void member(sdk.Room room, String userId, String membership) {
    room.setState(
      sdk.Event(
        type: sdk.EventTypes.RoomMember,
        stateKey: userId,
        content: {'membership': membership},
        eventId: '\$member$userId${room.id}',
        senderId: membership == 'invite' ? _bot : userId,
        originServerTs: DateTime(2026, 11, 1),
        room: room,
      ),
    );
  }

  /// A contact's chat as a bridge creates it: made by the bot, the user
  /// invited as to a direct chat and joined, the contact's ghost in it, and
  /// the bridge's state on it. Recorded in `m.direct` under the bot, which is
  /// what joining an invite does.
  sdk.Room addPortal({String id = _portal, bool withGhost = true}) {
    final room = sdk.Room(
      id: id,
      client: client,
      membership: sdk.Membership.join,
      summary: sdk.RoomSummary.fromJson({
        'm.joined_member_count': withGhost ? 3 : 2,
        'm.invited_member_count': 0,
      }),
    );
    member(room, _me, 'join');
    member(room, _bot, 'join');
    if (withGhost) member(room, _anna, 'join');
    room.setState(
      sdk.Event(
        type: 'm.bridge',
        stateKey: 'whatsapp',
        content: const {
          'bridgebot': _bot,
          'protocol': {'id': 'whatsapp'},
        },
        eventId: '\$bridge$id',
        senderId: _bot,
        originServerTs: DateTime(2026, 11, 1),
        room: room,
      ),
    );
    room.lastEvent = sdk.Event(
      type: sdk.EventTypes.Message,
      content: const {'msgtype': 'm.text', 'body': 'See you tomorrow'},
      eventId: '\$last$id',
      senderId: withGhost ? _anna : _me,
      originServerTs: DateTime(2026, 12, 20),
      room: room,
    );
    client.rooms.add(room);
    return room;
  }

  sdk.Room addManagementRoom() {
    final room = sdk.Room(
      id: _management,
      client: client,
      membership: sdk.Membership.join,
      summary: sdk.RoomSummary.fromJson({
        'm.joined_member_count': 2,
        'm.invited_member_count': 0,
      }),
    );
    member(room, _me, 'join');
    member(room, _bot, 'join');
    room.lastEvent = sdk.Event(
      type: sdk.EventTypes.Message,
      content: const {'msgtype': 'm.notice', 'body': 'Successfully logged in'},
      eventId: r'$lastManagement',
      senderId: _bot,
      originServerTs: DateTime(2026, 11, 2),
      room: room,
    );
    client.rooms.add(room);
    return room;
  }

  void direct(List<String> roomIds) {
    client.accountData['m.direct'] = sdk.BasicEvent(
      type: 'm.direct',
      content: {_bot: roomIds},
    );
  }

  Iterable<_Request> messagesTo(String roomId) => requests.where(
    (r) =>
        r.method == 'PUT' &&
        r.path.contains('/rooms/${Uri.encodeComponent(roomId)}/send/'),
  );

  setUp(() async {
    requests = [];
    final name = 'mgmt-${DateTime.now().microsecondsSinceEpoch}';
    client = _SignedInClient(
      name,
      database: await sdk.MatrixSdkDatabase.init(
        name,
        database: await openWeftSqfliteDatabase(inMemoryDatabasePath),
      ),
      httpClient: MockClient((request) async {
        final body = request.body.isEmpty ? null : jsonDecode(request.body);
        final path = request.url.path.replaceFirst('/_matrix', '');
        requests.add((method: request.method, path: path, body: body));
        if (path.endsWith('/createRoom')) {
          return http.Response(
            jsonEncode({'room_id': '!new:example.org'}),
            200,
          );
        }
        if (path.contains('/send/')) {
          return http.Response(jsonEncode({'event_id': r'$sent'}), 200);
        }
        return http.Response('{}', 200);
      }),
    );
    client.homeserver = Uri.parse('https://example.org');
    client.accessToken = 'token';
  });

  test('the SDK takes a contact the bot invited the user to for the bot chat; '
      'Sennit does not', () {
    addPortal();
    direct([_portal]);

    // What the sign-in flow and the bot chat used to ask, and got wrong.
    expect(client.getDirectChatFromUserId(_bot), _portal);
    expect(bridgeManagementRoomId(client, _bot), isNull);
  });

  test('the real management room wins over a more recent contact', () {
    addPortal();
    addManagementRoom();
    direct([_portal, _management]);

    expect(bridgeManagementRoomId(client, _bot), _management);
  });

  test('a two-person portal, such as a chat with oneself or the status '
      'broadcast, is not the bot chat either', () {
    addPortal(withGhost: false);

    expect(bridgeManagementRoomId(client, _bot), isNull);
  });

  test('a bridge-created management room not marked as direct is found', () {
    addPortal();
    addManagementRoom();

    expect(bridgeManagementRoomId(client, _bot), _management);
  });

  test('a sign-in command goes to the bot, never to the contact', () async {
    addPortal();
    addManagementRoom();
    direct([_portal]);

    final channel = MatrixBotChannel(client: client, botUserId: _bot);
    addTearDown(channel.close);
    await channel.send('login phone');

    expect(messagesTo(_portal), isEmpty);
    final sent = messagesTo(_management).single;
    expect((sent.body! as Map)['body'], 'login phone');
  });

  test('nothing is written to the bot before it has joined', () async {
    final room = addManagementRoom();
    member(room, _bot, 'invite');
    direct([_management]);

    final channel = MatrixBotChannel(client: client, botUserId: _bot);
    addTearDown(channel.close);
    final sending = channel.send('list-logins');
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(messagesTo(_management), isEmpty);

    member(room, _bot, 'join');
    await sending;
    expect(messagesTo(_management), hasLength(1));
  });

  test('a bot that never joins is written to in the end', () async {
    member(addManagementRoom(), _bot, 'invite');
    direct([_management]);

    final channel = MatrixBotChannel(
      client: client,
      botUserId: _bot,
      joinTimeout: const Duration(milliseconds: 300),
    );
    addTearDown(channel.close);
    await channel.send('list-logins');
    expect(messagesTo(_management), hasLength(1));
  });

  test('with only contacts around, the sign-in flow knows there is no bot '
      'chat yet', () async {
    addPortal();
    direct([_portal]);

    final channel = MatrixBotChannel(client: client, botUserId: _bot);
    addTearDown(channel.close);
    expect(await channel.exists(), isFalse);
  });
}
