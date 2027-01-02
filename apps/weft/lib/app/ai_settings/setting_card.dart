import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:weft_design/weft_design.dart';

import '../localisation.dart';
import '../notification_providers.dart';
import '../outgoing_card.dart' show OutgoingCardBox;
import '../providers.dart';
import '../reply_reminder_providers.dart';
import '../settings.dart';
import '../stores.dart';
import 'setting_catalogue.dart';
import 'setting_changes.dart';
import 'setting_control.dart';
import 'setting_spec.dart';

/// What [change] is about: the setting, and the chat it is of.
String settingChangeTitle(AppL10n l10n, SettingChange change) => [
  settingById(change.setting)?.name(l10n) ?? change.setting,
  if (change.chatTitle case final title?) cleanName(title),
].join(' · ');

/// A clock time for today, with the date before that.
String settingChangeTime(AppL10n l10n, DateTime at) {
  final local = at.toLocal();
  final now = clock.now().toLocal();
  final today =
      local.year == now.year &&
      local.month == now.month &&
      local.day == now.day;
  return today
      ? clockFormat(l10n.localeName).format(local)
      : DateFormat.MMMEd(l10n.localeName).addClock().format(local);
}

/// The change of a setting: what it was and what it is, with a way back; or
/// what it would be, to agree to; or the way to the page only the user can
/// change it on.
///
/// The same for the assistant's chat, the note about a program, and the list
/// of all changes.
class SettingChangeView extends ConsumerWidget {
  const SettingChangeView({
    super.key,
    required this.change,
    this.showClient = false,
    this.armed = true,
  });

  final SettingChange change;

  /// Whether to say which program it was.
  final bool showClient;

