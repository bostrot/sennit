import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/features/inbox/inbox_shell.dart';
import 'package:weft_design/weft_design.dart';

import '../support/golden_harness.dart';
import '../support/load_repository.dart';
import 'support/frame_work.dart';

/// What scrolling the chat list costs, per row, and what a sync costs it.
///
/// A thousand conversations, as a heavy bridged account has. Counted rather
/// than timed, like `chat_scroll_work_test.dart`: builds, layouts and paints
/// per row that scrolls into view, and — the inbox's own regression — how
/// many rows rebuild when a sync re-emits the list. [LoadChatRepository.tick]
/// hands over a new [List] of new chat objects every time, as the Matrix
/// repository does after every sync, so a row that compares by identity
/// rebuilds for nothing.
///
/// Budgets and how to update them: `docs/testing/performance.md`.
void main() {
  testWidgets('scrolling 1,000 chats and syncing stays within the per-row '
      'budget', (tester) async {
    final repo = LoadChatRepository(chatCount: 1000, groupMessages: 60);
    await pumpWeft(
      tester,
      const InboxShell(),
      repository: repo,
      size: const Size(412, 915),
    );
    await tester.pumpAndSettle();

    final seen = <String>{};
    int newRows() {
      var fresh = 0;
      for (final element
          in find.byType(ChatTile, skipOffstage: false).evaluate()) {
        if (seen.add((element.widget as ChatTile).chat.id)) fresh++;
      }
      return fresh;
    }

    newRows();
    final work = FrameWork()..start();
    final list = find
        .ancestor(
          of: find.byType(ChatTile).first,
          matching: find.byType(Scrollable),
        )
        .first;
    var rows = 0;
    for (var i = 0; i < 30; i++) {
      await tester.drag(list, const Offset(0, -600));
      for (var frame = 0; frame < 20; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      rows += newRows();
    }
    final scrolled = work.summary();
    final tileBuilds = work.buildsOf('ChatTile');

    // Syncs that change no conversation: every row on screen stays as it is.
    work.reset();
    for (var i = 0; i < 5; i++) {
      repo.tick(changeOne: false);
      await tester.pump(const Duration(milliseconds: 300));
    }
    final quiet = work.summary();
    final quietTileBuilds = work.buildsOf('ChatTile');

    // Syncs that change one conversation each — mostly off screen, since the
    // list has been scrolled away from the top.
    work.reset();
    for (var i = 0; i < 5; i++) {
      repo.tick();
      await tester.pump(const Duration(milliseconds: 300));
    }
    final busy = work.summary();
    final busyTileBuilds = work.buildsOf('ChatTile');
    work.stop();

    final onScreen = find.byType(ChatTile, skipOffstage: false).evaluate();
    double per(int n) => n / rows;
    String rate(String key) => per(scrolled[key]! as int).toStringAsFixed(1);
    // ignore: avoid_print
    print(
      'PERF chat_list {rows: $rows, on_screen: ${onScreen.length}, '
      'builds_per_row: ${rate('builds')}, '
      'layouts_per_row: ${rate('layouts')}, '
      'paints_per_row: ${rate('paints')}, '
      'tile_builds: $tileBuilds, quiet: $quiet, '
      'quiet_tile_builds: $quietTileBuilds, busy: $busy, '
      'busy_tile_builds: $busyTileBuilds}',
    );

    expect(rows, greaterThan(150), reason: 'the scroll reached new rows');
    expect(
      per(tileBuilds),
      lessThanOrEqualTo(_budget.tileBuildsPerRow),
      reason: 'times each row built while it was scrolled into view',
    );
    expect(
      per(scrolled['builds']! as int),
      lessThanOrEqualTo(_budget.buildsPerRow),
      reason: 'widget builds per row scrolled into view',
    );
    expect(
      per(scrolled['layouts']! as int),
      lessThanOrEqualTo(_budget.layoutsPerRow),
      reason: 'render object layouts per row scrolled into view',
    );
    expect(
      per(scrolled['paints']! as int),
      lessThanOrEqualTo(_budget.paintsPerRow),
      reason: 'render object paints per row scrolled into view',
    );

    expect(
      quietTileBuilds,
      0,
      reason: 'rows rebuilt for five syncs that changed no conversation',
    );
    expect(
      quiet['builds'],
      lessThanOrEqualTo(_budget.quietBuilds),
      reason: 'widgets built for five syncs that changed no conversation',
    );
    expect(
      quiet['layouts'],
      0,
      reason: 'layouts for five syncs that changed no conversation',
    );
    expect(
      quiet['paints'],
      0,
      reason: 'paints for five syncs that changed no conversation',
    );
    expect(
      busyTileBuilds,
      lessThanOrEqualTo(_budget.busyTileBuilds),
      reason: 'rows rebuilt for five syncs that changed one conversation each',
    );
    expect(
      busy['builds'],
      lessThanOrEqualTo(_budget.busyBuilds),
      reason: 'widgets built for five syncs that changed one conversation each',
    );
  });
}

/// The budgets: about one and a half times what the test measures today (the
/// `PERF chat_list` line it prints), and deterministic. See
/// `chat_scroll_work_test.dart` for why counts and not times.
///
/// Measured on 2026-12-03: one build per row, 44 builds, 53 layouts and 57
/// paints per row; 10 builds and nothing laid out or painted for five quiet
/// syncs; no row rebuilt for five syncs that each changed one conversation,
/// but some 2,900 widgets built for them. That last one is high for what
/// changed off screen, and is budgeted where it is so it does not get worse.
const _budget = (
  tileBuildsPerRow: 1.5,
  buildsPerRow: 65.0,
  layoutsPerRow: 80.0,
  paintsPerRow: 85.0,
  quietBuilds: 20,
  busyTileBuilds: 10,
  busyBuilds: 4400,
);
