import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/chat_opener.dart';
import '../../app/localisation.dart';
import '../../app/merge_actions.dart';
import '../../app/providers.dart';
import 'merge_look.dart';
import 'person_networks.dart';

/// One merged person: who, on which networks, and separating or adding one.
class MergedPersonScreen extends ConsumerWidget {
  const MergedPersonScreen({super.key, required this.contactId, this.hue});

  final String contactId;

  /// The colour of the card this was opened from.
  final MergeHue? hue;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final repository = ref.watch(chatRepositoryProvider);
    ref.watch(chatsProvider);
    // Separated down to one network there is no merged person left to show.
    ref.listen(chatsProvider, (_, _) {
      final left = repository.identityGraph.handlesInContact(contactId).length;
      final route = ModalRoute.of(context);
      if (left < 2 && (route?.isActive ?? false)) {
        Navigator.of(context).removeRoute(route!);
      }
    });

    final handles = repository.identityGraph.handlesInContact(contactId);
    if (handles.isEmpty) return Scaffold(appBar: WeftAppBar());
    final rooms = {for (final handle in handles) handle.roomId};
    final chat = ref
        .watch(chatsProvider)
        .value
        ?.where((c) => c.roomIds.any(rooms.contains))
        .firstOrNull;
    final contact = repository.identityGraph.mergedPreview(
      handles.first.id,
      handles.first.id,
    );
    final name = chat?.title ?? contact.displayName;
    final tone = mergeTone(
      context,
      hue ?? mergeHues(context, [contact.networks]).single,
    );

    return Scaffold(
      appBar: WeftAppBar(title: Text(l10n.contactTitle)),
      body: WeftReadingPane(
        maxWidth: 640,
        child: ListView(
          padding:
              const EdgeInsets.all(WeftSpace.lg) +
              EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom),
          children: [
            MergeCard(
              tone: tone,
              padding: const EdgeInsets.all(WeftSpace.xl),
              child: Column(
                children: [
                  WeftAvatar(
                    label: name,
                    imageUrl: chat?.avatarUrl ?? contact.avatarUrl,
                    imageHeaders: ref.watch(mediaHeadersProvider),
                    networks: contact.networks,
                    size: 88,
                    fill: tone.strong,
                    ink: tone.onStrong,
                    semanticsLabel: '',
                  ),
                  const SizedBox(height: WeftSpace.md),
                  Semantics(
                    header: true,
                    child: Text(
                      name,
                      textAlign: TextAlign.center,
                      style: context.text.headlineSmall?.copyWith(
                        color: tone.ink,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  if (chat != null) ...[
                    const SizedBox(height: WeftSpace.md),
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: tone.strong,
                        foregroundColor: tone.onStrong,
                        minimumSize: const Size(48, 48),
                      ),
                      icon: const Icon(
                        Icons.chat_bubble_outline_rounded,
                        size: 18,
                      ),
                      onPressed: () =>
                          ref.read(chatOpenerProvider)(context, chat.id),
                      label: Text(l10n.contactActionMessage),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: WeftSpace.lg),
            PersonNetworks(
              handles: handles,
              name: name,
              anchor: MergeSide(
                handle: handles.first,
                title: name,
                networks: contact.networks,
                avatarUrl: chat?.avatarUrl ?? contact.avatarUrl,
                chat: chat,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
