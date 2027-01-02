import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/data/room_activity.dart';
import 'package:weft_matrix/weft_matrix.dart';

/// The inbox's own clock: which message a room's row stands on — and with it
/// whether the chat still waits for the user's answer.
void main() {
  late sdk.Room room;

  setUpAll(() async {
    final client = sdk.Client(
      'weft-room-activity-test',
      database: await sdk.MatrixSdkDatabase.init(
        'weft-room-activity-test',
        database: await openWeftSqfliteDatabase(inMemoryDatabasePath),
      ),
    );
    room = sdk.Room(id: '!room:example.org', client: client);
  });

  sdk.Event message(
    String id,
    DateTime at, {
    String sender = '@whatsapp_anna:example.org',
    sdk.EventStatus status = sdk.EventStatus.synced,
    String? transactionId,
  }) => sdk.Event(
    type: sdk.EventTypes.Message,
    content: {'msgtype': 'm.text', 'body': id},
    eventId: id,
    senderId: sender,
    originServerTs: at,
    status: status,
    unsigned: transactionId == null ? null : {'transaction_id': transactionId},
    room: room,
  );

  final now = DateTime.now();
  const own = '@me:example.org';

  test('an older message from sync does not replace a newer one', () {
    final log = RoomActivityLog();
    log.record(room.id, message(r'$new', now));
    expect(log.record(room.id, message(r'$old', now.subtract(_minute))), false);
    expect(log[room.id]!.message!.eventId, r'$new');
  });

  test('an answer still sending wins over a phone clock behind the '
      "server's", () {
    final log = RoomActivityLog();
    log.record(room.id, message(r'$anna', now));
    // The SDK stamps the echo with the phone's clock, a minute behind.
    final echo = message(
      'txn1',
      now.subtract(_minute),
      sender: own,
      status: sdk.EventStatus.sending,
    );
    expect(log.record(room.id, echo), true);
    final mark = log[room.id]!.message!;
    expect(mark.eventId, 'txn1');
    expect(mark.event, same(echo));
    // Kept at the newer time: the row does not drop for being answered.
    expect(mark.at, now);

    // Seen again on the next rebuild, it stays put.
    expect(log.record(room.id, echo), false);
    expect(log[room.id]!.message!.at, now);
  });

  test('an answer waiting for the connection stays the newest', () {
    final log = RoomActivityLog();
    log.record(room.id, message(r'$anna', now));
    log.record(
      room.id,
      message(
        'txn1',
        now.subtract(_minute),
        sender: own,
        status: sdk.EventStatus.sending,
      ),
    );
    // The first try failed; the send queue retries once online.
    log.record(
      room.id,
      message(
        'txn1',
        now.subtract(_minute),
        sender: own,
        status: sdk.EventStatus.error,
      ),
    );
    expect(log[room.id]!.message!.eventId, 'txn1');
    expect(log[room.id]!.message!.at, now);
  });

  test("the server's echo takes over the answer with the server's time", () {
    final log = RoomActivityLog();
    log.record(room.id, message(r'$anna', now));
    log.record(
      room.id,
      message(
        'txn1',
        now.subtract(_minute),
        sender: own,
        status: sdk.EventStatus.sending,
      ),
    );
    final landed = now.add(const Duration(seconds: 2));
    expect(
      log.record(
        room.id,
        message(r'$mine', landed, sender: own, transactionId: 'txn1'),
      ),
      true,
    );
    expect(log[room.id]!.message!.eventId, r'$mine');
    expect(log[room.id]!.message!.at, landed);
  });

  test('an old failed echo read back from the cache does not jump ahead', () {
    final log = RoomActivityLog();
    log.record(room.id, message(r'$anna', now));
    expect(
      log.record(
        room.id,
        message(
          'txn-old',
          now.subtract(const Duration(days: 3)),
          sender: own,
          status: sdk.EventStatus.error,
        ),
      ),
      false,
    );
    expect(log[room.id]!.message!.eventId, r'$anna');
  });

  group('since when something is open', () {
    late RoomActivityLog log;
    setUp(() => log = RoomActivityLog());

    DateTime at(int minute) => now.add(_minute * minute);
    void theirs(int minute, {bool live = true}) => log.noteTurn(
      room.id,
      message('\$t$minute', at(minute)),
      own: false,
      live: live,
    );
    void mine(int minute, {sdk.EventStatus status = sdk.EventStatus.synced}) =>
        log.noteTurn(
          room.id,
          message('\$m$minute', at(minute), sender: own, status: status),
          own: true,
          live: true,
        );

    test('the first thing after the last answer', () {
      theirs(1);
      expect(log.openSince(room.id), isNull, reason: 'no answer known');
      mine(2);
      theirs(3);
      expect(log.openSince(room.id), at(3));
      theirs(4);
      expect(log.openSince(room.id), at(3));
      theirs(5);
      // No longer the last one's time, however many there are.
      expect(log.openSince(room.id)!.isBefore(at(5)), isTrue);
      mine(6);
      theirs(7);
      expect(log.openSince(room.id), at(7));
    });

    test('read back from the cache, newest first', () {
      theirs(5, live: false);
      theirs(4, live: false);
      mine(3);
      theirs(2, live: false);
      expect(log.openSince(room.id), at(4));
    });

    test('not known after a gap, or for one that came late', () {
      mine(1);
      theirs(2);
      log.forgetTurns(room.id);
      expect(log.openSince(room.id), isNull);
      theirs(3);
      expect(log.openSince(room.id), isNull);

      mine(5);
      // Sent before the answer, seen after it.
      theirs(4);
      theirs(6);
      expect(log.openSince(room.id), isNull);
    });

    test('a message still going out is no answer', () {
      theirs(1);
      mine(2, status: sdk.EventStatus.error);
      theirs(3);
      expect(log.openSince(room.id), isNull);
    });

    test('is kept over a restart', () {
      mine(1);
      theirs(2);
      final json = log[room.id]!.toJson();
      expect(RoomActivity.fromJson(json).toJson(), json);
      expect(RoomActivity.fromJson(json).turns.map((t) => t.own), [
        true,
        false,
      ]);
    });
  });
}

const _minute = Duration(minutes: 1);
