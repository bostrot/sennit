import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/a11y.dart';
import '../../app/auto_reply_providers.dart' show autoReplyEndpointProvider;
import '../../app/chat_opener.dart';
import '../../app/localisation.dart';
import '../../app/todo_gamification_providers.dart';
import '../../app/todo_providers.dart';
import '../../services/integrations/home_assistant.dart';
import '../../services/todo/todo_assistant.dart' show TodoProblem;
import '../../services/todo/todo_item.dart';
import '../../services/todo/todo_stats.dart' show kTodoMaxWeeklyGoal;
import '../settings/integrations_screen.dart' show homeAssistantProvider;
import '../settings/excluded_chats_list.dart';
import '../settings/settings_section.dart';
import 'todo_stats_screen.dart';

/// The to-do list: what is open on top, what is done folded away below.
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

  @override
  void dispose() {
    _field.dispose();
    _focus.dispose();
    super.dispose();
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
    final open = [
      for (final i in items)
        if (!i.done) i,
    ];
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
              icon: const Icon(Icons.insights_rounded),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const TodoStatsScreen(),
                ),
              ),
            ),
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
        child: ListView(
          padding: const EdgeInsets.symmetric(vertical: WeftSpace.md),
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: WeftSpace.lg),
              child: TextField(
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
            ),
            const SizedBox(height: WeftSpace.sm),
            if (points) const _PointsSummary(),
            const _AssistantProblem(),
            if (open.isEmpty)
              Padding(
                padding: const EdgeInsets.all(WeftSpace.lg),
                child: Text(
                  l10n.todoEmpty,
                  style: context.text.bodyMedium?.copyWith(
                    color: context.colors.onSurfaceVariant,
                  ),
                ),
              ),
            for (final item in open) _TodoTile(item: item),
            if (done.isNotEmpty) ...[
              const Divider(height: WeftSpace.xl),
              ListTile(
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
              if (_showDone)
                for (final item in done) _TodoTile(item: item),
            ],
          ],
        ),
      ),
    );
  }
}

/// This week's points against the goal and the streak, in one line that
/// opens the statistics.
class _PointsSummary extends ConsumerWidget {
  const _PointsSummary();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final stats = ref.watch(todoStatsProvider);
    final muted = context.colors.onSurfaceVariant;
    return InkWell(
      key: const ValueKey('todo-points-summary'),
      onTap: () => Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: (_) => const TodoStatsScreen())),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: WeftSpace.lg,
          vertical: WeftSpace.sm,
        ),
        child: Row(
          children: [
            Icon(Icons.star_rounded, size: 18, color: context.colors.primary),
            const SizedBox(width: WeftSpace.xs),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.todoStatsWeeklyGoalProgress(
                      stats.weekPoints,
                      stats.weeklyGoal,
                    ),
                    style: context.text.bodySmall?.copyWith(color: muted),
                  ),
                  const SizedBox(height: 2),
                  LinearProgressIndicator(value: stats.weekProgress),
                ],
              ),
            ),
            const SizedBox(width: WeftSpace.md),
            Icon(
              Icons.local_fire_department_rounded,
              size: 18,
              color: stats.currentStreak > 0 ? context.colors.tertiary : muted,
            ),
            Text(
              l10n.todoStatsStreakDays(stats.currentStreak),
              style: context.text.bodySmall?.copyWith(color: muted),
            ),
          ],
        ),
      ),
    );
  }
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
      padding: const EdgeInsets.symmetric(
        horizontal: WeftSpace.lg,
        vertical: WeftSpace.sm,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.error_outline_rounded, size: 18, color: color),
          const SizedBox(width: WeftSpace.sm),
          Expanded(
            child: Text(switch (problem) {
              TodoProblem.unreachable => l10n.todoAiProblemUnreachable,
              TodoProblem.refused => l10n.todoAiProblemRefused,
              TodoProblem.unreadable => l10n.todoAiProblemUnreadable,
            }, style: context.text.bodySmall?.copyWith(color: color)),
          ),
        ],
      ),
    );
  }
}

class _TodoTile extends ConsumerWidget {
  const _TodoTile({required this.item});

  final TodoItem item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final list = ref.read(todoListProvider.notifier);
    final points = ref.watch(todoGamificationProvider).enabled;
    final details = [
      if (points) l10n.todoDifficultyShort(item.effectiveDifficulty),
      if (item.due != null)
        l10n.todoDueOn(
          MaterialLocalizations.of(context).formatMediumDate(item.due!),
        ),
      if (item.chatTitle != null) l10n.todoFromChat(item.chatTitle!),
    ];
    final overdue =
        !item.done &&
        item.due != null &&
        item.due!.isBefore(DateUtils.dateOnly(DateTime.now()));

