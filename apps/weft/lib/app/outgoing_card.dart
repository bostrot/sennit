import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../services/companion/companion_outbox.dart';
import '../services/companion/companion_tools.dart';
import '../services/schedule/when.dart';
import 'broadcast_lists.dart' show kBroadcastNameToken;
import 'chat_opener.dart';
import 'localisation.dart';
import 'message_scheduler.dart';
import 'providers.dart';
import 'schedule_time_picker.dart';

/// What a card is about, in one line.
String outgoingCardTitle(AppL10n l10n, CompanionSendCard card) =>
    switch (card.action) {
      CompanionCardAction.change => l10n.outgoingCardChange(card.title),
      CompanionCardAction.cancel => l10n.outgoingCardCancel(card.title),
      _ when card.isBroadcast => l10n.outgoingCardToList(card.title),
      _ => l10n.companionCardTo(card.title),
    };

/// A date and time the way a scheduled message shows it, with its time zone.
String outgoingTime(AppL10n l10n, DateTime moment) {
  final local = moment.toLocal();
  return l10n.outgoingCardTime(
    DateFormat.yMMMEd().addClock().format(local),
    zoneLabel(local),
  );
}

/// The frame of a card in a conversation or a list.
class OutgoingCardBox extends StatelessWidget {
  const OutgoingCardBox({super.key, required this.child, this.warn = false});

  final Widget child;
  final bool warn;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: WeftSpace.sm),
    child: Align(
      alignment: AlignmentDirectional.centerStart,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Material(
          color: context.colors.surfaceContainerHigh,
          shape: RoundedRectangleBorder(
            borderRadius: WeftRadius.allLg,
            side: BorderSide(
              color: warn
                  ? context.colors.error
                  : context.colors.outlineVariant,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: child,
        ),
      ),
    ),
  );
}

/// A message to somebody, now or later, or a change to a scheduled one: to
/// agree to, change or refuse; and afterwards what became of it.
///
/// The same card for the companion, in its chat, and for a program connected
/// to the MCP server, above the scheduled messages.
class OutgoingCardView extends ConsumerWidget {
  const OutgoingCardView({
    super.key,
    required this.id,
    required this.text,
    required this.at,
    required this.card,
    required this.outbox,
  });

  final String id;

  /// The words of the message.
  final String text;
  final DateTime at;
  final CompanionSendCard card;
  final CompanionOutbox outbox;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final pending = card.status == CompanionCardStatus.pending;
    final cancels = card.action == CompanionCardAction.cancel;
    final chats = ref.watch(chatsProvider).value ?? const <Chat>[];
    final late = card.isLate(clock.now());
    final muted = context.text.bodySmall?.copyWith(
      color: context.colors.onSurfaceVariant,
    );
    final alert = context.text.bodySmall?.copyWith(color: context.colors.error);
    Widget line(String text, {TextStyle? style, Key? key}) => Padding(
      key: key,
      padding: const EdgeInsets.only(top: WeftSpace.xs),
      child: Text(text, style: style ?? muted),
    );

    Future<void> edit() async {
      final changed = await showDialog<String>(
        context: context,
        builder: (_) => _EditDialog(initial: text),
      );
      if (changed != null) outbox.edit(id, changed);
    }

    Future<void> retime() async {
      final when = await pickScheduleTime(
        context,
        from: card.dueAt?.toLocal() ?? clock.now(),
      );
      if (when != null) outbox.retime(id, when);
    }

