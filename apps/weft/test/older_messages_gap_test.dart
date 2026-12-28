import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_merge/weft_merge.dart';

import 'support/account_server.dart';

/// Reading back over the gaps a sync leaves when the device was away: nothing
/// may be missing in the middle, and the beginning is only said when it is
/// there. All invented.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final now = DateTime.utc(2026, 12, 20, 12);
  String roomOf(String network) => '!$network:example.org';
  String peerOf(String network) => '@${network}_1:example.org';

  late AccountServer server;
  late FakeDevice phone;
  setUp(() => server = AccountServer());
  tearDown(() => phone.close());

  void stamp(FakeRoom room, DateTime at) =>
      room.timeline.last['origin_server_ts'] = at.millisecondsSinceEpoch;

  FakeRoom chat(
    String network,
    int count, {
    Duration step = const Duration(hours: 1),
    bool encrypted = false,
  }) {
    final room = FakeRoom(
      roomOf(network),
      peer: peerOf(network),
      name: 'Sam',
      encrypted: encrypted,
      window: 10,
      gapWindow: 10,
      messages: 0,
    );
    for (var i = 0; i < count; i++) {
      room.write('\$${network}_$i');
      stamp(room, now.subtract(step * (count - i)));
    }
    return server.addRoom(room);
  }

  /// [count] messages from [first] after [now] on, of which the next sync
  /// brings the newest ten.
  void gap(
    FakeRoom room,
    String tag,
    int count, {
    Duration first = const Duration(hours: 1),
    Duration step = const Duration(hours: 1),
  }) {
    final name = room.id.substring(1).split(':').first;
    for (var i = 0; i < count - 1; i++) {
      room.write('\$${name}_$tag$i');
      stamp(room, now.add(first + step * i));
    }
    server.write(room.id, '\$${name}_${tag}last', limited: true);
    stamp(room, now.add(first + step * (count - 1)));
  }

  void live(FakeRoom room, String tag, Duration after) {
    final name = room.id.substring(1).split(':').first;
    server.write(room.id, '\$${name}_$tag');
    stamp(room, now.add(after));
  }

  /// What the server has, newest first.
  List<String> everything() {
    final all = [for (final room in server.rooms.values) ...room.timeline]
      ..sort(
        (a, b) => (b['origin_server_ts']! as int).compareTo(
          a['origin_server_ts']! as int,
        ),
      );
    return [for (final e in all) e['event_id']! as String];
  }

  List<String> shown(MergedTimeline timeline) => [
    for (final m in timeline.view().messages) m.eventId,
  ];

  void expectNoHole(MergedTimeline timeline, String when) {
    final have = shown(timeline);
    expect(have, everything().take(have.length), reason: when);
  }

  Future<void> toTheBeginning(MergedTimeline timeline, String when) async {
    var pages = 0;
    while (timeline.hasMoreHistory && pages++ < 200) {
      await timeline.loadMoreUntilVisibleGrowth();
      expectNoHole(timeline, '$when, page $pages');
    }
    expect(shown(timeline), everything(), reason: when);
  }

  Future<MergedTimeline> open(FakeRoom room) =>
      phone.repository.timelineFor(room.id);

  /// WhatsApp and Signal as one chat.
  Future<MergedTimeline> openMerged() async {
    phone = await FakeDevice.signIn(server, 'phone', verified: true);
    await phone.catchUp();
    await phone.repository.mergeHandles(peerOf('whatsapp'), peerOf('signal'));
    final merged = (await phone.chats).singleWhere((c) => c.isMerged);
    return phone.repository.timelineFor(merged.id);
  }

  group('away twice while the app was closed', () {
    for (final oldStore in [true, false]) {
      for (final encrypted in [true, false]) {
        for (final read in [0, 4, 100]) {
          final store = oldStore ? 'stored by 1.0.51' : 'stored now';
          final kind = encrypted ? 'encrypted' : 'plain';
          test('$store, $kind, $read pages read before', () async {
            final room = chat('signal', 200, encrypted: encrypted);
            phone = await FakeDevice.signIn(
              server,
              'phone',
              oldStore: oldStore,
            );
            await phone.catchUp();
            final timeline = await open(room);
            for (var i = 0; i < read && timeline.hasMoreHistory; i++) {
              await timeline.loadMoreUntilVisibleGrowth();
            }
            for (var i = 0; i < 3; i++) {
              live(room, 'live$i', Duration(minutes: i));
              await phone.catchUp();
            }
            server.offline = true;
            gap(room, 'gap', 80);
            phone = await phone.restart();
            server.historyAsked = server.contextAsked = 0;
            server.offline = false;
            await phone.catchUp();
            expect(
              server.historyAsked + server.contextAsked,
              lessThan(3),
              reason: 'starting loads no history',
            );
            await (await open(room)).loadMoreUntilVisibleGrowth();
            phone = await phone.restart();
            await phone.catchUp();
            server.offline = true;
            gap(room, 'second', 50, first: const Duration(hours: 100));
            phone = await phone.restart();
            server.offline = false;
            await phone.catchUp();
            await toTheBeginning(await open(room), 'after two gaps');

            phone = await phone.restart();
            await phone.catchUp();
            server.historyAsked = server.contextAsked = 0;
            await toTheBeginning(await open(room), 'started again');
            expect(server.historyAsked, lessThan(3));
            expect(server.contextAsked, lessThan(2));
          });
        }
      }
    }
  });

  test('a gap longer than all the room held, in an open chat', () async {
    final whatsapp = chat('whatsapp', 60);
    final signal = chat('signal', 5, step: const Duration(hours: 300));
    final timeline = await openMerged();
    await toTheBeginning(timeline, 'before');
    gap(
      whatsapp,
      'gap',
      9,
      first: const Duration(minutes: 30),
      step: const Duration(hours: 10),
    );
    gap(signal, 'gap', 50, step: const Duration(hours: 2));
    await phone.catchUp();
    expectNoHole(timeline, 'right after the gap');
    await toTheBeginning(timeline, 'after the gap');
  });

  test('a gap, then live messages, before anybody looks', () async {
    final whatsapp = chat('whatsapp', 100);
    final signal = chat('signal', 100, step: const Duration(minutes: 61));
    final timeline = await openMerged();
    await timeline.loadMoreUntilVisibleGrowth();
    gap(signal, 'gap', 50, step: const Duration(hours: 2));
    await phone.catchUp();
    for (var i = 0; i < 60; i++) {
      live(whatsapp, 'live$i', Duration(hours: 200 + i));
      live(signal, 'live$i', Duration(hours: 200 + i, minutes: 1));
      await phone.catchUp();
    }
    expectNoHole(timeline, 'looked at again');
    await toTheBeginning(timeline, 'after');
  });

  /// A page asked for before a gap, answered while the sync that brings the
  /// gap is being stored.
  Future<void> pageDuringCatchUp(FakeRoom room, MergedTimeline timeline) async {
    final held = server.historyHeld = Completer<void>();
    final page = timeline.loadMoreUntilVisibleGrowth();
    await pumpEventQueue();
    late final StreamSubscription<Object?> sub;
    sub = phone.client.onSyncStatus.stream.listen((s) {
      if (s.status == sdk.SyncStatus.processing && (s.progress ?? 0) > 0) {
        if (!held.isCompleted) held.complete();
        unawaited(sub.cancel());
      }
    });
    for (var i = 0; i < 80; i++) {
      server.write(roomOf('other$i'), '\$other${i}_new');
    }
    gap(room, 'gap', 50);
    await phone.catchUp();
    server.historyHeld = null;
    await page;
  }

  FakeRoom oneOfMany() {
    final room = chat('signal', 120);
    for (var i = 0; i < 80; i++) {
      chat('other$i', 12);
    }
    return room;
  }

  List<String> allOf(FakeRoom room) => [
    for (final e in room.timeline.reversed) e['event_id']! as String,
  ];

  Future<void> expectAllOf(FakeRoom room, MergedTimeline timeline) async {
    for (var i = 0; i < 200 && timeline.hasMoreHistory; i++) {
      await timeline.loadMoreUntilVisibleGrowth();
    }
    expect(shown(timeline), allOf(room));
  }

  for (final restart in [false, true]) {
    test('a page that arrives during a large catch-up'
        '${restart ? ', seen after a restart' : ''}', () async {
      final room = oneOfMany();
      phone = await FakeDevice.signIn(server, 'phone');
      await phone.catchUp();
      var timeline = await open(room);
      await timeline.loadMoreUntilVisibleGrowth();
      await pageDuringCatchUp(room, timeline);
      if (restart) {
        live(room, 'later', const Duration(hours: 60));
        await phone.catchUp();
        phone = await phone.restart();
        await phone.catchUp();
        timeline = await open(room);
      }
      await expectAllOf(room, timeline);
    });
  }

  test('messages read from the store before a gap are not shown after '
      'it', () async {
    final room = chat('signal', 60);
    phone = await FakeDevice.signIn(server, 'phone');
    await phone.catchUp();
    await toTheBeginning(await open(room), 'before');
    final store = phone.client.database as WeftMatrixStore;
    final sdkRoom = phone.client.getRoomById(room.id)!;
    expect(await store.getEventList(sdkRoom, start: 20), hasLength(40));
    final reading = store.getEventList(sdkRoom, start: 20);
    await store.deleteTimelineForRoom(room.id);
    expect(await reading, isEmpty);
  });

  group('nothing stored is taken away', () {
    sdk.Room sdkRoom(FakeRoom room) => phone.client.getRoomById(room.id)!;

    Future<Set<String>> held(FakeRoom room) async =>
        (await phone.client.database.getEventIdList(sdkRoom(room))).toSet();

    /// Of [ids], those whose event is not on the device any more.
    Future<List<String>> gone(FakeRoom room, Set<String> ids) async => [
      for (final id in ids)
        if (await phone.client.database.getEventById(id, sdkRoom(room)) == null)
          id,
    ];

    void cross(FakeRoom room, int fromNewest) {
      final at = room.timeline.length - fromNewest;
      final event = room.timeline.removeAt(at);
      room.timeline.insert(at - 1, event);
    }

    /// 400 messages of which the device read about 300.
    Future<FakeRoom> readBack({required bool oldStore}) async {
      final room = chat('signal', 400);
      phone = await FakeDevice.signIn(server, 'phone', oldStore: oldStore);
      await phone.catchUp();
      final timeline = await open(room);
      while (shown(timeline).length < 300) {
        await timeline.loadMoreUntilVisibleGrowth();
      }
      for (var i = 0; i < 6; i++) {
        live(room, 'live$i', Duration(minutes: i));
        await phone.catchUp();
      }
      return room;
    }

    // With the store of 1.0.51 the lost place is found again on the way.
    for (final oldStore in [true, false]) {
      final store = oldStore ? 'stored by 1.0.51' : 'stored now';
      test('$store, by an order that differs, a server that forgot or one in '
          'trouble', () async {
        final room = await readBack(oldStore: oldStore);
        // Sent while another came in: the two have it the other way round.
        for (final at in [2, 5, 40, 150, 299]) {
          cross(room, at);
        }
        // Everything but the newest 60.
        room.forgotten = room.timeline.length - 60;
        phone = await phone.restart();
        await phone.catchUp();
        final before = await held(room);
        expect(before.length, greaterThan(300));

        var timeline = await open(room);
        server.failing[room.id] = 2;
        for (var i = 0; i < 100 && timeline.hasMoreHistory; i++) {
          await timeline.loadMoreUntilVisibleGrowth(retry: true);
          expect(before.difference(await held(room)), isEmpty);
        }
        expect(timeline.hasMoreHistory, isFalse);
        expect(before.difference(shown(timeline).toSet()), isEmpty);

        phone = await phone.restart();
        await phone.catchUp();
        timeline = await open(room);
        await timeline.loadMoreUntilVisibleGrowth();
        expect(before.difference(await held(room)), isEmpty);
        expect(await gone(room, before), isEmpty);
      });

      test('$store, by a gap', () async {
        final room = await readBack(oldStore: oldStore);
        cross(room, 5);
        phone = await phone.restart();
        await phone.catchUp();
        final before = await held(room);
        final timeline = await open(room);
        await timeline.loadMoreUntilVisibleGrowth();
        gap(room, 'gap', 40);
        await phone.catchUp();
        expect(await gone(room, before), isEmpty);
        await expectAllOf(room, timeline);
        expect(before.difference(await held(room)), isEmpty);
      });
    }

    test('by a page that comes too late', () async {
      final room = oneOfMany();
      phone = await FakeDevice.signIn(server, 'phone');
      await phone.catchUp();
      final timeline = await open(room);
      await timeline.loadMoreUntilVisibleGrowth();
      final before = await held(room);
      await pageDuringCatchUp(room, timeline);
      expect(await gone(room, before), isEmpty);
      await expectAllOf(room, timeline);
      expect(before.difference(await held(room)), isEmpty);
    });

    test('but what the sender deleted for everyone stays deleted', () async {
      final room = await readBack(oldStore: false);
      const id = r'$signal_live2';
      final from = room.timeline.length;
      server.write(room.id, r'$signal_redaction');
      room.timeline[from]
        ..['type'] = 'm.room.redaction'
        ..['redacts'] = id
        ..['content'] = {'redacts': id};
      await phone.catchUp();
      phone = await phone.restart();
      await phone.catchUp();
      final timeline = await open(room);
      while (timeline.hasMoreHistory) {
        await timeline.loadMoreUntilVisibleGrowth();
      }
      expect(
        timeline.view().messages.singleWhere((m) => m.eventId == id).redacted,
        isTrue,
      );
    });
  });

  test('a server in trouble is asked for a lost place once', () async {
    final room = chat('signal', 900);
    server.forgetsPlaces = true;
    phone = await FakeDevice.signIn(server, 'phone', oldStore: true);
    await phone.catchUp();
    final first = await open(room);
    while (shown(first).length < 400) {
      await first.sources.single.loadMore(count: 100);
    }
    live(room, 'new', const Duration(hours: 1));
    await phone.catchUp();
    phone = await phone.restart();
    await phone.catchUp();
    server.contextAsked = 0;
    server.contextTrouble = true;
    await toTheBeginning(await open(room), 'the long way');
    expect(server.contextAsked, 1);
  });

  group('a passing error of the server', () {
    test('while a gap is filled leaves no hole', () async {
      final whatsapp = chat('whatsapp', 60);
      final signal = chat('signal', 60, step: const Duration(minutes: 61));
      final timeline = await openMerged();
      await toTheBeginning(timeline, 'before');
      gap(signal, 'gap', 50, step: const Duration(hours: 2));
      for (var i = 0; i < 9; i++) {
        live(whatsapp, 'live$i', Duration(hours: 5 + i * 10, minutes: 7));
      }
      await phone.catchUp();
      server.failing[signal.id] = 1;
      await toTheBeginning(timeline, 'the server is fine again');
      expect(server.failing[signal.id], 0);
    });

    test('that stays is said where the messages are missing', () async {
      chat('whatsapp', 60);
      final signal = chat('signal', 60, step: const Duration(minutes: 61));
      final timeline = await openMerged();
      server.failing[signal.id] = 4;
      while (timeline.hasMoreHistory) {
        await timeline.loadMoreUntilVisibleGrowth();
      }
      expect(server.failing[signal.id], 0, reason: 'asked three times more');
      final hole = timeline.view().holes.single;
      expect(hole.roomId, signal.id);
      expect(
        hole.at!.isAtSameMomentAs(
          now.subtract(const Duration(minutes: 61) * 10),
        ),
        isTrue,
      );
      await timeline.loadMoreUntilVisibleGrowth(retry: true);
      expect(timeline.view().holes, isEmpty);
      expectNoHole(timeline, 'asked again');
      await toTheBeginning(timeline, 'after');
    });
  });

  test('without its place a room is still read to the beginning', () async {
    final room = chat('signal', 900);
    server.forgetsPlaces = true;
    phone = await FakeDevice.signIn(server, 'phone', oldStore: true);
    await phone.catchUp();
    var timeline = await open(room);
    while (shown(timeline).length < 700) {
      await timeline.sources.single.loadMore(count: 100);
    }
    live(room, 'new', const Duration(hours: 1));
    await phone.catchUp();
    phone = await phone.restart();
    await phone.catchUp();
    timeline = await open(room);
    final source = timeline.sources.single;
    for (var i = 0; i < 400 && source.hasMore; i++) {
      await source.loadMore(count: 10);
    }
    expect(shown(timeline), everything());
  });

  test('a lost place is found with one question', () async {
    final room = chat('signal', 900, encrypted: true);
    phone = await FakeDevice.signIn(server, 'phone', oldStore: true);
    await phone.catchUp();
    var timeline = await open(room);
    while (shown(timeline).length < 700) {
      await timeline.sources.single.loadMore(count: 100);
    }
    live(room, 'new', const Duration(hours: 1));
    await phone.catchUp();
    phone = await phone.restart();
    server.historyAsked = server.contextAsked = 0;
    await phone.catchUp();
    expect(server.historyAsked + server.contextAsked, 0);
    timeline = await open(room);
    while (timeline.hasMoreHistory && shown(timeline).length < 760) {
      await timeline.loadMoreUntilVisibleGrowth();
    }
    expect(server.contextAsked, 1);
    live(room, 'new2', const Duration(hours: 2));
    await phone.catchUp();
    phone = await phone.restart();
    await phone.catchUp();
    server.contextAsked = 0;
    await toTheBeginning(await open(room), 'after');
    expect(server.contextAsked, 0);
  });

  test('old pages change neither unread nor the last message, and notify '
      'nobody', () async {
    final room = chat('signal', 200);
    phone = await FakeDevice.signIn(server, 'phone');
    await phone.catchUp();
    final told = <String>[];
    final subs = [
      phone.client.onNotification.stream.listen((e) => told.add(e.eventId)),
      phone.client.onTimelineEvent.stream.listen((e) => told.add(e.eventId)),
    ];
    final sdkRoom = phone.client.getRoomById(room.id)!;
    final before = (sdkRoom.notificationCount, sdkRoom.lastEvent?.eventId);
    await toTheBeginning(await open(room), 'all');
    expect((sdkRoom.notificationCount, sdkRoom.lastEvent?.eventId), before);
    expect(told, isEmpty);
    for (final s in subs) {
      await s.cancel();
    }
  });
}
