import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/localisation.dart';
import '../../app/todo_providers.dart';
import '../../services/todo/todo_order.dart';

/// The button for the order of the list.
class TodoOrderButton extends ConsumerWidget {
  const TodoOrderButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final current = ref.watch(todoPreferencesProvider.select((p) => p.order));
    return PopupMenuButton<TodoOrder>(
      key: const ValueKey('todo-order'),
      tooltip: l10n.todoOrderTooltip,
      icon: const Icon(Icons.swap_vert_rounded),
      onSelected: (order) =>
          writeTodoPreference(ref, TodoSettings.order, order.name),
      itemBuilder: (_) => [
        for (final order in TodoOrder.values)
          CheckedPopupMenuItem(
            key: ValueKey('todo-order-${order.name}'),
            value: order,
            checked: order == current,
            child: Text(switch (order) {
              TodoOrder.smart => l10n.todoOrderSmart,
              TodoOrder.day => l10n.todoOrderDay,
              TodoOrder.chat => l10n.todoOrderChat,
              TodoOrder.mine => l10n.todoOrderMine,
            }),
          ),
      ],
    );
  }
}

/// Where a to-do can be sent without dragging it.
enum TodoMove { start, up, down, end }

/// The names Flutter has for these in every language, the ones a screen
/// reader offers on any list that can be reordered.
String todoMoveName(BuildContext context, TodoMove move) {
  final names = WidgetsLocalizations.of(context);
  return switch (move) {
    TodoMove.start => names.reorderItemToStart,
    TodoMove.up => names.reorderItemUp,
    TodoMove.down => names.reorderItemDown,
    TodoMove.end => names.reorderItemToEnd,
  };
}

/// A button for the four [TodoMove]s: the handle in "My order", with [label]
/// in the to-do's own dialog.
class TodoMoveButton extends StatelessWidget {
  const TodoMoveButton({
    super.key,
    required this.onMove,
    this.color,
    this.label,
  });

  final ValueChanged<TodoMove> onMove;
  final Color? color;
  final String? label;

  @override
  Widget build(BuildContext context) => PopupMenuButton<TodoMove>(
    tooltip: context.l10n.todoMove,
    icon: label == null
        ? Icon(Icons.drag_indicator_rounded, size: 20, color: color)
        : null,
    onSelected: onMove,
    itemBuilder: (_) => [
      for (final move in TodoMove.values)
        PopupMenuItem(
          key: ValueKey('todo-move-${move.name}'),
          value: move,
          child: Row(
            children: [
              Icon(switch (move) {
                TodoMove.start => Icons.vertical_align_top_rounded,
                TodoMove.up => Icons.arrow_upward_rounded,
                TodoMove.down => Icons.arrow_downward_rounded,
                TodoMove.end => Icons.vertical_align_bottom_rounded,
              }, size: 20),
              const SizedBox(width: 12),
              Flexible(child: Text(todoMoveName(context, move))),
            ],
          ),
        ),
    ],
    child: label == null
        ? null
        : Padding(
            // The measures of the text buttons beside it.
            padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 12),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.swap_vert_rounded,
                  size: 18,
                  color: context.colors.primary,
                ),
                const SizedBox(width: WeftSpace.sm),
                Text(
                  label!,
                  style: context.text.labelLarge?.copyWith(
                    color: context.colors.primary,
                  ),
                ),
              ],
            ),
          ),
  );
}
