import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:weft_design/weft_design.dart';

import '../../../app/localisation.dart';
import '../../../services/todo/todo_stats.dart';
import '../todo_card.dart' show TodoEffortDots;
import 'board_look.dart';

/// The points of the last days, weeks or months.
class BoardChart extends StatefulWidget {
  const BoardChart({super.key, required this.stats});

  final TodoStats stats;

  @override
  State<BoardChart> createState() => _BoardChartState();
}

class _BoardChartState extends State<BoardChart> {
  TodoStatsPeriod _period = TodoStatsPeriod.day;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final steps = context.design.board == WeftBoardForm.steps;
    final buckets = widget.stats.buckets(
      _period,
      count: _period == TodoStatsPeriod.month ? 6 : 7,
    );
    return BoardPanel(
      hue: context.design.board == WeftBoardForm.blocks
          ? BoardHue.sky
          : BoardHue.plain,
      title: l10n.todoChartTitle,
      builder: (context, tone) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: WeftSpace.sm,
            children: [
              for (final period in TodoStatsPeriod.values)
                ChoiceChip(
                  label: Text(switch (period) {
                    TodoStatsPeriod.day => l10n.todoStatsPeriodDay,
                    TodoStatsPeriod.week => l10n.todoStatsPeriodWeek,
                    TodoStatsPeriod.month => l10n.todoStatsPeriodMonth,
                  }),
                  selected: period == _period,
                  showCheckmark: false,
                  onSelected: (_) => setState(() => _period = period),
                  shape: const StadiumBorder(),
                  side: BorderSide(color: tone.strong),
                  color: WidgetStateProperty.resolveWith(
                    (states) => states.contains(WidgetState.selected)
                        ? tone.strong
                        : tone.card,
                  ),
                  labelStyle: context.text.labelMedium?.copyWith(
                    color: period == _period ? tone.onStrong : tone.ink,
                    fontWeight: FontWeight.w700,
                  ),
                  materialTapTargetSize: MaterialTapTargetSize.padded,
                ),
            ],
          ),
          const SizedBox(height: WeftSpace.md),
          _Bars(
            // Grown anew for each period.
            key: ValueKey(_period),
            buckets: buckets,
            period: _period,
            tone: tone,
          ),
          const SizedBox(height: WeftSpace.md),
          if (steps) ...[const _Legend(), const SizedBox(height: WeftSpace.sm)],
          Text(
            l10n.todoPointsRule,
            style: context.text.bodySmall?.copyWith(color: tone.mutedInk),
          ),
        ],
      ),
    );
  }
}

/// One bar for each of [buckets], the points over it.
class _Bars extends StatelessWidget {
  const _Bars({
    super.key,
    required this.buckets,
    required this.period,
    required this.tone,
  });

  static const double _height = 132;

