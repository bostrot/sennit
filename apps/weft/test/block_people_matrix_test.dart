import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/data/matrix_chat_repository.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';

/// Blocking against a homeserver that only records what it was asked.
///
/// What matters about a block is what goes over the wire: the ignore list
/// written once with every account of the person on it, the bridge asked to
/// block on the network only where it said it could, and a report that names
/// the reason and the message. These rooms are built by hand and the
/// homeserver is a [MockClient], so each of those is checked as a request.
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

const _wa = '@whatsapp_4915100012345:example.org';
const _waRoom = '!wa:example.org';
const _ka = '@kleinanzeigen_77:example.org';
const _kaRoom = '!ka:example.org';
const _spammer = '@pamel_wade2:matrix.org';
const _spamRoom = '!spam:example.org';

/// One recorded request: method, path below `_matrix`, and JSON body.
typedef _Request = ({String method, String path, Object? body});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<_Request> requests;
  late sdk.Client client;

  /// A bridged or plain DM with [peer], its room features declaring
  /// [features] when given.
  void addDm(
    String roomId,
    String peer, {
    String name = 'Someone',
    Map<String, Object?>? features,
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
    room.setState(
      sdk.Event(
        type: sdk.EventTypes.RoomMember,
        stateKey: peer,
        content: {'membership': 'join', 'displayname': name},
        eventId: '\$member$roomId',
        senderId: peer,
        originServerTs: DateTime(2026, 11, 1),
        room: room,
      ),
    );
    if (features != null) {
      room.setState(
        sdk.Event(
          type: roomFeaturesStateType,
          stateKey: 'bridge',
          content: features,
          eventId: '\$features$roomId',
          senderId: '@bot:example.org',
          originServerTs: DateTime(2026, 11, 1),
          room: room,
        ),
      );
    }
    room.lastEvent = sdk.Event(
      type: sdk.EventTypes.Message,
      content: const {'msgtype': 'm.text', 'body': 'Hi dear, are you there?'},
      eventId: '\$last$roomId',
      senderId: peer,
      originServerTs: DateTime(2026, 11, 30),
      room: room,
    );
    // Accepted already, as the owner's spam DM was: an ordinary chat.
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
    final name = 'block-${DateTime.now().microsecondsSinceEpoch}';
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
        // The bridge's verdict on a network block, a moment after the send.
        if (path.contains('/send/com.beeper.block_user/')) {
          final roomId = Uri.decodeComponent(path.split('/')[4]);
          Timer.run(() {
            client.onTimelineEvent.add(
              sdk.Event(
                type: 'com.beeper.message_send_status',
                content: {
                  'status': 'SUCCESS',
                  'm.relates_to': {
                    'rel_type': 'm.reference',
                    'event_id': r'$block',
                  },
                },
                eventId: r'$status',
                senderId: '@whatsappbot:example.org',
                originServerTs: DateTime(2026, 11, 30),
                room: client.getRoomById(roomId)!,
              ),
            );
          });
          return http.Response(jsonEncode({'event_id': r'$block'}), 200);
        }
        if (path.contains('/report')) return http.Response('{}', 200);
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

  Iterable<_Request> puts(String type) => requests.where(
    (r) => r.method == 'PUT' && r.path.endsWith('/account_data/$type'),
  );

  test('a bridge that declares block_user is offered a network block; '
      'one that does not is hidden in Sennit only', () async {
    addDm(_waRoom, _wa, name: 'Anna', features: {'block_user': true});
    addDm(_kaRoom, _ka, name: 'Anna K.', features: {'delete_chat': true});
    final repository = repositoryFor();

    final wa = await repository.blockTarget(_waRoom);
    expect(wa!.legs.single.canBlockOnNetwork, isTrue);
    expect(wa.networkBlockable, [ChatNetwork.whatsapp]);
    // A bridged ghost reaches no admin who could act on a report.
    expect(wa.canReport, isFalse);

    final ka = await repository.blockTarget(_kaRoom);
    expect(ka!.legs.single.canBlockOnNetwork, isFalse);
    expect(ka.hiddenOnly, [ChatNetwork.kleinanzeigen]);
  });

  test('a merged contact is blocked on every leg in one write', () async {
    addDm(_waRoom, _wa, name: 'Anna', features: {'block_user': true});
    addDm(_kaRoom, _ka, name: 'Anna');
    final repository = repositoryFor();
    await repository.mergeHandles(_wa, _ka);
    final merged = repository.chatForRoom(_waRoom)!;
    expect(merged.sources, hasLength(2));

    final target = (await repository.blockTarget(merged.id))!;
    expect({for (final l in target.legs) l.userId}, {_wa, _ka});

    final outcome = await repository.block(
      target,
      const BlockOptions(blockOnNetwork: true),
    );

    // Only the leg whose bridge can was asked, and it confirmed.
    final sends = requests.where(
      (r) => r.path.contains('/send/com.beeper.block_user/'),
    );
    expect(sends.single.path, contains(Uri.encodeComponent(_waRoom)));
    expect(sends.single.body, {'block': true});
    expect(outcome.blockedOnNetwork, [ChatNetwork.whatsapp]);
    expect(outcome.networkRefused, isEmpty);

    final ignored = puts(kIgnoredUsersType).single.body! as Map;
    expect((ignored['ignored_users'] as Map).keys, unorderedEquals([_wa, _ka]));

    // Gone from the inbox at once, without waiting for the next sync.
    expect(repository.chatForRoom(_waRoom), isNull);
    expect(repository.chatForRoom(_kaRoom), isNull);
    final blocked = {for (final p in repository.blocked) p.userId: p};
    expect(blocked.keys, unorderedEquals([_wa, _ka]));
    expect(blocked[_wa]!.blockedOnNetwork, isTrue);
    expect(blocked[_ka]!.blockedOnNetwork, isFalse);
    expect(blocked[_wa]!.name, 'Anna');
  });

  test('a Matrix spammer is reported with the reason and their message, '
      'and the chat is left', () async {
    addDm(_spamRoom, _spammer, name: 'Pamela');
    final repository = repositoryFor();
    final target = (await repository.blockTarget(_spamRoom))!;
    expect(target.canReport, isTrue);
    expect(target.latestEventId, '\$last$_spamRoom');

    final outcome = await repository.block(
      target,
      const BlockOptions(leave: true, report: ReportReason.spam),
    );
    expect(outcome.reported, isTrue);

    final userReport = requests.singleWhere(
      (r) =>
          r.path == '/client/v3/users/${Uri.encodeComponent(_spammer)}/report',
    );
    expect(userReport.body, {'reason': 'Spam'});
    final eventReport = requests.singleWhere(
      (r) => r.path.contains('/report/'),
    );
    expect(
      eventReport.path,
      '/client/v3/rooms/${Uri.encodeComponent(_spamRoom)}'
      '/report/${Uri.encodeComponent('\$last$_spamRoom')}',
    );
    expect(eventReport.body, {'reason': 'Spam'});
    expect(
      requests.where((r) => r.method == 'POST' && r.path.endsWith('/leave')),
      hasLength(1),
    );
    // A plain Matrix account has no network to block on.
    expect(requests.where((r) => r.path.contains('block_user')), isEmpty);
  });

  test('unblocking takes them off the list and brings the chat back', () async {
    addDm(_spamRoom, _spammer, name: 'Pamela');
    final repository = repositoryFor();
    await repository.block(
      (await repository.blockTarget(_spamRoom))!,
      const BlockOptions(),
    );
    expect(repository.chatForRoom(_spamRoom), isNull);

    expect(await repository.unblock(_spammer), isTrue);
    final ignored = puts(kIgnoredUsersType).last.body! as Map;
    expect(ignored['ignored_users'], isEmpty);
    expect(repository.blocked, isEmpty);
    expect(repository.chatForRoom(_spamRoom), isNotNull);
  });

  test('someone blocked from another client is hidden and listed', () async {
    addDm(_spamRoom, _spammer, name: 'Pamela');
    client.accountData[kIgnoredUsersType] = sdk.BasicEvent(
      type: kIgnoredUsersType,
      content: ignoredUsersContent(null, add: [_spammer]),
    );
    final repository = repositoryFor();
    expect(repository.chatForRoom(_spamRoom), isNull);
    expect(repository.blocked.single.userId, _spammer);
    expect(repository.blocked.single.network, ChatNetwork.matrix);
  });
}
