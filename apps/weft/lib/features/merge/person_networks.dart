import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/a11y.dart';
import '../../app/localisation.dart';
import '../../app/merge_actions.dart';
import 'merge_sheet.dart';

/// Where a person can be reached: a row for each network, the way to separate
/// one that does not belong, and the way to add another.
///
/// The same in the contact details and on a merged person's page.
class PersonNetworks extends ConsumerWidget {
  const PersonNetworks({
    super.key,
    required this.handles,
    required this.name,
    this.anchor,
    this.openerOf,
  });

  /// The person's accounts, one row each.
  final List<NetworkHandle> handles;

  /// What the person is called, for whoever hears "Separate" without seeing
  /// the row.
  final String name;

  /// What another chat would be merged with; null offers no merging.
  final MergeSide? anchor;

  /// Opens an account in its network's own app, where there is a link to it.
  final VoidCallback? Function(NetworkHandle handle)? openerOf;

  Future<void> _separate(
    BuildContext context,
    WidgetRef ref,
    NetworkHandle handle,
  ) async {
    // The rows go with the last network, the bar does not.
    final host = Navigator.of(context, rootNavigator: true).context;
    final label = handleLabel(context.l10n, handle);
    try {
      final undo = await ref.read(mergeActionsProvider).separate(handle);
      if (host.mounted) {
        showMergeUndo(host, host.l10n.mergeUnmerged(label), undo);
      }
    } on Object catch (error) {
      debugPrint('weft: separating failed: ${error.runtimeType}');
      if (host.mounted) {
        showWeftMessage(host, host.l10n.mergeFailed('$error'));
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final anchor = this.anchor;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final handle in handles)
          _NetworkRow(
            handle: handle,
            onOpen: openerOf?.call(handle),
            separateLabel: l10n.mergeUnmergeSemantics(
              handleLabel(l10n, handle),
              name,
            ),
            // The last one is the person; there is nothing to separate it
            // from.
            onSeparate: handles.length < 2
                ? null
                : () => _separate(context, ref, handle),
          ),
        if (anchor != null)
          ListTile(
            key: const ValueKey('person-add-network'),
            leading: SizedBox(
              width: 24,
              child: Icon(Icons.add_rounded, color: context.colors.primary),
            ),
            title: Text(
              l10n.chatMergeWith,
              style: TextStyle(color: context.colors.primary),
            ),
            onTap: () =>
                ref.read(mergeStarterProvider)(context, anchor: anchor),
          ),
      ],
    );
  }
}

class _NetworkRow extends StatelessWidget {
  const _NetworkRow({
    required this.handle,
    required this.separateLabel,
    this.onOpen,
    this.onSeparate,
  });

  final NetworkHandle handle;
  final String separateLabel;
  final VoidCallback? onOpen;
  final VoidCallback? onSeparate;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final name = handle.displayName ?? handle.remoteId;
    // Beside words this size the button would leave the name no room.
    final large = MediaQuery.textScalerOf(context).scale(14) > 19;
    return ListTile(
      contentPadding: const EdgeInsetsDirectional.only(
        start: WeftSpace.lg,
        end: WeftSpace.sm,
      ),
      leading: SizedBox(
        width: 24,
        child: NetworkGlyph(
          network: handle.network,
          size: 24,
          semanticsLabel: '',
        ),
      ),
      title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        handle.remoteId == name
            ? handle.network.label
            : l10n.handleOnNetwork(handle.network.label, handle.remoteId),
        // A number cut short is another number.
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      onTap: onOpen,
      trailing: onOpen == null && onSeparate == null
          ? null
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (onOpen != null)
                  IconButton(
                    tooltip: l10n.contactOpenInApp(handle.network.label),
                    icon: const Icon(Icons.open_in_new_rounded),
                    onPressed: onOpen,
                  ),
                if (onSeparate case final separate?)
                  if (large)
                    IconButton(
                      tooltip: separateLabel,
                      icon: const Icon(Icons.link_off_rounded),
                      onPressed: separate,
                    )
                  else
                    NamedButton(
                      label: separateLabel,
                      onPressed: separate,
                      child: TextButton(
                        style: TextButton.styleFrom(
                          minimumSize: const Size(48, 48),
                        ),
                        onPressed: separate,
                        child: Text(l10n.mergeUnmerge),
                      ),
                    ),
              ],
            ),
    );
  }
}

/// A person and the network they are that person on: "Anna on Signal".
String handleLabel(AppL10n l10n, NetworkHandle handle) => l10n.mergeHandleLabel(
  handle.displayName ?? handle.remoteId,
  handle.network.label,
);

/// The glyphs of [networks] in one line, read as their names.
class NetworkGlyphs extends StatelessWidget {
  const NetworkGlyphs(this.networks, {super.key});

  final List<ChatNetwork> networks;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: WeftSpace.xs,
    runSpacing: WeftSpace.xs,
    children: [
      for (final network in networks) NetworkGlyph(network: network, size: 18),
    ],
  );
}
