import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/chat/rich_text_view.dart';
import 'package:weft/services/attachments/attachment_byte_cache.dart';
import 'package:weft/services/attachments/chat_prefetch.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_merge/weft_merge.dart';

import 'support/golden_harness.dart';
import 'support/load_repository.dart';

/// What a prefetched chat saves when it is opened.
///
/// A room read cold from the database is modelled as [_coldOpen] of waiting,
/// paid once per room as the Matrix repository pays it: after that the
/// timeline is kept. Time is the test's virtual clock, so the numbers are the
/// waits removed, not the speed of the debug-mode JIT. Each run prints one
/// `PREFETCH {…}` line, which is where the numbers in the change came from.
const _coldOpen = Duration(milliseconds: 300);

class _ColdRepository extends LoadChatRepository {
  _ColdRepository()
    : super(chatCount: 12, groupMessages: 400, cachesTimelines: true);

  final _warm = <String>{};

  @override
  Future<MergedTimeline> timelineFor(String chatId) async {
    if (_warm.add(chatId)) await Future<void>.delayed(_coldOpen);
    return super.timelineFor(chatId);
  }
}

void main() {
  setUp(clearMessageDocumentCache);

  Finder bubbles() => find.descendant(
    of: find.byType(ChatView),
    matching: find.byType(WeftSelectionLine),
  );

  /// Virtual milliseconds from opening the chat to its first bubble, and the
  /// history pages the open asked for.
  Future<({int ms, int pages})> open(
    WidgetTester tester,
    _ColdRepository repo,
  ) async {
    final pagesBefore = repo.pages;
    await pumpWeft(
      tester,
      const ChatView(chatId: LoadChatRepository.groupChatId),
      repository: repo,
      size: const Size(412, 915),
      settle: false,
    );
    // The harness pumps a frame and 50 ms: the first reading's resolution.
    var ms = 50;
    while (bubbles().evaluate().isEmpty && ms < 5000) {
      await tester.pump(const Duration(milliseconds: 10));
      ms += 10;
    }
    await tester.pumpAndSettle();
    return (ms: ms, pages: repo.pages - pagesBefore);
  }

  void report(String scenario, Map<String, Object> numbers) =>
      // ignore: avoid_print
      print('PREFETCH $scenario $numbers');

  testWidgets('a cold chat waits for its room', (tester) async {
    final cold = await open(tester, _ColdRepository());
    report('cold_open', {'ms_to_first_message': cold.ms, 'pages': cold.pages});
    expect(cold.ms, greaterThanOrEqualTo(_coldOpen.inMilliseconds));
  });

  testWidgets('a prefetched chat opens without waiting', (tester) async {
    final repo = _ColdRepository();
    final prefetcher = ChatPrefetcher(
      repository: repo,
      byteCache: AttachmentByteCache(),
      mode: () => MediaPrefetch.always,
      autoDownload: () => true,
      metered: () async => false,
      batteryLow: () async => false,
      pause: Duration.zero,
    );
    PrefetchReport? done;
    final run = prefetcher.run();
    unawaited(run.then((r) => done = r));
    for (var i = 0; i < 400 && done == null; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await run;
    expect(done?.chats, greaterThan(0));
    final pagesBefore = repo.pages;

    final warm = await open(tester, repo);
    report('prefetched_open', {
      'ms_to_first_message': warm.ms,
      'pages': warm.pages,
      'prefetch_pages': pagesBefore,
    });
    expect(warm.ms, lessThan(_coldOpen.inMilliseconds));
    expect(warm.ms, lessThanOrEqualTo(50), reason: 'the first frame, no wait');
  });
}