    return Dismissible(
      key: ValueKey('todo-${item.id}'),
      direction: DismissDirection.endToStart,
      background: Container(
        alignment: AlignmentDirectional.centerEnd,
        padding: const EdgeInsets.symmetric(horizontal: WeftSpace.lg),
        color: context.colors.errorContainer,
        child: Icon(
          Icons.delete_outline_rounded,
          color: context.colors.onErrorContainer,
        ),
      ),
      onDismissed: (_) {
        list.remove(item.id);
        showWeftMessage(context, l10n.todoDeleted);
      },
      child: _tile(
        context,
        title: Text(
          item.title,
          style: item.done
              ? TextStyle(
                  decoration: TextDecoration.lineThrough,
                  color: context.colors.onSurfaceVariant,
                )
              : null,
        ),
        subtitle: details.isEmpty
            ? null
            : Text(
                details.join(' · '),
                style: overdue ? TextStyle(color: context.colors.error) : null,
              ),
        onChanged: (value) => list.setDone(item.id, done: value ?? false),
        onOpen: item.hasOrigin
            ? () => openTodoOrigin(context, ref, item)
            : null,
        secondary: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (item.fromAi)
              Tooltip(
                message: l10n.todoAddedByAssistant,
                child: Icon(
                  Icons.auto_awesome_outlined,
                  size: 18,
                  semanticLabel: l10n.todoAddedByAssistant,
                  color: context.colors.onSurfaceVariant,
                ),
              ),
            IconButton(
              tooltip: l10n.todoEditTitle,
              icon: const Icon(Icons.edit_outlined),
              onPressed: () => _edit(context, ref),
            ),
          ],
        ),
      ),
    );
  }

  /// A tap that ticks the entry off — or, for one that came from a chat,
  /// opens that chat at the message, with the box beside it still ticking.
  Widget _tile(
    BuildContext context, {
    required Widget title,
    required Widget? subtitle,
    required Widget secondary,
    required ValueChanged<bool?> onChanged,
    required VoidCallback? onOpen,
  }) {
    if (onOpen == null) {
      return CheckboxListTile(
        controlAffinity: ListTileControlAffinity.leading,
        value: item.done,
        onChanged: onChanged,
        title: title,
        subtitle: subtitle,
        secondary: secondary,
      );
    }
    return Semantics(
      onTapHint: item.latestSource == null
          ? context.l10n.todoOpenChat
          : context.l10n.todoOpenSourceHint,
      child: ListTile(
        key: ValueKey('todo-open-${item.id}'),
        leading: Checkbox(value: item.done, onChanged: onChanged),
        title: title,
        subtitle: subtitle,
        trailing: secondary,
        onTap: onOpen,
      ),
    );
  }

  Future<void> _edit(BuildContext context, WidgetRef ref) async {
    final points = ref.read(todoGamificationProvider).enabled;
    final result = await showDialog<_Edit>(
      context: context,
      builder: (dialog) => _EditDialog(
        item: item,
        showDifficulty: points,
        onOpen: item.hasOrigin
            ? (source) {
                Navigator.of(dialog).pop();
                openTodoOrigin(context, ref, item, source: source);
              }
            : null,
      ),
    );
    if (result == null) return;
    if (result.delete) {
      ref.read(todoListProvider.notifier).remove(item.id);
      return;
    }
    ref
        .read(todoListProvider.notifier)
        .edit(
          item.id,
          title: result.title,
          due: result.due,
          difficulty: result.difficulty,
        );
  }
}

class _Edit {
  const _Edit({
    required this.title,
    this.due,
    this.difficulty,
    this.delete = false,
  });

  final String title;
  final DateTime? due;
  final int? difficulty;
  final bool delete;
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
    this.showDifficulty = false,
    this.onOpen,
  });

  final TodoItem item;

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
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _title,
            inputFormatters: const [TabMovesFocusFormatter()],
            autofocus: true,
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
        FilledButton(
          onPressed: () => Navigator.of(
            context,
          ).pop(_Edit(title: _title.text, due: _due, difficulty: _difficulty)),
          child: Text(l10n.commonSave),
        ),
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

/// The two switches: the assistant, and the Home Assistant mirror.
///
/// Each says what it sends where before it can be switched on, like every
/// other gate in settings. Neither can be switched on without what it needs —
/// an AI endpoint, a connected Home Assistant — and says where to set that up
/// instead of failing quietly later.
class TodoSettingsSheet extends ConsumerStatefulWidget {
  const TodoSettingsSheet({super.key});

