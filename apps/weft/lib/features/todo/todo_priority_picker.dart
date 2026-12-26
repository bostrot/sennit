import 'package:flutter/material.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/localisation.dart';
import '../../app/todo_order_providers.dart' show TodoOrigin;
import '../../services/todo/todo_priority.dart';

/// Which way a level points: up or down, so it says the same without colour.
IconData? todoLevelIcon(TodoImportance level) => switch (level) {
  TodoImportance.high => Icons.keyboard_double_arrow_up_rounded,
  TodoImportance.normal => null,
  TodoImportance.low => Icons.keyboard_double_arrow_down_rounded,
};

String _levelName(AppL10n l10n, TodoImportance level) => switch (level) {
  TodoImportance.high => l10n.todoPriorityHigh,
  TodoImportance.normal => l10n.todoPriorityNormal,
  TodoImportance.low => l10n.todoPriorityLow,
};

/// [why] in a few words. Nobody is named out of a group: who of them asked is
/// not known here.
String todoWhyText(
  BuildContext context,
  TodoWhy why, {
  required String? name,
  required DateTime? due,
}) {
  final l10n = context.l10n;
  String date(DateTime day) =>
      MaterialLocalizations.of(context).formatMediumDate(day);
  return switch (why.kind) {
    TodoWhyKind.overdue => l10n.todoGroupOverdue,
    TodoWhyKind.today => l10n.todoWhyToday,
    TodoWhyKind.tomorrow => l10n.todoWhyTomorrow,
    TodoWhyKind.soon => l10n.todoDueOn(date(due ?? why.day!)),
    TodoWhyKind.by => l10n.todoWhyBy(date(why.day!)),
    TodoWhyKind.asked when name != null => l10n.todoWhyAsked(why.count, name),
    TodoWhyKind.asked => l10n.todoWhyAskedSomeone(why.count),
    TodoWhyKind.waiting when name != null => l10n.todoWhyWaiting(name),
    TodoWhyKind.waiting => l10n.todoWhyWaitingSomeone,
    TodoWhyKind.urgent => l10n.todoWhyUrgent,
    TodoWhyKind.promised => l10n.todoWhyPromised,
    TodoWhyKind.official => l10n.todoWhyOfficial,
    TodoWhyKind.close => l10n.todoWhyClose(name ?? ''),
    TodoWhyKind.noRush => l10n.todoWhyNoRush,
    TodoWhyKind.old => l10n.todoWhyOld,
    TodoWhyKind.model => l10n.todoWhyModel,
  };
}

/// The priority of a to-do: automatic with what it comes to and why, or one
/// set by hand. Under it, for one dragged to a place, how to give that back.
class TodoPriorityPicker extends StatelessWidget {
  const TodoPriorityPicker({
    super.key,
    required this.value,
    required this.automatic,
    required this.onChanged,
    this.origin,
    this.due,
    this.onUnpin,
  });

  /// Set by hand, or null for automatic.
  final TodoImportance? value;

  /// What the rules come to.
  final TodoPriority automatic;
  final ValueChanged<TodoImportance?> onChanged;
  final TodoOrigin? origin;
  final DateTime? due;

  /// Gives up its place in the smart order. Null while it has none.
  final VoidCallback? onUnpin;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final muted = context.colors.onSurfaceVariant;
    final name = origin == null || origin!.group ? null : origin!.title;
    final reason = value != null
        ? l10n.todoWhyByHand
        : [
            _levelName(l10n, automatic.level),
            for (final why in automatic.why)
              todoWhyText(context, why, name: name, due: due),
          ].join(' · ');

    Widget choice(TodoImportance? level, String label) => ChoiceChip(
      key: ValueKey('todo-priority-${level?.name ?? 'auto'}'),
      avatar: switch (level) {
        null => null,
        final level => switch (todoLevelIcon(level)) {
          null => null,
          final icon => Icon(icon, size: 18),
        },
      },
      label: Text(label),
      showCheckmark: false,
      selected: value == level,
      onSelected: (_) => onChanged(level),
    );

    return Column(
      key: const ValueKey('todo-priority'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(l10n.todoPriorityLabel, style: context.text.labelLarge),
        const SizedBox(height: WeftSpace.xs),
        Wrap(
          spacing: WeftSpace.xs,
          children: [
            choice(null, l10n.todoPriorityAuto),
            for (final level in TodoImportance.values)
              choice(level, _levelName(l10n, level)),
          ],
        ),
        const SizedBox(height: WeftSpace.xs),
        Text(
          reason,
          key: const ValueKey('todo-why'),
          style: context.text.bodyMedium?.copyWith(color: muted),
        ),
        if (onUnpin case final unpin?)
          Row(
            children: [
              Icon(Icons.push_pin_outlined, size: 18, color: muted),
              const SizedBox(width: WeftSpace.xs),
              Flexible(
                child: Text(
                  l10n.todoPlacedByHand,
                  style: context.text.bodyMedium?.copyWith(color: muted),
                ),
              ),
              TextButton(
                key: const ValueKey('todo-unpin'),
                onPressed: unpin,
                child: Text(l10n.todoPriorityAuto),
              ),
            ],
          ),
      ],
    );
  }
}
