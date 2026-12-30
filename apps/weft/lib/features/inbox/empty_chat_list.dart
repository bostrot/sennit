import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/inbox_shortcuts.dart';
import '../../app/localisation.dart';
import '../../app/providers.dart';
import '../../app/session_providers.dart';
import 'inbox_shortcut_bar.dart';

/// What stands in an empty chat list: the way to the first chats when the
/// account has none, that they are coming once a messenger is connected, and [filtered] when it does but none is shown.
///
/// Somebody who had just signed up was told to clear a filter they had never
/// set.
class EmptyChatList extends ConsumerWidget {
  const EmptyChatList({super.key, required this.filtered});

  final Widget filtered;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final service = ref.watch(chatRepositoryProvider).serviceChatIds;
    final hasChats = ref.watch(
      chatsProvider.select(
        (chats) =>
            chats.value?.any((chat) => !service.contains(chat.id)) ?? true,
      ),
    );
    if (hasChats) return filtered;

    final l10n = context.l10n;
    // Nothing is known to be missing while the first sync is on its way.
    final waiting = ref.watch(catchingUpProvider).value ?? false;
    final connected = ref
        .watch(connectedNetworksProvider)
        // A new SimpleX profile has no chats to bring.
        .where((network) => network != ChatNetwork.simplex)
        .toList();
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(WeftSpace.xl),
        child: waiting
            ? Text(l10n.inboxCatchingUp, style: context.text.bodyMedium)
            : ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 340),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    MergeSemantics(
                      child: Column(
                        children: [
                          Icon(
                            connected.isEmpty
                                ? Icons.forum_outlined
                                : Icons.downloading_rounded,
                            size: 48,
                            color: context.colors.primary,
                          ),
                          const SizedBox(height: WeftSpace.lg),
                          Text(
                            switch (connected) {
                              [] => l10n.inboxNoChatsTitle,
                              [final one] => l10n.inboxChatsComingTitle(
                                one.label,
                              ),
                              _ => l10n.inboxChatsComingTitleAll,
                            },
                            style: context.text.titleLarge,
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: WeftSpace.sm),
                          Text(
                            connected.isEmpty
                                ? l10n.inboxNoChatsBody
                                : l10n.inboxChatsComingBody,
                            style: context.text.bodyMedium?.copyWith(
                              color: context.colors.onSurfaceVariant,
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: WeftSpace.xl),
                    if (connected.isEmpty)
                      FilledButton(
                        onPressed: () =>
                            InboxShortcut.bridges.open(context, ref),
                        child: Text(l10n.tourBridgesAction),
                      )
                    else
                      TextButton(
                        onPressed: () =>
                            InboxShortcut.bridges.open(context, ref),
                        child: Text(l10n.commonBridges),
                      ),
                  ],
                ),
              ),
      ),
    );
  }
}
