import 'package:flutter/material.dart';

/// The conversations below the reorderable pins, with one row among them that
/// is no conversation: the AI's, while it is not kept on top.
///
/// Rows are keyed by conversation and found by it, so one that moves — a
/// message arrives and its chat jumps to the top — takes its element with it.
/// Without this the list matches rows by position, and every row the jump
/// displaced is handed another conversation's widget and rebuilt from scratch.
class ChatRowsSliver extends StatelessWidget {
  const ChatRowsSliver({
    super.key,
    required this.count,
    required this.first,
    required this.indexOf,
    required this.rowBuilder,
    required this.slot,
    required this.extra,
  });

  /// How many conversations there are, and the first one shown here.
  final int count;
  final int first;

  /// Where a row's key is among the conversations.
  final int? Function(Key key) indexOf;
  final Widget Function(int index) rowBuilder;

  /// The conversation [extra] goes before, or null for no [extra].
  final int? slot;
  final Widget extra;

  @override
  Widget build(BuildContext context) {
    final at = slot == null ? null : slot! - first;
    return SliverList.builder(
      itemCount: count - first + (at == null ? 0 : 1),
      findChildIndexCallback: (key) {
        if (key == extra.key) return at;
        final i = indexOf(key);
        if (i == null || i < first) return null;
        final row = i - first;
        return at != null && row >= at ? row + 1 : row;
      },
      itemBuilder: (_, i) => i == at
          ? extra
          : rowBuilder(first + (at != null && i > at ? i - 1 : i)),
    );
  }
}
