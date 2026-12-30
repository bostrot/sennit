import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/a11y.dart';
import '../../app/localisation.dart';
import '../../app/providers.dart';
import '../../data/person_blocker.dart';

/// The account's block list, where the repository keeps one; null hides every
/// Block action.
final personBlockerProvider = Provider<PersonBlocker?>((ref) {
  final repository = ref.watch(chatRepositoryProvider);
  return repository is PersonBlocker ? repository as PersonBlocker : null;
});

/// Everyone the user blocked, as it changes.
final blockedPeopleProvider = StreamProvider<List<BlockedPerson>>((ref) {
  final blocker = ref.watch(personBlockerProvider);
  return blocker?.watchBlocked() ?? Stream.value(const []);
});

/// The blocked user ids alone, for the chat view to fold their messages.
final blockedUserIdsProvider = Provider<Set<String>>((ref) {
  final people =
      ref.watch(blockedPeopleProvider).value ??
      ref.watch(personBlockerProvider)?.blocked ??
      const <BlockedPerson>[];
  return {for (final person in people) person.userId};
});

/// Whether [chat] has someone to block: one person, on a network with an
/// ignore list. A group has nobody in particular, and SMS has no list to put
/// a number on.
bool chatCanBeBlocked(Chat chat) =>
    !chat.isGroup &&
    !chat.isNoteToSelf &&
    chat.networks.any((n) => n != ChatNetwork.sms);

/// Asks before blocking the person behind [chatId], then blocks them and says
/// what happened.
///
/// True when they were blocked — the conversation is gone from the inbox
/// then, so a caller showing it closes it.
Future<bool> confirmAndBlock(
  BuildContext context,
  WidgetRef ref,
  String chatId,
) async {
  final blocker = ref.read(personBlockerProvider);
  if (blocker == null) return false;
  final l10n = context.l10n;
  final BlockTarget? target;
  try {
    target = await blocker.blockTarget(chatId);
  } on Object {
    if (context.mounted) showWeftMessage(context, l10n.blockFailed);
    return false;
  }
  if (target == null || !context.mounted) return false;

  final options = await showDialog<BlockOptions>(
    context: context,
    builder: (_) => BlockDialog(target: target!),
  );
  if (options == null || !context.mounted) return false;

  final BlockOutcome outcome;
  try {
    outcome = await blocker.block(target, options);
  } on Object catch (error) {
    debugPrint('weft: block failed: $error');
    if (context.mounted) showWeftMessage(context, l10n.blockFailed);
    return false;
  }
  if (!context.mounted) return true;
  showWeftMessage(context, blockOutcomeMessage(l10n, target.name, outcome));
  return true;
}

/// What the snack bar says after a block: that it worked, where the network
/// blocked them too, and whatever part of the request did not happen.
String blockOutcomeMessage(AppL10n l10n, String name, BlockOutcome outcome) {
  String join(List<ChatNetwork> networks) =>
      networks.map((n) => n.label).join(l10n.listSeparator);
  return [
    outcome.blockedOnNetwork.isEmpty
        ? l10n.blockDone(name)
        : l10n.blockDoneOnNetwork(name, join(outcome.blockedOnNetwork)),
    if (outcome.networkRefused.isNotEmpty)
      l10n.blockNetworkRefused(join(outcome.networkRefused)),
    if (outcome.reportFailed) l10n.blockReportFailed,
  ].join('\n');
}

/// The confirmation: who, what blocking does, and the three things that can
/// go with it — leaving, blocking on the network, reporting.
///
/// Pops the options the user chose, or nothing when they cancelled.
class BlockDialog extends StatefulWidget {
  const BlockDialog({super.key, required this.target});

  final BlockTarget target;

  @override
  State<BlockDialog> createState() => _BlockDialogState();
}

class _BlockDialogState extends State<BlockDialog> {
  // Every target is a one-to-one conversation, and a block that leaves the
  // chat open is rarely what was meant.
  bool _leave = true;
  bool _onNetwork = true;
  bool _report = false;
  ReportReason _reason = ReportReason.spam;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final target = widget.target;
    final remote = target.networkBlockable;
    final hidden = target.hiddenOnly;
    final muted = context.text.bodySmall?.copyWith(
      color: context.colors.onSurfaceVariant,
    );

