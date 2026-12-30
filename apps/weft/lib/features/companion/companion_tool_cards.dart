import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/companion_mode_picker.dart';
import '../../app/companion_tool_texts.dart';
import '../../app/companion_tools_providers.dart';
import '../../app/localisation.dart';
import '../../app/outgoing_card.dart';
import '../../app/providers.dart';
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
          onPressed: () => unawaited(showCompanionModeSheet(context)),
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

    return OutgoingCardBox(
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
