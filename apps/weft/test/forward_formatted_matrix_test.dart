import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/data/matrix_chat_repository.dart';
import 'package:weft_richtext/weft_richtext.dart' show FormattedText;
import 'package:weft_matrix/weft_matrix.dart';

/// Forwarding with formatting, checked as the event the homeserver receives:
/// the original's formatted body and mentions, so the bridge converts them.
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

const _tgRoom = '!tg:example.org';
const _tg = '@telegram_42:example.org';

typedef _Request = ({String method, String path, Object? body});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<_Request> requests;
  late sdk.Client client;

  void addDm(String roomId, String peer) {
    final room = sdk.Room(
      id: roomId,
      client: client,
      summary: sdk.RoomSummary.fromJson({
        'm.joined_member_count': 2,
        'm.invited_member_count': 0,
        'm.heroes': [peer],
      }),
    );
    room.setState(
      sdk.Event(
        type: sdk.EventTypes.RoomMember,
        stateKey: peer,
        content: {'membership': 'join', 'displayname': 'Anna'},
        eventId: '\$member$roomId',
        senderId: peer,
        originServerTs: DateTime(2026, 12, 1),
        room: room,
      ),
    );
    room.lastEvent = sdk.Event(
      type: sdk.EventTypes.Message,
      content: const {'msgtype': 'm.text', 'body': 'Hi'},
      eventId: '\$last$roomId',
      senderId: peer,
      originServerTs: DateTime(2026, 12, 6),
      room: room,
    );
    client.accountData['m.direct'] = sdk.BasicEvent(
      type: 'm.direct',
      content: {
        ...?client.accountData['m.direct']?.content,
        peer: [roomId],
      },
    );
    client.rooms.add(room);
  }

  setUp(() async {
    requests = [];
    final name = 'forward-${DateTime.now().microsecondsSinceEpoch}';
    client = _SignedInClient(
      name,
      database: await sdk.MatrixSdkDatabase.init(
        name,
        database: await openWeftSqfliteDatabase(inMemoryDatabasePath),
      ),
      httpClient: MockClient((request) async {
        final body = request.body.isEmpty ? null : jsonDecode(request.body);
        final path = Uri.decodeFull(
          request.url.path.replaceFirst('/_matrix', ''),
        );
        requests.add((method: request.method, path: path, body: body));
        if (path.contains('/send/')) {
          return http.Response(jsonEncode({'event_id': r'$sent'}), 200);
        }
        return http.Response('{}', 200);
      }),
    );
    client.homeserver = Uri.parse('https://example.org');
    client.accessToken = 'token';
    addDm(_tgRoom, _tg);
  });

  MatrixChatRepository repositoryFor() {
    final repository = MatrixChatRepository(_OfflineSession(client));
    addTearDown(repository.dispose);
    return repository;
  }

  test('a forward carries the formatted body and mentions', () async {
    final repository = repositoryFor();
    final chat = repository.chatForRoom(_tgRoom)!;
    const text = FormattedText(
      body: 'Ada, meet at six :tea:',
      formattedBody:
          '<a href="https://matrix.to/#/@ada:example.org">Ada</a>, meet at '
          '<b>six</b> <img data-mx-emoticon src="mxc://x/tea" alt=":tea:">',
      userIds: ['@ada:example.org'],
    );

    await repository.sendFormatted(chat.id, text);

    final sent = requests
        .where(
          (r) => r.method == 'PUT' && r.path.contains('/send/m.room.message/'),
        )
        .map((r) => r.body)
        .single;
    expect(sent, {
      'msgtype': 'm.text',
      'body': 'Ada, meet at six :tea:',
      'format': 'org.matrix.custom.html',
      'formatted_body': text.formattedBody,
      'm.mentions': {
        'user_ids': ['@ada:example.org'],
      },
    });
  });
}
