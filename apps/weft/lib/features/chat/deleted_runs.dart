/// Several deleted messages in a row, drawn as one quiet line.
///
/// Disappearing messages from a bridged network arrive as redactions, and a
/// chat where they expire fills with one "Message deleted" row per message.
/// A run of them says one thing — some messages are gone — so it is drawn
/// once, as "4 messages deleted". A single deleted message keeps its own row.
library;

import 'package:weft_domain/weft_domain.dart';

/// How many deleted messages in a row it takes to fold them into one line.
const int kDeletedRunMinimum = 2;

/// One folded run: how many messages it stands for and where it sits.
class DeletedRun {
  const DeletedRun({required this.count, required this.oldestIndex});

  /// How many deleted messages the line stands for.
  final int count;

  /// Index of the run's oldest message in the newest-first list.
  final int oldestIndex;
}

/// Where the folded runs are in a newest-first timeline.
class DeletedRunLayout {
  const DeletedRunLayout({required this.runs, required this.hidden});

  /// Keyed by the index of each run's *newest* message, the row that draws
  /// the line.
  final Map<int, DeletedRun> runs;

  /// The rows whose message is counted by a line further down.
  final Set<int> hidden;

  static const DeletedRunLayout none = DeletedRunLayout(runs: {}, hidden: {});
}

/// Finds the runs of deleted messages in [newestFirst].
///
/// A run is [kDeletedRunMinimum] or more deleted messages in a row on the same
/// day, so the day divider above it stays true. [standsAlone] keeps out
/// anything the caller knows more about — a deleted thread root whose replies
/// still hang off it, say.
DeletedRunLayout deletedRunLayout(
  List<WeftMessage> newestFirst, {
  bool Function(WeftMessage message)? standsAlone,
}) {
  bool fits(WeftMessage m) =>
      m.redacted &&
      !m.isNetworkNotice &&
      !m.isMembershipChange &&
      !(standsAlone?.call(m) ?? false);

  final runs = <int, DeletedRun>{};
  final hidden = <int>{};
  var start = 0;
  while (start < newestFirst.length) {
    if (!fits(newestFirst[start])) {
      start++;
      continue;
    }
    var end = start;
    while (end + 1 < newestFirst.length &&
        fits(newestFirst[end + 1]) &&
        _sameDay(newestFirst[end + 1], newestFirst[start])) {
      end++;
    }
    if (end - start + 1 >= kDeletedRunMinimum) {
      runs[start] = DeletedRun(count: end - start + 1, oldestIndex: end);
      hidden.addAll([for (var i = start + 1; i <= end; i++) i]);
    }
    start = end + 1;
  }
  return runs.isEmpty
      ? DeletedRunLayout.none
      : DeletedRunLayout(runs: runs, hidden: hidden);
}

bool _sameDay(WeftMessage a, WeftMessage b) {
  final x = a.timestamp.toLocal();
  final y = b.timestamp.toLocal();
  return x.year == y.year && x.month == y.month && x.day == y.day;
}
