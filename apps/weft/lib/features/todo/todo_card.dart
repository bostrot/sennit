import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:intl/intl.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/localisation.dart';
import '../../services/todo/todo_groups.dart';
import '../../services/todo/todo_item.dart';
import '../../services/todo/todo_marks.dart' show TodoImportance;
import '../../services/todo/todo_order.dart' show TodoSectionKind;
import 'todo_priority_picker.dart' show todoLevelIcon;

/// One to-do as a card in the colour of its effort: the checkbox, the title,
/// who it came from, the effort as dots, the day it is due, the assistant's
/// mark and the pencil.
///
/// Every entry has the same parts in the same places, whether it was typed or
/// found in a chat, so all rows line up.
class TodoCard extends StatelessWidget {
  const TodoCard({
    super.key,
    required this.item,
    required this.now,
    required this.showEffort,
    required this.onChanged,
    this.onEdit,
    this.onOpen,
    this.chat,
    this.imageHeaders,
    this.level = TodoImportance.normal,
    this.pinned = false,
    this.handle,
    this.actions,
  });

  final TodoItem item;
  final DateTime now;

  /// How pressing it is. Normal shows nothing.
  final TodoImportance level;

  /// Whether the user dragged it to its place, against the order's own.
  final bool pinned;

  /// What it is moved by, at the end of the row.
  final Widget Function(Color color)? handle;

  /// What a screen reader offers on the card beside a tap.
  final Map<CustomSemanticsAction, VoidCallback>? actions;

  /// Whether points are on. Off, nothing says how much work a to-do is, the
  /// colour included.
  final bool showEffort;

  final ValueChanged<bool> onChanged;

  /// Null where a to-do cannot be changed, which leaves the pencil out.
  final VoidCallback? onEdit;

  /// Opens the message it came from. Null for an entry typed by hand, where a
  /// tap ticks it off.
  final VoidCallback? onOpen;

  /// The conversation it came from, while the account still has it.
  final Chat? chat;
  final Map<String, String>? imageHeaders;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.todoColors;
    final effort = showEffort ? item.difficulty : null;
    final tone = colors.toneFor(item.done ? null : effort);
    final open = onOpen;
    final box = Checkbox(
      value: item.done,
      onChanged: (value) => onChanged(value ?? false),
      semanticLabel: item.title,
      side: BorderSide(color: tone.strong, width: 2),
      shape: const RoundedRectangleBorder(borderRadius: WeftRadius.allXs),
      activeColor: tone.strong,
      checkColor: tone.onStrong,
    );
    final row = InkWell(
      key: open == null ? null : ValueKey('todo-open-${item.id}'),
      onTap: open ?? () => onChanged(!item.done),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: WeftSpace.xs),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Said by the row itself where a tap on the row ticks it.
            if (open == null) ExcludeSemantics(child: box) else box,
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: WeftSpace.md),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      style: context.text.bodyLarge?.copyWith(
                        fontWeight: FontWeight.w500,
                        color: item.done ? tone.mutedInk : tone.ink,
                        decoration: item.done
                            ? TextDecoration.lineThrough
                            : null,
                      ),
                    ),
                    const SizedBox(height: WeftSpace.dense),
                    Wrap(
                      spacing: WeftSpace.sm,
                      runSpacing: WeftSpace.xs,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (!item.done && level != TodoImportance.normal)
                          _LevelMark(level: level),
                        if (!item.done && pinned)
                          Tooltip(
                            message: l10n.todoPlacedByHand,
                            excludeFromSemantics: true,
                            child: Icon(
                              Icons.push_pin_outlined,
                              size: 16,
                              semanticLabel: l10n.todoPlacedByHand,
                              color: tone.mutedInk,
                            ),
                          ),
                        _Source(
                          item: item,
                          chat: chat,
                          imageHeaders: imageHeaders,
                          color: tone.mutedInk,
                        ),
                        if (effort != null)
                          TodoEffortDots(effort: effort, color: tone.strong),
                        if (item.due case final due?)
                          _DuePill(due: due, now: now, done: item.done),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            // In a row of their own, so the mark sits level with the pencil at
            // whatever size the platform gives a button.
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (item.fromAi)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(
                      start: WeftSpace.xs,
                    ),
                    child: Tooltip(
                      message: l10n.todoAddedByAssistant,
                      child: Icon(
                        Icons.auto_awesome_outlined,
                        size: 18,
                        semanticLabel: l10n.todoAddedByAssistant,
                        color: tone.mutedInk,
                      ),
                    ),
                  ),
                if (onEdit != null)
                  IconButton(
                    tooltip: l10n.todoEditTitle,
                    icon: const Icon(Icons.edit_outlined, size: 20),
                    color: tone.mutedInk,
                    onPressed: onEdit,
                  ),
                ?handle?.call(tone.mutedInk),
              ],
            ),
          ],
        ),
      ),
    );
    return Material(
      color: tone.card,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: WeftRadius.allMd,
        side: BorderSide(
          color: tone.outline,
          width: tone.outline.a == 0 ? 0 : 2,
        ),
      ),
      child: open == null
          ? Semantics(
              container: true,
              checked: item.done,
              customSemanticsActions: actions,
              child: row,
            )
          : Semantics(
              container: true,
              customSemanticsActions: actions,
              onTapHint: item.latestSource == null
                  ? l10n.todoOpenChat
                  : l10n.todoOpenSourceHint,
              child: row,
            ),
    );
  }
}

