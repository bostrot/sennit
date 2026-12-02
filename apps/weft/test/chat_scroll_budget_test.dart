import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/chat/rich_text_view.dart';
import 'package:weft_design/weft_design.dart';

import 'support/golden_harness.dart';
import 'support/load_repository.dart';

/// What a bubble costs the frame that scrolls it into view.
///
/// Timed, unlike its neighbours in `chat_switch_load_test.dart`, because the
/// regression this guards was not more work counted but the same work made
/// slow: every text bubble runs the date detector as it is first built, and
/// when that started compiling its patterns per message, a bubble cost a
/// tenth of a second in a debug test and several frames on a phone. Nothing a
/// count of bubbles, pages or rebuilds would have shown.
///
/// The budget is a debug-mode number with a wide margin either side: well
/// above what a bubble costs here now, an order of magnitude below what it
/// cost then. `integration_test/perf/perf_test.dart` has the profile-mode
/// frame times.
void main() {
  setUp(clearMessageDocumentCache);

  testWidgets('scrolling back through a long group builds each bubble within '
      'the budget', (tester) async {
    final repo = LoadChatRepository(
      chatCount: 20,
      groupMessages: 1500,
      groupMembers: 40,
      preloaded: 1500,
    );
    await pumpWeft(
      tester,
      const ChatView(chatId: LoadChatRepository.groupChatId),
      repository: repo,
      // With stores, so settings exist and the detector is on, as it is by
      // default in the app.
      stores: WeftStores.inMemory(),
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
    final thread = find.byType(Scrollable).first;
    final clock = Stopwatch();
    var built = 0;
    var slowest = Duration.zero;
    for (var i = 0; i < 16; i++) {
      await tester.drag(thread, const Offset(0, 600));
      for (var frame = 0; frame < 20; frame++) {
        final before = clock.elapsed;
        clock.start();
        await tester.pump(const Duration(milliseconds: 16));
        clock.stop();
        final took = clock.elapsed - before;
        if (took > slowest) slowest = took;
      }
      built += newBubbles();
    }

    final perBubble = clock.elapsedMicroseconds / 1000 / built;
    // ignore: avoid_print
    print(
      'SCROLL {bubbles: $built, ms_per_bubble: '
      '${perBubble.toStringAsFixed(1)}, slowest_frame_ms: '
      '${slowest.inMilliseconds}}',
    );
    expect(built, greaterThan(50), reason: 'the scroll reached new history');
    expect(
      perBubble,
      lessThan(60),
      reason: 'milliseconds of frame time per bubble scrolled into view',
    );
  });
}
