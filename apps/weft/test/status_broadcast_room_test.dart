// ignore_for_file: invalid_use_of_visible_for_testing_member

import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/data/direct_peer.dart';
import 'package:weft/data/matrix_chat_repository.dart';
import 'package:weft/services/status/status_feed.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';

/// mautrix-whatsapp's status broadcast as it is the day after the bridge made
/// it: the bot, the user, and the one contact who has posted a status since.
/// Three members is exactly what a bridged DM looks like, and the room was
/// taken for a chat with that contact — titled and merged as them, with a
/// composer whose every message the bridge refused.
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
const bot = '@whatsappbot:example.org';
const poster = '@whatsapp_lid-111:example.org';
const posterPhone = '@whatsapp_4915111111111:example.org';
const statusRoomId = '!status:example.org';
const dmRoomId = '!dm:example.org';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<sdk.Client> client(String name) async => _SignedInClient(
    name,
    database: await sdk.MatrixSdkDatabase.init(
      name,
      database: await openWeftSqfliteDatabase(inMemoryDatabasePath),
    ),
  );

  void state(
    sdk.Room room,
    String type,
    Map<String, Object?> content, {
    String stateKey = '',
    String sender = bot,
  }) => room.setState(
    sdk.Event(
      type: type,
      stateKey: stateKey,
      content: content,
      eventId: '\$${type}_$stateKey',
      senderId: sender,
      originServerTs: DateTime(2026, 12, 2, 9),
      room: room,
    ),
  );

  void member(sdk.Room room, String userId, String name) => state(
    room,
    sdk.EventTypes.RoomMember,
    {'membership': 'join', 'displayname': name},
    stateKey: userId,
    sender: userId,
  );

  sdk.Room bridged(
    sdk.Client client,
    String id, {
    String? name,
    String? channel,
    required String peer,
  }) {
    final room = sdk.Room(
      id: id,
      client: client,
      membership: sdk.Membership.join,
      summary: sdk.RoomSummary.fromJson({
        'm.joined_member_count': 3,
        'm.invited_member_count': 0,
      }),
    );
    state(room, 'm.bridge', {
      'bridgebot': bot,
      'protocol': {'id': 'whatsapp', 'displayname': 'WhatsApp'},
      'channel': ?(channel == null ? null : {'id': channel}),
    }, stateKey: 'whatsapp://$id');
    if (name != null) state(room, sdk.EventTypes.RoomName, {'name': name});
    member(room, me, 'Eric');
    member(room, bot, 'WhatsApp bridge bot');
    member(room, peer, 'Tanja (WA)');
    return room;
  }

  sdk.Room statusRoom(sdk.Client c, {bool withChannel = true}) => bridged(
    c,
    statusRoomId,
    name: 'WhatsApp Status Broadcast',
    channel: withChannel ? 'status@broadcast' : null,
    peer: poster,
  );

  test('a status broadcast with one poster is not a chat with them', () async {
    final c = await client('status-one-poster');
    c.rooms.add(statusRoom(c));
    final repository = MatrixChatRepository(_OfflineSession(c));
    addTearDown(repository.dispose);

    final chat = repository.chatForRoom(statusRoomId)!;
    expect(chat.isGroup, isTrue);
    expect(chat.contactId, isNull);
    expect(chat.title, 'WhatsApp Status Broadcast');
    // Which is what keeps it out of the inbox and in the status rings.
    expect(isStatusBroadcastChat(chat), isTrue);
    expect(
      repository.identityGraph.contacts().expand((c) => c.handles),
      isEmpty,
    );
  });

  test('a stored handle naming the status room merges nothing', () async {
    final c = await client('status-stale-handle');
    c.rooms
      ..add(statusRoom(c))
      ..add(bridged(c, dmRoomId, peer: posterPhone));
    final repository = MatrixChatRepository(_OfflineSession(c));
    addTearDown(repository.dispose);

    // Written by a build that took the status room for a DM with the poster,
    // then merged with the poster's real chat, as the merge scorer does for
    // two ghosts of one contact.
    repository.identityGraph.upsertHandle(
      const NetworkHandle(
        id: poster,
        network: ChatNetwork.whatsapp,
        remoteId: 'lid-111',
        matrixUserId: poster,
        roomId: statusRoomId,
        displayName: 'Tanja',
      ),
    );
    await repository.mergeHandles(poster, posterPhone);

    expect(repository.chatForRoom(statusRoomId)!.id, statusRoomId);
    expect(repository.chatForRoom(dmRoomId)!.roomIds, [dmRoomId]);
  });

  group('isStatusBroadcastRoom', () {
    test('by the bridge channel', () async {
      final c = await client('status-by-channel');
      final room = bridged(
        c,
        statusRoomId,
        channel: 'status@broadcast',
        peer: poster,
      );
      expect(isStatusBroadcastRoom(room), isTrue);
    });

    test('by the name, for a bridge that sets no channel', () async {
      final c = await client('status-by-name');
      expect(isStatusBroadcastRoom(statusRoom(c, withChannel: false)), isTrue);
    });

    test('not a DM', () async {
      final c = await client('status-not-dm');
      expect(
        isStatusBroadcastRoom(bridged(c, dmRoomId, peer: poster)),
        isFalse,
      );
    });
  });
}