    Future<void> delete() async {
      final sure = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(l10n.messageActionDeleteTitle),
          content: Text(l10n.messageActionDeleteBody),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(l10n.commonCancel),
            ),
            FilledButton(
              key: const ValueKey('companion-card-delete-confirm'),
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(l10n.commonDelete),
            ),
          ],
        ),
      );
      if (!(sure ?? false)) return;
      final gone = await outbox.delete(id);
      if (gone || !context.mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.companionCardDeleteFailed)));
    }

    final body = Padding(
      padding: const EdgeInsets.all(WeftSpace.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Head(card: card, chats: chats, chevron: !pending),
          if (card.client case final client? when client.isNotEmpty)
            line(l10n.outgoingCardClient(client)),
          if (card.isBroadcast) ...[
            line(l10n.outgoingCardPeople(card.people.length)),
            // All of them, always: who is not shown cannot be agreed to.
            Text(
              [
                for (final person in card.people)
                  l10n.companionToolOfServer(
                    person.name,
                    ChatNetwork.fromId(person.network).label,
                  ),
              ].join(l10n.listSeparator),
              key: ValueKey('companion-card-people-$id'),
              style: context.text.bodySmall,
            ),
            if (card.leftOut > 0)
              line(l10n.outgoingCardLeftOut(card.leftOut), style: alert),
          ],
          if (card.dueAt case final due?) ...[
            const SizedBox(height: WeftSpace.sm),
            Row(
              children: [
                Icon(
                  Icons.schedule_send_rounded,
                  size: 18,
                  color: context.colors.primary,
                ),
                const SizedBox(width: WeftSpace.sm),
                Expanded(
                  child: Text(
                    outgoingTime(l10n, due),
                    key: ValueKey('companion-card-time-$id'),
                    style: context.text.titleSmall?.copyWith(
                      color: context.colors.primary,
                    ),
                  ),
                ),
              ],
            ),
            if (late) line(l10n.outgoingCardLate, style: alert),
          ],
          const SizedBox(height: WeftSpace.sm),
          // All of it, always: what is not shown cannot be agreed to.
          Text(text, style: context.text.bodyLarge),
          if (card.isBroadcast && text.contains(kBroadcastNameToken))
            line(l10n.broadcastNameHelp(kBroadcastNameToken)),
          if (card.before case final before?)
            line(
              l10n.outgoingCardBefore(
                [
                  if (before.title != card.title) before.title,
                  if (before.dueAt != card.dueAt)
                    outgoingTime(l10n, before.dueAt),
                  if (before.text != text) before.text,
                ].join(' · '),
              ),
              key: ValueKey('companion-card-before-$id'),
            ),
          if (pending && !cancels && card.dueAt != null) ...[
            if (card.isBroadcast) line(l10n.outgoingCardFixedPeople),
            line(l10n.outgoingOpenNote),
          ],
          if (card.overLimit && pending) line(l10n.companionCardLimit),
          const SizedBox(height: WeftSpace.sm),
          _StatusLine(
            card: card,
            at: at,
            trailing: outbox.canDelete(card)
                ? TextButton(
                    key: ValueKey('companion-card-delete-$id'),
                    onPressed: () => unawaited(delete()),
                    child: Text(l10n.commonDelete),
                  )
                : null,
          ),
          if (pending)
            Wrap(
              alignment: WrapAlignment.end,
              spacing: WeftSpace.sm,
              children: [
                TextButton(
                  key: ValueKey('companion-card-cancel-$id'),
                  onPressed: () => outbox.cancel(id),
                  child: Text(
                    cancels ? l10n.outgoingCardKeep : l10n.commonCancel,
                  ),
                ),
                if (!cancels)
                  TextButton(
                    key: ValueKey('companion-card-edit-$id'),
                    onPressed: () => unawaited(edit()),
                    child: Text(l10n.messageActionEdit),
                  ),
                if (!cancels && card.dueAt != null)
                  TextButton(
                    key: ValueKey('companion-card-retime-$id'),
                    onPressed: () => unawaited(retime()),
                    child: Text(l10n.scheduledChangeTime),
                  ),
                FilledButton.icon(
                  key: ValueKey('companion-card-send-$id'),
                  onPressed: late ? null : () => unawaited(outbox.confirm(id)),
                  icon: Icon(switch (card.action) {
                    CompanionCardAction.send => Icons.send_rounded,
                    CompanionCardAction.cancel => Icons.block_rounded,
                    _ => Icons.schedule_send_rounded,
                  }, size: 18),
                  label: Text(switch (card.action) {
                    CompanionCardAction.send => l10n.commonSend,
                    CompanionCardAction.schedule => l10n.outgoingCardSchedule,
                    CompanionCardAction.change => l10n.commonSave,
                    CompanionCardAction.cancel => l10n.outgoingCardUnschedule,
                  }),
                ),
              ],
            ),
        ],
      ),
    );

    // Where it leads: to the chat it went to, or to the scheduled messages.
    final VoidCallback? open;
    if (pending) {
      open = null;
    } else if (card.action != CompanionCardAction.send) {
      open = ref.read(scheduledOpenerProvider);
    } else if (card.isBroadcast) {
      open = null;
    } else {
      open = () => ref.read(chatOpenerProvider)(context, card.chatId);
    }
    return OutgoingCardBox(
      key: ValueKey('companion-card-$id'),
      child: open == null ? body : InkWell(onTap: open, child: body),
    );
  }
}

/// Whom it goes to, and on which network.
class _Head extends StatelessWidget {
  const _Head({required this.card, required this.chats, required this.chevron});

