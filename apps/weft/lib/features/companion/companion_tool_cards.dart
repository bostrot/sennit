import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/chat_opener.dart';
import '../../app/companion_mode_picker.dart';
import '../../app/companion_tool_texts.dart';
import '../../app/companion_tools_providers.dart';
import '../../app/localisation.dart';
import '../../app/providers.dart';
import '../../services/companion/companion.dart';
import '../../services/companion/companion_tool_desk.dart';
import '../../services/companion/companion_tools.dart';

/// How much the companion asks, above its message field: the current mode,
/// and a tap away the others. Not there while it has no tools.
class CompanionModeChip extends ConsumerWidget {
  const CompanionModeChip({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(companionToolsActiveProvider)) {
      return const SizedBox.shrink();
    }
    final l10n = context.l10n;
    final mode = ref.watch(companionToolSettingsProvider.select((s) => s.mode));
    final yolo = mode == CompanionToolMode.yolo;
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: WeftSpace.md),
        child: ActionChip(
          key: const ValueKey('companion-mode-chip'),
          avatar: Icon(
            companionModeIcon(mode),
            size: 18,
            color: yolo ? context.colors.error : null,
          ),
          label: Text(companionModeLabel(l10n, mode)),
          tooltip: l10n.companionModeTitle,
          onPressed: () => unawaited(
            showModalBottomSheet<void>(
              context: context,
              isScrollControlled: true,
              showDragHandle: true,
              builder: (context) => SafeArea(
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: WeftSpace.lg,
                        ),
                        child: Text(
                          l10n.companionModeTitle,
                          style: context.text.titleMedium,
                        ),
                      ),
                      const SizedBox(height: WeftSpace.sm),
                      CompanionModePicker(
                        onPicked: () => Navigator.of(context).pop(),
                      ),
                      const SizedBox(height: WeftSpace.md),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// What the companion is using right now, with the button that stops it; and
/// a call waiting for the user's yes.
class CompanionToolStatus extends ConsumerWidget {
  const CompanionToolStatus({super.key, required this.name});

  final String name;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final desk = ref.watch(companionToolDeskProvider);
    return ListenableBuilder(
      listenable: desk,
      builder: (context, _) {
        if (!desk.running) return const SizedBox.shrink();
        final question = desk.question;
        final activity = desk.activity;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (question != null)
              _QuestionCard(name: name, question: question, desk: desk),
            Row(
              children: [
                Expanded(
                  child: Semantics(
                    liveRegion: true,
                    child: Text(
                      activity == null
                          ? ''
                          : context.l10n.companionToolUsing(
                              companionToolLabel(context.l10n, activity),
                            ),
                      key: const ValueKey('companion-using'),
                      style: context.text.bodySmall?.copyWith(
                        color: context.colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
                TextButton.icon(
                  key: const ValueKey('companion-stop'),
                  onPressed: desk.stop,
                  icon: const Icon(Icons.stop_circle_outlined, size: 18),
                  label: Text(context.l10n.commonStop),
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}

class _CardBox extends StatelessWidget {
  const _CardBox({super.key, required this.child, this.warn = false});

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

/// A call waiting for the user: which tool, whose, and everything it would
/// be given.
class _QuestionCard extends ConsumerWidget {
  const _QuestionCard({
    required this.name,
    required this.question,
    required this.desk,
  });

  final String name;
  final CompanionToolQuestion question;
  final CompanionToolDesk desk;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final muted = context.text.bodySmall?.copyWith(
      color: context.colors.onSurfaceVariant,
    );
    final server = question.activity.server;
    final chat = server == null ? _chatMeant(ref) : null;
    final arguments = question.arguments;
    void decide(CompanionToolDecision decision) =>
        desk.decide(question.id, decision);

    return _CardBox(
      key: const ValueKey('companion-question'),
      warn: question.changed,
      child: Padding(
        padding: const EdgeInsets.all(WeftSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              l10n.companionAskTitle(
                name,
                companionToolLabel(l10n, question.activity),
              ),
              style: context.text.titleSmall,
            ),
            if (question.changed)
              Padding(
                padding: const EdgeInsets.only(top: WeftSpace.xs),
                child: Text(
                  l10n.companionAskChanged,
                  style: context.text.bodySmall?.copyWith(
                    color: context.colors.error,
                  ),
                ),
              ),
            if (question.sennitData)
              Padding(
                key: const ValueKey('companion-ask-data'),
                padding: const EdgeInsets.only(top: WeftSpace.xs),
                child: Text(
                  l10n.companionAskData(name),
                  style: context.text.bodySmall,
                ),
              ),
            if (chat != null)
              Padding(
                padding: const EdgeInsets.only(top: WeftSpace.xs),
                child: Text(l10n.companionAskChat(chat), style: muted),
              ),
            if (arguments != '{}') ...[
              const SizedBox(height: WeftSpace.sm),
              Text(
                server == null
                    ? l10n.companionAskArguments
                    : l10n.companionAskSentTo(companionVisibleText(server)),
                style: muted,
              ),
              const SizedBox(height: WeftSpace.xs),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 220),
                child: SingleChildScrollView(
                  child: Directionality(
                    textDirection: TextDirection.ltr,
                    child: SelectableText(
                      arguments,
                      style: context.text.bodySmall?.copyWith(
                        fontFamily: 'monospace',
                      ),
                    ),
                  ),
                ),
              ),
            ],
            const SizedBox(height: WeftSpace.sm),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: WeftSpace.sm,
              children: [
                TextButton(
                  key: const ValueKey('companion-ask-no'),
                  onPressed: () => decide(CompanionToolDecision.no),
                  child: Text(l10n.companionAskNo),
                ),
                if (question.canAllowAlways)
                  TextButton(
                    key: const ValueKey('companion-ask-always'),
                    onPressed: () => decide(CompanionToolDecision.always),
                    child: Text(l10n.companionAskAlways),
                  ),
                FilledButton(
                  key: const ValueKey('companion-ask-once'),
                  onPressed: () => decide(CompanionToolDecision.once),
                  child: Text(l10n.companionAskOnce),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// The chat a call is about, by name: its id says nothing to anyone.
  String? _chatMeant(WidgetRef ref) {
    for (final chat in ref.watch(chatsProvider).value ?? const <Chat>[]) {
      if (question.arguments.contains('"${chat.id}"')) {
        return companionVisibleText(chat.title);
      }
    }
    return null;
  }
}

/// A message to somebody: to send, change or cancel; or one that went out,
/// with the way to its chat and, where the network can, to delete it.
class CompanionSendCardView extends ConsumerWidget {
  const CompanionSendCardView({super.key, required this.message});

  final CompanionMessage message;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final card = message.card;
    if (card == null) return const SizedBox.shrink();
    final l10n = context.l10n;
    final outbox = ref.watch(companionOutboxProvider);
    final pending = card.status == CompanionCardStatus.pending;
    final network = ChatNetwork.fromId(card.network);
    final chats = ref.watch(chatsProvider).value ?? const <Chat>[];
    final now = [
      for (final chat in chats)
        if (chat.id == card.chatId) chat,
    ].firstOrNull;
    final twins =
        pending &&
        chats.any(
          (c) =>
              c.id != card.chatId &&
              c.title.trim().toLowerCase() == card.title.toLowerCase(),
        );
    final muted = context.text.bodySmall?.copyWith(
      color: context.colors.onSurfaceVariant,
    );
    final handle = now?.sourceFor(network)?.handleId;
    final time = clockFormat(
      l10n.localeName,
    ).format((card.doneAt ?? message.at).toLocal());
    final (String status, IconData icon) = switch (card.status) {
      CompanionCardStatus.pending => (
        l10n.companionCardPending,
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
      CompanionCardStatus.cancelled => (
        l10n.companionCardCancelled,
        Icons.block_rounded,
      ),
      CompanionCardStatus.failed => (
        l10n.companionCardFailed,
        Icons.error_outline_rounded,
      ),
      CompanionCardStatus.deleted => (
        l10n.companionCardDeleted,
        Icons.delete_outline_rounded,
      ),
    };

    Future<void> edit() async {
      final text = await showDialog<String>(
        context: context,
        builder: (_) => _EditDialog(initial: message.text),
      );
      if (text != null) outbox.edit(message.id, text);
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
      final gone = await outbox.delete(message.id);
      if (gone || !context.mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.companionCardDeleteFailed)));
    }

    void open() => ref.read(chatOpenerProvider)(context, card.chatId);

    final body = Padding(
      padding: const EdgeInsets.all(WeftSpace.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              NetworkGlyph(network: network, size: 28),
              const SizedBox(width: WeftSpace.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.companionCardTo(card.title),
                      style: context.text.titleSmall,
                    ),
                    Text(
                      [
                        network.label,
                        if (twins) ?handle,
                      ].join(l10n.listSeparator),
                      style: muted,
                    ),
                  ],
                ),
              ),
              if (!pending) const Icon(Icons.chevron_right_rounded),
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
          const SizedBox(height: WeftSpace.sm),
          // All of it, always: what is not shown cannot be agreed to.
          Text(message.text, style: context.text.bodyLarge),
          const SizedBox(height: WeftSpace.sm),
          if (card.overLimit && pending)
            Padding(
              padding: const EdgeInsets.only(bottom: WeftSpace.xs),
              child: Text(l10n.companionCardLimit, style: muted),
            ),
          Row(
            children: [
              Icon(icon, size: 16, color: context.colors.onSurfaceVariant),
              const SizedBox(width: WeftSpace.xs),
              Expanded(child: Text(status, style: muted)),
              if (outbox.canDelete(card))
                TextButton(
                  key: ValueKey('companion-card-delete-${message.id}'),
                  onPressed: () => unawaited(delete()),
                  child: Text(l10n.commonDelete),
                ),
            ],
          ),
          if (pending)
            Wrap(
              alignment: WrapAlignment.end,
              spacing: WeftSpace.sm,
              children: [
                TextButton(
                  key: ValueKey('companion-card-cancel-${message.id}'),
                  onPressed: () => outbox.cancel(message.id),
                  child: Text(l10n.commonCancel),
                ),
                TextButton(
                  key: ValueKey('companion-card-edit-${message.id}'),
                  onPressed: () => unawaited(edit()),
                  child: Text(l10n.messageActionEdit),
                ),
                FilledButton.icon(
                  key: ValueKey('companion-card-send-${message.id}'),
                  onPressed: () => unawaited(outbox.confirm(message.id)),
                  icon: const Icon(Icons.send_rounded, size: 18),
                  label: Text(l10n.commonSend),
                ),
              ],
            ),
        ],
      ),
    );
    return _CardBox(
      key: ValueKey('companion-card-${message.id}'),
      child: pending ? body : InkWell(onTap: open, child: body),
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
