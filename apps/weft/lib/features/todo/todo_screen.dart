import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart' show Chat;

import '../../app/a11y.dart';
import '../../app/auto_reply_providers.dart' show autoReplyEndpointProvider;
import '../../app/chat_opener.dart';
import '../../app/localisation.dart';
import '../../app/providers.dart'
    show ChatContent, chatsProvider, clockProvider, mediaHeadersProvider;
import '../../app/settings_paths.dart';
import '../../app/todo_gamification_providers.dart';
import '../../app/todo_order_providers.dart';
import '../../app/todo_providers.dart';
import '../../services/todo/todo_assistant.dart' show TodoProblem;
import '../../services/todo/todo_item.dart';
import '../../services/todo/todo_order.dart';
import '../../services/todo/todo_priority.dart';
import '../../services/todo/todo_stats.dart' show kTodoMaxWeeklyGoal;
import '../settings/excluded_chats_list.dart';
import '../settings/settings_section.dart';
import 'todo_card.dart';
import 'todo_home_assistant_settings.dart';
import 'todo_order_menu.dart';
import 'todo_points_card.dart';
import 'todo_priority_picker.dart';
import 'todo_reminders_settings.dart';
import 'todo_share_sheet.dart';
import 'todo_stats_screen.dart';

/// The to-do list: what is open on top, in the order the user chose, what is
/// done folded away below.
///
/// The order is taken when the list comes into view and then holds still, see
/// [TodoArrangement].
///
/// Entries come from two places — the field at the top, and the assistant
/// reading chats when the user has switched it on in the settings sheet. An
/// assistant entry says which chat it came from, so "Send Anna the photos"
/// can be traced back to the conversation that asked for it: a tap opens that
/// chat at the message, the latest one when it was asked for more than once.
class TodoScreen extends ConsumerStatefulWidget {
  const TodoScreen({super.key});

  @override
  ConsumerState<TodoScreen> createState() => _TodoScreenState();
}

class _TodoScreenState extends ConsumerState<TodoScreen> {
  final _field = TextEditingController();
  final _focus = FocusNode();
  bool _showDone = false;

  /// As wide as the list gets, like [WeftReadingPane].
  static const double _maxWidth = 720;

  /// The list as it stands, null to take the order afresh, and the order it
  /// is in.
  TodoArrangement? _standing;
  TodoOrder? _order;

  /// Those the user changed here, which go to their new place.
  final _moved = <String>{};

  bool _visible = false;
  bool _chatsKnown = false;
  DateTime? _awaySince;
  late final AppLifecycleListener _lifecycle;
  late final ProviderSubscription<Object?> _awake;

  /// Away for longer than a glance at a notification, the list may be sorted
  /// again: nobody was looking.
  static const Duration _away = Duration(seconds: 30);

  @override
  void initState() {
    super.initState();
    // Kept going behind another page: what the priorities are made of would
    // otherwise all be worked out in the middle of the frame that comes back.
    _awake = ProviderScope.containerOf(
      context,
      listen: false,
    ).listen(todoPrioritiesProvider, (_, _) {});
    DateTime now() => ref.read(clockProvider)();
    _lifecycle = AppLifecycleListener(
      onInactive: () => _awaySince ??= now(),
      onResume: () {
        final since = _awaySince;
        _awaySince = null;
        if (since == null || now().difference(since) < _away) return;
        ref.invalidate(todoPrioritiesProvider);
        setState(() => _standing = null);
      },
    );
  }

