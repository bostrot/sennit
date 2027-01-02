import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/home_assistant_providers.dart';
import '../../app/home_assistant_todo_providers.dart';
import '../../app/localisation.dart';
import '../../app/show_more.dart';
import '../../app/settings_paths.dart';
import '../../app/todo_gamification_providers.dart';
import '../../app/todo_providers.dart';
import '../../services/integrations/home_assistant.dart';
import '../../services/todo/home_assistant/home_assistant_todo_sync.dart';

/// "Sync with Home Assistant" in the to-do settings: the switch, which list,
/// what that list cannot take, and what is wrong when something is.
///
/// Turning the switch on only asks for the list. Nothing is read or written
/// before one is chosen.
class TodoHomeAssistantSettings extends ConsumerStatefulWidget {
  const TodoHomeAssistantSettings({super.key});

  @override
  ConsumerState<TodoHomeAssistantSettings> createState() =>
      _TodoHomeAssistantSettingsState();
}

class _TodoHomeAssistantSettingsState
    extends ConsumerState<TodoHomeAssistantSettings> {
  List<HomeAssistantTodoList>? _lists;
  bool _loading = false;
  bool _loadFailed = false;
  bool _choosing = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    if (ref.read(homeAssistantTodoStatusProvider)?.list != null) {
      unawaited(_loadLists());
    }
  }

  Future<void> _loadLists() async {
    final api = ref.read(homeAssistantListsProvider);
    if (api == null || _loading) return;
    setState(() {
      _loading = true;
      _loadFailed = false;
    });
    List<HomeAssistantTodoList>? lists;
    try {
      lists = await api.lists();
    } on Object {
      // Said below, without the reason: it would quote the address.
    }
    if (!mounted) return;
    setState(() {
      _loading = false;
      _loadFailed = lists == null;
      _lists = lists ?? _lists;
    });
  }

  Future<void> _run(
    Future<void> Function(HomeAssistantTodoSync sync) action,
  ) async {
    final sync = ref.read(homeAssistantTodoSyncProvider);
    if (sync == null || _busy) return;
    setState(() => _busy = true);
    await action(sync);
    if (mounted) setState(() => _busy = false);
  }

  /// Whether to take out of the current list what Sennit put there; null to
  /// cancel.
  Future<bool?> _askRemove(ConnectedList list) {
    final l10n = context.l10n;
    return showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(l10n.todoHaOffTitle),
        content: Text(l10n.todoHaOffBody(list.name)),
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

  Future<void> _toggle(ConnectedList? list, {required bool on}) async {
    if (on) {
      setState(() => _choosing = true);
      return _loadLists();
    }
    if (list == null) return setState(() => _choosing = false);
    final remove = await _askRemove(list);
    if (remove == null || !mounted) return;
    setState(() => _choosing = false);
    await _run((sync) => sync.disconnect(removeOurs: remove));
  }

  Future<void> _choose(ConnectedList? current, String? entity) async {
    final to = _lists?.where((l) => l.entityId == entity).firstOrNull;
    if (to == null || to.entityId == current?.entity) return;
    if (current == null) {
      await _run((sync) => sync.connect(to.entityId, to.name));
      if (mounted) setState(() => _choosing = false);
      return;
    }
    final remove = await _askRemove(current);
    if (!mounted) return;
    // Rebuilt either way, so a cancelled choice shows the old list again.
    if (remove == null) return setState(() {});
    await _run(
      (sync) => sync.useList(to.entityId, to.name, removeOurs: remove),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final status = ref.watch(homeAssistantTodoStatusProvider);
    final counts = ref.watch(todoGamificationProvider.select((g) => g.enabled));
    final muted = context.text.bodySmall?.copyWith(
      color: context.colors.onSurfaceVariant,
    );
    final list = status?.list;
    final on = status != null && (list != null || _choosing);
    Widget note(String text, {String? more}) => Padding(
      padding: const EdgeInsets.only(top: WeftSpace.sm),
      child: ShortText(text, more: more, style: muted),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Divider(height: WeftSpace.xl),
        if (status == null)
          // Straight there: the settings do not list the connections for
          // everybody.
          ListTile(
            key: const ValueKey('todo-ha-connect'),
            contentPadding: EdgeInsets.zero,
            title: Text(l10n.todoHaTitle),
            subtitle: Text(
              l10n.todoHaNeedsSetup(SettingsPaths.integrations(l10n)),
            ),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () => ref.read(integrationsOpenerProvider)?.call(context),
          )
        else
          MoreTile(
            key: const ValueKey('todo-ha'),
            contentPadding: EdgeInsets.zero,
            title: Text(l10n.todoHaTitle),
            text: l10n.todoHaSubtitle,
            more: l10n.todoHaMore,
            value: on,
            onChanged: _busy ? null : (on) => _toggle(list, on: on),
          ),
        if (status != null && status.oneWay && !on)
          _Line(
            key: const ValueKey('todo-ha-one-way'),
            text: l10n.todoHaOneWay,
            style: muted,
            actions: [
              (
                l10n.todoHaOneWayStop,
                () => writeTodoPreference(
                  ref,
                  TodoSettings.homeAssistantSync,
                  false,
                ),
              ),
            ],
          ),
        if (status?.problem case final problem?)
          _problem(l10n, status!, problem),
        if (on) ...[
          if (_loadFailed)
            // The problem above already says that nothing answers.
            if (status.problem == null)
              _Line(
                key: const ValueKey('todo-ha-lists-failed'),
                text: l10n.todoHaLoadFailed,
                actions: [(l10n.settingsTryAgain, _loadLists)],
              )
            else
              const SizedBox.shrink()
          else if (_lists == null)
            const Padding(
              padding: EdgeInsets.all(WeftSpace.md),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (_lists!.isEmpty)
            note(l10n.todoHaNoLists)
          else ...[
            const SizedBox(height: WeftSpace.md),
            WeftDropdownField<String>(
              // A new field for each list in use: it keeps its own value.
              key: ValueKey('todo-ha-list-${list?.entity}-$_busy'),
              isExpanded: true,
              initialValue: _lists!.any((l) => l.entityId == list?.entity)
                  ? list?.entity
                  : null,
              decoration: InputDecoration(labelText: l10n.todoHaListField),
              items: [
                for (final list in _lists!)
                  DropdownMenuItem(
                    value: list.entityId,
                    child: Text(list.name, overflow: TextOverflow.ellipsis),
                  ),
              ],
              onChanged: _busy ? null : (entity) => _choose(list, entity),
            ),
          ],
          note(l10n.todoHaListHint, more: l10n.todoHaListHintMore),
          if (status.features case final features? when list != null) ...[
            if (!features.dates) note(l10n.todoHaNoDates),
            if (!features.complete) note(l10n.todoHaLimited),
          ],
          note(l10n.todoHaOrderStays),
          if (counts) note(l10n.todoHaPoints),
        ],
      ],
    );
  }

  /// What is wrong, and what helps.
  Widget _problem(
    AppL10n l10n,
    HomeAssistantTodoStatus status,
    HomeAssistantTodoProblem problem,
  ) {
    final tryAgain = (l10n.settingsTryAgain, () => _run((s) => s.tryAgain()));
    final (text, actions) = switch (problem) {
      HomeAssistantTodoProblem.unreachable => (
        l10n.todoHaUnreachable,
        [tryAgain],
      ),
      HomeAssistantTodoProblem.refused => (
        l10n.todoHaRefused(SettingsPaths.integrations(l10n)),
        [tryAgain],
      ),
      HomeAssistantTodoProblem.notReady => (l10n.todoHaNotReady, [tryAgain]),
      HomeAssistantTodoProblem.listGone => (l10n.todoHaListGone, [tryAgain]),
      HomeAssistantTodoProblem.failed => (l10n.todoHaFailed, [tryAgain]),
      HomeAssistantTodoProblem.manyGone => (
        l10n.todoHaManyGone(status.goneCount),
        [
          (l10n.todoHaRemoveHere, () => _run((s) => s.removeGone())),
          (l10n.todoRemindersAddAgain, () => _run((s) => s.addAgain())),
        ],
      ),
      HomeAssistantTodoProblem.otherServer => (
        l10n.todoHaOtherServer,
        [(l10n.todoHaUseThisServer, () => _run((s) => s.useThisServer()))],
      ),
    };
    return Semantics(
      liveRegion: true,
      child: _Line(
        key: ValueKey('todo-ha-${problem.name}'),
        text: text,
        style: TextStyle(color: context.colors.error),
        actions: _busy
            ? [for (final (label, _) in actions) (label, null)]
            : actions,
      ),
    );
  }
}

/// A sentence with what can be done about it under it.
class _Line extends StatelessWidget {
  const _Line({
    super.key,
    required this.text,
    required this.actions,
    this.style,
  });

  final String text;
  final TextStyle? style;
  final List<(String, VoidCallback?)> actions;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(text, style: style),
      Wrap(
        spacing: WeftSpace.sm,
        children: [
          for (final (label, onPressed) in actions)
            TextButton(onPressed: onPressed, child: Text(label)),
        ],
      ),
    ],
  );
}
