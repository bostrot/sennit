import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/hot_path.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/chat/rich_text_view.dart';
import 'package:weft_design/weft_design.dart';

import '../support/golden_harness.dart';
import 'support/frame_work.dart';
import 'support/long_chat_repository.dart';

/// What scrolling back through a long chat costs, per bubble.
///
/// The chat is [LongChatRepository]'s: two thousand messages over two merged
/// rooms, all loaded, with photos, link previews, replies, reactions and
/// formatted text. The test scrolls back through the newest few hundred and
/// holds each bubble that comes into view to a budget of work:
///
/// - **builds, layouts and paints** per bubble, counted by [FrameWork] — a
///   bubble that rebuilds its neighbours, or a list that relays out on every
///   frame, multiplies these;
/// - **expensive calls** per bubble, counted by [HotPath] — the body parsed
///   once and the date detector run once, not once per frame;
/// - **what each expensive call costs**, averaged over every call in the
///   scroll. This is the one number that is timed, because the regression it
///   guards did no extra work, only slower work: from #135 until 3d2aa116
///   the detector compiled its patterns per message, which cost 10ms a
///   bubble on a Mac, several frames on a phone, and over 200ms in this
///   debug test. The budget is an order of magnitude above what the call
///   costs now and two below what it cost then;
/// - **nothing**, when a sync arrives that changes no message.
///
/// Budgets and how to update them: `docs/testing/performance.md`.
void main() {
  setUp(clearMessageDocumentCache);

  testWidgets('scrolling back through 2,000 messages stays within the '
      'per-bubble budget', (tester) async {
    final repo = LongChatRepository();
    final stores = WeftStores.inMemory();
    addTearDown(stores.dispose);
    await pumpWeft(
      tester,
      const ChatView(chatId: LongChatRepository.chatId),
      repository: repo,
      // With stores, so settings exist and the detector is on, as it is by
      // default in the app.
      stores: stores,
      size: const Size(412, 915),
    );
    await tester.pumpAndSettle();

    final seen = <Key>{};
    int newBubbles() {
      var fresh = 0;
      for (final element
          in find.byType(WeftSelectionLine, skipOffstage: false).evaluate()) {
        final key = element.widget.key;
        if (key != null && seen.add(key)) fresh++;
      }
      return fresh;
    }

    newBubbles();
    final pagesBefore = repo.historyReads;
    final photosBefore = repo.photosFetched;
    final fetchesBefore = repo.byteFetchCount;
    final work = FrameWork()..start();
    HotPath.record();

    final thread = find.byType(Scrollable).first;
    var bubbles = 0;
    var frames = 0;
    for (var i = 0; i < 40; i++) {
      await tester.drag(thread, const Offset(0, 600));
      for (var frame = 0; frame < 20; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        frames++;
      }
      bubbles += newBubbles();
    }
    HotPath.stop();
    final scrolled = work.summary();
    final bubbleBuilds = work.buildsOf('_MessageBubble');

    // A sync that changes no message, as most syncs are: a receipt, a
    // typing notice. Nothing on screen should build for it.
    work.reset();
    for (var i = 0; i < 5; i++) {
      repo.tick(changeOne: false);
      await tester.pump(const Duration(milliseconds: 300));
    }
    final idle = work.summary();
    final idleBubbleBuilds = work.buildsOf('_MessageBubble');
    work.stop();

    double per(int n) => n / bubbles;
    String rate(String key) => per(scrolled[key]! as int).toStringAsFixed(1);
    double avg(String name) {
      final calls = HotPath.calls(name);
      return calls == 0 ? 0 : HotPath.micros(name) / calls;
    }

    final detects = HotPath.calls('agenda.detect');
    final parses = HotPath.calls('richtext.parse');
    final photos = repo.photosFetched - photosBefore;
    final fetches = repo.byteFetchCount - fetchesBefore;
    // ignore: avoid_print
    print(
      'PERF chat_scroll {bubbles: $bubbles, frames: $frames, '
      'history_reads: ${repo.historyReads}, loaded: ${repo.loaded}, '
      'builds_per_bubble: ${rate('builds')}, '
      'layouts_per_bubble: ${rate('layouts')}, '
      'paints_per_bubble: ${rate('paints')}, '
      'bubble_builds: $bubbleBuilds, parses: $parses, detects: $detects, '
      'parse_us: ${avg('richtext.parse').round()}, '
      'detect_us: ${avg('agenda.detect').round()}, '
      'photos: $photos, photo_fetches: $fetches, '
      'idle: $idle, idle_bubble_builds: $idleBubbleBuilds}',
    );

    expect(bubbles, greaterThan(80), reason: 'the scroll reached new history');
    expect(
      repo.historyReads - pagesBefore,
      0,
      reason: 'history pages read with all ${repo.loaded} messages loaded',
    );

    // Work per bubble scrolled into view.
    expect(
      per(bubbleBuilds),
      lessThanOrEqualTo(_budget.bubbleBuildsPerBubble),
      reason: 'times each bubble built while it was scrolled into view',
    );
    expect(
      per(scrolled['builds']! as int),
      lessThanOrEqualTo(_budget.buildsPerBubble),
      reason: 'widget builds per bubble scrolled into view',
    );
    expect(
      per(scrolled['layouts']! as int),
      lessThanOrEqualTo(_budget.layoutsPerBubble),
      reason: 'render object layouts per bubble scrolled into view',
    );
    expect(
      per(scrolled['paints']! as int),
      lessThanOrEqualTo(_budget.paintsPerBubble),
      reason: 'render object paints per bubble scrolled into view',
    );

    // Expensive calls: once per message at most, however often it builds.
    expect(
      parses,
      lessThanOrEqualTo(bubbles),
      reason: 'bodies parsed for $bubbles bubbles',
    );
    expect(
      detects,
      lessThanOrEqualTo(bubbles),
      reason: 'date detector runs for $bubbles bubbles',
    );
    expect(photos, greaterThan(0), reason: 'the scroll reached photos');
    expect(
      fetches,
      lessThanOrEqualTo(photos * _budget.fetchesPerPhoto),
      reason: 'byte fetches (and so decodes) for $photos photos',
    );

    // What each one costs.
    expect(
      avg('agenda.detect'),
      lessThan(_budget.detectMicros),
      reason: 'µs the date detector takes per message, on the UI thread',
    );
    expect(
      avg('richtext.parse'),
      lessThan(_budget.parseMicros),
      reason: 'µs parsing a body takes per message, on the UI thread',
    );

    // And a sync that changed nothing costs no bubble anything.
    expect(
      idleBubbleBuilds,
      0,
      reason: 'bubbles rebuilt for syncs that changed no message',
    );
    expect(
      idle['layouts'],
      0,
      reason: 'layouts for syncs that changed no message',
    );
    expect(
      idle['paints'],
      0,
      reason: 'paints for syncs that changed no message',
    );
  });
}

/// The budgets. The counts are deterministic — the same on every run and
/// every machine — and each budget is about one and a half times what the
/// scroll measures today (the `PERF chat_scroll` line the test prints), so the
/// margin is for honest growth, a new chip on a bubble, and not for noise.
///
/// Measured on 2026-12-03: 1.08 bubble builds, 90 builds, 96 layouts and 95
/// paints per bubble; one fetch per photo; detector 0.2ms and parse 0.3ms a
/// message in a debug run on an M-series Mac, against 237ms a message for the
/// detector before 3d2aa116.
const _budget = (
  bubbleBuildsPerBubble: 1.5,
  buildsPerBubble: 140.0,
  layoutsPerBubble: 145.0,
  paintsPerBubble: 145.0,
  fetchesPerPhoto: 1,
  detectMicros: 3000.0,
  parseMicros: 3000.0,
);