  final List<TodoStatsBucket> buckets;
  final TodoStatsPeriod period;
  final WeftTodoTone tone;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final locale = Localizations.localeOf(context).toLanguageTag();
    final format = switch (period) {
      TodoStatsPeriod.day => DateFormat.E(locale),
      TodoStatsPeriod.week => DateFormat.Md(locale),
      TodoStatsPeriod.month => DateFormat.MMM(locale),
    };
    final most = buckets.map((b) => b.points).fold(0, math.max);
    return Semantics(
      container: true,
      label: [
        for (final b in buckets)
          '${format.format(b.start)}: ${l10n.todoPoints(b.points)}',
      ].join(', '),
      excludeSemantics: true,
      child: Row(
        key: const ValueKey('todo-stats-chart'),
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (final (index, b) in buckets.indexed)
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _label(
                    context,
                    b.points == 0 ? '' : context.boardNumber(b.points),
                    strong: true,
                  ),
                  const SizedBox(height: WeftSpace.xs),
                  SizedBox(
                    height: _height,
                    child: BoardGrow(
                      index: index,
                      curve: Curves.easeOutBack,
                      builder: (context, share) => _bar(
                        context,
                        b,
                        most == 0 ? 0 : _height * b.points / most * share,
                        current: index == buckets.length - 1,
                      ),
                    ),
                  ),
                  const SizedBox(height: WeftSpace.xs),
                  _label(
                    context,
                    format.format(b.start),
                    strong: index == buckets.length - 1,
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _label(BuildContext context, String text, {required bool strong}) =>
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 1),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            text,
            maxLines: 1,
            style: context.text.labelMedium?.copyWith(
              color: strong ? tone.ink : tone.mutedInk,
              fontWeight: strong ? FontWeight.w800 : null,
            ),
          ),
        ),
      );

  Widget _bar(
    BuildContext context,
    TodoStatsBucket bucket,
    double height, {
    required bool current,
  }) {
    final colors = context.todoColors;
    final tall = height.clamp(0.0, _height);
    switch (context.design.board) {
      case WeftBoardForm.steps:
        // The colours of the cards the points came from, little effort at the
        // bottom. The legend has the same order and the same dots.
        final parts = [
          (bucket.hardPoints, colors.hard.strong),
          (bucket.mediumPoints, colors.medium.strong),
          (bucket.easyPoints, colors.easy.strong),
        ];
        return Align(
          alignment: Alignment.bottomCenter,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: WeftSpace.xs),
            child: ClipRRect(
              borderRadius: WeftRadius.allXs,
              child: SizedBox(
                height: math.max(4, tall),
                child: bucket.points == 0
                    ? ColoredBox(
                        color: boardTrack(tone),
                        child: const SizedBox.expand(),
                      )
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: tall > 24 ? 2 : 0,
                        children: [
                          for (final (points, color) in parts)
                            if (points > 0)
                              Expanded(
                                flex: points,
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: boardVivid(context, color),
                                    borderRadius: WeftRadius.allXs,
                                    border: Border.all(
                                      color: color,
                                      width: 1.5,
                                    ),
                                  ),
                                ),
                              ),
                        ],
                      ),
              ),
            ),
          ),
        );
      case WeftBoardForm.blocks:
        return Align(
          alignment: Alignment.bottomCenter,
          child: Container(
            margin: const EdgeInsets.symmetric(horizontal: 2),
            height: math.max(6, tall),
            decoration: BoxDecoration(
              color: bucket.points == 0 ? boardTrack(tone) : tone.strong,
              borderRadius: WeftRadius.allSm,
            ),
          ),
        );
      case WeftBoardForm.rings:
      case WeftBoardForm.deck:
        final accent = tone.strong;
        return Center(
          child: Container(
            width: 14,
            decoration: BoxDecoration(
              color: boardTrack(tone),
              borderRadius: WeftRadius.pill,
            ),
            alignment: Alignment.bottomCenter,
            child: bucket.points == 0
                ? null
                : Container(
                    height: math.max(14, tall),
                    decoration: BoxDecoration(
                      borderRadius: WeftRadius.pill,
                      color: accent,
                      gradient: current && !MediaQuery.highContrastOf(context)
                          ? LinearGradient(
                              begin: Alignment.bottomCenter,
                              end: Alignment.topCenter,
                              colors: [accent, colors.heroEdgeOn(tone.card)],
                            )
                          : null,
                    ),
                  ),
          ),
        );
    }
  }
}

/// What the colours of the chart are, with the dots of the to-do cards.
class _Legend extends StatelessWidget {
  const _Legend();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.todoColors;
    return Wrap(
      spacing: WeftSpace.lg,
      runSpacing: WeftSpace.xs,
      children: [
        for (final (effort, tone, name) in [
          (1, colors.easy, l10n.todoEffortLittle),
          (2, colors.medium, l10n.todoEffortSome),
          (3, colors.hard, l10n.todoEffortMuch),
        ])
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ExcludeSemantics(
                child: TodoEffortDots(effort: effort, color: tone.strong),
              ),
              const SizedBox(width: WeftSpace.dense),
              Flexible(child: Text(name, style: context.text.labelMedium)),
            ],
          ),
      ],
    );
  }
}
