import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/a11y.dart' show showWeftMessage;
import '../../app/localisation.dart';
import '../../app/providers.dart' show chatsProvider;
import '../../app/todo_gamification_providers.dart';
import '../../services/todo/todo_stats.dart';

/// What the to-do list adds up to: points by difficulty, the level they
/// reach, the streak, the weekly goal, a chart over days, weeks or months,
/// how much was done on time, where the to-dos came from — and, when the
/// user shares, how that compares with contacts who share too.
///
/// Everything but the leaderboard is worked out on the device from the
/// completion log; nothing here is sent anywhere.
class TodoStatsScreen extends ConsumerStatefulWidget {
  const TodoStatsScreen({super.key});

  @override
  ConsumerState<TodoStatsScreen> createState() => _TodoStatsScreenState();
}

class _TodoStatsScreenState extends ConsumerState<TodoStatsScreen> {
  TodoStatsPeriod _period = TodoStatsPeriod.day;

  Future<void> _confirmClear() async {
    final l10n = context.l10n;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.todoStatsClear),
        content: Text(l10n.todoStatsClearConfirm),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l10n.commonCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l10n.todoStatsClearAction),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    clearTodoStats(ref);
    showWeftMessage(context, l10n.todoStatsCleared);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final stats = ref.watch(todoStatsProvider);
    final prefs = ref.watch(todoGamificationProvider);

    return Scaffold(
      appBar: WeftAppBar(
        title: Text(l10n.todoStatsTitle),
        actions: [
          if (!stats.isEmpty)
            IconButton(
              key: const ValueKey('todo-stats-clear'),
              tooltip: l10n.todoStatsClear,
              icon: const Icon(Icons.restart_alt_rounded),
              onPressed: _confirmClear,
            ),
        ],
      ),
      body: WeftReadingPane(
        child: ListView(
          padding: const EdgeInsets.all(WeftSpace.lg),
          children: [
            _LevelCard(stats: stats),
            const SizedBox(height: WeftSpace.md),
            _Tiles(stats: stats),
            const SizedBox(height: WeftSpace.md),
            _WeeklyGoal(stats: stats),
            if (stats.isEmpty) ...[
              const SizedBox(height: WeftSpace.lg),
              Text(
                l10n.todoStatsEmpty,
                style: context.text.bodyMedium?.copyWith(
                  color: context.colors.onSurfaceVariant,
                ),
              ),
            ] else ...[
              const SizedBox(height: WeftSpace.lg),
              SegmentedButton<TodoStatsPeriod>(
                segments: [
                  ButtonSegment(
                    value: TodoStatsPeriod.day,
                    label: Text(l10n.todoStatsPeriodDay),
                  ),
                  ButtonSegment(
                    value: TodoStatsPeriod.week,
                    label: Text(l10n.todoStatsPeriodWeek),
                  ),
                  ButtonSegment(
                    value: TodoStatsPeriod.month,
                    label: Text(l10n.todoStatsPeriodMonth),
                  ),
                ],
                selected: {_period},
                showSelectedIcon: false,
                onSelectionChanged: (s) => setState(() => _period = s.first),
              ),
              const SizedBox(height: WeftSpace.md),
              _Chart(
                buckets: stats.buckets(
                  _period,
                  count: _period == TodoStatsPeriod.month ? 6 : 7,
                ),
                period: _period,
              ),
              const SizedBox(height: WeftSpace.lg),
              _OnTime(stats: stats),
              const SizedBox(height: WeftSpace.lg),
              _ByChat(stats: stats),
            ],
            const SizedBox(height: WeftSpace.lg),
            _Leaderboard(share: prefs.share),
          ],
        ),
      ),
    );
  }
}

/// [value] in the reader's own digits.
String _number(BuildContext context, int value) => NumberFormat.decimalPattern(
  Localizations.localeOf(context).toLanguageTag(),
).format(value);

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: WeftSpace.sm),
    child: Text(text, style: context.text.titleMedium),
  );
}

class _LevelCard extends StatelessWidget {
  const _LevelCard({required this.stats});

