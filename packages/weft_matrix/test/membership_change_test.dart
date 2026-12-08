import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';

/// Who joined, left, was added or removed: which member events become a line
/// in the group, and what the line names.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late sdk.Room room;
  const me = '@me:example.org';
  const anna = '@whatsapp_491511111:example.org';
  const ben = '@whatsapp_491512222:example.org';
  const bot = '@whatsappbot:example.org';

  setUpAll(() async {
    final client = sdk.Client(
      'weft-membership-test',
      database: await sdk.MatrixSdkDatabase.init(
        'weft-membership-test',
        database: await openWeftSqfliteDatabase(inMemoryDatabasePath),
      ),
    );
    room = sdk.Room(id: '!group:example.org', client: client);
    for (final member in const [
      (me, 'Me'),
      (anna, 'Anna (WA)'),
      (ben, 'Ben (WA)'),
      (bot, 'WhatsApp bridge bot'),
    ]) {
      room.setState(
        sdk.Event(
          type: sdk.EventTypes.RoomMember,
          stateKey: member.$1,
          content: {'membership': 'join', 'displayname': member.$2},
          eventId: '\$member${member.$1}',
          senderId: member.$1,
          originServerTs: DateTime(2026, 12, 1, 9),
          room: room,
        ),
      );
    }
  });

  WeftMessage? map({
    required String target,
    required String sender,
    required Map<String, Object?> content,
    Map<String, Object?>? prev,
    Map<String, Object?>? unsigned,
    ChatNetwork network = ChatNetwork.whatsapp,
  }) => mapMembershipChange(
    sdk.Event(
      type: sdk.EventTypes.RoomMember,
      stateKey: target,
      content: content,
      prevContent: prev,
      unsigned: unsigned,
      eventId: r'$change',
      senderId: sender,
      originServerTs: DateTime(2026, 12, 1, 10),
      room: room,
    ),
    network: network,
    ownUserId: me,
  );

  test('a ghost joining on its own is "joined", named as the contact', () {
    final line = map(
      target: ben,
      sender: ben,
      content: {'membership': 'join', 'displayname': 'Ben (WA)'},
    );
    expect(line, isNotNull);
    expect(line!.isNetworkNotice, isTrue);
    expect(line.isMembershipChange, isTrue);
    expect(
      line.membershipChange,
      const MembershipChange(
        kind: MembershipChangeKind.joined,
        targetId: ben,
        targetName: 'Ben',
      ),
    );
  });

  test('somebody inviting a ghost in a bridged group "added" them', () {
    final change = map(
      target: ben,
      sender: anna,
      content: {'membership': 'invite', 'displayname': 'Ben (WA)'},
    )?.membershipChange;
    expect(change?.kind, MembershipChangeKind.added);
    expect(change?.actorId, anna);
    expect(change?.actorName, 'Anna');
    expect(change?.targetName, 'Ben');
  });

  test('the join after somebody added a ghost says nothing more', () {
    expect(
      map(
        target: ben,
        sender: ben,
        content: {'membership': 'join'},
        prev: {'membership': 'invite'},
        unsigned: {'prev_sender': anna},
      ),
      isNull,
    );
  });

  test('a Matrix invitation is "invited"', () {
    final change = map(
      target: '@carol:example.org',
      sender: '@dave:example.org',
      content: {'membership': 'invite', 'displayname': 'Carol'},
      network: ChatNetwork.matrix,
    )?.membershipChange;
    expect(change?.kind, MembershipChangeKind.invited);
    expect(change?.targetName, 'Carol');
  });

  test('leaving, being removed and declining', () {
    expect(
      map(
        target: ben,
        sender: ben,
        content: {'membership': 'leave'},
        prev: {'membership': 'join', 'displayname': 'Ben (WA)'},
      )?.membershipChange,
      const MembershipChange(
        kind: MembershipChangeKind.left,
        targetId: ben,
        targetName: 'Ben',
      ),
    );
    final removed = map(
      target: ben,
      sender: anna,
      content: {'membership': 'leave'},
      prev: {'membership': 'join', 'displayname': 'Ben (WA)'},
    )?.membershipChange;
    expect(removed?.kind, MembershipChangeKind.removed);
    expect(removed?.actorName, 'Anna');
    expect(
      map(
        target: ben,
        sender: ben,
        content: {'membership': 'leave'},
        prev: {'membership': 'invite'},
      )?.membershipChange?.kind,
      MembershipChangeKind.declined,
    );
  });

  test('a bridge bot taking a ghost out reads as them leaving', () {
    final change = map(
      target: ben,
      sender: bot,
      content: {'membership': 'leave'},
      prev: {'membership': 'join'},
    )?.membershipChange;
    expect(change?.kind, MembershipChangeKind.left);
    expect(change?.actorId, isNull);
  });

  test('a ban names who banned', () {
    final change = map(
      target: ben,
      sender: anna,
      content: {'membership': 'ban'},
      prev: {'membership': 'join'},
    )?.membershipChange;
    expect(change?.kind, MembershipChangeKind.banned);
    expect(change?.actorId, anna);
  });

  test('a new name is a line; a new picture is not', () {
    final renamed = map(
      target: ben,
      sender: ben,
      content: {'membership': 'join', 'displayname': 'Benjamin (WA)'},
      prev: {'membership': 'join', 'displayname': 'Ben (WA)'},
    )?.membershipChange;
    expect(renamed?.kind, MembershipChangeKind.renamed);
    expect(renamed?.targetName, 'Ben');
    expect(renamed?.newName, 'Benjamin');

    expect(
      map(
        target: ben,
        sender: ben,
        content: {
          'membership': 'join',
          'displayname': 'Ben (WA)',
          'avatar_url': 'mxc://example.org/new',
        },
        prev: {'membership': 'join', 'displayname': 'Ben (WA)'},
      ),
      isNull,
    );
    // Only the network tag changed: the same name to a reader.
    expect(
      map(
        target: ben,
        sender: ben,
        content: {'membership': 'join', 'displayname': 'Ben'},
        prev: {'membership': 'join', 'displayname': 'Ben (WA)'},
      ),
      isNull,
    );
  });

  test('no line for the user, the bridge bot or a bot invitation', () {
    expect(
      map(target: me, sender: me, content: {'membership': 'join'}),
      isNull,
    );
    expect(
      map(target: bot, sender: bot, content: {'membership': 'join'}),
      isNull,
    );
    expect(
      map(target: ben, sender: bot, content: {'membership': 'invite'}),
      isNull,
    );
  });

  test('a message is never a membership line', () {
    expect(
      mapMembershipChange(
        sdk.Event(
          type: sdk.EventTypes.Message,
          content: const {'msgtype': 'm.text', 'body': 'hi'},
          eventId: r'$msg',
          senderId: ben,
          originServerTs: DateTime(2026, 12, 1, 10),
          room: room,
        ),
        network: ChatNetwork.whatsapp,
        ownUserId: me,
      ),
      isNull,
    );
  });

  test('mapEvent, which notifications and previews use, ignores them', () {
    expect(
      mapEvent(
        sdk.Event(
          type: sdk.EventTypes.RoomMember,
          stateKey: ben,
          content: const {'membership': 'join'},
          eventId: r'$join',
          senderId: ben,
          originServerTs: DateTime(2026, 12, 1, 10),
          room: room,
        ),
        network: ChatNetwork.whatsapp,
        ownUserId: me,
      ),
      isNull,
    );
  });
}
