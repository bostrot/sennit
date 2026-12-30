import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/apple_reminders_providers.dart';
import '../../app/localisation.dart';
import '../../app/show_more.dart';
import '../../services/todo/reminders/apple_reminders.dart';
import '../../services/todo/reminders/reminder_sync.dart';

/// "Apple Reminders" in the to-do settings: the switch, which list, and what
/// is wrong when something is. Nothing at all off Apple's platforms.
class TodoRemindersSettings extends ConsumerStatefulWidget {
  const TodoRemindersSettings({super.key});

  @override
  ConsumerState<TodoRemindersSettings> createState() =>
      _TodoRemindersSettingsState();
}

class _TodoRemindersSettingsState extends ConsumerState<TodoRemindersSettings> {
  /// The drop-down's value for a list that does not exist yet.
  static const String _newList = '';

  List<RemindersList> _lists = const [];
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_loadLists());
  }

  Future<void> _loadLists() async {
    final sync = ref.read(reminderSyncProvider);
    if (sync == null || !sync.enabled) return;
    try {
      final lists = await sync.api.lists();
      if (mounted) setState(() => _lists = lists);
    } on Object {
      // Without access there are none; the problem line says so.
    }
  }

  Future<void> _run(Future<void> Function(ReminderSync sync) action) async {
    final sync = ref.read(reminderSyncProvider);
    if (sync == null || _busy) return;
    setState(() => _busy = true);
    await action(sync);
    if (!mounted) return;
    setState(() => _busy = false);
    await _loadLists();
  }

  /// Whether to remove the reminders from the current list; null to cancel.
  /// Not asked where Sennit cannot reach them anyway.
  Future<bool?> _askRemove(ReminderStatus status) async {
    final list = status.list;
    if (list == null ||
        status.problem == ReminderProblem.noAccess ||
        status.problem == ReminderProblem.listGone) {
      return false;
    }
    final l10n = context.l10n;
    return showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(l10n.todoRemindersOffTitle),
        content: Text(l10n.todoRemindersOffBody(list.title)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(),
            child: Text(l10n.commonCancel),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(true),
            child: Text(l10n.todoRemindersRemove),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialog).pop(false),
            child: Text(l10n.todoRemindersKeep),
          ),
        ],
      ),
    );
  }

  Future<void> _toggle(ReminderStatus status, {required bool on}) async {
    if (on) return _run((sync) => sync.enable());
    final remove = await _askRemove(status);
    if (remove == null || !mounted) return;
    await _run((sync) => sync.disable(removeReminders: remove));
  }

  Future<void> _choose(ReminderStatus status, String? id) async {
    final to = _lists.where((list) => list.id == id).firstOrNull;
    if (id == null || id == status.list?.id) return;
    final remove = await _askRemove(status);
    if (!mounted) return;
    // Rebuilt either way, so a cancelled choice shows the old list again.
    if (remove == null) return setState(() {});
    await _run((sync) => sync.useList(to, removeReminders: remove));
  }

  @override
  Widget build(BuildContext context) {
    final status = ref.watch(reminderStatusProvider);
    if (status == null) return const SizedBox.shrink();
    final l10n = context.l10n;
    final muted = context.text.bodySmall?.copyWith(
      color: context.colors.onSurfaceVariant,
    );
    final current = status.list?.id;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Divider(height: WeftSpace.xl),
        MoreTile(
          key: const ValueKey('todo-reminders'),
          contentPadding: EdgeInsets.zero,
          title: Text(l10n.todoRemindersTitle),
          text: l10n.todoRemindersSubtitle,
          more: l10n.todoRemindersMore,
          value: status.enabled,
          onChanged: _busy ? null : (on) => _toggle(status, on: on),
        ),
        if (status.problem case final problem?)
          _Problem(
            problem: problem,
            onOpenSettings: () =>
                unawaited(ref.read(appleRemindersProvider).openSettings()),
            onAddAgain: _busy ? null : () => _run((sync) => sync.addAgain()),
          ),
        if (status.enabled && _lists.isNotEmpty) ...[
          const SizedBox(height: WeftSpace.sm),
          DropdownButtonFormField<String>(
            // A new field for each list in use: it keeps its own value.
            key: ValueKey('todo-reminders-list-$current-$_busy'),
            isExpanded: true,
            initialValue: _lists.any((list) => list.id == current)
                ? current
                : null,
            decoration: InputDecoration(labelText: l10n.todoRemindersListField),
            items: [
              for (final list in _lists)
                DropdownMenuItem(
                  value: list.id,
                  child: Text(
                    [list.title, ?list.account].join(' · '),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              if (!_lists.any((l) => l.title == ReminderSync.ownListTitle))
                DropdownMenuItem(
                  value: _newList,
                  child: Text(
                    l10n.todoRemindersNewList(ReminderSync.ownListTitle),
                  ),
                ),
            ],
            onChanged: _busy ? null : (id) => _choose(status, id),
          ),
          const SizedBox(height: WeftSpace.sm),
          ShortText(
            l10n.todoRemindersListHint,
            more: l10n.todoRemindersListHintMore,
            style: muted,
          ),
        ],
      ],
    );
  }
}

/// What is wrong, and the one thing that helps.
class _Problem extends StatelessWidget {
  const _Problem({
    required this.problem,
    required this.onOpenSettings,
    required this.onAddAgain,
  });

  final ReminderProblem problem;
  final VoidCallback onOpenSettings;
  final VoidCallback? onAddAgain;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final (message, action, onPressed) = switch (problem) {
      ReminderProblem.noAccess => (
        l10n.todoRemindersNoAccess,
        l10n.commonSettings,
        onOpenSettings,
      ),
      ReminderProblem.listGone => (l10n.todoRemindersListGone, null, null),
      ReminderProblem.emptied => (
        l10n.todoRemindersEmptied,
        l10n.todoRemindersAddAgain,
        onAddAgain,
      ),
      ReminderProblem.failed => (l10n.todoRemindersFailed, null, null),
    };
    return Semantics(
      liveRegion: true,
      child: Row(
        key: ValueKey('todo-reminders-${problem.name}'),
        children: [
          Expanded(
            child: Text(message, style: TextStyle(color: context.colors.error)),
          ),
          if (action != null)
            TextButton(onPressed: onPressed, child: Text(action)),
        ],
      ),
    );
  }
}
