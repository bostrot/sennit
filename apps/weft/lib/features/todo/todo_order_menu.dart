import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/localisation.dart';
import '../../app/todo_order_providers.dart';
import '../../app/todo_providers.dart';
import '../../services/todo/todo_order.dart';
import '../../services/todo/todo_store.dart';

/// The button for the order of the list.
class TodoOrderButton extends ConsumerWidget {
  const TodoOrderButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final current = ref.watch(todoPreferencesProvider.select((p) => p.order));
    return WeftMenuButton<TodoOrder>(
      key: const ValueKey('todo-order'),
      tooltip: l10n.todoOrderTooltip,
      icon: const Icon(Icons.swap_vert_rounded),
      onSelected: (order) =>
          writeTodoPreference(ref, TodoSettings.order, order.name),
      groups: (_) => [
        [
          for (final order in TodoOrder.values)
            WeftMenuEntry(
              key: ValueKey('todo-order-${order.name}'),
              value: order,
              label: switch (order) {
                TodoOrder.smart => l10n.todoOrderSmart,
                TodoOrder.day => l10n.todoOrderDay,
                TodoOrder.chat => l10n.todoOrderChat,
                TodoOrder.mine => l10n.todoOrderMine,
              },
              icon: switch (order) {
                TodoOrder.smart => Icons.auto_awesome_outlined,
                TodoOrder.day => Icons.event_outlined,
                TodoOrder.chat => Icons.chat_bubble_outline_rounded,
                TodoOrder.mine => Icons.back_hand_outlined,
              },
              selected: order == current,
            ),
        ],
      ],
    );
  }
}

/// Says once that the list is sorted now and where to change that, to those
/// who knew it otherwise. Gone once closed, or once an order is chosen.
class TodoOrderNote extends ConsumerWidget {
  const TodoOrderNote({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(todoOrderNoteProvider)) return const SizedBox.shrink();
    final muted = context.colors.onSurfaceVariant;
    return Container(
      key: const ValueKey('todo-order-note'),
      margin: const EdgeInsets.symmetric(vertical: WeftSpace.xs),
      padding: const EdgeInsetsDirectional.only(start: WeftSpace.md),
      decoration: BoxDecoration(
        color: context.colors.surfaceContainerHigh,
        borderRadius: WeftRadius.allMd,
      ),
      child: Row(
        children: [
          // The sign of the button it speaks of.
          Icon(Icons.swap_vert_rounded, size: 20, color: muted),
          const SizedBox(width: WeftSpace.sm),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: WeftSpace.sm),
              child: Text(
                context.l10n.todoOrderNote,
                style: context.text.bodyMedium,
              ),
            ),
          ),
          IconButton(
            key: const ValueKey('todo-order-note-close'),
            tooltip: context.l10n.commonClose,
            color: muted,
            icon: const Icon(Icons.close_rounded, size: 20),
            onPressed: () =>
                writeTodoPreference(ref, TodoStore.orderNoteClosed, true),
          ),
        ],
      ),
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
  Widget build(BuildContext context) => WeftMenuButton<TodoMove>(
    tooltip: context.l10n.todoMove,
    icon: label == null
        ? Icon(Icons.drag_indicator_rounded, size: 20, color: color)
        : null,
    onSelected: onMove,
    groups: (_) => [
      [
        for (final move in TodoMove.values)
          WeftMenuEntry(
            key: ValueKey('todo-move-${move.name}'),
            value: move,
            icon: switch (move) {
              TodoMove.start => Icons.vertical_align_top_rounded,
              TodoMove.up => Icons.arrow_upward_rounded,
              TodoMove.down => Icons.arrow_downward_rounded,
              TodoMove.end => Icons.vertical_align_bottom_rounded,
            },
            label: todoMoveName(context, move),
          ),
      ],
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
