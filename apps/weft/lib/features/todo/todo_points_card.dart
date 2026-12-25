import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/localisation.dart';
import '../../app/todo_gamification_providers.dart';
import '../../services/todo/todo_stats.dart';
import 'todo_stats_screen.dart';

/// This week's points as a card: a ring filling towards the goal, how many
/// are missing, and the streak. A tap opens the statistics.
class TodoPointsCard extends ConsumerWidget {
  const TodoPointsCard({super.key});

  /// Narrower than this, at the normal text size, the streak goes under the
  /// text instead of beside it.
  static const double _besideFrom = 324;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final stats = ref.watch(todoStatsProvider);
    // Larger text needs as much more room as it is larger. Asked at a text
    // size: Android scales large sizes less.
    final needed =
        _besideFrom * MediaQuery.textScalerOf(context).scale(14) / 14;
    return LayoutBuilder(
      builder: (context, constraints) => _card(
        context,
        stats,
        // "No streak yet" is a sentence rather than a number, too long to
        // stand beside another one on a phone.
        stacked: stats.currentStreak == 0 || constraints.maxWidth < needed,
      ),
    );
  }

  Widget _card(BuildContext context, TodoStats stats, {required bool stacked}) {
    final l10n = context.l10n;
    final colors = context.todoColors;
    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          l10n.todoPointsOfGoal(stats.weekPoints, stats.weeklyGoal),
          style: context.text.titleSmall?.copyWith(
            color: colors.onHero,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: WeftSpace.xxs),
        Text(
          stats.weeklyGoalReached
              ? l10n.todoStatsWeeklyGoalReached
              : l10n.todoPointsToGoal(stats.weeklyGoal - stats.weekPoints),
          style: context.text.bodySmall?.copyWith(color: colors.onHero),
        ),
        if (stacked) ...[
          const SizedBox(height: WeftSpace.sm),
          _Streak(days: stats.currentStreak),
        ],
      ],
    );
    return Material(
      type: MaterialType.transparency,
      child: Ink(
        decoration: BoxDecoration(
          borderRadius: WeftRadius.allLg,
          gradient: LinearGradient(
            begin: AlignmentDirectional.centerStart,
            end: AlignmentDirectional.centerEnd,
            colors: colors.heroGradient,
          ),
        ),
        child: Semantics(
          button: true,
          child: InkWell(
            key: const ValueKey('todo-points-summary'),
            borderRadius: WeftRadius.allLg,
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const TodoStatsScreen()),
            ),
            child: Padding(
              padding: const EdgeInsets.all(WeftSpace.md),
              child: Row(
                children: [
                  _Ring(stats: stats),
                  const SizedBox(width: WeftSpace.md),
                  Expanded(child: text),
                  if (!stacked) ...[
                    const SizedBox(width: WeftSpace.sm),
                    _Streak(days: stats.currentStreak),
                  ],
                  // There is a page behind it.
                  Icon(Icons.chevron_right_rounded, color: colors.onHero),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// How far the week is, with the points inside; a tick once the goal is
/// reached. The text beside it says the same, so it is hidden from a screen
/// reader and does not grow with the text.
class _Ring extends StatelessWidget {
  const _Ring({required this.stats});

  static const double _size = 52;

  final TodoStats stats;

  @override
  Widget build(BuildContext context) {
    final colors = context.todoColors;
    return ExcludeSemantics(
      child: SizedBox.square(
        dimension: _size,
        child: Stack(
          fit: StackFit.expand,
          children: [
            CircularProgressIndicator(
              value: stats.weekProgress,
              strokeWidth: 6,
              strokeAlign: BorderSide.strokeAlignInside,
              color: colors.heroRing,
              backgroundColor: colors.heroTrack,
            ),
            Center(
              child: stats.weeklyGoalReached
                  ? Icon(Icons.check_rounded, size: 28, color: colors.onHero)
                  : MediaQuery.withNoTextScaling(
                      child: Text(
                        NumberFormat.decimalPattern(
                          Localizations.localeOf(context).toLanguageTag(),
                        ).format(stats.weekPoints),
                        style: context.text.titleSmall?.copyWith(
                          color: colors.onHero,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The streak as a pill, or a quiet word that there is none yet.
class _Streak extends StatelessWidget {
  const _Streak({required this.days});

  final int days;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.todoColors;
    final running = days > 0;
    final ink = running ? colors.onHeroPill : colors.onHero;
    final label = running ? l10n.todoStatsStreakDays(days) : l10n.todoNoStreak;
    return Semantics(
      label: running ? semanticsSentence([l10n.todoStatsStreak, label]) : label,
      excludeSemantics: true,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 200),
        padding: const EdgeInsets.symmetric(
          horizontal: WeftSpace.sm,
          vertical: WeftSpace.xs,
        ),
        decoration: BoxDecoration(
          color: running ? colors.heroPill : null,
          borderRadius: WeftRadius.pill,
          border: Border.all(color: colors.heroPill),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              running
                  ? Icons.local_fire_department_rounded
                  : Icons.local_fire_department_outlined,
              size: 16,
              color: ink,
            ),
            const SizedBox(width: WeftSpace.xs),
            Flexible(
              child: Text(
                label,
                style: context.text.labelMedium?.copyWith(
                  color: ink,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