  /// A tab that is shown again, or a page that was under another one.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final visible = TickerMode.valuesOf(context).enabled;
    if (visible && !_visible) _standing = null;
    _visible = visible;
  }

  @override
  void dispose() {
    _awake.close();
    _lifecycle.dispose();
    _field.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// The open to-dos as they stand now.
  List<TodoPlaced> _arrange(TodoOrder order) {
    final sorted = ref.watch(todosInOrderProvider(order));
    // Who a to-do is from is not known before the chats are.
    final known = ref.watch(chatsProvider.select((chats) => chats.hasValue));
    final standing = order == _order && _chatsKnown == known ? _standing : null;
    _order = order;
    _chatsKnown = known;
    final next = standing == null
        ? TodoArrangement.of(sorted)
        : standing.settle(sorted, moved: _moved);
    _moved.clear();
    _standing = next;
    return next.show(sorted);
  }

  TodoImportance _levelOf(TodoItem item) =>
      ref.read(todoPrioritiesProvider)[item.id]?.level ?? TodoImportance.normal;

  /// Puts [item] under [above] and over [below], both under the heading
  /// [section]. Only its own place is written.
  void _place(
    TodoItem item, {
    required TodoItem? above,
    required TodoItem? below,
    required TodoSection section,
  }) {
    if (above == null && below == null) return;
    final list = ref.read(todoListProvider.notifier);
    _standing = _standing?.move(item.id, above: above?.id, section: section);
    if (_order == TodoOrder.mine) {
      String keyOf(TodoItem item) => item.marks.place ?? todoKeyOf(item);
      list.place(
        item.id,
        todoKeyBetween(
          above == null ? null : keyOf(above),
          below == null ? null : keyOf(below),
          id: item.id,
        ),
      );
    } else {
      list.pin(
        item.id,
        pinBetween(item, above: above, below: below, levelOf: _levelOf),
      );
    }
  }

  /// [entries] are headings and to-dos as the list draws them; [to] is the
  /// place without the one that is moved.
  void _drop(List<_Entry> entries, int from, int to) {
    final item = entries[from].item;
    if (item == null || from == to) return;
    final rest = [...entries]..removeAt(from);
    // Over the first heading there is nowhere to be.
    final at = to == 0 && rest.first.item == null ? 1 : to;
    final before = at == 0 ? rest.first : rest[at - 1];
    final after = at < rest.length ? rest[at] : null;
    _place(
      item,
      above: at == 0 ? null : before.item,
      below: after?.section == before.section ? after?.item : null,
      section: before.section,
    );
  }

  void _move(List<TodoPlaced> rows, TodoItem item, TodoMove move) {
    final from = rows.indexWhere((row) => row.item.id == item.id);
    if (from < 0) return;
    final rest = [...rows]..removeAt(from);
    final up = move == TodoMove.start || move == TodoMove.up;
    final beside = switch (move) {
      TodoMove.start => 0,
      TodoMove.up => from - 1,
      TodoMove.down => from,
      TodoMove.end => rest.length - 1,
    };
    if (beside < 0 || beside >= rest.length) return;
    final section = rest[beside].section;
    TodoItem? at(int index) =>
        index >= 0 && index < rest.length && rest[index].section == section
        ? rest[index].item
        : null;
    _place(
      item,
      above: at(up ? beside - 1 : beside),
      below: at(up ? beside : beside + 1),
      section: section,
    );
  }

  void _add() {
    final added = ref.read(todoListProvider.notifier).add(_field.text);
    if (added == null) return;
    _field.clear();
    // Kept focused: lists are typed in runs.
    _focus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final items = ref.watch(todoListProvider);
    final points = ref.watch(todoGamificationProvider).enabled;
    final now = ref.watch(clockProvider)();
    final order = ref.watch(todoPreferencesProvider.select((p) => p.order));
    final rows = _arrange(order);
    final entries = _entriesOf(rows, order);
    final priorities = ref.watch(todoPrioritiesProvider);
    final origins = ref.watch(todoOriginsProvider);
    final done = [
      for (final i in items)
        if (i.done) i,
    ];

    return Scaffold(
      appBar: WeftAppBar(
        title: Text(l10n.todoTitle),
        actions: [
          if (points)
            IconButton(
              key: const ValueKey('todo-stats'),
              tooltip: l10n.todoStatsTitle,
              icon: const Icon(Icons.emoji_events_rounded),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const TodoStatsScreen(),
                ),
              ),
            ),
          const TodoOrderButton(),
          IconButton(
            tooltip: l10n.todoSettingsTooltip,
            icon: const Icon(Icons.tune_rounded),
            onPressed: () => showModalBottomSheet<void>(
              context: context,
              isScrollControlled: true,
              showDragHandle: true,
              builder: (_) => const TodoSettingsSheet(),
            ),
          ),
        ],
      ),
      body: WeftReadingPane(
        child: LayoutBuilder(
          builder: (context, constraints) {
            // A tablet gets a column too, by its margins, so the whole width
            // still scrolls.
            final side = EdgeInsets.symmetric(
              horizontal: math.max(
                WeftSpace.lg,
                (constraints.maxWidth - _maxWidth) / 2,
              ),
            );
            Widget part(List<Widget> children) => SliverPadding(
              padding: side,
              sliver: SliverList.list(children: children),
            );
            return CustomScrollView(
              slivers: [
                part([
                  const SizedBox(height: WeftSpace.md),
                  if (points) ...[
                    const TodoPointsCard(),
                    const SizedBox(height: WeftSpace.md),
                  ],
                  TextField(
                    controller: _field,
                    focusNode: _focus,
                    inputFormatters: const [TabMovesFocusFormatter()],
                    textInputAction: TextInputAction.done,
                    textCapitalization: TextCapitalization.sentences,
                    onSubmitted: (_) => _add(),
                    decoration: InputDecoration(
                      hintText: l10n.todoAddHint,
                      suffixIcon: IconButton(
                        tooltip: l10n.commonAdd,
                        icon: const Icon(Icons.add_rounded),
                        onPressed: _add,
                      ),
                    ),
                  ),
                  const SizedBox(height: WeftSpace.sm),
                  const TodoOrderNote(),
                  const _AssistantProblem(),
                  if (rows.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: WeftSpace.lg,
                      ),
                      child: Text(
                        l10n.todoEmpty,
                        style: context.text.bodyMedium?.copyWith(
                          color: context.colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                ]),
                SliverPadding(
                  padding: side,
                  sliver: SliverReorderableList(
                    itemCount: entries.length,
                    onReorderItem: (from, to) => _drop(entries, from, to),
                    proxyDecorator: (child, _, _) => Material(
                      color: Colors.transparent,
                      elevation: 6,
                      borderRadius: WeftRadius.allMd,
                      child: child,
                    ),
                    itemBuilder: (context, index) {
                      final entry = entries[index];
                      final item = entry.item;
                      if (item == null) {
                        final (:kind, :chat) = entry.section;
                        return TodoSectionHeading(
                          key: ValueKey('todo-section-${kind.name}-$chat'),
                          kind: kind,
                          count: entry.count,
                          // The name the chat has now, over the one it had then.
                          chatTitle: origins[entry.first]?.title ?? entry.title,
                        );
                      }
                      final priority = priorities[item.id];
                      final tile = _TodoTile(
                        item: item,
                        now: now,
                        // What is due now says so already.
                        level: priority == null || priority.dayOnly
                            ? TodoImportance.normal
                            : priority.level,
                        pinned:
                            order == TodoOrder.smart && item.marks.pin != null,
                        order: order,
                        index: index,
                        onMove: order.movable
                            ? (move) => _move(rows, item, move)
                            : null,
                        onChangedHere: () => _moved.add(item.id),
                      );
                      return order.movable
                          ? ReorderableDelayedDragStartListener(
                              key: ValueKey('todo-drag-${item.id}'),
                              index: index,
                              child: tile,
                            )
                          : tile;
                    },
                  ),
                ),
                if (done.isNotEmpty) ...[
                  part([
                    const Divider(height: WeftSpace.xl),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(l10n.todoDoneSection(done.length)),
                      leading: Icon(
                        _showDone
                            ? Icons.expand_less_rounded
                            : Icons.expand_more_rounded,
                      ),
                      onTap: () => setState(() => _showDone = !_showDone),
                      trailing: TextButton(
                        onPressed: () {
                          ref.read(todoListProvider.notifier).clearDone();
                          showWeftMessage(context, l10n.todoDoneCleared);
                        },
                        child: Text(l10n.todoClearDone),
                      ),
                    ),
                  ]),
                  if (_showDone)
                    SliverPadding(
                      padding: side,
                      sliver: SliverList.builder(
                        itemCount: done.length,
                        itemBuilder: (_, index) =>
                            _TodoTile(item: done[index], now: now),
                      ),
                    ),
                ],
                // Clear of the bar that floats over the page.
                SliverPadding(
                  padding: EdgeInsets.only(
                    bottom: WeftSpace.md + MediaQuery.paddingOf(context).bottom,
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

/// A line of the list: a to-do, or the heading over some.
class _Entry {
  const _Entry(
    this.section, {
    this.item,
    this.count = 0,
    this.first,
    this.title,
  });

  final TodoSection section;

  /// Null for a heading.
  final TodoItem? item;

  /// Under a heading: how many, and the id and the chat of the first.
  final int count;
  final String? first;
  final String? title;
}

List<_Entry> _entriesOf(List<TodoPlaced> rows, TodoOrder order) {
  final counts = <TodoSection, int>{};
  for (final row in rows) {
    counts[row.section] = (counts[row.section] ?? 0) + 1;
  }
  TodoSection? current;
  return [
    for (final (:item, :section) in rows) ...[
      if (order != TodoOrder.mine && section != current)
        _Entry(
          current = section,
          count: counts[section]!,
          first: item.id,
          title: item.chatTitle,
        ),
      _Entry(section, item: item),
    ],
  ];
}

/// One quiet line when the assistant's last try to keep the list failed —
/// so a list that stays empty says why, without a dialog or a badge.
class _AssistantProblem extends ConsumerWidget {
  const _AssistantProblem();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final problem = ref.watch(todoReviewProblemProvider);
    if (problem == null) return const SizedBox.shrink();
    if (!ref.watch(todoPreferencesProvider).aiEnabled) {
      return const SizedBox.shrink();
    }
    if (ref.watch(autoReplyEndpointProvider) == null) {
      return const SizedBox.shrink();
    }
    final l10n = context.l10n;
    final color = context.colors.onSurfaceVariant;
    return Padding(
      key: const ValueKey('todo-assistant-problem'),
      padding: const EdgeInsets.symmetric(vertical: WeftSpace.sm),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.error_outline_rounded, size: 18, color: color),
          const SizedBox(width: WeftSpace.sm),
          Expanded(
            child: Text(switch (problem) {
              TodoProblem.unreachable => l10n.todoAiProblemUnreachable,
              TodoProblem.refused => l10n.todoAiProblemRefused(
                SettingsPaths.ai(l10n),
              ),
              TodoProblem.unreadable => l10n.todoAiProblemUnreadable,
            }, style: context.text.bodySmall?.copyWith(color: color)),
          ),
        ],
      ),
    );
  }
}

/// A [TodoCard] that swipes away, knows its chat and can be edited.
class _TodoTile extends ConsumerWidget {
  _TodoTile({
    required this.item,
    required this.now,
    this.level = TodoImportance.normal,
    this.pinned = false,
    this.order,
    this.index = 0,
    this.onMove,
    this.onChangedHere,
  }) : super(key: ValueKey('todo-row-${item.id}'));

  final TodoItem item;
  final DateTime now;
  final TodoImportance level;
  final bool pinned;

  /// The order it is in and its line there; null for one that is done.
  final TodoOrder? order;
  final int index;

  /// Moves it without dragging. Null where nothing is moved.
  final ValueChanged<TodoMove>? onMove;

  /// Told before a change made in its dialog.
  final VoidCallback? onChangedHere;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final list = ref.read(todoListProvider.notifier);
    final move = onMove;
    final ids = {?item.latestSource?.roomId, ?item.chatId};
    final chat = ids.isEmpty
        ? null
        : ref.watch(chatsProvider.select((chats) => _chatOf(chats.value, ids)));

    final row = Padding(
      padding: const EdgeInsets.only(bottom: WeftSpace.sm),
      child: Dismissible(
        key: ValueKey('todo-${item.id}'),
        direction: DismissDirection.endToStart,
        background: Container(
          alignment: AlignmentDirectional.centerEnd,
          padding: const EdgeInsets.symmetric(horizontal: WeftSpace.lg),
          decoration: BoxDecoration(
            color: context.colors.errorContainer,
            borderRadius: WeftRadius.allMd,
          ),
          child: Icon(
            Icons.delete_outline_rounded,
            color: context.colors.onErrorContainer,
          ),
        ),
        onDismissed: (_) {
          list.remove(item.id);
          showWeftMessage(context, l10n.todoDeleted);
        },
        child: TodoCard(
          item: item,
          now: now,
          showEffort: ref.watch(todoGamificationProvider).enabled,
          chat: chat?.chat,
          imageHeaders: chat?.chat.avatarUrl == null
              ? null
              : ref.watch(mediaHeadersProvider),
          onChanged: (done) => list.setDone(item.id, done: done),
          onOpen: item.hasOrigin
              ? () => openTodoOrigin(context, ref, item)
              : null,
          onEdit: () => _edit(context, ref),
          level: level,
          pinned: pinned,
          actions: move == null
              ? null
              : {
                  for (final way in TodoMove.values)
                    CustomSemanticsAction(
                      label: todoMoveName(context, way),
                    ): () =>
                        move(way),
                },
          // Only where moving is what the order is for; in the smart one a
          // long press does it, and the dialog.
          handle: move != null && order == TodoOrder.mine
              ? (color) => ReorderableDragStartListener(
                  index: index,
                  child: TodoMoveButton(
                    key: ValueKey('todo-handle-${item.id}'),
                    onMove: move,
                    color: color,
                  ),
                )
              : null,
        ),
      ),
    );
    if (move == null) return row;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowUp, alt: true): () =>
            move(TodoMove.up),
        const SingleActivator(LogicalKeyboardKey.arrowDown, alt: true): () =>
            move(TodoMove.down),
      },
      child: row,
    );
  }

  /// The conversation a to-do came from. By its own id first; a chat merged
  /// since has another one, and is found by the room the message is in.
  static ChatContent? _chatOf(List<Chat>? chats, Set<String> ids) {
    if (chats == null) return null;
    for (final id in ids.toList().reversed) {
      if (ChatContent.find(chats, id) case final found?) return found;
    }
    for (final chat in chats) {
      if (chat.sources.any((s) => ids.contains(s.roomId))) {
        return ChatContent(chat);
      }
    }
    return null;
  }

  Future<void> _edit(BuildContext context, WidgetRef ref) async {
    final points = ref.read(todoGamificationProvider).enabled;
    final result = await showDialog<_Edit>(
      context: context,
      builder: (dialog) => _EditDialog(
        item: item,
        showDifficulty: points,
        automatic: (due) => automaticTodoPriority(ref, item, due: due),
        origin: ref.read(todoOriginsProvider)[item.id],
        pinned: pinned,
        canMove: onMove != null,
        onOpen: item.hasOrigin
            ? (source) {
                Navigator.of(dialog).pop();
                openTodoOrigin(context, ref, item, source: source);
              }
            : null,
      ),
    );
    if (result == null) return;
    final list = ref.read(todoListProvider.notifier);
    if (result.delete) {
      list.remove(item.id);
      return;
    }
    final set = result.priority != item.marks.level;
    if (set || result.unpin || result.due != item.due) onChangedHere?.call();
    if (set) {
      list.setPriority(item.id, result.priority);
    } else if (result.unpin) {
      list.unpin(item.id);
    }
    list.edit(
      item.id,
      title: result.title,
      due: result.due,
      difficulty: result.difficulty,
    );
    if (result.move case final way?) onMove?.call(way);
    if (result.share && context.mounted) {
      await showTodoShareSheet(context, item.id);
    }
  }
}

class _Edit {
  const _Edit({
    required this.title,
    this.due,
    this.difficulty,
    this.priority,
    this.unpin = false,
    this.move,
    this.delete = false,
    this.share = false,
  });

  final String title;
  final DateTime? due;
  final int? difficulty;

  /// Null for automatic.
  final TodoImportance? priority;

  /// Gives up the place it was dragged to.
  final bool unpin;
  final TodoMove? move;
  final bool delete;

  /// Saved to be shared: what was just typed goes out, not what it replaced.
  final bool share;
}

/// Opens the chat [item] came from at [source], or at its latest source
/// message when none is given. An entry from before sources were kept opens
/// its chat where it was.
void openTodoOrigin(
  BuildContext context,
  WidgetRef ref,
  TodoItem item, {
  TodoSource? source,
}) {
  final at = source ?? item.latestSource;
  final chatId = at?.roomId ?? item.chatId;
  if (chatId == null) return;
  ref.read(chatOpenerProvider)(context, chatId, eventId: at?.eventId);
}

class _EditDialog extends StatefulWidget {
  const _EditDialog({
    required this.item,
    required this.automatic,
    this.origin,
    this.pinned = false,
    this.canMove = false,
    this.showDifficulty = false,
    this.onOpen,
  });

  final TodoItem item;

  /// What its priority comes to by itself on a day, and the chat it is from.
  final TodoPriority Function(DateTime? due) automatic;
  final TodoOrigin? origin;
  final bool pinned;
  final bool canMove;

  /// Opens the chat at a source message — null for the chat itself, on an
  /// entry from before sources were kept. Null for entries typed by hand.
  final void Function(TodoSource? source)? onOpen;

  /// Whether points are on, so how much work it is matters.
  final bool showDifficulty;

  @override
  State<_EditDialog> createState() => _EditDialogState();
}

class _EditDialogState extends State<_EditDialog> {
  late final _title = TextEditingController(text: widget.item.title);
  late DateTime? _due = widget.item.due;
  late int? _difficulty = widget.item.difficulty;
  late TodoImportance? _priority = widget.item.marks.level;
  bool _unpin = false;

  void _close({TodoMove? move, bool share = false}) =>
      Navigator.of(context).pop(
        _Edit(
          title: _title.text,
          due: _due,
          difficulty: _difficulty,
          priority: _priority,
          unpin: _unpin,
          move: move,
          share: share,
        ),
      );

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  Future<void> _pickDue() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _due ?? now,
      firstDate: DateTime(now.year - 1),
      lastDate: DateTime(now.year + 5),
    );
    if (picked != null) setState(() => _due = picked);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AlertDialog(
      title: Text(l10n.todoEditTitle),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _title,
            inputFormatters: const [TabMovesFocusFormatter()],
            textCapitalization: TextCapitalization.sentences,
            decoration: InputDecoration(labelText: l10n.todoTitleField),
          ),
          const SizedBox(height: WeftSpace.md),
          Wrap(
            spacing: WeftSpace.sm,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              OutlinedButton.icon(
                icon: const Icon(Icons.event_outlined, size: 18),
                label: Text(
                  _due == null
                      ? l10n.todoSetDue
                      : l10n.todoDueOn(
                          MaterialLocalizations.of(
                            context,
                          ).formatMediumDate(_due!),
                        ),
                ),
                onPressed: _pickDue,
              ),
              if (_due != null)
                IconButton(
                  tooltip: l10n.todoClearDue,
                  icon: const Icon(Icons.close_rounded),
                  onPressed: () => setState(() => _due = null),
                ),
            ],
          ),
          if (!widget.item.done) ...[
            const SizedBox(height: WeftSpace.md),
            TodoPriorityPicker(
              value: _priority,
              automatic: widget.automatic(_due),
              origin: widget.origin,
              due: _due,
              onChanged: (value) => setState(() => _priority = value),
              onUnpin:
                  widget.pinned &&
                      !_unpin &&
                      _priority == widget.item.marks.level &&
                      _due == widget.item.due
                  ? () => setState(() => _unpin = true)
                  : null,
            ),
          ],
          if (widget.canMove)
            TodoMoveButton(
              key: const ValueKey('todo-move'),
              label: l10n.todoMove,
              onMove: (move) => _close(move: move),
            ),
          if (widget.showDifficulty) ...[
            const SizedBox(height: WeftSpace.md),
            TodoDifficultyPicker(
              value: _difficulty ?? widget.item.effectiveDifficulty,
              onChanged: (value) => setState(() => _difficulty = value),
            ),
          ],
          if (widget.onOpen case final open?) ...[
            const SizedBox(height: WeftSpace.md),
            _Sources(item: widget.item, onOpen: open),
          ],
          const SizedBox(height: WeftSpace.sm),
          TextButton.icon(
            key: const ValueKey('todo-share'),
            icon: const Icon(Icons.share_outlined, size: 18),
            label: Text(l10n.commonShare),
            onPressed: () => _close(share: true),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(
            context,
          ).pop(_Edit(title: widget.item.title, delete: true)),
          child: Text(l10n.commonDelete),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.commonCancel),
        ),
        FilledButton(onPressed: _close, child: Text(l10n.commonSave)),
      ],
    );
  }
}

