import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:weft_design/weft_design.dart';

import '../../../app/localisation.dart';
import '../../../services/todo/todo_board.dart';
import '../../../services/todo/todo_stats.dart';
import 'board_look.dart';

/// What the week came to so far, against the goal.
class BoardSummary extends StatelessWidget {
  const BoardSummary({super.key, required this.stats});

  final TodoStats stats;

  @override
  Widget build(BuildContext context) => KeyedSubtree(
    key: const ValueKey('todo-stats-goal'),
    child: switch (context.design.board) {
      WeftBoardForm.steps => _card(context),
      WeftBoardForm.rings => _page(context),
      WeftBoardForm.blocks => _block(context),
      WeftBoardForm.deck => _header(context),
    },
  );

  String _toGo(AppL10n l10n) => stats.weeklyGoalReached
      ? l10n.todoStatsWeeklyGoalReached
      : l10n.todoPointsToGoal(stats.weeklyGoal - stats.weekPoints);

  /// The gradient card of the to-do list, with a larger ring.
  Widget _card(BuildContext context) {
    final l10n = context.l10n;
    final ink = context.todoColors.onHero;
    return WeftHeroCard(
      margin: EdgeInsets.zero,
      padding: const EdgeInsets.all(WeftSpace.lg),
      builder: (context, _) => Row(
        children: [
          _Ring(stats: stats, size: 104, width: 11),
          const SizedBox(width: WeftSpace.lg),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.todoWeekThis,
                  style: context.text.labelLarge?.copyWith(color: ink),
                ),
                const SizedBox(height: WeftSpace.xxs),
                Text(
                  l10n.todoPointsOfGoal(stats.weekPoints, stats.weeklyGoal),
                  style: context.boardLoud(ink),
                ),
                const SizedBox(height: WeftSpace.xs),
                Text(
                  _toGo(l10n),
                  style: context.text.bodyMedium?.copyWith(color: ink),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// A large ring straight on the page.
  Widget _page(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      children: [
        const SizedBox(height: WeftSpace.sm),
        _Ring(stats: stats, size: 184, width: 14, onPage: true),
        const SizedBox(height: WeftSpace.lg),
        Text(
          l10n.todoPointsOfGoal(stats.weekPoints, stats.weeklyGoal),
          textAlign: TextAlign.center,
          style: context.boardLoud(context.colors.onSurface),
        ),
        const SizedBox(height: WeftSpace.xs),
        Text(
          _toGo(l10n),
          textAlign: TextAlign.center,
          style: context.text.bodyMedium?.copyWith(
            color: context.colors.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: WeftSpace.sm),
      ],
    );
  }

  /// The number as large as it gets.
  Widget _block(BuildContext context) {
    final l10n = context.l10n;
    return BoardPanel(
      hue: BoardHue.leaf,
      title: l10n.todoWeekThis,
      builder: (context, tone) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Said by the line under it.
          ExcludeSemantics(
            child: SizedBox(
              height: 112,
              child: FittedBox(
                child: BoardGrow(
                  builder: (context, share) => Text(
                    context.boardNumber((stats.weekPoints * share).round()),
                    textScaler: TextScaler.noScaling,
                    style: context.text.displayLarge?.copyWith(
                      color: tone.ink,
                      fontSize: 120,
                      height: 0.95,
                      fontWeight: FontWeight.w900,
                      letterSpacing: -6,
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: WeftSpace.md),
          BoardBar(value: stats.weekProgress, tone: tone, height: 18),
          const SizedBox(height: WeftSpace.md),
          Text(
            l10n.todoPointsOfGoal(stats.weekPoints, stats.weeklyGoal),
            style: context.boardLoud(tone.ink),
          ),
          const SizedBox(height: WeftSpace.xxs),
          Text(
            _toGo(l10n),
            style: context.text.bodyLarge?.copyWith(color: tone.ink),
          ),
        ],
      ),
    );
  }

  /// The header of the start tab.
  Widget _header(BuildContext context) {
    final l10n = context.l10n;
    return WeftHeroCard(
      margin: EdgeInsets.zero,
      padding: const EdgeInsets.all(WeftSpace.lg),
      builder: (context, hero) => Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(_toGo(l10n), style: context.boardLoud(hero.ink)),
                const SizedBox(height: WeftSpace.xs),
                Text(
                  l10n.todoPointsOfGoal(stats.weekPoints, stats.weeklyGoal),
                  style: context.text.bodySmall?.copyWith(
                    color: hero.ink,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: WeftSpace.md),
          _Ring(stats: stats, size: 56, width: 6),
        ],
      ),
    );
  }
}

/// The week's points in a ring that fills towards the goal. The text beside
/// it says the same, so it is hidden from a screen reader and does not grow
/// with the text.
class _Ring extends StatelessWidget {
  const _Ring({
    required this.stats,
    required this.size,
    required this.width,
    this.onPage = false,
  });

  final TodoStats stats;
  final double size;
  final double width;

  /// On the page rather than on the gradient, which the ring then has itself.
  final bool onPage;

  @override
  Widget build(BuildContext context) {
    final colors = context.todoColors;
    final ink = onPage ? context.colors.onSurface : colors.onHero;
    return ExcludeSemantics(
      child: SizedBox.square(
        dimension: size,
        child: BoardGrow(
          builder: (context, share) {
            final ring = CircularProgressIndicator(
              value: stats.weekProgress * share,
              strokeWidth: width,
              strokeAlign: BorderSide.strokeAlignInside,
              strokeCap: StrokeCap.round,
              color: onPage ? Colors.white : colors.heroRing,
            );
            return Stack(
              fit: StackFit.expand,
              children: [
                CircularProgressIndicator(
                  value: 1,
                  strokeWidth: width,
                  strokeAlign: BorderSide.strokeAlignInside,
                  color: onPage
                      ? context.colors.surfaceContainerHighest
                      : colors.heroTrack,
                ),
                if (onPage)
                  ShaderMask(
                    blendMode: BlendMode.srcIn,
                    shaderCallback: (bounds) => LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        for (final stop in colors.heroGradient)
                          WeftContrast.ensure(
                            stop,
                            context.colors.surface,
                            minRatio: WeftContrast.uiComponent,
                          ),
                      ],
                    ).createShader(bounds),
                    child: ring,
                  )
                else
                  ring,
                Padding(
                  padding: EdgeInsets.all(width + size * 0.12),
                  child: FittedBox(
                    child: Text(
                      context.boardNumber((stats.weekPoints * share).round()),
                      textScaler: TextScaler.noScaling,
                      style: context.text.headlineLarge?.copyWith(
                        color: ink,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.5,
                        height: 1,
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// The streak and the level side by side, or one over the other in large
/// text.
class BoardStreakAndLevel extends StatelessWidget {
  const BoardStreakAndLevel({super.key, required this.stats});

  final TodoStats stats;

  @override
  Widget build(BuildContext context) {
    final streak = BoardPanel(
      hue: BoardHue.coral,
      builder: (context, tone) => BoardStreak(stats: stats, tone: tone),
    );
    final level = BoardPanel(
      hue: BoardHue.accent,
      builder: (context, tone) => BoardLevel(stats: stats, tone: tone),
    );
    if (context.boardLargeText) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          streak,
          const SizedBox(height: WeftSpace.md),
          level,
        ],
      );
    }
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: streak),
          const SizedBox(width: WeftSpace.md),
          Expanded(child: level),
        ],
      ),
    );
  }
}

/// The days in a row, and which days of this week had something done.
class BoardStreak extends StatelessWidget {
  const BoardStreak({super.key, required this.stats, required this.tone});

  final TodoStats stats;
  final WeftTodoTone tone;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final running = stats.currentStreak > 0;
    return Column(
      key: const ValueKey('todo-stats-streak'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        BoardMark(
          icon: running
              ? Icons.local_fire_department_rounded
              : Icons.local_fire_department_outlined,
          tone: tone,
          filled: running,
        ),
        const SizedBox(height: WeftSpace.sm),
        Text(
          running
              ? l10n.todoStreakInRow(stats.currentStreak)
              : l10n.todoNoStreak,
          style: context.boardLoud(tone.ink),
        ),
        if (stats.bestStreak > 0) ...[
          const SizedBox(height: WeftSpace.xxs),
          Text(
            l10n.todoStatsBestStreak(stats.bestStreak),
            style: context.text.bodySmall?.copyWith(color: tone.mutedInk),
          ),
        ],
        const SizedBox(height: WeftSpace.md),
        _Days(stats: stats, tone: tone),
      ],
    );
  }
}

class _Days extends StatelessWidget {
  const _Days({required this.stats, required this.tone});

  final TodoStats stats;
  final WeftTodoTone tone;

  @override
  Widget build(BuildContext context) {
    final locale = Localizations.localeOf(context).toLanguageTag();
    final monday = weekStart(stats.now);
    DateTime day(int i) => DateTime(monday.year, monday.month, monday.day + i);
    final done = stats.weekDays;
    final names = DateFormat.E(locale);
    final letters = DateFormat.EEEEE(locale);
    final said = [
      for (final (i, did) in done.indexed)
        if (did) names.format(day(i)),
    ];
    return Semantics(
      label: said.isEmpty ? null : context.l10n.todoDaysDone(said.join(', ')),
      child: ExcludeSemantics(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 240),
          child: Row(
            children: [
              for (final (i, did) in done.indexed)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 1.5),
                    child: Column(
                      children: [
                        AspectRatio(
                          aspectRatio: 1,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: did ? tone.strong : null,
                              border: did
                                  ? null
                                  : Border.all(
                                      color: tone.strong.withValues(
                                        alpha: 0.45,
                                      ),
                                      width: 1.5,
                                    ),
                            ),
                            child: did
                                ? FittedBox(
                                    child: Icon(
                                      Icons.check_rounded,
                                      color: tone.onStrong,
                                    ),
                                  )
                                : null,
                          ),
                        ),
                        const SizedBox(height: WeftSpace.xxs),
                        Text(
                          letters.format(day(i)),
                          textScaler: TextScaler.noScaling,
                          maxLines: 1,
                          softWrap: false,
                          style: context.text.labelSmall?.copyWith(
                            color: tone.mutedInk,
                            fontWeight: day(i) == dateOnly(stats.now)
                                ? FontWeight.w800
                                : null,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The level and how far it is to the next.
class BoardLevel extends StatelessWidget {
  const BoardLevel({super.key, required this.stats, required this.tone});

  final TodoStats stats;
  final WeftTodoTone tone;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final level = stats.level;
    return Column(
      key: const ValueKey('todo-stats-level'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        BoardMark(icon: Icons.military_tech_rounded, tone: tone),
        const SizedBox(height: WeftSpace.sm),
        Text(
          l10n.todoStatsLevel(level.level),
          style: context.boardLoud(tone.ink),
        ),
        const SizedBox(height: WeftSpace.xxs),
        Text(
          l10n.todoLevelGap(level.to - stats.totalPoints, level.level + 1),
          style: context.text.bodySmall?.copyWith(color: tone.mutedInk),
        ),
        const SizedBox(height: WeftSpace.md),
        BoardBar(value: level.progress(stats.totalPoints), tone: tone),
      ],
    );
  }
}