/// That a to-do has high or low priority: an arrow up in a filled circle or
/// one down in an empty one, so shape alone tells them apart.
class _LevelMark extends StatelessWidget {
  const _LevelMark({required this.level});

  final TodoImportance level;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.todoColors;
    final high = level == TodoImportance.high;
    final label = high ? l10n.todoPriorityHighMark : l10n.todoPriorityLowMark;
    return Tooltip(
      message: label,
      excludeFromSemantics: true,
      child: Container(
        width: 20,
        height: 20,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: high ? colors.dueNow : colors.due,
          border: Border.all(color: high ? colors.dueNow : colors.dueBorder),
        ),
        child: Icon(
          todoLevelIcon(level),
          size: 16,
          semanticLabel: label,
          color: high ? colors.onDueNow : colors.onDue,
        ),
      ),
    );
  }
}

/// Who a to-do came from: the chat's picture and name, or the user.
class _Source extends StatelessWidget {
  const _Source({
    required this.item,
    required this.chat,
    required this.imageHeaders,
    required this.color,
  });

  static const double _size = 20;

  final TodoItem item;
  final Chat? chat;
  final Map<String, String>? imageHeaders;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    // The name the chat has now, over the one it had when this was written.
    final name = chat?.title ?? item.chatTitle;
    return Semantics(
      label: name == null ? l10n.todoFromYou : l10n.todoFromChat(name),
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (name == null)
            Icon(Icons.person_outline_rounded, size: _size, color: color)
          else
            WeftAvatar(
              label: name,
              imageUrl: chat?.avatarUrl,
              imageHeaders: imageHeaders,
              size: _size,
              showNetworkBadge: false,
              semanticsLabel: '',
            ),
          const SizedBox(width: WeftSpace.dense),
          Flexible(
            child: Text(
              name ?? l10n.todoFromYou,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: context.text.bodySmall?.copyWith(color: color),
            ),
          ),
        ],
      ),
    );
  }
}

/// How much work a to-do is, as filled dots out of three. The two efforts
/// above three add a fourth and a fifth dot, so no two look the same.
class TodoEffortDots extends StatelessWidget {
  const TodoEffortDots({super.key, required this.effort, required this.color});

  static const int _scale = 3;

