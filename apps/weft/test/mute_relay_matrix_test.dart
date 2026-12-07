import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/data/matrix_chat_repository.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';

/// Muting a bridged chat, checked as the requests the homeserver receives:
/// the push rules written and lifted, and the command that carries the mute
/// to the network where the bridge can do that.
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
const _signalRoom = '!signal:example.org';
const _signal = '@signal_0a1b:example.org';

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

  /// The account's push rules, with [room] rules as a bridge writes them.
  void pushRules({
    List<String> room = const [],
    List<String> override = const [],
  }) {
    client.accountData['m.push_rules'] = sdk.BasicEvent(
      type: 'm.push_rules',
      content: {
        'global': {
          'override': [
            for (final id in override)
              {
                'rule_id': id,
                'default': false,
                'enabled': true,
                'actions': <Object?>[],
                'conditions': [
                  {'kind': 'event_match', 'key': 'room_id', 'pattern': id},
                ],
              },
          ],
          'room': [
            for (final id in room)
              {
                'rule_id': id,
                'default': false,
                'enabled': true,
                'actions': <Object?>[],
              },
          ],
          'content': <Object?>[],
          'sender': <Object?>[],
          'underride': <Object?>[],
        },
      },
    );
  }

  setUp(() async {
    requests = [];
    final name = 'mute-${DateTime.now().microsecondsSinceEpoch}';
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
    addDm(_signalRoom, _signal);
  });

  MatrixChatRepository repositoryFor({String? prefix = '!tg'}) {
    final repository = MatrixChatRepository(
      _OfflineSession(client),
      commandPrefixFor: (network) async =>
          network == ChatNetwork.telegram ? prefix : null,
    );
    addTearDown(repository.dispose);
    return repository;
  }

  Iterable<Object?> commandsSent() => requests
      .where(
        (r) => r.method == 'PUT' && r.path.contains('/send/m.room.message/'),
      )
      .map((r) => (r.body as Map?)?['body']);

  /// Waits for the command the repository sends without waiting itself.
  Future<void> commandSent() async {
    for (var i = 0; i < 200 && commandsSent().isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
  }

  test('a Telegram mute is written on Matrix and sent to Telegram', () async {
    pushRules();
    final repository = repositoryFor();
    final chat = repository.chatForRoom(_tgRoom)!;

    await repository.setMuted(chat.id, muted: true);
    await commandSent();

    expect(
      requests.where((r) => r.method == 'PUT').map((r) => r.path),
      contains('/client/v3/pushrules/global/override/$_tgRoom'),
    );
    expect(commandsSent(), ['!tg mute']);
    final sent = requests.lastWhere((r) => r.path.contains('/send/')).body;
    expect(isBridgeCommand((sent! as Map).cast<String, Object?>()), isTrue);
  });

  test('unmuting lifts the rule the bridge wrote as well as our own', () async {
    pushRules(room: [_tgRoom], override: [_tgRoom]);
    final repository = repositoryFor();
    final chat = repository.chatForRoom(_tgRoom)!;
    expect(chat.muted, isTrue);

    await repository.setMuted(chat.id, muted: false);
    await commandSent();

    final deleted = requests
        .where((r) => r.method == 'DELETE')
        .map((r) => r.path)
        .toList();
    expect(deleted, [
      '/client/v3/pushrules/global/override/$_tgRoom',
      '/client/v3/pushrules/global/room/$_tgRoom',
    ]);
    expect(commandsSent(), ['!tg unmute']);
  });

  test('a network whose bridge cannot mute keeps the mute on Matrix', () async {
    pushRules();
    final repository = repositoryFor();
    final chat = repository.chatForRoom(_signalRoom)!;

    await repository.setMuted(chat.id, muted: true);
    await Future<void>.delayed(const Duration(milliseconds: 500));

    expect(
      requests.where((r) => r.method == 'PUT').map((r) => r.path),
      contains('/client/v3/pushrules/global/override/$_signalRoom'),
    );
    expect(commandsSent(), isEmpty);
  });

  test('no command is sent without a prefix the bridge named', () async {
    pushRules();
    final repository = repositoryFor(prefix: null);
    final chat = repository.chatForRoom(_tgRoom)!;

    await repository.setMuted(chat.id, muted: true);
    await Future<void>.delayed(const Duration(milliseconds: 500));

    expect(commandsSent(), isEmpty);
  });
}
