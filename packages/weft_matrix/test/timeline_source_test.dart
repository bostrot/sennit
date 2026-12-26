import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as sdk;
// Not exported from `matrix.dart`, and `Timeline` requires one: the SDK's own
// public way to a timeline is `Room.getTimeline()`, which wants a synced client
// and a homeserver. A chunk of hand-built events is the whole point here.
// ignore: implementation_imports
import 'package:matrix/src/models/timeline_chunk.dart' as sdk_chunk;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';

/// What the timeline hands the rest of the app, and what it withholds.
///
/// The tombstone filter is the whole of "a deleted message stays deleted" for a
/// message Sennit cannot redact. Removing the event from the SDK's database is
/// not enough on its own — the homeserver still has it and the next backfill
/// serves it straight back — so this is the check that the filter is applied at
/// the mapper, before anything downstream can index, notify on, or quote it.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late sdk.Room room;

  setUpAll(() async {
    final client = sdk.Client(
      'weft-timeline-test',
      database: await sdk.MatrixSdkDatabase.init(
        'weft-timeline-test',
        database: await openWeftSqfliteDatabase(inMemoryDatabasePath),
      ),
    );
    room = sdk.Room(id: '!room:example.org', client: client);
    room.setState(
      sdk.Event(
        type: sdk.EventTypes.RoomMember,
        stateKey: '@sam:example.org',
        content: const {'membership': 'join', 'displayname': 'Sam'},
        eventId: r'$member:example.org',
        senderId: '@sam:example.org',
        originServerTs: DateTime(2026, 5, 1, 9),
        room: room,
      ),
    );
  });

  sdk.Event message(String eventId, String body) => sdk.Event(
    type: sdk.EventTypes.Message,
    content: {'msgtype': 'm.text', 'body': body},
    eventId: eventId,
    senderId: '@sam:example.org',
    originServerTs: DateTime(2026, 5, 1, 10),
    room: room,
  );

  sdk.Event own(String eventId, sdk.EventStatus status) => sdk.Event(
    type: sdk.EventTypes.Message,
    content: const {'msgtype': 'm.text', 'body': 'when do you need the HDDs?'},
    eventId: eventId,
    senderId: '@me:example.org',
    originServerTs: DateTime(2026, 5, 1, 10),
    status: status,
    room: room,
  );

  MatrixTimelineSource sourceOver(
    List<sdk.Event> events, {
    Set<String> purged = const {},
    sdk.Timeline? timeline,
  }) {
    return MatrixTimelineSource(
      timeline:
          timeline ??
          sdk.Timeline(
            room: room,
            chunk: sdk_chunk.TimelineChunk(events: events),
          ),
      network: ChatNetwork.matrix,
      ownUserId: '@me:example.org',
      purgedEventIds: purged,
    );
  }

  test('every message is mapped when nothing has been purged', () {
    final source = sourceOver([
      message(r'$b:example.org', 'second'),
      message(r'$a:example.org', 'first'),
    ]);

    expect(source.loaded.map((m) => m.body), ['second', 'first']);
  });

  test('a purged event never becomes a message', () {
    final source = sourceOver(
      [
        message(r'$b:example.org', 'second'),
        message(r'$a:example.org', 'first'),
      ],
      purged: {r'$a:example.org'},
    );

    expect(source.loaded.map((m) => m.body), ['second']);
    expect(
      source.loaded.map((m) => m.eventId),
      isNot(contains(r'$a:example.org')),
      reason: 'the homeserver still holds it; this is what keeps it gone',
    );
  });

  test('a tombstone for another room does not hide anything here', () {
    // Event ids are only unique within a room, and the store answers per room
    // for exactly that reason.
    final source = sourceOver(
      [message(r'$a:example.org', 'first')],
      purged: {r'$somewhere-else:example.org'},
    );

    expect(source.loaded, hasLength(1));
  });

  // The SDK settles a send by replacing its local echo where it stands. When a
  // reply landed above it first, neither the length nor the newest event
  // moves, and the clock stayed for good — in the app and in Sennit Web, which
  // is served from this same source.
  test('a send settled in place below a newer event is seen', () {
    final timeline = sdk.Timeline(
      room: room,
      chunk: sdk_chunk.TimelineChunk(
        events: [
          message(r'$reply:example.org', 'one sec'),
          own('txn-1', sdk.EventStatus.sending),
        ],
      ),
    );
    final source = sourceOver(const [], timeline: timeline);
    expect(source.loaded.last.deliveryState, DeliveryState.sending);

    timeline.events[1] = own(r'$sent:example.org', sdk.EventStatus.sent);
    expect(source.loaded.last.eventId, r'$sent:example.org');
    expect(source.loaded.last.deliveryState, DeliveryState.sent);
  });

  test('the remote echo moves a send on to delivered', () {
    final timeline = sdk.Timeline(
      room: room,
      chunk: sdk_chunk.TimelineChunk(
        events: [own(r'$sent:example.org', sdk.EventStatus.sent)],
      ),
    );
    final source = sourceOver(const [], timeline: timeline);
    expect(source.loaded.single.deliveryState, DeliveryState.sent);

    timeline.events[0] = own(r'$sent:example.org', sdk.EventStatus.synced);
    expect(source.loaded.single.deliveryState, DeliveryState.delivered);
  });

  // A key that arrives late — shared again by the sender, answered by one of
  // the user's other devices, or restored from the backup — makes the SDK
  // decrypt the event where it stands: same id, same place, new type. The
  // bubble has to turn from "Unable to decrypt" into the picture without
  // waiting for the next message in the room.
  test('a key that arrives late turns the placeholder into the message', () {
    sdk.Event encrypted() => sdk.Event(
      type: sdk.EventTypes.Encrypted,
      content: const {
        'algorithm': sdk.AlgorithmTypes.megolmV1AesSha2,
        'ciphertext': 'AwgAEnB…',
        'session_id': 'session-1',
        'sender_key': 'curve-key',
        'device_id': 'PHONE',
      },
      eventId: r'$photo:example.org',
      senderId: '@sam:example.org',
      originServerTs: DateTime(2026, 5, 1, 10),
      room: room,
    );
    final timeline = sdk.Timeline(
      room: room,
      chunk: sdk_chunk.TimelineChunk(
        events: [message(r'$after:example.org', 'did it arrive?'), encrypted()],
      ),
    );
    final source = sourceOver(const [], timeline: timeline);
    expect(source.loaded.last.undecryptable, isTrue);

    timeline.events[1] = sdk.Event(
      type: sdk.EventTypes.Message,
      content: const {
        'msgtype': 'm.image',
        'body': 'schnarcher.jpg',
        'url': 'mxc://example.org/photo',
      },
      eventId: r'$photo:example.org',
      senderId: '@sam:example.org',
      originServerTs: DateTime(2026, 5, 1, 10),
      room: room,
    );

    final photo = source.loaded.last;
    expect(photo.eventId, r'$photo:example.org');
    expect(photo.undecryptable, isFalse);
    expect(photo.kind, MessageKind.image);
  });

  test('an unchanged timeline is not mapped again', () {
    final source = sourceOver([message(r'$a:example.org', 'first')]);
    expect(identical(source.loaded, source.loaded), isTrue);
  });

  group('calendar files next to an invitation', () {
    final start = DateTime.utc(2027, 1, 9, 17).toLocal();
    final line = bridgedCalendarInviteLine('Board games', start);
    var minute = 0;

    sdk.Event sent(
      String id,
      Map<String, Object?> content, {
      String sender = '@sam:example.org',
    }) => sdk.Event(
      type: sdk.EventTypes.Message,
      content: content,
      eventId: id,
      senderId: sender,
      originServerTs: DateTime(2027, 1, 2, 10, minute++),
      room: room,
    );
    Map<String, Object?> text(String body) => {
      'msgtype': 'm.text',
      'body': body,
    };
    Map<String, Object?> file(String name, {String? caption}) => {
      'msgtype': 'm.file',
      'body': caption ?? name,
      'filename': name,
      'url': 'mxc://example.org/ics',
      'info': {'mimetype': 'text/calendar', 'size': 200},
    };
    // Newest first, as the SDK keeps them.
    List<WeftMessage> loaded(List<sdk.Event> events) =>
        sourceOver(events.reversed.toList()).loaded;

    test('a captioned file from across a bridge is one card', () {
      final message = loaded([
        sent('a', file('Board games.ics', caption: line)),
      ]).single;
      expect(message.calendarInvite?.title, 'Board games');
      expect(message.calendarInvite?.start, start);
    });

    test('a file after the text belongs to the card', () {
      expect(
        loaded([
          sent('a', text(line)),
          sent('b', file('Board games.ics')),
        ]).map((m) => m.eventId),
        ['a'],
      );
    });

    test('other calendar files stay', () {
      expect(
        loaded([
          sent('a', text(line)),
          sent('b', file('Holidays.ics')),
          sent('c', file('Board games.ics'), sender: '@kim:example.org'),
        ]),
        hasLength(3),
      );
    });

    test('an update shows only when the edit did not come along', () {
      final moved = bridgedCalendarInviteLine(
        'Board games',
        start.add(const Duration(hours: 1)),
      );
      expect(
        loaded([
          sent('a', file('Board games.ics', caption: line)),
          sent('b', file('Board games.ics', caption: moved)),
        ]).map((m) => m.eventId),
        ['b', 'a'],
      );
      expect(
        loaded([
          sent('a', file('Board games.ics', caption: moved)),
          sent('b', file('Board games.ics', caption: moved)),
        ]).map((m) => m.eventId),
        ['a'],
      );
    });

    test('a marked file is never drawn, and is not news', () {
      final marked = sent('b', {
        ...file('Board games.ics', caption: line),
        kCalendarInviteKey: {
          'uid': 'u',
          'title': 'Board games',
          'start': start.toUtc().toIso8601String(),
        },
        kCalendarFileKey: 'u',
      });
      expect(loaded([sent('a', text('hi')), marked]), hasLength(1));
      expect(roomActivityOf(marked), isNull);
      expect(calendarInviteUpdateFrom(marked), isNull);
    });
  });
}
