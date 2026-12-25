import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart' show Chat;

import '../../../app/localisation.dart';
import '../../../app/providers.dart' show chatsProvider, mediaHeadersProvider;
import '../../../services/todo/todo_board.dart';
import '../../../services/todo/todo_stats.dart';
import 'board_look.dart';

/// The numbers since the start, and how much was done on time.
class BoardTotals extends StatelessWidget {
  const BoardTotals({super.key, required this.stats});

  final TodoStats stats;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final numbers = [
      (l10n.todoStatsTotalPoints, stats.totalPoints),
      (l10n.todoStatsDone, stats.totalDone),
      (l10n.todoBestWeek, stats.bestWeeks.firstOrNull?.points ?? 0),
    ];
    return BoardPanel(
      title: l10n.todoAllTime,
      builder: (context, tone) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: WeftSpace.xl,
            runSpacing: WeftSpace.sm,
            children: [
              for (final (label, value) in numbers)
                MergeSemantics(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        context.boardNumber(value),
                        style: context.text.headlineMedium?.copyWith(
                          color: tone.ink,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.5,
                        ),
                      ),
                      Text(
                        label,
                        style: context.text.bodySmall?.copyWith(
                          color: tone.mutedInk,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
          const SizedBox(height: WeftSpace.lg),
          _OnTime(stats: stats, tone: tone),
        ],
      ),
    );
  }
}

class _OnTime extends StatelessWidget {
  const _OnTime({required this.stats, required this.tone});

  final TodoStats stats;
  final WeftTodoTone tone;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.todoColors;
    final small = context.text.bodySmall?.copyWith(color: tone.mutedInk);
    if (stats.onTime + stats.late == 0) {
      return Text(l10n.todoStatsNoDue, style: small);
    }
    Color on(WeftTodoTone hue) => WeftContrast.ensure(
      hue.strong,
      tone.card,
      minRatio: WeftContrast.uiComponent,
    );
    final parts = [
      if (stats.onTime > 0)
        (
          stats.onTime,
          on(colors.easy),
          Icons.check_circle_rounded,
          l10n.todoStatsOnTimeCount(stats.onTime),
        ),
      if (stats.late > 0)
        (
          stats.late,
          on(colors.medium),
          Icons.schedule_rounded,
          l10n.todoStatsLateCount(stats.late),
        ),
    ];
    return Column(
      key: const ValueKey('todo-stats-on-time'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ExcludeSemantics(
          child: SizedBox(
            height: 10,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 3,
              children: [
                for (final (count, color, _, _) in parts)
                  Expanded(
                    flex: count,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: boardVivid(context, color),
                        borderRadius: WeftRadius.pill,
                        border: Border.all(color: color, width: 1.5),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: WeftSpace.sm),
        Wrap(
          spacing: WeftSpace.lg,
          runSpacing: WeftSpace.xs,
          children: [
            for (final (_, color, icon, text) in parts)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 16, color: color),
                  const SizedBox(width: WeftSpace.xs),
                  Flexible(
                    child: Text(
                      text,
                      style: context.text.bodyMedium?.copyWith(color: tone.ink),
                    ),
                  ),
                ],
              ),
          ],
        ),
      ],
    );
  }
}

/// The conversations the to-dos came from, with the points of each.
class BoardByChat extends ConsumerWidget {
  const BoardByChat({super.key, required this.stats});

  final TodoStats stats;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final tallies = stats.byChat().take(8).toList();
    final chats = ref.watch(chatsProvider).value ?? const <Chat>[];
    final headers = ref.watch(mediaHeadersProvider);
    Chat? chatOf(String? id) => id == null
        ? null
        : chats
              .where((c) => c.id == id || c.sources.any((s) => s.roomId == id))
              .firstOrNull;
    return BoardPanel(
      key: const ValueKey('todo-stats-by-chat'),
      title: l10n.todoStatsByChat,
      builder: (context, tone) => Column(
        spacing: WeftSpace.md,
        children: [
          for (final t in tallies)
            () {
              final chat = chatOf(t.chatId);
              final name = t.chatId == null
                  ? l10n.todoStatsByYou
                  : chat?.title ?? t.chatTitle ?? t.chatId!;
              return MergeSemantics(
                child: Row(
                  children: [
                    if (t.chatId == null)
                      BoardMark(icon: Icons.edit_rounded, tone: tone)
                    else
                      WeftAvatar(
                        label: name,
                        imageUrl: chat?.avatarUrl,
                        imageHeaders: headers,
                        size: 36,
                        showNetworkBadge: false,
                        semanticsLabel: '',
                      ),
                    const SizedBox(width: WeftSpace.md),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            textDirection: textDirectionOf(name),
                            style: context.text.bodyMedium?.copyWith(
                              color: tone.ink,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: WeftSpace.xs),
                          BoardBar(
                            value: t.points / tallies.first.points,
                            tone: tone,
                            height: 6,
                          ),
                          const SizedBox(height: WeftSpace.xs),
                          Text(
                            [
                              l10n.todoPoints(t.points),
                              l10n.todoStatsTodoCount(t.count),
                            ].join(' · '),
                            style: context.text.bodySmall?.copyWith(
                              color: tone.mutedInk,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              );
            }(),
        ],
      ),
    );
  }
}
