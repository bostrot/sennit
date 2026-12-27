import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/chat/history_footer.dart';
import 'package:weft/features/chat/message_bubble.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart';

import 'support/golden_harness.dart';
import 'support/paged_chat.dart';

/// Reading a chat back on screen: by scrolling, by the button, and what stands
/// at its top.
void main() {
  const phone = Size(412, 915);

  List<WeftMessage> page(ChatNetwork network, int from, int count) => [
    for (var i = from; i < from + count; i++) pagedMessage(network, i),
  ];

  Future<PagedChat> open(
    WidgetTester tester,
    List<TimelineSource> sources, {
    bool group = false,
    WeftDesign design = WeftDesign.current,
    String? threadRootId,
    bool settle = true,
  }) async {
    final chat = PagedChat(sources, group: group);
    await pumpWeft(
      tester,
      ChatView(chatId: PagedChat.id, threadRootId: threadRootId),
      repository: chat,
      size: phone,
      design: design,
      settle: settle,
    );
    return chat;
  }

  ScrollPosition thread(WidgetTester tester) => tester
      .state<ScrollableState>(
        find
            .descendant(
              of: find.byType(ChatView),
              matching: find.byType(Scrollable),
            )
            .first,
      )
      .position;

  HistoryState footer(WidgetTester tester) => tester
      .widget<HistoryFooter>(find.byType(HistoryFooter, skipOffstage: false))
      .state;

  Finder text(String text) => find.text(text, findRichText: true);

  /// To the top of what is loaded.
  Future<void> toTop(WidgetTester tester) async {
    // More than once: the length of a list is an estimate until it is built.
    for (var i = 0; i < 20; i++) {
      final position = thread(tester);
      if (position.pixels >= position.maxScrollExtent) return;
      position.jumpTo(position.maxScrollExtent);
      await tester.pump();
    }
  }

  testWidgets('scrolling loads seven networks to the beginning', (
    tester,
  ) async {
    const shape = {
      ChatNetwork.matrix: (45, 6),
      ChatNetwork.whatsapp: (100, 5),
      ChatNetwork.signal: (50, 9),
      ChatNetwork.telegram: (12, 70),
      ChatNetwork.discord: (3, 100),
      ChatNetwork.instagram: (35, 9),
      ChatNetwork.slack: (1, 1),
    };
    final sources = [
      for (final MapEntry(key: n, value: (count, hours)) in shape.entries)
        InMemoryTimelineSource(
          roomId: '!${n.id}:example.org',
          network: n,
          pageSize: 15,
          history: [
            for (var i = 0; i < count; i++) pagedMessage(n, 1 + i * hours),
          ],
        ),
    ];
    final chat = await open(tester, sources);
    final seen = <String>{};
    var offers = 0;
    for (var i = 0; i < 2000; i++) {
      for (final b in tester.widgetList<MessageBubble>(
        find.byType(MessageBubble, skipOffstage: false),
      )) {
        seen.add(b.message.eventId);
      }
      final footers = find.byType(HistoryFooter);
      if (footers.evaluate().isNotEmpty) {
        final state = footer(tester);
        if (state == HistoryState.bridgedBeginning) break;
        if (state == HistoryState.more) offers++;
      }
      final position = thread(tester);
      final before = position.pixels;
      await tester.drag(find.byType(ListView), const Offset(0, 750));
      await tester.pump();
      expect(position.pixels, greaterThanOrEqualTo(before), reason: 'a jump');
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(footer(tester), HistoryState.bridgedBeginning);
    expect(offers, 0, reason: 'the reader ended at the button');
    final total = shape.values.fold(0, (n, s) => n + s.$1);
    final view = chat.timeline.view().messages;
    expect(view, hasLength(total));
    expect({for (final m in view) m.eventId}, hasLength(total));
    expect(seen, hasLength(total));
    for (var i = 1; i < view.length; i++) {
      expect(view[i].timestamp.isAfter(view[i - 1].timestamp), isFalse);
    }
    await tester.pumpAndSettle();
  });

  testWidgets('a fling that ends at the top right after a page goes on', (
    tester,
  ) async {
    final source = PagedSource(ChatNetwork.signal, [
      for (var p = 0; p < 6; p++) page(ChatNetwork.signal, 1 + p * 30, 30),
    ]);
    await open(tester, [source]);
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(ListView)),
    );
    // Within the pause between two pages, to the top and lifted there.
    for (var i = 0; i < 40; i++) {
      await gesture.moveBy(const Offset(0, 400));
      await tester.pump();
    }
    await gesture.up();
    await tester.pumpAndSettle();
    await toTop(tester);
    expect(footer(tester), isNot(HistoryState.more));
  });

  testWidgets('a tap shows at once that it works, and goes on through pages '
      'that show nothing', (tester) async {
    final source = PagedSource(ChatNetwork.signal, [
      page(ChatNetwork.signal, 1, 40),
      for (var i = 0; i < 25; i++) <WeftMessage>[],
      // Joining is not drawn in a chat with one person.
      [pagedMessage(ChatNetwork.signal, 50, joined: true)],
      page(ChatNetwork.signal, 60, 40),
      <WeftMessage>[],
    ], delay: const Duration(milliseconds: 100))..error = StateError('offline');
    await open(tester, [source]);
    await toTop(tester);
    await tester.pumpAndSettle();
    expect(find.text('Older messages could not be loaded.'), findsOneWidget);
    source.error = null;

    await tester.tap(find.text('Try again'));
    await tester.pump();
    expect(footer(tester), HistoryState.loading);
    expect(find.bySemanticsLabel('Loading older messages'), findsOneWidget);
    // Not a moment of the button in between, for as long as nothing shows.
    for (var i = 0; i < 26; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      expect(footer(tester), HistoryState.loading, reason: 'page $i');
    }
    await tester.pumpAndSettle();
    expect(source.loaded.length, 81);
  });

  testWidgets('an error is said in one line, and scrolling is no hammer', (
    tester,
  ) async {
    final source = PagedSource(ChatNetwork.whatsapp, [
      page(ChatNetwork.whatsapp, 1, 40),
      page(ChatNetwork.whatsapp, 41, 40),
    ])..error = const SocketException('offline');
    await open(tester, [source]);
    await toTop(tester);
    await tester.pumpAndSettle();
    expect(footer(tester), HistoryState.failed);
    expect(source.requests, 1);
    for (var i = 0; i < 5; i++) {
      await tester.drag(find.byType(ListView), Offset(0, i.isEven ? -90 : 90));
      await tester.pumpAndSettle();
    }
    expect(source.requests, 1);

    source.error = null;
    await toTop(tester);
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(source.loaded, hasLength(80));
    await toTop(tester);
    expect(footer(tester), HistoryState.bridgedBeginning);
  });

  testWidgets('a room that refuses is said at the top of the others', (
    tester,
  ) async {
    final refusing = PagedSource(ChatNetwork.signal, [
      page(ChatNetwork.signal, 1, 20),
      page(ChatNetwork.signal, 21, 20),
    ])..error = const HistoryRefused('M_FORBIDDEN');
    final fine = PagedSource(ChatNetwork.whatsapp, [
      for (var p = 0; p < 4; p++) page(ChatNetwork.whatsapp, 1 + p * 30, 30),
    ]);
    final chat = await open(tester, [refusing, fine]);
    for (var i = 0; i < 6; i++) {
      await toTop(tester);
      await tester.pumpAndSettle();
    }
    expect(fine.loaded, hasLength(120));
    expect(chat.timeline.view().messages, hasLength(140));
    expect(footer(tester), HistoryState.failed);

    refusing.error = null;
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(chat.timeline.view().messages, hasLength(160));
    await toTop(tester);
    expect(footer(tester), HistoryState.bridgedBeginning);
  });

  testWidgets('a hole is said where it is, and filled from there', (
    tester,
  ) async {
    final failing = PagedSource(ChatNetwork.signal, [
      page(ChatNetwork.signal, 1, 5),
      page(ChatNetwork.signal, 6, 5),
      page(ChatNetwork.signal, 11, 70),
    ], delay: const Duration(milliseconds: 50));
    final fine = PagedSource(ChatNetwork.whatsapp, [
      for (var p = 0; p < 4; p++) page(ChatNetwork.whatsapp, 1 + p * 20, 20),
    ]);
    failing.error = const HistoryFailed('M_UNKNOWN');
    final chat = await open(tester, [failing, fine], settle: false);
    // Asked again after 1, 2 and 4 seconds, and the rest waits for it.
    await tester.pump(const Duration(seconds: 1));
    await toTop(tester);
    await tester.pump(const Duration(seconds: 3));
    expect(fine.loaded, hasLength(20));
    expect(find.byType(HistoryHoleLine), findsNothing);
    await tester.pump(const Duration(seconds: 8));
    await tester.pumpAndSettle();
    expect(failing.requests, 4);
    for (var i = 0; i < 6; i++) {
      await toTop(tester);
      await tester.pumpAndSettle();
    }
    expect(fine.loaded, hasLength(80));
    expect(footer(tester), HistoryState.failed);

    // Under the message that follows it, over the last one before.
    final hole = find.byType(HistoryHoleLine, skipOffstage: false);
    for (var i = 0; i < 40 && hole.evaluate().isEmpty; i++) {
      thread(tester).jumpTo(thread(tester).pixels - 400);
      await tester.pump();
    }
    await tester.ensureVisible(hole);
    await tester.pumpAndSettle();
    expect(find.text('Some Signal messages are missing here.'), findsOneWidget);
    double top(WeftMessage m) => tester
        .getTopLeft(
          find.byWidgetPredicate(
            (w) => w is MessageBubble && w.message.eventId == m.eventId,
            skipOffstage: false,
          ),
        )
        .dy;
    final line = tester.getTopLeft(hole).dy;
    expect(top(pagedMessage(ChatNetwork.signal, 5)), greaterThan(line));
    expect(
      top(
        chat.timeline.view().messages.firstWhere(
          (m) => m.timestamp.isBefore(
            pagedMessage(ChatNetwork.signal, 5).timestamp,
          ),
        ),
      ),
      lessThan(line),
    );

    failing.error = null;
    final button = find.descendant(of: hole, matching: find.text('Try again'));
    await tester.tap(button);
    await tester.pump();
    expect(tester.widget<HistoryHoleLine>(hole).loading, isTrue);
    expect(tester.getTopLeft(hole).dy, line, reason: 'nothing moves');
    await tester.pumpAndSettle();
    expect(find.byType(HistoryHoleLine, skipOffstage: false), findsNothing);
    expect(chat.timeline.view().messages, hasLength(160));
    await toTop(tester);
    await tester.pumpAndSettle();
    expect(footer(tester), HistoryState.bridgedBeginning);
  });

  testWidgets('Try again at the top fills a hole further down and leaves the '
      'reader where they are', (tester) async {
    final failing = PagedSource(ChatNetwork.signal, [
      page(ChatNetwork.signal, 1, 5),
      page(ChatNetwork.signal, 6, 40),
      page(ChatNetwork.signal, 46, 35),
    ], delay: const Duration(milliseconds: 300));
    final fine = PagedSource(ChatNetwork.whatsapp, [
      for (var p = 0; p < 4; p++) page(ChatNetwork.whatsapp, 1 + p * 20, 20),
    ]);
    failing.error = const HistoryRefused('M_FORBIDDEN');
    await open(tester, [failing, fine], settle: false);
    await tester.pumpAndSettle();
    for (var i = 0; i < 6; i++) {
      await toTop(tester);
      await tester.pumpAndSettle();
    }
    // A little below the top, so that no edge hides a jump.
    await tester.drag(find.byType(ListView), const Offset(0, -60));
    await tester.pumpAndSettle();
    Map<String, double> places() => {
      for (final e in find.byType(MessageBubble).evaluate())
        if (tester.getRect(find.byWidget(e.widget)) case final place
            // Above the composer.
            when place.bottom > 100 && place.bottom < 840)
          (e.widget as MessageBubble).message.eventId: place.bottom,
    };
    final before = places();
    // Between those shown, rows come in above the lowest one: that is the one
    // to stay.
    final lowest = before.entries.reduce((a, b) => a.value > b.value ? a : b);
    failing.error = null;
    await tester.tap(
      find.descendant(
        of: find.byType(HistoryFooter),
        matching: find.text('Try again'),
      ),
    );
    var frames = 0;
    do {
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        places()[lowest.key],
        moreOrLessEquals(lowest.value, epsilon: 1),
        reason: 'frame $frames',
      );
    } while (++frames < 40);
    await tester.pumpAndSettle();
    expect(failing.loaded, hasLength(80));
    expect(places()[lowest.key], moreOrLessEquals(lowest.value, epsilon: 1));

    // And the way down is still whole.
    for (var i = 0; i < 200 && thread(tester).pixels > 0; i++) {
      final at = thread(tester);
      at.jumpTo((at.pixels - 600).clamp(0, double.infinity));
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(text('WhatsApp 1'), findsOneWidget);
  });

  testWidgets('a room of which nothing came is said under the newest', (
    tester,
  ) async {
    final failing = PagedSource(ChatNetwork.signal, [
      <WeftMessage>[],
      page(ChatNetwork.signal, 1, 5),
    ])..error = const HistoryRefused('M_FORBIDDEN');
    await open(tester, [
      failing,
      PagedSource(ChatNetwork.whatsapp, [page(ChatNetwork.whatsapp, 1, 20)]),
    ]);
    await tester.pumpAndSettle();
    expect(find.text('Some Signal messages are missing here.'), findsOneWidget);
    failing.error = null;
    await tester.tap(
      find.descendant(
        of: find.byType(HistoryHoleLine),
        matching: find.text('Try again'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(HistoryHoleLine), findsNothing);
    expect(text('Signal 1'), findsOneWidget);
  });

  testWidgets('the beginning is said, and what a bridge cannot bring', (
    tester,
  ) async {
    await open(tester, [
      PagedSource(ChatNetwork.matrix, [page(ChatNetwork.matrix, 1, 3)]),
    ]);
    expect(find.text('Beginning of the conversation'), findsOneWidget);
    expect(find.text('Load older messages'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await open(tester, [
      PagedSource(ChatNetwork.whatsapp, [page(ChatNetwork.whatsapp, 1, 3)]),
    ]);
    expect(
      find.text(
        'The messages in Sennit begin here. Older ones may still be in the '
        'other app.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('with Photos on, a tap goes on to the next photo', (
    tester,
  ) async {
    const net = ChatNetwork.signal;
    WeftMessage photo(int i) => pagedMessage(net, i, kind: MessageKind.image);
    final source = PagedSource(net, [
      [photo(1), ...page(net, 2, 29)],
      for (var p = 1; p < 13; p++) page(net, 1 + p * 30, 30),
      [photo(400), ...page(net, 401, 9)],
      page(net, 410, 10),
    ]);
    await open(tester, [source], design: WeftDesign.now);
    await tester.tap(find.text('Photos'));
    await tester.pumpAndSettle();
    final chosen = source.requests;
    expect(chosen, lessThanOrEqualTo(2), reason: 'choosing loads nothing');
    expect(find.byType(MessageBubble), findsOneWidget);

    await tester.tap(find.text('Load older messages'));
    await tester.pumpAndSettle();
    expect(source.loaded.map((m) => m.eventId), contains(photo(400).eventId));
    expect(source.hasMore, isTrue, reason: 'it stops at the photo');
  });

  testWidgets('above the root of a thread nothing is offered', (tester) async {
    const net = ChatNetwork.discord;
    final root = pagedMessage(net, 5);
    final source = PagedSource(net, [
      [
        pagedMessage(net, 1, threadRootId: root.eventId),
        pagedMessage(net, 2, threadRootId: root.eventId),
        root,
      ],
      page(net, 10, 30),
      page(net, 40, 30),
    ]);
    await open(tester, [source], group: true, threadRootId: root.eventId);
    expect(text('Discord 5'), findsWidgets);
    expect(find.text('Load older messages'), findsNothing);
    // The oldest message loaded is held back until the page before it is
    // there, and that is the root here.
    expect(source.requests, 1);
  });
}
