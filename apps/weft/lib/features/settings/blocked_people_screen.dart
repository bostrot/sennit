import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/a11y.dart';
import '../../app/localisation.dart';
import '../../app/providers.dart';
import '../contact/block_flow.dart';

/// Everyone the user blocked, and the way to unblock them.
///
/// The list is the account's ignore list, so it is the same on every device
/// and includes people blocked from another Matrix client — those show by
/// their id until a profile names them.
class BlockedPeopleScreen extends ConsumerWidget {
  const BlockedPeopleScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final people =
        ref.watch(blockedPeopleProvider).value ??
        ref.watch(personBlockerProvider)?.blocked ??
        const <BlockedPerson>[];
    final headers = ref.watch(mediaHeadersProvider);

    return Scaffold(
      appBar: WeftAppBar(title: Text(l10n.blockedPeopleTitle)),
      body: WeftReadingPane(
        child: people.isEmpty
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(WeftSpace.xl),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.block_rounded,
                        size: 40,
                        color: context.colors.onSurfaceVariant,
                      ),
                      const SizedBox(height: WeftSpace.md),
                      Text(
                        l10n.blockedPeopleEmpty,
                        style: context.text.titleMedium,
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: WeftSpace.sm),
                      Text(
                        l10n.blockedPeopleEmptyHint,
                        style: context.text.bodyMedium?.copyWith(
                          color: context.colors.onSurfaceVariant,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ),
                ),
              )
            : ListView(
                padding: const EdgeInsets.symmetric(vertical: WeftSpace.sm),
                children: [
                  for (final person in people)
                    ListTile(
                      key: ValueKey('blocked:${person.userId}'),
                      leading: WeftAvatar(
                        label: person.displayName,
                        imageUrl: person.avatarUrl,
                        imageHeaders: headers,
                        networks: [person.network],
                        size: 40,
                      ),
                      title: Text(person.displayName),
                      subtitle: Text(
                        person.blockedOnNetwork
                            ? l10n.blockedPeopleAlsoOnNetwork(
                                person.network.label,
                              )
                            : person.network.label,
                      ),
                      trailing: TextButton(
                        onPressed: () => _unblock(context, ref, person),
                        child: Text(l10n.unblockAction),
                      ),
                    ),
                ],
              ),
      ),
    );
  }

  Future<void> _unblock(
    BuildContext context,
    WidgetRef ref,
    BlockedPerson person,
  ) async {
    final blocker = ref.read(personBlockerProvider);
    if (blocker == null) return;
    final l10n = context.l10n;
    final name = person.displayName;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(dialog.l10n.unblockDialogTitle(name)),
        content: Text(
          [
            dialog.l10n.unblockDialogBody,
            if (person.blockedOnNetwork)
              dialog.l10n.unblockDialogAlsoNetwork(person.network.label),
          ].join('\n\n'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(false),
            child: Text(dialog.l10n.commonCancel),
          ),
          TextButton(
            key: const ValueKey('unblock-confirm'),
            onPressed: () => Navigator.of(dialog).pop(true),
            child: Text(dialog.l10n.unblockAction),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    final bool undoneOnNetwork;
    try {
      undoneOnNetwork = await blocker.unblock(person.userId);
    } on Object catch (error) {
      debugPrint('weft: unblock failed: $error');
      if (context.mounted) showWeftMessage(context, l10n.unblockFailed);
      return;
    }
    if (!context.mounted) return;
    showWeftMessage(
      context,
      [
        l10n.unblockDone(name),
        if (!undoneOnNetwork) l10n.unblockNetworkLeft(person.network.label),
      ].join('\n'),
    );
  }
}