/// The messages an entry came from, newest first, each opening the chat at
/// it — the ones a tap on the entry does not reach. An entry from before
/// sources were kept offers its chat instead.
class _Sources extends StatelessWidget {
  const _Sources({required this.item, required this.onOpen});

  final TodoItem item;
  final void Function(TodoSource? source) onOpen;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    if (item.sources.isEmpty) {
      return TextButton.icon(
        key: const ValueKey('todo-open-chat'),
        icon: const Icon(Icons.chat_bubble_outline_rounded, size: 18),
        label: Text(l10n.todoOpenChat),
        onPressed: () => onOpen(null),
      );
    }
    final localisations = MaterialLocalizations.of(context);
    final alwaysUse24 = MediaQuery.alwaysUse24HourFormatOf(context);
    String when(TodoSource source) => l10n.todoSourceMessage(
      '${localisations.formatMediumDate(source.at)} '
      '${localisations.formatTimeOfDay(TimeOfDay.fromDateTime(source.at), alwaysUse24HourFormat: alwaysUse24)}',
    );
    return Column(
      key: const ValueKey('todo-sources'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(l10n.todoSourcesTitle, style: context.text.labelLarge),
        for (final source in item.sources.reversed)
          TextButton.icon(
            key: ValueKey('todo-source-${source.eventId}'),
            icon: const Icon(Icons.chat_bubble_outline_rounded, size: 18),
            label: Text(when(source)),
            onPressed: () => onOpen(source),
          ),
      ],
    );
  }
}