  @override
  ConsumerState<TodoSettingsSheet> createState() => _TodoSettingsSheetState();
}

class _TodoSettingsSheetState extends ConsumerState<TodoSettingsSheet> {
  Future<List<HomeAssistantTodoList>>? _lists;

  /// Asks again on the next build. Not here: every settings write rebuilds
  /// [homeAssistantProvider] and closes the client it had, so a request
  /// started on the client in hand would be cut off by the write that
  /// prompted it. The build reads the fresh one.
  void _reloadLists() {
    setState(() {
      _lists = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final prefs = ref.watch(todoPreferencesProvider);
    final hasEndpoint = ref.watch(autoReplyEndpointProvider) != null;
    final ha = ref.watch(homeAssistantProvider);
    final game = ref.watch(todoGamificationProvider);
    if (ha != null && prefs.homeAssistantSync && _lists == null) {
      _lists = ha.todoLists();
    }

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
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: PrivacyGatedTitle(
                title: l10n.todoAiTitle,
                warning: l10n.todoAiWarning,
              ),
              subtitle: Text(
                hasEndpoint ? l10n.todoAiSubtitle : l10n.todoAiNeedsEndpoint,
              ),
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
                excluded: todoPreferencesProvider.select(
                  (p) => p.excludedChats,
                ),
                onChanged: (chatId, {required excluded}) =>
                    writeTodoChatExcluded(ref, chatId, excluded: excluded),
                icon: Icons.playlist_remove_rounded,
                includeAgainTooltip: l10n.todoIncludeAgain,
              ),
            ],
            const Divider(height: WeftSpace.xl),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(l10n.todoHaTitle),
              subtitle: Text(
                ha == null ? l10n.todoHaNeedsSetup : l10n.todoHaSubtitle,
              ),
              value: prefs.homeAssistantSync && ha != null,
              onChanged: ha == null
                  ? null
                  : (v) {
                      writeTodoPreference(
                        ref,
                        TodoSettings.homeAssistantSync,
                        v,
                      );
                      if (v) _reloadLists();
                    },
            ),
            if (ha != null && prefs.homeAssistantSync)
              FutureBuilder<List<HomeAssistantTodoList>>(
                future: _lists,
                builder: (context, snapshot) {
                  if (snapshot.connectionState != ConnectionState.done) {
                    return const Padding(
                      padding: EdgeInsets.all(WeftSpace.md),
                      child: Center(child: CircularProgressIndicator()),
                    );
                  }
                  if (snapshot.hasError) {
                    return Row(
                      children: [
                        Expanded(
                          child: Text(
                            l10n.todoHaLoadFailed('${snapshot.error}'),
                            style: TextStyle(color: context.colors.error),
                          ),
                        ),
                        TextButton(
                          onPressed: _reloadLists,
                          child: Text(l10n.commonRetry),
                        ),
                      ],
                    );
                  }
                  final lists = snapshot.data ?? const [];
                  if (lists.isEmpty) {
                    return Text(
                      l10n.todoHaNoLists,
                      style: context.text.bodySmall?.copyWith(
                        color: context.colors.onSurfaceVariant,
                      ),
                    );
                  }
                  final current = prefs.homeAssistantEntity;
                  return DropdownButtonFormField<String>(
                    initialValue: lists.any((l) => l.entityId == current)
                        ? current
                        : null,
                    decoration: InputDecoration(
                      labelText: l10n.todoHaListField,
                    ),
                    items: [
                      for (final list in lists)
                        DropdownMenuItem(
                          value: list.entityId,
                          child: Text(list.name),
                        ),
                    ],
                    onChanged: (entity) {
                      if (entity == null) return;
                      writeTodoPreference(
                        ref,
                        TodoSettings.homeAssistantEntity,
                        entity,
                      );
                    },
                  );
                },
              ),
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
                child: DropdownButtonFormField<int>(
                  key: const ValueKey('todo-weekly-goal'),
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
            SwitchListTile(
              key: const ValueKey('todo-share'),
              contentPadding: EdgeInsets.zero,
              title: PrivacyGatedTitle(
                title: l10n.todoShareTitle,
                warning: l10n.todoShareWarning,
              ),
              subtitle: Text(
                game.enabled
                    ? l10n.todoShareSubtitle
                    : l10n.todoShareNeedsGamification,
              ),
              value: game.share,
              onChanged: game.enabled
                  ? (v) => writeTodoGamification(
                      ref,
                      TodoGamificationSettings.share,
                      v,
                    )
                  : null,
            ),
          ],
        ),
      ),
    );
  }
}
