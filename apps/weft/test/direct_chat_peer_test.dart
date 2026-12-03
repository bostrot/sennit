// ignore_for_file: invalid_use_of_visible_for_testing_member

import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/data/direct_peer.dart';
import 'package:weft/data/matrix_chat_repository.dart';
import 'package:weft_matrix/weft_matrix.dart';

/// A native Matrix DM the user has just started: one joined member, one
/// invited, and — on tuwunel — no heroes in the summary. It has to be a
/// conversation with that person, not a group of two.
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
const liphis = '@liphis:example.org';
const roomId = '!fresh:example.org';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<sdk.Client> client(String name) async => _SignedInClient(
    name,
    database: await sdk.MatrixSdkDatabase.init(
      name,
      database: await openWeftSqfliteDatabase(inMemoryDatabasePath),
    ),
  );

  sdk.Room freshDm(sdk.Client client, {bool withMembers = true}) {
    final room = sdk.Room(
      id: roomId,
      client: client,
      membership: sdk.Membership.join,
      summary: sdk.RoomSummary.fromJson({
        'm.joined_member_count': 1,
        'm.invited_member_count': 1,
      }),
    );
    if (withMembers) {
      void member(String userId, String membership, String name) =>
          room.setState(
            sdk.Event(
              type: sdk.EventTypes.RoomMember,
              stateKey: userId,
              content: {
                'membership': membership,
                'displayname': name,
                'is_direct': true,
              },
              eventId: '\$member_$userId',
              senderId: me,
              originServerTs: DateTime(2026, 12, 1, 9),
              room: room,
            ),
          );
      member(me, 'join', 'Eric');
      member(liphis, 'invite', 'liphis 💕');
    }
    return room;
  }

  test('a DM whose other side is only invited is a person', () async {
    final c = await client('fresh-dm-invited');
    c.rooms.add(freshDm(c));
    final repository = MatrixChatRepository(_OfflineSession(c));
    addTearDown(repository.dispose);

    final chat = repository.chatForRoom(roomId)!;
    expect(chat.isGroup, isFalse);
    expect(chat.title, 'liphis 💕');
    // And the merge picker has a handle to offer for it.
    final handles = repository.identityGraph.contacts().expand(
      (contact) => contact.handles,
    );
    expect(handles.map((h) => h.id), contains(liphis));
  });

  test('a room becomes a person once m.direct names it', () async {
    final c = await client('fresh-dm-mdirect');
    c.rooms.add(freshDm(c, withMembers: false));
    final repository = MatrixChatRepository(_OfflineSession(c));
    addTearDown(repository.dispose);
    // Nothing yet says who the room is with.
    expect(repository.chatForRoom(roomId)!.isGroup, isTrue);

    // `startDirectChat` writes m.direct a moment after the room arrives.
    final direct = {
      liphis: [roomId],
    };
    c.accountData['m.direct'] = sdk.BasicEvent(
      type: 'm.direct',
      content: direct,
    );
    c.onSync.add(
      sdk.SyncUpdate(
        nextBatch: 'next',
        accountData: [sdk.BasicEvent(type: 'm.direct', content: direct)],
      ),
    );
    await Future<void>.delayed(Duration.zero);
    repository.debugRebuild();

    expect(repository.chatForRoom(roomId)!.isGroup, isFalse);
  });

  group('peerFromMembers', () {
    ({String userId, Object? membership}) m(String id, String membership) =>
        (userId: id, membership: membership);

    test('counts an invited member as the peer', () {
      expect(
        peerFromMembers([m(me, 'join'), m(liphis, 'invite')], ownId: me),
        liphis,
      );
    });

    test('ignores the bridge bot and people who left', () {
      expect(
        peerFromMembers(
          [
            m(me, 'join'),
            m('@bot:example.org', 'join'),
            m('@gone:example.org', 'leave'),
            m(liphis, 'join'),
          ],
          ownId: me,
          bot: '@bot:example.org',
        ),
        liphis,
      );
    });

    test('two other people are a group', () {
      expect(
        peerFromMembers([
          m(me, 'join'),
          m(liphis, 'invite'),
          m('@anna:example.org', 'join'),
        ], ownId: me),
        isNull,
      );
    });
  });

  group('roomsWithStalePeers', () {
    test('m.direct changing touches every room', () {
      expect(
        roomsWithStalePeers(
          sdk.SyncUpdate(
            nextBatch: 'n',
            accountData: [sdk.BasicEvent(type: 'm.direct', content: {})],
          ),
        ),
        isNull,
      );
    });

    test('only rooms whose members moved', () {
      final update = sdk.SyncUpdate(
        nextBatch: 'n',
        rooms: sdk.RoomsUpdate(
          join: {
            '!summary:x': sdk.JoinedRoomUpdate(
              summary: sdk.RoomSummary.fromJson({'m.joined_member_count': 2}),
            ),
            '!member:x': sdk.JoinedRoomUpdate(
              timeline: sdk.TimelineUpdate(
                events: [
                  sdk.MatrixEvent(
                    type: sdk.EventTypes.RoomMember,
                    content: {'membership': 'join'},
                    senderId: liphis,
                    stateKey: liphis,
                    eventId: r'$join',
                    originServerTs: DateTime(2026, 12, 1),
                  ),
                ],
              ),
            ),
            '!quiet:x': sdk.JoinedRoomUpdate(
              timeline: sdk.TimelineUpdate(
                events: [
                  sdk.MatrixEvent(
                    type: sdk.EventTypes.Message,
                    content: {'body': 'hi'},
                    senderId: liphis,
                    eventId: r'$msg',
                    originServerTs: DateTime(2026, 12, 1),
                  ),
                ],
              ),
            ),
          },
        ),
      );
      expect(roomsWithStalePeers(update), {'!summary:x', '!member:x'});
    });
  });
}