  final TodoStats stats;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final level = stats.level;
    return Card(
      key: const ValueKey('todo-stats-level'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(WeftSpace.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.military_tech_rounded,
                  color: context.colors.primary,
                  size: 32,
                ),
                const SizedBox(width: WeftSpace.sm),
                Expanded(
                  child: Text(
                    l10n.todoStatsLevel(level.level),
                    style: context.text.headlineSmall,
                  ),
                ),
              ],
            ),
            const SizedBox(height: WeftSpace.sm),
            LinearProgressIndicator(value: level.progress(stats.totalPoints)),
            const SizedBox(height: WeftSpace.xs),
            Text(
              l10n.todoStatsLevelProgress(stats.totalPoints, level.to),
              style: context.text.bodySmall?.copyWith(
                color: context.colors.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Tiles extends StatelessWidget {
  const _Tiles({required this.stats});

  final TodoStats stats;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: _Tile(
              icon: Icons.star_rounded,
              label: l10n.todoStatsTotalPoints,
              value: _number(context, stats.totalPoints),
            ),
          ),
          const SizedBox(width: WeftSpace.sm),
          Expanded(
            child: _Tile(
              icon: Icons.task_alt_rounded,
              label: l10n.todoStatsDone,
              value: _number(context, stats.totalDone),
            ),
          ),
          const SizedBox(width: WeftSpace.sm),
          Expanded(
            child: _Tile(
              key: const ValueKey('todo-stats-streak'),
              icon: Icons.local_fire_department_rounded,
              label: l10n.todoStatsStreak,
              value: _number(context, stats.currentStreak),
              caption: l10n.todoStatsBestStreak(stats.bestStreak),
            ),
          ),
        ],
      ),
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile({
    super.key,
    required this.icon,
    required this.label,
    required this.value,
    this.caption,
  });

  final IconData icon;
  final String label;
  final String value;
  final String? caption;

  @override
  Widget build(BuildContext context) => Card(
    margin: EdgeInsets.zero,
    child: Padding(
      padding: const EdgeInsets.all(WeftSpace.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: context.colors.primary),
          const SizedBox(height: WeftSpace.xs),
          Text(value, style: context.text.headlineSmall),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: context.text.labelMedium,
          ),
          if (caption != null)
            Text(
              caption!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.text.bodySmall?.copyWith(
                color: context.colors.onSurfaceVariant,
              ),
            ),
        ],
      ),
    ),
  );
}

class _WeeklyGoal extends StatelessWidget {
  const _WeeklyGoal({required this.stats});

