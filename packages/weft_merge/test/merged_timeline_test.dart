import 'dart:math';

import 'package:test/test.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart';

import 'support/fixtures.dart';

/// Independent oracle for the expected merge order.
///
/// Deliberately a different algorithm from the one under test: a single global
/// sort keyed on (timestamp desc, roomId asc, position-within-source asc)
/// rather than a k-way cursor walk. Agreeing answers from two different methods
/// is worth far more than a copy of the implementation.
List<WeftMessage> _referenceMerge(List<List<WeftMessage>> lists) {
  final keyed = <({WeftMessage m, String room, int index})>[];
  for (final list in lists) {
    for (var i = 0; i < list.length; i++) {
      keyed.add((m: list[i], room: list[i].roomId, index: i));
    }
  }
  keyed.sort((x, y) {
    final byTs = y.m.timestamp.compareTo(x.m.timestamp);
    if (byTs != 0) return byTs;
    final byRoom = x.room.compareTo(y.room);
    if (byRoom != 0) return byRoom;
    return x.index.compareTo(y.index);
  });
  return keyed.map((e) => e.m).toList();
}

void main() {
  group('MergedTimeline watermark', () {
    test('hides messages that a slower source could still outrank', () async {
      // WhatsApp reaches further back than Signal. Signal's unloaded history
      // could contain anything older than t=160, so nothing below 160 is safe.
      final whatsapp = InMemoryTimelineSource(
        roomId: '!wa',
        network: ChatNetwork.whatsapp,
        pageSize: 4,
        history: [
          for (var t = 100; t <= 190; t += 10)
            msg('!wa', ChatNetwork.whatsapp, t),
        ],
      );
      final signal = InMemoryTimelineSource(
        roomId: '!sg',
        network: ChatNetwork.signal,
        pageSize: 2,
        history: [
          for (var t = 105; t <= 195; t += 10)
            msg('!sg', ChatNetwork.signal, t),
        ],
      );

      final timeline = MergedTimeline(sources: [whatsapp, signal]);
      await timeline.loadMore();

      final view = timeline.view();
      expect(view.watermark, isNotNull);

      // Signal loaded 195 and 185; WhatsApp loaded 190..160.
      // Watermark is max(oldest) = max(160, 185) = 185, and it is exclusive,
      // so 185 itself is withheld for one more round.
      expect(
        view.watermark,
        DateTime.fromMillisecondsSinceEpoch(185 * 1000, isUtc: true),
      );
      expect(
        view.messages.map((m) => m.timestamp.millisecondsSinceEpoch ~/ 1000),
        [195, 190],
      );
    });

    test('exposes nothing while a source has history but no loaded page', () {
      final loaded = InMemoryTimelineSource(
        roomId: '!wa',
        network: ChatNetwork.whatsapp,
        history: [msg('!wa', ChatNetwork.whatsapp, 100)],
      );
      final untouched = InMemoryTimelineSource(
        roomId: '!sg',
        network: ChatNetwork.signal,
        history: [msg('!sg', ChatNetwork.signal, 999)],
      );

      final timeline = MergedTimeline(sources: [loaded, untouched]);
      // Nothing is primed, so no ordering claim can be made at all.
      expect(timeline.view().messages, isEmpty);
    });

    test('drops the watermark once every source is exhausted', () async {
      final a = InMemoryTimelineSource(
        roomId: '!a',
        network: ChatNetwork.whatsapp,
        pageSize: 50,
        history: [
          msg('!a', ChatNetwork.whatsapp, 10),
          msg('!a', ChatNetwork.whatsapp, 30),
        ],
      );
      final b = InMemoryTimelineSource(
        roomId: '!b',
        network: ChatNetwork.signal,
        pageSize: 50,
        history: [msg('!b', ChatNetwork.signal, 20)],
      );

      final timeline = MergedTimeline(sources: [a, b]);
      while (timeline.hasMoreHistory) {
        await timeline.loadMore();
      }

      final view = timeline.view();
      expect(view.watermark, isNull);
      expect(view.hasMoreHistory, isFalse);
      expect(
        view.messages.map((m) => m.timestamp.millisecondsSinceEpoch ~/ 1000),
        [30, 20, 10],
      );
    });
  });

  group('MergedTimeline pagination', () {
    test('pulls only from the source holding the watermark up', () async {
      // Signal is the laggard; paginating WhatsApp could not lower the
      // watermark, so it must be left alone.
      final whatsapp = InMemoryTimelineSource(
        roomId: '!wa',
        network: ChatNetwork.whatsapp,
        pageSize: 5,
        history: [
          for (var t = 100; t <= 200; t += 10)
            msg('!wa', ChatNetwork.whatsapp, t),
        ],
      );
      final signal = InMemoryTimelineSource(
        roomId: '!sg',
        network: ChatNetwork.signal,
        pageSize: 1,
        history: [
          for (var t = 100; t <= 200; t += 10)
            msg('!sg', ChatNetwork.signal, t),
        ],
      );

      final timeline = MergedTimeline(sources: [whatsapp, signal]);
      await timeline.loadMore(); // primes both
      final waCallsAfterPriming = whatsapp.loadCallCount;

      await timeline.loadMore();
      await timeline.loadMore();

      expect(signal.loadCallCount, greaterThan(1));
      expect(
        whatsapp.loadCallCount,
        waCallsAfterPriming,
        reason: 'WhatsApp is already older than the watermark',
      );
    });

    test(
      'loadMoreUntilVisibleGrowth keeps going until the view grows',
      () async {
        // Signal pages one at a time from far in the future, so several rounds
        // are needed before any new message becomes visible.
        final whatsapp = InMemoryTimelineSource(
          roomId: '!wa',
          network: ChatNetwork.whatsapp,
          pageSize: 20,
          history: [
            for (var t = 100; t <= 120; t += 10)
              msg('!wa', ChatNetwork.whatsapp, t),
          ],
        );
        final signal = InMemoryTimelineSource(
          roomId: '!sg',
          network: ChatNetwork.signal,
          pageSize: 1,
          history: [
            for (var t = 300; t <= 400; t += 10)
              msg('!sg', ChatNetwork.signal, t),
          ],
        );

        final timeline = MergedTimeline(sources: [whatsapp, signal]);
        await timeline.loadMore();
        final before = timeline.view().messages.length;

        final after = await timeline.loadMoreUntilVisibleGrowth();
        expect(after.messages.length, greaterThan(before));
      },
    );
  });

  group('MergedTimeline with a room that is no help', () {
    InMemoryTimelineSource room(String id, ChatNetwork network, int count) =>
        InMemoryTimelineSource(
          roomId: id,
          network: network,
          history: [for (var t = 0; t < count; t++) msg(id, network, t * 10)],
        );

    test('pages without a message do not end it', () async {
      final quiet = _Awkward(room('!sg', ChatNetwork.signal, 30), barren: 20);
      final timeline = MergedTimeline(
        sources: [room('!wa', ChatNetwork.whatsapp, 30), quiet],
      );
      while (timeline.hasMoreHistory) {
        final before = timeline.view().messages.length;
        final after = await timeline.loadMoreUntilVisibleGrowth();
        expect(after.messages.length, greaterThan(before));
      }
      expect(timeline.view().messages, hasLength(60));
    });

    test('one that refuses lets the others go on, and catches up', () async {
      final refusing = _Awkward(room('!sg', ChatNetwork.signal, 30));
      final timeline = MergedTimeline(
        sources: [room('!wa', ChatNetwork.whatsapp, 30), refusing],
      );
      await timeline.loadMoreUntilVisibleGrowth();
      refusing.error = const HistoryRefused('M_FORBIDDEN');
      while (timeline.hasMoreHistory) {
        await timeline.loadMoreUntilVisibleGrowth();
      }
      expect(timeline.view().incomplete, isTrue);
      expect(timeline.view().messages, hasLength(40));

      refusing.error = null;
      do {
        await timeline.loadMoreUntilVisibleGrowth(retry: true);
      } while (timeline.hasMoreHistory);
      expect(timeline.view().incomplete, isFalse);
      expect(
        timeline.view().messages.map((m) => m.eventId),
        _referenceMerge([
          for (final s in timeline.sources) s.loaded,
        ]).map((m) => m.eventId),
      );
      expect(timeline.view().messages, hasLength(60));
    });

    test('no connection is an error, and nothing is skipped for it', () async {
      final offline = _Awkward(room('!sg', ChatNetwork.signal, 30));
      final timeline = MergedTimeline(
        sources: [room('!wa', ChatNetwork.whatsapp, 30), offline],
      );
      await timeline.loadMoreUntilVisibleGrowth();
      offline.error = StateError('offline');
      await expectLater(() async {
        while (true) {
          await timeline.loadMoreUntilVisibleGrowth();
        }
      }(), throwsStateError);
      expect(timeline.view().incomplete, isFalse);
      expect(timeline.hasMoreHistory, isTrue);
      expect(
        timeline.view().messages.every(
          (m) => m.timestamp.isAfter(offline.oldestLoadedTimestamp!),
        ),
        isTrue,
      );
    });
  });

  group('MergedTimeline when the server stumbles', () {
    // Newest at the same time; Signal goes on only after a while.
    InMemoryTimelineSource room(String id, ChatNetwork network) =>
        InMemoryTimelineSource(
          roomId: id,
          network: network,
          history: [for (var t = 0; t < 60; t++) msg(id, network, t * 10)],
        );
    const pauses = [
      Duration(milliseconds: 5),
      Duration(milliseconds: 10),
      Duration(milliseconds: 20),
    ];

    Future<(MergedTimeline, _Awkward)> open() async {
      final awkward = _Awkward(room('!sg', ChatNetwork.signal));
      final timeline = MergedTimeline(
        pauses: pauses,
        sources: [room('!wa', ChatNetwork.whatsapp), awkward],
      );
      await timeline.loadMoreUntilVisibleGrowth();
      return (timeline, awkward);
    }

    List<String> reference(MergedTimeline timeline) => [
      for (final m in _referenceMerge([
        for (final s in timeline.sources) s.loaded,
      ]))
        m.eventId,
    ];

    test('it asks again by itself, a little later each time', () async {
      final (timeline, awkward) = await open();
      awkward
        ..error = const HistoryFailed('M_UNKNOWN')
        ..errors = 3
        ..asked.clear();
      await timeline.loadMoreUntilVisibleGrowth();
      expect(awkward.asked.length, greaterThanOrEqualTo(4));
      for (var i = 0; i < 3; i++) {
        expect(
          awkward.asked[i + 1] - awkward.asked[i],
          greaterThanOrEqualTo(pauses[i] - const Duration(milliseconds: 1)),
        );
      }
      expect(timeline.view().incomplete, isFalse);
      expect(timeline.view().holes, isEmpty);
    });

    test('then says where the hole is, and fills it when asked', () async {
      final (timeline, awkward) = await open();
      awkward.error = const HistoryFailed('M_UNKNOWN');
      final oldest = awkward.oldestLoadedTimestamp;
      while (timeline.hasMoreHistory) {
        await timeline.loadMoreUntilVisibleGrowth();
      }
      expect(timeline.view().holes, [
        (roomId: '!sg', network: ChatNetwork.signal, at: oldest),
      ]);
      // It fails again after one page: the hole is still there, further up.
      awkward
        ..error = const HistoryFailed('M_UNKNOWN')
        ..good = 1;
      await timeline.loadMoreUntilVisibleGrowth(retry: true);
      expect(timeline.view().holes.single.at!.isBefore(oldest!), isTrue);

      awkward.error = null;
      await timeline.loadMoreUntilVisibleGrowth(retry: true);
      expect(timeline.view().holes, isEmpty);
      expect(timeline.view().messages, hasLength(120));
      expect([
        for (final m in timeline.view().messages) m.eventId,
      ], reference(timeline));
    });

    test('and skips no room when all would fare the same', () async {
      final (timeline, awkward) = await open();
      awkward.error = const HistoryFailed('M_LIMIT_EXCEEDED', everyRoom: true);
      await expectLater(() async {
        while (true) {
          await timeline.loadMoreUntilVisibleGrowth();
        }
      }(), throwsA(isA<HistoryFailed>()));
      expect(timeline.view().holes, isEmpty);
      expect(timeline.view().incomplete, isFalse);
      expect(timeline.hasMoreHistory, isTrue);
    });

    test('and nobody is waited for who is gone', () async {
      final (timeline, awkward) = await open();
      awkward
        ..error = const HistoryFailed('M_UNKNOWN')
        ..asked.clear();
      var gone = false;
      final loading = timeline.loadMore(stop: () => gone);
      gone = true;
      await loading;
      expect(awkward.asked, hasLength(1));
      expect(timeline.view().incomplete, isFalse);
    });
  });

  group('MergedTimeline ordering', () {
    test('breaks timestamp ties deterministically', () async {
      final a = InMemoryTimelineSource(
        roomId: '!aaa',
        network: ChatNetwork.whatsapp,
        pageSize: 10,
        history: [msg('!aaa', ChatNetwork.whatsapp, 500, eventId: r'$z')],
      );
      final b = InMemoryTimelineSource(
        roomId: '!bbb',
        network: ChatNetwork.signal,
        pageSize: 10,
        history: [msg('!bbb', ChatNetwork.signal, 500, eventId: r'$a')],
      );

      final first = MergedTimeline(sources: [a, b]);
      await first.loadMore();
      final orderOne = first.view().messages.map((m) => m.roomId).toList();

      final a2 = InMemoryTimelineSource(
        roomId: '!aaa',
        network: ChatNetwork.whatsapp,
        pageSize: 10,
        history: [msg('!aaa', ChatNetwork.whatsapp, 500, eventId: r'$z')],
      );
      final b2 = InMemoryTimelineSource(
        roomId: '!bbb',
        network: ChatNetwork.signal,
        pageSize: 10,
        history: [msg('!bbb', ChatNetwork.signal, 500, eventId: r'$a')],
      );
      // Same messages, sources supplied in the opposite order.
      final second = MergedTimeline(sources: [b2, a2]);
      await second.loadMore();

      expect(second.view().messages.map((m) => m.roomId).toList(), orderOne);
    });

    test('applies per-source clock-skew correction', () async {
      // Raw timestamps say WhatsApp is newer; a +60s correction on Signal
      // flips the true order.
      final whatsapp = InMemoryTimelineSource(
        roomId: '!wa',
        network: ChatNetwork.whatsapp,
        pageSize: 10,
        history: [msg('!wa', ChatNetwork.whatsapp, 1000)],
      );
      final signal = InMemoryTimelineSource(
        roomId: '!sg',
        network: ChatNetwork.signal,
        pageSize: 10,
        history: [msg('!sg', ChatNetwork.signal, 970)],
        clockOffset: const Duration(seconds: 60),
      );

      final timeline = MergedTimeline(sources: [whatsapp, signal]);
      await timeline.loadMore();

      expect(timeline.view().messages.first.roomId, '!sg');
    });
  });

  group('MergedTimeline invariants (randomised)', () {
    // The property that actually matters: as backfill proceeds, the visible
    // timeline may only *grow downwards*. A message must never be inserted
    // above one the user has already read.
    test('the visible list only ever extends, never reorders', () async {
      final rng = Random(20260815);

      for (var trial = 0; trial < 200; trial++) {
        final sourceCount = 2 + rng.nextInt(4);
        final sources = <InMemoryTimelineSource>[];

        for (var s = 0; s < sourceCount; s++) {
          final roomId = '!room$s';
          final network = ChatNetwork.values[s % ChatNetwork.values.length];
          final count = rng.nextInt(25);
          final history = <WeftMessage>[];
          for (var i = 0; i < count; i++) {
            // Deliberately overlapping ranges and duplicate timestamps.
            final t = 1000 + rng.nextInt(60);
            history.add(msg(roomId, network, t, eventId: '\$${s}_$i'));
          }
          sources.add(
            InMemoryTimelineSource(
              roomId: roomId,
              network: network,
              history: history,
              pageSize: 1 + rng.nextInt(5),
            ),
          );
        }

        final timeline = MergedTimeline(sources: sources);
        var previous = timeline.view().messages;

        var guard = 0;
        while (timeline.hasMoreHistory && guard++ < 500) {
          await timeline.loadMore();
          final current = timeline.view().messages;

          expect(
            current.length,
            greaterThanOrEqualTo(previous.length),
            reason: 'trial $trial: the visible list shrank',
          );
          for (var i = 0; i < previous.length; i++) {
            expect(
              current[i].eventId,
              previous[i].eventId,
              reason:
                  'trial $trial: message at index $i was displaced — a '
                  'later backfill reordered already-visible history',
            );
          }
          previous = current;
        }

        // Once exhausted, the merged view must equal what an independent
        // reference merge produces from the complete, unpaginated histories.
        final expected = _referenceMerge([for (final s in sources) s.loaded]);
        expect(
          previous.map((m) => m.eventId).toList(),
          expected.map((m) => m.eventId).toList(),
          reason: 'trial $trial: final order diverged from the reference merge',
        );
      }
    });
  });
}

/// [inner] with pages that hold nothing first, or an error in place of them.
class _Awkward extends TimelineSource {
  _Awkward(this.inner, {this.barren = 0});

  final InMemoryTimelineSource inner;
  int barren;
  Object? error;

  /// How often [error] is thrown, and after how many good pages.
  int? errors;
  int good = 0;

  final List<Duration> asked = [];
  final _clock = Stopwatch()..start();

  @override
  String get roomId => inner.roomId;

  @override
  ChatNetwork get network => inner.network;

  @override
  List<WeftMessage> get loaded => inner.loaded;

  @override
  bool get hasMore => inner.hasMore;

  @override
  Future<int> loadMore({int count = 30}) async {
    asked.add(_clock.elapsed);
    if (error case final error? when good-- <= 0) {
      if (errors case final left?) {
        errors = left - 1;
        if (left <= 1) this.error = errors = null;
      }
      throw error;
    }
    if (barren-- > 0) return 0;
    return inner.loadMore(count: count);
  }
}