  /// False while a tap may still have been meant for what was there before.
  final bool armed;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Whatever a setting is kept in: undoing depends on what is set now.
    ref
      ..watch(settingsRevisionProvider)
      ..watch(appearanceProvider)
      ..watch(notificationPolicyProvider)
      ..watch(replyReminderSettingsProvider)
      ..watch(chatsProvider);
    final l10n = context.l10n;
    final ledger = ref.read(settingChangesProvider.notifier);
    final spec = settingById(change.setting);
    final control = spec?.control;
    final waiting = change.status == SettingChangeStatus.waiting;
    final leads = change.status == SettingChangeStatus.page;
    final muted = context.text.bodySmall?.copyWith(
      color: context.colors.onSurfaceVariant,
    );
    // Undoing goes back to what is set at the tap, so that is what a waiting
    // one shows.
    final before = waiting && spec != null
        ? ledger.current(spec, change.chatId)
        : change.before;
    final after = change.after;
    final brings = waiting && spec != null && after != null
        ? ledger.brings(spec, l10n, after)
        : null;
    final undoable = ledger.canUndo(change);
    // Not while it is as it was before: a mute takes a moment to come back
    // from the server.
    final again =
        change.status == SettingChangeStatus.changed &&
        !undoable &&
        spec != null &&
        !SettingControl.same(ledger.current(spec, change.chatId), before);
    final time = settingChangeTime(l10n, change.at);
    final (String status, IconData icon) = switch (change.status) {
      SettingChangeStatus.waiting => (
        l10n.outgoingStateNotChangedYet,
        Icons.schedule_rounded,
      ),
      SettingChangeStatus.changed => (
        l10n.aiSettingStateChanged(time),
        Icons.check_rounded,
      ),
      SettingChangeStatus.undone => (
        l10n.aiSettingStateUndone,
        Icons.undo_rounded,
      ),
      SettingChangeStatus.refused => (
        l10n.outgoingStateRefused,
        Icons.block_rounded,
      ),
      SettingChangeStatus.expired => (
        l10n.aiSettingStateExpired,
        Icons.timer_off_outlined,
      ),
      SettingChangeStatus.failed => (
        l10n.aiSettingStateFailed,
        Icons.error_outline_rounded,
      ),
      SettingChangeStatus.page => (
        l10n.aiSettingStatePage,
        Icons.lock_outline_rounded,
      ),
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(settingChangeTitle(l10n, change), style: context.text.titleSmall),
        if (showClient && change.client != null)
          Text(l10n.aiSettingByProgram(change.client!), style: muted),
        if (control != null && before != null && after != null && !leads)
          Padding(
            padding: const EdgeInsets.only(top: WeftSpace.xs),
            child: _FromTo(
              before: control.show(l10n, before),
              after: control.show(l10n, after),
              made: change.status == SettingChangeStatus.changed || waiting,
            ),
          ),
        // What it does, before somebody agrees to it; or what else it starts,
        // which matters more.
        if (waiting && brings == null)
          if (spec?.about?.call(l10n) case final about?)
            Padding(
              padding: const EdgeInsets.only(top: WeftSpace.xs),
              child: Text(about, style: muted),
            ),
        if (brings != null)
          Padding(
            key: ValueKey('setting-brings-${change.id}'),
            padding: const EdgeInsets.only(top: WeftSpace.sm),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.info_outline_rounded,
                  size: 18,
                  color: context.colors.primary,
                ),
                const SizedBox(width: WeftSpace.sm),
                Expanded(child: Text(brings, style: context.text.bodyMedium)),
              ],
            ),
          ),
        const SizedBox(height: WeftSpace.sm),
        Row(
          children: [
            Icon(icon, size: 16, color: context.colors.onSurfaceVariant),
            const SizedBox(width: WeftSpace.xs),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(status, style: muted),
                  if (again) Text(l10n.aiSettingStateAgain, style: muted),
                ],
              ),
            ),
            if (undoable)
              TextButton(
                key: ValueKey('setting-undo-${change.id}'),
                onPressed: () => unawaited(ledger.undo(change.id)),
                child: Text(l10n.aiSettingUndo),
              ),
            if (leads && spec != null)
              FilledButton.tonal(
                key: ValueKey('setting-open-${change.id}'),
                onPressed: () =>
                    ref.read(settingPageOpenerProvider)(context, spec.page),
                child: Text(l10n.aiSettingOpenPage),
              ),
          ],
        ),
        if (waiting)
          Padding(
            padding: const EdgeInsets.only(top: WeftSpace.sm),
            child: Wrap(
              alignment: WrapAlignment.end,
              spacing: WeftSpace.sm,
              children: [
                TextButton(
                  key: ValueKey('setting-refuse-${change.id}'),
                  onPressed: armed ? () => ledger.refuse(change.id) : null,
                  child: Text(l10n.commonNotNow),
                ),
                FilledButton(
                  key: ValueKey('setting-approve-${change.id}'),
                  onPressed: armed
                      ? () => unawaited(ledger.approve(change.id))
                      : null,
                  child: Text(l10n.aiSettingChange),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

/// "Light → Dark".
class _FromTo extends StatelessWidget {
  const _FromTo({
    required this.before,
    required this.after,
    required this.made,
  });

  final String before;
  final String after;

  /// Whether [after] is what counts now, or would with a yes.
  final bool made;

  @override
  Widget build(BuildContext context) {
    final quiet = context.text.bodyLarge?.copyWith(
      color: context.colors.onSurfaceVariant,
    );
    return Semantics(
      container: true,
      label: context.l10n.aiSettingFromTo(before, after),
      excludeSemantics: true,
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: WeftSpace.sm,
        children: [
          Text(before, style: quiet),
          Icon(
            Icons.arrow_forward_rounded,
            size: 18,
            color: context.colors.onSurfaceVariant,
          ),
          Text(
            after,
            style: made
                ? context.text.bodyLarge?.copyWith(fontWeight: FontWeight.w600)
                : quiet,
          ),
        ],
      ),
    );
  }
}

/// The change kept as [id], as a card in the assistant's chat. Nothing for
/// one that is not kept any more: the chat may come from a backup, the
/// changes never do.
class SettingCardView extends ConsumerWidget {
  const SettingCardView({super.key, required this.id});

  final String id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final change = ref.watch(
      settingChangesProvider.select(
        (changes) => changes.where((c) => c.id == id).firstOrNull,
      ),
    );
    if (change == null) return const SizedBox.shrink();
    return OutgoingCardBox(
      key: ValueKey('setting-card-$id'),
      child: Padding(
        padding: const EdgeInsets.all(WeftSpace.md),
        child: SettingChangeView(change: change),
      ),
    );
  }
}
