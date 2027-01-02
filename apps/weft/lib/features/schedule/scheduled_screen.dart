import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/localisation.dart';
import '../../app/message_scheduler.dart';
import '../../app/outgoing_card.dart';
import '../../app/outgoing_requests.dart';
import '../../app/outgoing_tools_providers.dart';
import '../../app/schedule_time_picker.dart';
import '../../app/waiting_separations.dart';
import '../../services/schedule/scheduled_actions.dart';

/// Everything waiting on a time: messages queued to send and reminders. Above
/// them, what programs connected to the MCP server want to send or schedule,
/// which waits for the user.
///
/// One list for both because the user's question is the same — "what did I
/// set up for later?" — and the answer used to be scattered over every chat
/// it was set up in. Each entry can be moved, edited or taken back here.
class ScheduledScreen extends ConsumerWidget {
  const ScheduledScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final messages = [...ref.watch(messageSchedulerProvider)]
      ..sort((a, b) => a.dueAtMs.compareTo(b.dueAtMs));
    final reminders = [...ref.watch(reminderListProvider)]
      ..sort((a, b) => a.dueAtMs.compareTo(b.dueAtMs));

    final waiting = ref.watch(waitingRequestsProvider);

    return Scaffold(
      appBar: WeftAppBar(title: Text(l10n.scheduledTitle)),
      body: WeftReadingPane(
        child: messages.isEmpty && reminders.isEmpty && waiting.isEmpty
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(WeftSpace.xl),
                  child: Text(
                    l10n.scheduledEmpty,
                    textAlign: TextAlign.center,
                    style: context.text.bodyMedium?.copyWith(
                      color: context.colors.onSurfaceVariant,
                    ),
                  ),
                ),
              )
            : ListView(
                padding: EdgeInsets.only(
                  bottom: WeftSpace.xxl + MediaQuery.paddingOf(context).bottom,
                ),
                children: [
                  if (waiting.isNotEmpty) ...[
                    _Header(l10n.outgoingWaitingHeader),
                    for (final request in waiting)
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: WeftSpace.lg,
                        ),
                        child: OutgoingCardView(
                          id: request.id,
                          text: request.text,
                          at: request.at,
                          card: request.card,
                          outbox: ref.watch(programOutboxProvider),
                        ),
                      ),
                  ],
                  if (messages.isNotEmpty) ...[
                    _Header(l10n.scheduledMessagesHeader),
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: WeftSpace.lg,
                      ),
                      child: Text(
                        l10n.outgoingOpenNote,
                        style: context.text.bodySmall?.copyWith(
                          color: context.colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                    for (final message in messages)
                      _ScheduledMessageTile(message: message),
                  ],
                  if (reminders.isNotEmpty) ...[
                    _Header(l10n.scheduledRemindersHeader),
                    for (final reminder in reminders)
                      _ReminderTile(reminder: reminder),
                  ],
                ],
              ),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsetsDirectional.fromSTEB(
      WeftSpace.lg,
      WeftSpace.lg,
      WeftSpace.lg,
      WeftSpace.xs,
    ),
    child: Semantics(
      header: true,
      child: Text(
        text,
        style: context.text.labelLarge?.copyWith(
          color: context.colors.primary,
          fontWeight: FontWeight.w700,
        ),
      ),
    ),
  );
}

enum _Action { choosePerson, sendAgain, people, editText, changeTime, delete }

class _ScheduledMessageTile extends ConsumerWidget {
  const _ScheduledMessageTile({required this.message});

  final ScheduledMessage message;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheduler = ref.read(messageSchedulerProvider.notifier);

    Future<void> act(_Action action) async {
      switch (action) {
        case _Action.choosePerson:
          for (final key in message.failed) {
            if (!context.mounted) return;
            // Also a single one: only here it has its address, and the name
            // may be that of two people.
            final chat = await pickSeparated(
              context,
              ref,
              title: context.l10n.scheduledChoosePerson,
              body: message.body,
              chats: scheduler.choicesFor(message.id, key),
            );
            if (chat == null || !context.mounted) return;
            if (!await confirmSendTo(context, chat.title)) return;
            await scheduler.sendTo(message.id, key, chat);
          }
        case _Action.sendAgain:
          await scheduler.sendAgain(message.id);
        case _Action.people:
          await showDialog<void>(
            context: context,
            builder: (_) => _PeopleDialog(message: message),
          );
        case _Action.editText:
          final body = await _editText(context, message.body);
          if (body != null) scheduler.edit(message.id, body: body);
        case _Action.changeTime:
          final when = await pickScheduleTime(context, from: message.dueAt);
          if (when != null) scheduler.edit(message.id, dueAt: when);
        case _Action.delete:
          scheduler.cancel(message.id);
      }
    }

    final l10n = context.l10n;
    final people = message.people.length;
    return _EntryTile(
      icon: message.isBroadcast
          ? Icons.campaign_outlined
          : Icons.schedule_send_rounded,
      chatTitle: !message.isBroadcast
          ? message.chatTitle
          : message.chatTitle.isEmpty
          ? l10n.scheduledChats(people)
          : [
              message.chatTitle,
              l10n.broadcastListMemberCount(people),
            ].join(' · '),
      dueAt: message.dueAt,
      body: message.body,
      problem: message.separated
          ? l10n.scheduledSeparated
          : !message.stuck
          ? null
          : message.unsure
          ? l10n.scheduledUnsure
          : l10n.scheduledStuck,
      progress: message.isBroadcast && message.done.isNotEmpty
          ? l10n.scheduledPartly(message.done.length, people)
          : null,
      actions: [
        if (message.separated)
          _Action.choosePerson
        else if (message.stuck)
          _Action.sendAgain,
        if (message.isBroadcast) _Action.people,
        _Action.editText,
        _Action.changeTime,
        _Action.delete,
      ],
      onAction: act,
    );
  }
}

