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
}

const _minute = Duration(minutes: 1);