    return AlertDialog(
      title: Text(l10n.blockDialogTitle(target.name)),
      scrollable: true,
      contentPadding: const EdgeInsetsDirectional.fromSTEB(
        WeftSpace.lg,
        WeftSpace.md,
        WeftSpace.lg,
        0,
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l10n.blockDialogBody),
          if (target.legs.length > 1) ...[
            const SizedBox(height: WeftSpace.md),
            Text(l10n.blockDialogAccounts, style: context.text.labelLarge),
            for (final leg in target.legs)
              Padding(
                padding: const EdgeInsets.only(top: WeftSpace.xs),
                child: Row(
                  children: [
                    Icon(
                      Icons.circle,
                      size: 10,
                      color: context.palette.networkColor(leg.network),
                    ),
                    const SizedBox(width: WeftSpace.sm),
                    Expanded(
                      child: Text(
                        context.l10n.handleOnNetwork(
                          leg.network.label,
                          leg.name,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
          if (hidden.isNotEmpty) ...[
            const SizedBox(height: WeftSpace.md),
            Text(
              l10n.blockDialogHiddenOnly(
                hidden.map((n) => n.label).join(l10n.listSeparator),
              ),
              style: muted,
            ),
          ],
          const SizedBox(height: WeftSpace.sm),
          CheckboxListTile(
            key: const ValueKey('block-leave'),
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: _leave,
            title: Text(l10n.blockDialogLeave),
            onChanged: (v) => setState(() => _leave = v ?? false),
          ),
          if (remote.isNotEmpty)
            CheckboxListTile(
              key: const ValueKey('block-on-network'),
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: _onNetwork,
              title: Text(
                l10n.blockDialogOnNetwork(
                  remote.map((n) => n.label).join(l10n.listSeparator),
                ),
              ),
              subtitle: Text(l10n.blockDialogOnNetworkSubtitle),
              onChanged: (v) => setState(() => _onNetwork = v ?? false),
            ),
          if (target.canReport) ...[
            CheckboxListTile(
              key: const ValueKey('block-report'),
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: _report,
              title: Text(l10n.blockDialogReport),
              subtitle: Text(l10n.blockDialogReportSubtitle),
              onChanged: (v) => setState(() => _report = v ?? false),
            ),
            if (_report)
              Padding(
                padding: const EdgeInsetsDirectional.only(
                  start: WeftSpace.xl,
                  bottom: WeftSpace.sm,
                ),
                child: DropdownButtonFormField<ReportReason>(
                  key: const ValueKey('block-report-reason'),
                  initialValue: _reason,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: l10n.blockDialogReportReason,
                  ),
                  items: [
                    for (final reason in ReportReason.values)
                      DropdownMenuItem(
                        value: reason,
                        child: Text(reportReasonLabel(l10n, reason)),
                      ),
                  ],
                  onChanged: (r) => setState(() => _reason = r ?? _reason),
                ),
              ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.commonCancel),
        ),
        TextButton(
          key: const ValueKey('block-confirm'),
          style: TextButton.styleFrom(foregroundColor: context.colors.error),
          onPressed: () => Navigator.of(context).pop(
            BlockOptions(
              leave: _leave,
              blockOnNetwork: remote.isNotEmpty && _onNetwork,
              report: target.canReport && _report ? _reason : null,
            ),
          ),
          child: Text(l10n.blockAction),
        ),
      ],
    );
  }
}

/// A report reason in the user's language.
String reportReasonLabel(AppL10n l10n, ReportReason reason) => switch (reason) {
  ReportReason.spam => l10n.blockReportReasonSpam,
  ReportReason.scam => l10n.blockReportReasonScam,
  ReportReason.harassment => l10n.blockReportReasonHarassment,
  ReportReason.inappropriate => l10n.blockReportReasonInappropriate,
};

/// [confirmAndBlock] from inside the conversation or its profile: once they
/// are blocked the conversation is gone, so everything showing it closes and
/// the inbox is what is left.
Future<void> blockAndClose(
  BuildContext context,
  WidgetRef ref,
  String chatId,
) async {
  final navigator = Navigator.of(context);
  final selected = ref.read(selectedChatProvider.notifier);
  if (!await confirmAndBlock(context, ref, chatId)) return;
  if (ref.read(selectedChatProvider) == chatId) selected.select(null);
  navigator.popUntil((route) => route.isFirst);
}