  final CompanionSendCard card;
  final List<Chat> chats;
  final bool chevron;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final network = ChatNetwork.fromId(card.network);
    final now = [
      for (final chat in chats)
        if (chat.id == card.chatId) chat,
    ].firstOrNull;
    final twins =
        !card.isBroadcast &&
        card.status == CompanionCardStatus.pending &&
        chats.any(
          (c) =>
              c.id != card.chatId &&
              c.title.trim().toLowerCase() == card.title.toLowerCase(),
        );
    final handle = now?.sourceFor(network)?.handleId;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            if (card.isBroadcast)
              Icon(Icons.campaign_outlined, color: context.colors.primary)
            else
              NetworkGlyph(network: network, size: 28),
            const SizedBox(width: WeftSpace.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    outgoingCardTitle(l10n, card),
                    style: context.text.titleSmall,
                  ),
                  if (!card.isBroadcast)
                    Text(
                      [
                        network.label,
                        if (twins) ?handle,
                      ].join(l10n.listSeparator),
                      style: context.text.bodySmall?.copyWith(
                        color: context.colors.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
            if (chevron && !card.isBroadcast)
              const Icon(Icons.chevron_right_rounded),
          ],
        ),
        if (twins)
          Padding(
            padding: const EdgeInsets.only(top: WeftSpace.sm),
            child: Text(
              l10n.companionCardSameName,
              style: context.text.bodySmall?.copyWith(
                color: context.colors.error,
              ),
            ),
          ),
      ],
    );
  }
}

class _StatusLine extends ConsumerWidget {
  const _StatusLine({required this.card, required this.at, this.trailing});

  final CompanionSendCard card;
  final DateTime at;
  final Widget? trailing;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final time = clockFormat(
      l10n.localeName,
    ).format((card.doneAt ?? at).toLocal());
    final sends = card.action == CompanionCardAction.send;
    final (String status, IconData icon) = switch (card.status) {
      CompanionCardStatus.pending => (
        switch (card.action) {
          CompanionCardAction.send => l10n.companionCardPending,
          CompanionCardAction.schedule => l10n.outgoingStateNotScheduledYet,
          CompanionCardAction.change => l10n.outgoingStateNotChangedYet,
          CompanionCardAction.cancel => l10n.outgoingStateStillScheduled,
        },
        Icons.schedule_rounded,
      ),
      CompanionCardStatus.sending => (
        l10n.companionCardSending,
        Icons.upload_rounded,
      ),
      CompanionCardStatus.sent => (
        card.auto
            ? l10n.companionCardSentAuto(time)
            : l10n.companionCardSent(time),
        Icons.check_rounded,
      ),
      // As it is now: it may have been changed or deleted in the list since.
      CompanionCardStatus.scheduled
          when !ref
              .watch(messageSchedulerProvider)
              .any((m) => m.id == card.scheduledId) =>
        (l10n.outgoingStateNoLonger, Icons.event_busy_outlined),
      CompanionCardStatus.scheduled => (
        card.auto
            ? l10n.outgoingStateScheduledAuto(time)
            : l10n.outgoingStateScheduled,
        Icons.event_available_outlined,
      ),
      CompanionCardStatus.unscheduled => (
        l10n.outgoingStateUnscheduled,
        Icons.block_rounded,
      ),
      CompanionCardStatus.cancelled => (
        switch (card.action) {
          CompanionCardAction.send => l10n.companionCardCancelled,
          CompanionCardAction.cancel => l10n.outgoingStateStillScheduled,
          _ => l10n.outgoingStateRefused,
        },
        Icons.block_rounded,
      ),
      CompanionCardStatus.failed => (
        !sends
            ? l10n.outgoingStateFailed
            : card.isBroadcast
            ? l10n.outgoingListFailed
            : l10n.companionCardFailed,
        Icons.error_outline_rounded,
      ),
      CompanionCardStatus.deleted => (
        l10n.companionCardDeleted,
        Icons.delete_outline_rounded,
      ),
    };
    return Row(
      children: [
        Icon(icon, size: 16, color: context.colors.onSurfaceVariant),
        const SizedBox(width: WeftSpace.xs),
        Expanded(
          child: Text(
            status,
            style: context.text.bodySmall?.copyWith(
              color: context.colors.onSurfaceVariant,
            ),
          ),
        ),
        ?trailing,
      ],
    );
  }
}

class _EditDialog extends StatefulWidget {
  const _EditDialog({required this.initial});

  final String initial;

  @override
  State<_EditDialog> createState() => _EditDialogState();
}

class _EditDialogState extends State<_EditDialog> {
  late final _text = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(context.l10n.companionCardEditTitle),
    content: TextField(
      key: const ValueKey('companion-card-text'),
      controller: _text,
      textCapitalization: TextCapitalization.sentences,
      autofocus: true,
      minLines: 3,
      maxLines: 10,
      maxLength: kCompanionMaxSendChars,
      inputFormatters: const [TabMovesFocusFormatter()],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: Text(context.l10n.commonCancel),
      ),
      FilledButton(
        key: const ValueKey('companion-card-save'),
        onPressed: () => Navigator.of(context).pop(_text.text),
        child: Text(context.l10n.commonSave),
      ),
    ],
  );
}
