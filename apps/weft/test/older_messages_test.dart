import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart';

import 'support/account_server.dart';

/// Reading one person's chat back to its beginning over seven networks: the
/// real client, its database and its paging, against an offline server that
/// pages the way Synapse does. Everything in it is invented.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const networks = [
    'matrix',
    'whatsapp',
    'signal',
    'telegram',
    'discord',
    'instagram',
    'slack',
  ];
  String roomOf(String network) => '!$network:example.org';
  String peerOf(String network) =>
      network == 'matrix' ? '@sam:example.org' : '@${network}_1:example.org';

  /// Messages per room, and how many hours lie between two of them: from a
  /// year of a few to three weeks of many.
  const shape = {
    'matrix': (90, 6),
    'whatsapp': (400, 20),
    'signal': (150, 30),
    'telegram': (12, 700),
    'discord': (3, 100),
    'instagram': (60, 9),
    'slack': (1, 1),
  };
  final now = DateTime.utc(2026, 12, 20, 12);

  late AccountServer server;
  late FakeDevice phone;

  FakeRoom history(
    String network,
    int count,
    int hours, {
    int window = 10,
    List<Map<String, Object?>> Function(int i)? before,
  }) {
    final room = FakeRoom(
      roomOf(network),
      peer: peerOf(network),
      name: 'Sam',
      encrypted: false,
      window: window,
      messages: 0,
    );
    final minute = networks.indexOf(network);
    for (var i = 0; i < count; i++) {
      final at = now.subtract(
        Duration(hours: (count - i) * hours, minutes: minute),
      );
      room.timeline.addAll([...?before?.call(i), event(network, '$i', at: at)]);
    }
    return room;
  }

  Future<Chat> merged(FakeDevice device) async =>
      (await device.chats).singleWhere((c) => c.isMerged);

  Future<void> signIn({bool oldStore = false}) async {
    phone = await FakeDevice.signIn(
      server,
      'phone',
      verified: true,
      oldStore: oldStore,
    );
    await phone.catchUp();
    final present = [
      for (final n in networks)
        if (server.rooms.containsKey(roomOf(n))) n,
    ];
    for (final n in present.skip(1)) {
      await phone.repository.mergeHandles(peerOf(present.first), peerOf(n));
    }
  }

  Future<MergedTimeline> open() async =>
      phone.repository.timelineFor((await merged(phone)).id);

  /// What the server has, newest first: what the chat shows at its beginning.
  List<String> everything() {
    final all =
        [
          for (final room in server.rooms.values)
            for (final e in room.timeline)
              if (e['type'] == 'm.room.message') e,
        ]..sort(
          (a, b) => (b['origin_server_ts']! as int).compareTo(
            a['origin_server_ts']! as int,
          ),
        );
    return [for (final e in all) e['event_id']! as String];
  }

  /// Taps "Load older messages" until there is nothing more, and fails on a
  /// tap that shows nothing new.
  Future<int> tapToTheBeginning(MergedTimeline timeline) async {
    var taps = 0;
    var shown = timeline.view().messages;
    while (timeline.view().hasMoreHistory) {
      final next = (await timeline.loadMoreUntilVisibleGrowth()).messages;
      taps++;
      expect(
        [for (final m in next.take(shown.length)) m.eventId],
        [for (final m in shown) m.eventId],
        reason: 'tap $taps moved what was already there',
      );
      if (timeline.view().hasMoreHistory) {
        expect(next.length, greaterThan(shown.length), reason: 'tap $taps');
      }
      shown = next;
    }
    return taps;
  }

  List<String> shownIn(MergedTimeline timeline) => [
    for (final m in timeline.view().messages) m.eventId,
  ];

  setUp(() => server = AccountServer());
  tearDown(() => phone.close());

  void sevenRooms() {
    for (final MapEntry(key: n, value: (count, hours)) in shape.entries) {
      server.addRoom(history(n, count, hours));
    }
  }

  test('seven rooms load to the beginning, complete and in order', () async {
    sevenRooms();
    await signIn();
    final timeline = await open();
    expect(timeline.sources, hasLength(7));
    await tapToTheBeginning(timeline);
    expect(shownIn(timeline), everything());
  });

  // What an install up to 1.0.51 has stored is a lost place in every room, and
  // the update has to find it again.
  for (final oldStore in [true, false]) {
    final store = oldStore ? 'stored by 1.0.51' : 'stored now';
    test('every tap shows something after a restart, $store', () async {
      sevenRooms();
      await signIn(oldStore: oldStore);
      // Read back a good way, then a message lands in each room.
      final before = await open();
      for (var i = 0; i < 12; i++) {
        await before.loadMoreUntilVisibleGrowth();
      }
      for (final n in networks) {
        final room = server.rooms[roomOf(n)]!;
        server.write(room.id, '\$new_$n');
        room.timeline.last['origin_server_ts'] = now
            .add(Duration(minutes: networks.indexOf(n)))
            .millisecondsSinceEpoch;
      }
      await phone.catchUp();
      phone = await phone.restart();
      await phone.catchUp();

      final timeline = await open();
      await tapToTheBeginning(timeline);
      expect(shownIn(timeline), everything());
    });

    test('one encrypted bridged group after a restart, $store', () async {
      final room = FakeRoom(
        roomOf('signal'),
        peer: peerOf('signal'),
        name: 'Hiking group',
        window: 10,
        messages: 0,
      );
      for (var i = 0; i < 300; i++) {
        // No key for any of it: a placeholder each, and each has to be there.
        room.write('\$group_$i');
      }
      server.addRoom(room);
      phone = await FakeDevice.signIn(server, 'phone', oldStore: oldStore);
      await phone.catchUp();
      final before = await phone.repository.timelineFor(room.id);
      for (var i = 0; i < 5; i++) {
        await before.loadMoreUntilVisibleGrowth();
      }
      server.write(room.id, '\$group_new');
      await phone.catchUp();
      phone = await phone.restart();
      await phone.catchUp();
      server.historySent.clear();

      final timeline = await phone.repository.timelineFor(room.id);
      await tapToTheBeginning(timeline);
      expect(shownIn(timeline), [
        for (final e in room.timeline.reversed) e['event_id'],
      ]);
      // 301 messages, 160 or more of them on the device: but for the page
      // that shows the place is lost, those are not fetched again. What 1.0.51
      // stored is compared with the server's once, which is two pages here.
      expect(server.historySent[room.id], lessThan(oldStore ? 400 : 200));
    });
  }

  test('a room without any events does not hold the others back', () async {
    server
      ..addRoom(history('whatsapp', 120, 5))
      ..addRoom(history('signal', 0, 1));
    await signIn();
    final timeline = await open();
    await tapToTheBeginning(timeline);
    expect(shownIn(timeline), everything());
  });

  test('a room that refuses does not stop the others, and says so', () async {
    server
      ..addRoom(history('whatsapp', 120, 5))
      ..addRoom(history('signal', 120, 7))
      ..addRoom(history('telegram', 200, 3));
    await signIn();
    server.refusing.add(roomOf('signal'));
    final timeline = await open();
    await tapToTheBeginning(timeline);
    expect(timeline.view().incomplete, isTrue);
    final all = everything();
    expect(shownIn(timeline), [
      for (final id in all)
        if (!id.startsWith(r'$signal') || int.parse(id.split('_').last) >= 110)
          id,
    ]);

    // It answers again: what was missing comes to its place.
    server.refusing.clear();
    await timeline.loadMoreUntilVisibleGrowth(retry: true);
    expect(timeline.view().incomplete, isFalse);
    while (timeline.hasMoreHistory) {
      await timeline.loadMoreUntilVisibleGrowth();
    }
    expect(shownIn(timeline), all);
  });

  test('one tap goes through hundreds of events that show nothing', () async {
    server
      ..addRoom(history('whatsapp', 40, 30))
      ..addRoom(
        history(
          'signal',
          40,
          30,
          // 500 reactions between two messages, and only state before others.
          before: (i) => [
            if (i == 25)
              for (var r = 0; r < 500; r++)
                event(
                  'signal',
                  'reaction_$r',
                  at: now.subtract(
                    Duration(hours: 15 * 30 + 1, seconds: 500 - r),
                  ),
                  type: 'm.reaction',
                  content: {
                    'm.relates_to': {
                      'rel_type': 'm.annotation',
                      'event_id': r'$signal_24',
                      'key': '$r',
                    },
                  },
                ),
            if (i == 10)
              for (var r = 0; r < 60; r++)
                event(
                  'signal',
                  'topic_$r',
                  at: now.subtract(
                    Duration(hours: 30 * 30 + 1, seconds: 60 - r),
                  ),
                  type: 'm.room.topic',
                  stateKey: '',
                  content: {'topic': '$r'},
                ),
          ],
        ),
      );
    await signIn();
    final timeline = await open();
    await tapToTheBeginning(timeline);
    expect(shownIn(timeline), everything());
  });

  test('a room whose newest events show nothing hides no other', () async {
    server.addRoom(history('whatsapp', 40, 5));
    final signal = server.addRoom(history('signal', 0, 1));
    for (var r = 0; r < 40; r++) {
      signal.timeline.add(
        event(
          'signal',
          'topic_$r',
          at: now.subtract(Duration(days: 60, minutes: 50 - r)),
          type: 'm.room.topic',
          stateKey: '',
          content: {'topic': '$r'},
        ),
      );
    }
    await signIn();
    final timeline = await open();
    // Before anything is loaded: the topics are older than these messages.
    expect(timeline.view().messages, isNotEmpty);
    await tapToTheBeginning(timeline);
    expect(shownIn(timeline), everything());
  });

  test(
    'a gap in the sync is filled, also while a page is on its way',
    () async {
      server
        ..addRoom(history('whatsapp', 100, 5))
        ..addRoom(history('signal', 100, 5));
      await signIn();
      final timeline = await open();
      await timeline.loadMoreUntilVisibleGrowth();
      final room = server.rooms[roomOf('signal')]!;

      final held = server.historyHeld = Completer<void>();
      final page = timeline.loadMoreUntilVisibleGrowth();
      await pumpEventQueue();
      for (var i = 0; i < 40; i++) {
        room.timeline.add(
          event('signal', 'gap_$i', at: now.add(Duration(minutes: i))),
        );
      }
      server.write(room.id, r'$signal_last', limited: true);
      room.timeline.last['origin_server_ts'] = now
          .add(const Duration(hours: 2))
          .millisecondsSinceEpoch;
      await phone.catchUp();
      held.complete();
      server.historyHeld = null;
      await page;

      while (timeline.hasMoreHistory) {
        await timeline.loadMoreUntilVisibleGrowth();
      }
      expect(shownIn(timeline), everything());
    },
  );

  test('a last page without a token is not thrown away', () async {
    server.addRoom(history('whatsapp', 47, 5));
    server.endsWithoutToken = true;
    phone = await FakeDevice.signIn(server, 'phone');
    await phone.catchUp();
    final timeline = await phone.repository.timelineFor(roomOf('whatsapp'));
    await tapToTheBeginning(timeline);
    expect(shownIn(timeline), everything());
  });

  test('a message waiting to be sent does not hide an older one', () async {
    final room = server.addRoom(history('whatsapp', 90, 5));
    phone = await FakeDevice.signIn(server, 'phone');
    await phone.catchUp();
    final first = await phone.repository.timelineFor(room.id);
    await tapToTheBeginning(first);
    phone = await phone.restart();
    // The app starts with one unsent message in the room.
    await phone.client.database.storeEventUpdate(
      room.id,
      sdk.Event(
        type: 'm.room.message',
        content: {'msgtype': 'm.text', 'body': 'waiting'},
        eventId: 'waiting',
        senderId: accountUser,
        originServerTs: now.add(const Duration(hours: 1)),
        status: sdk.EventStatus.error,
        room: phone.client.getRoomById(room.id)!,
      ),
      sdk.EventUpdateType.timeline,
      phone.client,
    );
    await phone.catchUp();
    final timeline = await phone.repository.timelineFor(room.id);
    await tapToTheBeginning(timeline);
    expect(shownIn(timeline), ['waiting', ...everything()]);
  });

  test('a room that replaced another ends at its own beginning', () async {
    // The older room is a chat of its own; what this shows is that the newer
    // one does not go on offering messages it does not have.
    final room = history('whatsapp', 35, 5);
    room.timeline.insert(
      0,
      event(
        'whatsapp',
        'create',
        at: now.subtract(const Duration(days: 30)),
        type: 'm.room.create',
        stateKey: '',
        content: {
          'room_version': '12',
          'predecessor': {'room_id': '!earlier:example.org'},
        },
      ),
    );
    server.addRoom(room);
    phone = await FakeDevice.signIn(server, 'phone');
    await phone.catchUp();
    final timeline = await phone.repository.timelineFor(room.id);
    await tapToTheBeginning(timeline);
    expect(shownIn(timeline), everything());
    expect(timeline.view().hasMoreHistory, isFalse);
  });

  test('two readers of one chat both get the page', () async {
    server.addRoom(history('whatsapp', 100, 5));
    phone = await FakeDevice.signIn(server, 'phone');
    await phone.catchUp();
    final timeline = await phone.repository.timelineFor(roomOf('whatsapp'));
    final grown = await Future.wait([
      timeline.loadMoreUntilVisibleGrowth(),
      timeline.loadMoreUntilVisibleGrowth(),
    ]);
    expect([
      for (final v in grown) v.messages.length,
    ], everyElement(greaterThan(10)));
  });
}

/// An invented event of [network]'s room.
Map<String, Object?> event(
  String network,
  String id, {
  required DateTime at,
  String type = 'm.room.message',
  String? sender,
  Map<String, Object?>? content,
  String? stateKey,
}) => {
  'type': type,
  'sender':
      sender ??
      (network == 'matrix' ? '@sam:example.org' : '@${network}_1:example.org'),
  'event_id': '\$${network}_$id',
  'origin_server_ts': at.millisecondsSinceEpoch,
  'content': content ?? {'msgtype': 'm.text', 'body': '$network $id'},
  'state_key': ?stateKey,
};
