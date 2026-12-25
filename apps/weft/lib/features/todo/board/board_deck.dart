import 'package:flutter/material.dart';
import 'package:weft_design/weft_design.dart';

import '../../../app/localisation.dart';
import '../../../services/todo/todo_board.dart';
import '../../../services/todo/todo_stats.dart';
import 'board_badges.dart';
import 'board_look.dart';
import 'board_places.dart';
import 'board_week.dart';

/// The week one thing at a time, like the start tab asks one question at a
/// time: where the user stands, the streak, the level and the next badge.
class BoardDeck extends StatefulWidget {
  const BoardDeck({super.key, required this.stats, required this.people});

  final TodoStats stats;
  final BoardPeople people;

  @override
  State<BoardDeck> createState() => _BoardDeckState();
}

class _BoardDeckState extends State<BoardDeck> {
  int _front = 0;

  @override
  Widget build(BuildContext context) {
    final stats = widget.stats;
    final next = stats.badges.where((b) => !b.earned).firstOrNull;
    final cards = [
      _stand,
      (BuildContext context) =>
          BoardStreak(stats: stats, tone: boardTone(context, BoardHue.coral)),
      (BuildContext context) =>
          BoardLevel(stats: stats, tone: boardTone(context, BoardHue.accent)),
      if (next != null) (BuildContext context) => _badge(context, next),
    ];
    final front = _front % cards.length;
    final palette = context.palette;
    return WeftDeck(
      inset: 0,
      behind: cards.length - 1,
      child: WeftDeckCard(
        // Each tap is a new card, also when it says what an earlier one did.
        key: ValueKey(_front),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 236),
          child: Padding(
            padding: const EdgeInsets.all(WeftSpace.lg),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Semantics(
                  // The card changes in place; this says so.
                  liveRegion: _front > 0,
                  container: true,
                  child: cards[front](context),
                ),
                Padding(
                  padding: const EdgeInsets.only(top: WeftSpace.lg),
                  child: FilledButton(
                    key: const ValueKey('todo-board-next'),
                    onPressed: () => setState(() => _front++),
                    style: FilledButton.styleFrom(
                      backgroundColor: palette.ownBubble,
                      foregroundColor: palette.ownBubbleText,
                      minimumSize: const Size.fromHeight(kWeftMinTapTarget),
                      shape: const StadiumBorder(),
                    ),
                    child: Text(context.l10n.todoNextCard),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Between the others, or this week between the user's own.
  Widget _stand(BuildContext context) {
    final l10n = context.l10n;
    final people = widget.people;
    final ink = context.colors.onSurface;
    final standing = people.standing;
    final place = standing?.place;
    final faces = standing == null
        ? boardWeeks(context, widget.stats)
        : people.entries;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (faces.isEmpty)
          BoardMark(
            icon: Icons.flag_rounded,
            tone: boardTone(context, BoardHue.sun),
            size: 48,
          )
        else
          ExcludeSemantics(
            child: Row(
              children: [
                for (final entry in faces.take(3))
                  Padding(
                    padding: const EdgeInsetsDirectional.only(
                      end: WeftSpace.xs,
                    ),
                    child: entry.face(context, 48),
                  ),
              ],
            ),
          ),
        const SizedBox(height: WeftSpace.md),
        Text(
          standing == null
              ? boardRecord(l10n, widget.stats)
              : people.sentence(context),
          key: standing == null ? null : const ValueKey('todo-board-standing'),
          style: context.boardLoud(ink),
        ),
        if (widget.stats.isEmpty || place != null) ...[
          const SizedBox(height: WeftSpace.xs),
          Text(
            place == null ? l10n.todoPointsRule : l10n.todoPlace(place),
            style: context.text.bodyMedium?.copyWith(
              color: context.colors.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
  }

  Widget _badge(BuildContext context, TodoBadge badge) {
    final l10n = context.l10n;
    final look = boardBadge(l10n, badge.kind);
    final tone = boardTone(context, look.hue);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        BoardMark(icon: look.icon, tone: tone),
        const SizedBox(height: WeftSpace.sm),
        Text(look.name, style: context.boardLoud(tone.ink)),
        const SizedBox(height: WeftSpace.xxs),
        Text(
          semanticsSentence([
            look.rule,
            l10n.todoBadgeProgress(badge.count, badge.kind.target),
          ]),
          style: context.text.bodySmall?.copyWith(color: tone.mutedInk),
        ),
        const SizedBox(height: WeftSpace.md),
        BoardBar(value: badge.count / badge.kind.target, tone: tone),
      ],
    );
  }
}

/// How this week compares with the user's best, in a sentence.
String boardRecord(AppL10n l10n, TodoStats stats) {
  final others = [
    for (final week in stats.bestWeeks)
      if (week.start != weekStart(stats.now)) week,
  ];
  if (stats.isEmpty) return l10n.todoStatsEmpty;
  if (others.isEmpty || stats.weekPoints > others.first.points) {
    return l10n.todoBestWeekNow;
  }
  return l10n.todoBestWeekGap(others.first.points - stats.weekPoints + 1);
}