  final int effort;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final label = context.l10n.todoDifficultyShort(effort);
    // Dots stand in for text, so they grow with it.
    final size = MediaQuery.textScalerOf(context).scale(8);
    return Tooltip(
      message: label,
      excludeFromSemantics: true,
      child: Semantics(
        label: label,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var dot = 1; dot <= math.max(_scale, effort); dot++) ...[
              if (dot > 1) const SizedBox(width: WeftSpace.xs),
              Container(
                width: size,
                height: size,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: dot <= effort ? color : null,
                  border: Border.all(color: color),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// The day a to-do is due. Filled, and with a mark of its own, once that is
/// today or past.
class _DuePill extends StatelessWidget {
  const _DuePill({required this.due, required this.now, required this.done});

  final DateTime due;
  final DateTime now;
  final bool done;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.todoColors;
    final date = MaterialLocalizations.of(context).formatMediumDate(due);
    final overdue = !done && todoGroupOf(due, now: now) == TodoGroup.overdue;
    final today = !done && DateUtils.isSameDay(due, now);
    final urgent = overdue || today;
    final ink = urgent ? colors.onDueNow : colors.onDue;
    return Semantics(
      label: semanticsSentence([
        if (overdue) l10n.todoGroupOverdue,
        today ? l10n.todoDueOn(l10n.todoDueToday) : l10n.todoDueOn(date),
      ]),
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.symmetric(
          horizontal: WeftSpace.sm,
          vertical: WeftSpace.xxs,
        ),
        decoration: BoxDecoration(
          color: urgent ? colors.dueNow : colors.due,
          borderRadius: WeftRadius.pill,
          border: Border.all(color: urgent ? colors.dueNow : colors.dueBorder),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (urgent) ...[
              Icon(
                overdue ? Icons.priority_high_rounded : Icons.today_rounded,
                size: 14,
                color: ink,
              ),
              const SizedBox(width: WeftSpace.xs),
            ],
            Flexible(
              child: Text(
                today ? l10n.todoDueToday : date,
                style: context.text.labelMedium?.copyWith(
                  color: ink,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The heading over a part of the list, with how many to-dos are in it.
class TodoSectionHeading extends StatelessWidget {
  const TodoSectionHeading({
    super.key,
    required this.kind,
    required this.count,
    this.chatTitle,
  });

  final TodoSectionKind kind;
  final int count;

  /// For [TodoSectionKind.chat]; null for what the user typed.
  final String? chatTitle;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colors = context.todoColors;
    final color = switch (kind) {
      TodoSectionKind.overdue ||
      TodoSectionKind.today ||
      TodoSectionKind.important => colors.urgentHeading,
      _ => colors.heading,
    };
    final name = switch (kind) {
      TodoSectionKind.overdue => l10n.todoGroupOverdue,
      TodoSectionKind.today => l10n.todoDueToday,
      TodoSectionKind.important => l10n.todoSectionImportant,
      TodoSectionKind.soon => l10n.todoGroupSoon,
      TodoSectionKind.later => l10n.todoGroupLater,
      TodoSectionKind.noDate => l10n.todoGroupNoDate,
      TodoSectionKind.chat => chatTitle ?? l10n.todoFromYou,
      TodoSectionKind.all => '',
    };
    final number = NumberFormat.decimalPattern(
      Localizations.localeOf(context).toLanguageTag(),
    ).format(count);
    final style = context.text.labelLarge?.copyWith(
      color: color,
      fontWeight: FontWeight.w700,
    );
    return Semantics(
      header: true,
      label: semanticsSentence([name, number]),
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(
          WeftSpace.xs,
          WeftSpace.md,
          WeftSpace.xs,
          WeftSpace.sm,
        ),
        child: Row(
          children: [
            Flexible(child: Text(name, style: style)),
            const SizedBox(width: WeftSpace.sm),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: WeftSpace.sm),
              decoration: BoxDecoration(
                borderRadius: WeftRadius.pill,
                border: Border.all(color: color),
              ),
              child: Text(number, style: style),
            ),
          ],
        ),
      ),
    );
  }
}
