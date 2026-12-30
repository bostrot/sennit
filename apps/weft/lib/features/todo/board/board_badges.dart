import 'package:flutter/material.dart';
import 'package:weft_design/weft_design.dart';

import '../../../app/localisation.dart';
import '../../../services/todo/todo_board.dart';
import 'board_look.dart';

/// How a badge looks and what it is for.
({IconData icon, BoardHue hue, String name, String rule}) boardBadge(
  AppL10n l10n,
  TodoBadgeKind kind,
) => switch (kind) {
  TodoBadgeKind.first => (
    icon: Icons.rocket_launch_rounded,
    hue: BoardHue.leaf,
    name: l10n.todoBadgeFirst,
    rule: l10n.todoBadgeFirstRule,
  ),
  TodoBadgeKind.streak => (
    icon: Icons.local_fire_department_rounded,
    hue: BoardHue.coral,
    name: l10n.todoBadgeStreak,
    rule: l10n.todoStreakInRow(kind.target),
  ),
  TodoBadgeKind.week => (
    icon: Icons.bolt_rounded,
    hue: BoardHue.sun,
    name: l10n.todoBadgeWeek,
    rule: l10n.todoBadgeWeekRule(kind.target),
  ),
  TodoBadgeKind.hard => (
    icon: Icons.landscape_rounded,
    hue: BoardHue.sky,
    name: l10n.todoBadgeHard,
    rule: l10n.todoBadgeHardRule,
  ),
  TodoBadgeKind.onTime => (
    icon: Icons.schedule_rounded,
    hue: BoardHue.accent,
    name: l10n.todoBadgeOnTime,
    rule: l10n.todoBadgeOnTimeRule(kind.target),
  ),
  TodoBadgeKind.hundred => (
    icon: Icons.workspace_premium_rounded,
    hue: BoardHue.sun,
    name: l10n.todoBadgeHundred,
    rule: l10n.todoBadgeHundredRule(kind.target),
  ),
};

/// Every badge, with what it is for and how far the user is.
class BoardBadges extends StatelessWidget {
  const BoardBadges({super.key, required this.badges});

  final List<TodoBadge> badges;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final sheet =
        context.design.board == WeftBoardForm.rings ||
        context.design.board == WeftBoardForm.deck;
    Widget grid(BuildContext context) => LayoutBuilder(
      builder: (context, constraints) {
        final columns = context.boardLargeText
            ? 1
            : constraints.maxWidth > 520
            ? 3
            : 2;
        return Column(
          spacing: WeftSpace.sm,
          children: [
            for (var row = 0; row < badges.length; row += columns)
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: WeftSpace.sm,
                  children: [
                    for (final badge in badges.skip(row).take(columns))
                      Expanded(
                        child: _Badge(badge: badge, plain: sheet),
                      ),
                  ],
                ),
              ),
          ],
        );
      },
    );
    if (sheet) {
      return BoardPanel(
        title: l10n.todoBadges,
        builder: (context, _) => grid(context),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        BoardHeading(l10n.todoBadges, ink: context.colors.onSurface),
        const SizedBox(height: WeftSpace.md),
        grid(context),
      ],
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({required this.badge, required this.plain});

  final TodoBadge badge;

  /// Straight on the sheet, rather than on a card of its own.
  final bool plain;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final look = boardBadge(l10n, badge.kind);
    final own = boardTone(context, look.hue);
    final tone = badge.earned ? own : boardTone(context, BoardHue.plain);
    final blocks = context.design.board == WeftBoardForm.blocks;
    // Its own colour from the start; earned, the whole card has it.
    final mark = WeftContrast.ensure(
      blocks ? tone.strong : own.strong,
      tone.card,
      minRatio: WeftContrast.uiComponent,
    );
    final body = Column(
      children: [
        SizedBox.square(
          dimension: 56,
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (!badge.earned)
                BoardGrow(
                  builder: (context, share) => CircularProgressIndicator(
                    value: badge.count / badge.kind.target * share,
                    strokeWidth: 3,
                    strokeAlign: BorderSide.strokeAlignInside,
                    color: mark,
                    backgroundColor: mark.withValues(alpha: 0.2),
                  ),
                ),
              if (badge.earned)
                BoardMark(icon: look.icon, tone: tone, size: 56)
              else
                Center(
                  child: Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: blocks ? own.card : mark.withValues(alpha: 0.12),
                    ),
                    child: Icon(
                      look.icon,
                      size: 24,
                      color: blocks ? own.ink : mark,
                    ),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: WeftSpace.sm),
        Text(
          look.name,
          textAlign: TextAlign.center,
          style: context.text.titleSmall?.copyWith(
            color: tone.ink,
            fontWeight: FontWeight.w800,
          ),
        ),
        Text(
          look.rule,
          textAlign: TextAlign.center,
          style: context.text.bodySmall?.copyWith(color: tone.mutedInk),
        ),
        const SizedBox(height: WeftSpace.xs),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (badge.earned) ...[
              ExcludeSemantics(
                child: Icon(Icons.check_rounded, size: 16, color: tone.ink),
              ),
              const SizedBox(width: WeftSpace.xxs),
            ],
            Flexible(
              child: Text(
                badge.earned
                    ? l10n.todoBadgeEarned
                    : l10n.todoBadgeProgress(badge.count, badge.kind.target),
                style: context.text.labelMedium?.copyWith(
                  color: tone.ink,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
      ],
    );
    return MergeSemantics(
      child: Container(
        padding: plain
            ? const EdgeInsets.symmetric(vertical: WeftSpace.sm)
            : const EdgeInsets.all(WeftSpace.md),
        decoration: plain
            ? null
            : BoxDecoration(
                color: tone.card,
                borderRadius: context.design.board == WeftBoardForm.blocks
                    ? WeftRadius.allXl
                    : context.design.card.radius,
                border: tone.outline.a == 0
                    ? null
                    : Border.all(color: tone.outline, width: 1.5),
              ),
        child: body,
      ),
    );
  }
}