/// How much work a to-do is, 1 to 5, with what the chosen one means.
class TodoDifficultyPicker extends StatelessWidget {
  const TodoDifficultyPicker({
    super.key,
    required this.value,
    required this.onChanged,
  });

  final int value;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      key: const ValueKey('todo-difficulty'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(l10n.todoDifficultyLabel, style: context.text.labelLarge),
        const SizedBox(height: WeftSpace.xs),
        SegmentedButton<int>(
          segments: [
            for (var d = kTodoMinDifficulty; d <= kTodoMaxDifficulty; d++)
              ButtonSegment(
                value: d,
                label: Text('$d'),
                tooltip: todoDifficultyName(l10n, d),
              ),
          ],
          selected: {value},
          showSelectedIcon: false,
          onSelectionChanged: (s) => onChanged(s.first),
        ),
        const SizedBox(height: WeftSpace.xs),
        Text(
          todoDifficultyName(l10n, value),
          style: context.text.bodySmall?.copyWith(
            color: context.colors.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

/// What a difficulty means, in a few words.
String todoDifficultyName(AppL10n l10n, int difficulty) => switch (difficulty) {
  1 => l10n.todoDifficulty1,
  2 => l10n.todoDifficulty2,
  3 => l10n.todoDifficulty3,
  4 => l10n.todoDifficulty4,
  _ => l10n.todoDifficulty5,
};

/// The weekly goals offered, in points.
const List<int> kTodoWeeklyGoals = [
  10,
  20,
  30,
  50,
  75,
  100,
  kTodoMaxWeeklyGoal,
];

/// The switches: the assistant, the Home Assistant list, Apple Reminders and
/// the points.
///
/// Each says what it sends where before it can be switched on, like every
/// other gate in settings. Neither can be switched on without what it needs —
/// an AI endpoint, a connected Home Assistant — and says where to set that up
/// instead of failing quietly later.
class TodoSettingsSheet extends ConsumerStatefulWidget {
  const TodoSettingsSheet({super.key, this.toSharing = false});

  /// Opens at the switch for sharing points, which is the last one.
  final bool toSharing;

  @override
  ConsumerState<TodoSettingsSheet> createState() => _TodoSettingsSheetState();
}

class _TodoSettingsSheetState extends ConsumerState<TodoSettingsSheet> {
  final _sharing = GlobalKey();

  @override
  void initState() {
    super.initState();
    if (!widget.toSharing) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final sharing = _sharing.currentContext;
      if (sharing != null) unawaited(Scrollable.ensureVisible(sharing));
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final prefs = ref.watch(todoPreferencesProvider);
    final hasEndpoint = ref.watch(autoReplyEndpointProvider) != null;
    final game = ref.watch(todoGamificationProvider);

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsetsDirectional.fromSTEB(
          WeftSpace.lg,
          0,
          WeftSpace.lg,
          WeftSpace.lg,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            MoreTile(
              contentPadding: EdgeInsets.zero,
              title: PrivacyGatedTitle(
                title: l10n.todoAiTitle,
                warning: l10n.todoAiWarning,
              ),
              text: hasEndpoint
                  ? l10n.todoAiSubtitle
                  : l10n.todoAiNeedsEndpoint(SettingsPaths.ai(l10n)),
              more: hasEndpoint ? l10n.todoAiMore : null,
              value: prefs.aiEnabled && hasEndpoint,
              onChanged: hasEndpoint
                  ? (v) => writeTodoPreference(ref, TodoSettings.aiEnabled, v)
                  : null,
            ),
            // Only while the assistant reads chats: leaving a chat out of a
            // feature that is off would be a list that does nothing.
            if (prefs.aiEnabled && hasEndpoint) ...[
              ExcludedChatsRow(
                title: l10n.todoExcludedTitle,
                explanation: l10n.todoExcludedSubtitle,
                more: l10n.todoExcludedMore,
                excluded: todoPreferencesProvider.select(
                  (p) => p.excludedChats,
                ),
                onChanged: (chatId, {required excluded}) =>
                    writeTodoChatExcluded(ref, chatId, excluded: excluded),
                icon: Icons.playlist_remove_rounded,
                includeAgainTooltip: l10n.todoIncludeAgain,
              ),
            ],
            SwitchListTile(
              key: const ValueKey('todo-auto-priority'),
              contentPadding: EdgeInsets.zero,
              title: Text(l10n.todoAutoPriorityTitle),
              subtitle: Text(l10n.todoAutoPrioritySubtitle),
              value: prefs.autoPriority,
              onChanged: (v) =>
                  writeTodoPreference(ref, TodoSettings.autoPriority, v),
            ),
            const TodoHomeAssistantSettings(),
            const TodoRemindersSettings(),
            const Divider(height: WeftSpace.xl),
            SwitchListTile(
              key: const ValueKey('todo-gamification'),
              contentPadding: EdgeInsets.zero,
              title: Text(l10n.todoGamificationTitle),
              subtitle: Text(l10n.todoGamificationSubtitle),
              value: game.enabled,
              onChanged: (v) => writeTodoGamification(
                ref,
                TodoGamificationSettings.enabled,
                v,
              ),
            ),
            if (game.enabled)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: WeftSpace.sm),
                child: WeftDropdownField<int>(
                  key: const ValueKey('todo-weekly-goal'),
                  isExpanded: true,
                  initialValue: kTodoWeeklyGoals.contains(game.weeklyGoal)
                      ? game.weeklyGoal
                      : null,
                  decoration: InputDecoration(
                    labelText: l10n.todoStatsWeeklyGoal,
                  ),
                  items: [
                    for (final goal in kTodoWeeklyGoals)
                      DropdownMenuItem(
                        value: goal,
                        child: Text(l10n.todoPoints(goal)),
                      ),
                  ],
                  onChanged: (goal) {
                    if (goal == null) return;
                    writeTodoGamification(
                      ref,
                      TodoGamificationSettings.weeklyGoal,
                      goal,
                    );
                  },
                ),
              ),
            KeyedSubtree(
              key: _sharing,
              child: MoreTile(
                key: const ValueKey('todo-share'),
                contentPadding: EdgeInsets.zero,
                title: PrivacyGatedTitle(
                  title: l10n.todoShareTitle,
                  warning: l10n.todoShareWarning,
                ),
                text: game.enabled
                    ? l10n.todoShareSubtitle
                    : l10n.todoShareNeedsGamification,
                more: game.enabled ? l10n.todoShareMore : null,
                value: game.share,
                onChanged: game.enabled
                    ? (v) => writeTodoGamification(
                        ref,
                        TodoGamificationSettings.share,
                        v,
                      )
                    : null,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