  final TodoStats stats;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      key: const ValueKey('todo-stats-goal'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _SectionTitle(l10n.todoStatsWeeklyGoal),
        LinearProgressIndicator(value: stats.weekProgress, minHeight: 8),
        const SizedBox(height: WeftSpace.xs),
        Text(
          stats.weeklyGoalReached
              ? l10n.todoStatsWeeklyGoalReached
              : l10n.todoStatsWeeklyGoalProgress(
                  stats.weekPoints,
                  stats.weeklyGoal,
                ),
          style: context.text.bodySmall?.copyWith(
            color: stats.weeklyGoalReached
                ? context.colors.primary
                : context.colors.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

/// Bars of points per day, week or month; the count above each bar.
class _Chart extends StatelessWidget {
  const _Chart({required this.buckets, required this.period});

  final List<TodoStatsBucket> buckets;
  final TodoStatsPeriod period;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final locale = Localizations.localeOf(context).toLanguageTag();
    final format = switch (period) {
      TodoStatsPeriod.day => DateFormat.E(locale),
      TodoStatsPeriod.week => DateFormat.Md(locale),
      TodoStatsPeriod.month => DateFormat.MMM(locale),
    };
    final number = NumberFormat.decimalPattern(locale);
    final most = buckets.map((b) => b.points).fold(0, math.max);
    const height = 120.0;
    return Semantics(
      container: true,
      label: [
        for (final b in buckets)
          '${format.format(b.start)}: ${l10n.todoPoints(b.points)}',
      ].join(', '),
      child: ExcludeSemantics(
        child: SizedBox(
          key: const ValueKey('todo-stats-chart'),
          height: height + 44,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              for (final b in buckets)
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        Text(
                          b.points == 0 ? '' : number.format(b.points),
                          style: context.text.labelSmall,
                        ),
                        const SizedBox(height: 2),
                        Container(
                          height: most == 0
                              ? 2
                              : math.max(2, height * b.points / most),
                          decoration: BoxDecoration(
                            color: b.points == 0
                                ? context.colors.surfaceContainerHighest
                                : context.colors.primary,
                            borderRadius: const BorderRadius.vertical(
                              top: Radius.circular(4),
                            ),
                          ),
                        ),
                        const SizedBox(height: WeftSpace.xs),
                        Text(
                          format.format(b.start),
                          maxLines: 1,
                          overflow: TextOverflow.fade,
                          softWrap: false,
                          style: context.text.labelSmall?.copyWith(
                            color: context.colors.onSurfaceVariant,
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

class _OnTime extends StatelessWidget {
  const _OnTime({required this.stats});

  final TodoStats stats;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final total = stats.onTime + stats.late;
    return Column(
      key: const ValueKey('todo-stats-on-time'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _SectionTitle(l10n.todoStatsOnTimeTitle),
        if (total == 0)
          Text(
            l10n.todoStatsNoDue,
            style: context.text.bodySmall?.copyWith(
              color: context.colors.onSurfaceVariant,
            ),
          )
        else ...[
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: SizedBox(
              height: 8,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (stats.onTime > 0)
                    Expanded(
                      flex: stats.onTime,
                      child: ColoredBox(color: context.colors.primary),
                    ),
                  if (stats.late > 0)
                    Expanded(
                      flex: stats.late,
                      child: ColoredBox(color: context.colors.error),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: WeftSpace.xs),
          Wrap(
            spacing: WeftSpace.lg,
            children: [
              Text(l10n.todoStatsOnTimeCount(stats.onTime)),
              Text(l10n.todoStatsLateCount(stats.late)),
            ],
          ),
        ],
      ],
    );
  }
}

class _ByChat extends StatelessWidget {
  const _ByChat({required this.stats});

  final TodoStats stats;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tallies = stats.byChat().take(8);
    return Column(
      key: const ValueKey('todo-stats-by-chat'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _SectionTitle(l10n.todoStatsByChat),
        for (final t in tallies)
          ListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            leading: WeftAvatar(
              label: t.chatId == null
                  ? l10n.todoStatsByYou
                  : t.chatTitle ?? t.chatId!,
              size: 32,
              showNetworkBadge: false,
            ),
            title: Text(
              t.chatId == null ? l10n.todoStatsByYou : t.chatTitle ?? t.chatId!,
            ),
            subtitle: Text(l10n.todoStatsTodoCount(t.count)),
            trailing: Text(
              l10n.todoPoints(t.points),
              style: context.text.labelLarge,
            ),
          ),
      ],
    );
  }
}

class _Leaderboard extends ConsumerWidget {
  const _Leaderboard({required this.share});

  final bool share;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final muted = context.text.bodySmall?.copyWith(
      color: context.colors.onSurfaceVariant,
    );
    if (!share) {
      return Column(
        key: const ValueKey('todo-leaderboard-off'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _SectionTitle(l10n.todoLeaderboardTitle),
          Text(l10n.todoLeaderboardOff, style: muted),
        ],
      );
    }
    final rows = ref.watch(todoLeaderboardProvider).value ?? const [];
    final chats = ref.watch(chatsProvider).value ?? const <Chat>[];
    String nameOf(TodoLeaderboardEntry row) {
      if (row.isSelf) return l10n.todoLeaderboardYou;
      for (final chat in chats) {
        if (chat.sources.any((s) => s.roomId == row.roomId)) return chat.title;
      }
      return row.userId ?? '';
    }

    final monday = weekStart(DateTime.now());
    return Column(
      key: const ValueKey('todo-leaderboard'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _SectionTitle(l10n.todoLeaderboardTitle),
        for (final (index, row) in rows.indexed)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: SizedBox(
              width: 72,
              child: Row(
                children: [
                  SizedBox(
                    width: 24,
                    child: Text(
                      _number(context, index + 1),
                      style: context.text.titleMedium,
                    ),
                  ),
                  WeftAvatar(
                    label: nameOf(row),
                    size: 40,
                    showNetworkBadge: false,
                  ),
                ],
              ),
            ),
            title: Text(
              nameOf(row),
              style: row.isSelf
                  ? const TextStyle(fontWeight: FontWeight.w600)
                  : null,
            ),
            subtitle: Text(
              [
                l10n.todoStatsLevel(row.score.level),
                l10n.todoStatsStreakDays(row.score.streak),
              ].join(' · '),
            ),
            trailing: Text(
              l10n.todoLeaderboardWeek(row.score.weekPointsFor(monday)),
              style: context.text.labelLarge,
            ),
          ),
        if (rows.length <= 1) Text(l10n.todoLeaderboardEmpty, style: muted),
      ],
    );
  }
}