class _ReminderTile extends ConsumerWidget {
  const _ReminderTile({required this.reminder});

  final PendingReminder reminder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final reminders = ref.read(reminderListProvider.notifier);

    Future<void> act(_Action action) async {
      switch (action) {
        case _Action.changeTime:
          final when = await pickScheduleTime(context, from: reminder.dueAt);
          if (when != null) await reminders.reschedule(reminder, when);
        case _Action.delete:
          await reminders.cancel(reminder);
        case _Action.editText ||
            _Action.people ||
            _Action.choosePerson ||
            _Action.sendAgain:
          break;
      }
    }

    return _EntryTile(
      icon: Icons.alarm_rounded,
      chatTitle: reminder.chatTitle.isEmpty
          ? reminder.title
          : reminder.chatTitle,
      dueAt: reminder.dueAt,
      body: reminder.body,
      actions: const [_Action.changeTime, _Action.delete],
      onAction: act,
    );
  }
}

class _EntryTile extends StatelessWidget {
  const _EntryTile({
    required this.icon,
    required this.chatTitle,
    required this.dueAt,
    required this.body,
    required this.actions,
    required this.onAction,
    this.problem,
    this.progress,
  });

  final IconData icon;
  final String chatTitle;
  final DateTime dueAt;
  final String body;

  /// Why it is still here although its time has come.
  final String? problem;

  /// How many got it already.
  final String? progress;
  final List<_Action> actions;
  final Future<void> Function(_Action) onAction;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    String label(_Action action) => switch (action) {
      _Action.choosePerson => l10n.scheduledChoosePerson,
      _Action.sendAgain => l10n.scheduledSendAgain,
      _Action.people => l10n.broadcastListPeople,
      _Action.editText => l10n.scheduledEditText,
      _Action.changeTime => l10n.scheduledChangeTime,
      _Action.delete => l10n.commonDelete,
    };

    return ListTile(
      leading: Icon(icon),
      title: Text(chatTitle, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            DateFormat.MMMEd().addClock().format(dueAt),
            style: context.text.labelMedium?.copyWith(
              color: context.colors.primary,
            ),
          ),
          if (progress case final progress?)
            Text(progress, style: context.text.bodySmall),
          if (problem case final problem?)
            Text(
              problem,
              style: context.text.bodySmall?.copyWith(
                color: context.colors.error,
              ),
            ),
          if (body.isNotEmpty)
            Text(body, maxLines: 2, overflow: TextOverflow.ellipsis),
        ],
      ),
      isThreeLine: body.isNotEmpty,
      trailing: WeftMenuButton<_Action>(
        tooltip: l10n.commonMore,
        onSelected: onAction,
        groups: (_) => [
          [
            for (final action in actions)
              WeftMenuEntry(
                value: action,
                icon: switch (action) {
                  _Action.choosePerson => Icons.person_search_outlined,
                  _Action.sendAgain => Icons.refresh_rounded,
                  _Action.people => Icons.people_outline_rounded,
                  _Action.editText => Icons.edit_outlined,
                  _Action.changeTime => Icons.schedule_rounded,
                  _Action.delete => Icons.delete_outline_rounded,
                },
                label: label(action),
                destructive: action == _Action.delete,
              ),
          ],
        ],
      ),
    );
  }
}

/// Who gets a message to several people, and who got it already.
class _PeopleDialog extends StatelessWidget {
  const _PeopleDialog({required this.message});

  final ScheduledMessage message;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    String? state(OutgoingPerson person) => message.done.contains(person.key)
        ? l10n.broadcastStateSent
        : message.failed.contains(person.key)
        ? l10n.broadcastStateFailed
        : null;
    return AlertDialog(
      title: Text(l10n.broadcastListPeople),
      content: SizedBox(
        width: 360,
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final person in message.people)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: NetworkGlyph(
                  network: ChatNetwork.fromId(person.network),
                  size: 28,
                ),
                title: Text(person.name),
                subtitle: switch (state(person)) {
                  final state? => Text(state),
                  null => null,
                },
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.commonDone),
        ),
      ],
    );
  }
}

/// Asks for the new text of a scheduled message; null when dismissed or
/// emptied.
Future<String?> _editText(BuildContext context, String current) async {
  final result = await showDialog<String>(
    context: context,
    builder: (context) => _EditTextDialog(current: current),
  );
  return result == null || result.isEmpty ? null : result;
}

/// Owns its controller so it lives as long as the dialog does, closing
/// animation included.
class _EditTextDialog extends StatefulWidget {
  const _EditTextDialog({required this.current});

  final String current;

  @override
  State<_EditTextDialog> createState() => _EditTextDialogState();
}

class _EditTextDialogState extends State<_EditTextDialog> {
  late final _controller = TextEditingController(text: widget.current);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(context.l10n.scheduledEditText),
    content: TextField(
      controller: _controller,
      textCapitalization: TextCapitalization.sentences,
      inputFormatters: const [TabMovesFocusFormatter()],
      autofocus: true,
      minLines: 1,
      maxLines: 6,
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: Text(context.l10n.commonCancel),
      ),
      FilledButton(
        onPressed: () => Navigator.of(context).pop(_controller.text.trim()),
        child: Text(context.l10n.commonSave),
      ),
    ],
  );
}
