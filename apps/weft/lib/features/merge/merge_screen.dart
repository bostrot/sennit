import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart';

import '../../app/a11y.dart';
import '../../app/chat_search.dart';
import '../../app/l10n_labels.dart';
import '../../app/localisation.dart';
import '../../app/merge_actions.dart';
import '../../app/providers.dart';
import 'merged_person_screen.dart';
import 'person_networks.dart';

export 'merge_sheet.dart' show openMergeSheet;
export 'person_networks.dart' show PersonNetworks, handleLabel;

/// The people who are one chat across several networks, and who else might
/// be.
///
/// A suggestion says why it is one, because a merge the user can't understand
/// is a merge they won't trust. Nothing merges without the button of the
/// preview; what was turned down or separated is not suggested again.
class MergeScreen extends ConsumerStatefulWidget {
  const MergeScreen({super.key});

  @override
  ConsumerState<MergeScreen> createState() => _MergeScreenState();
}

/// From this many people on, the page can be searched.
const _searchFrom = 9;

class _MergeScreenState extends ConsumerState<MergeScreen> {
  String _query = '';

  Future<void> _reject(MergeCandidate candidate) async {
    final l10n = context.l10n;
    try {
      await ref
          .read(chatRepositoryProvider)
          .rejectSuggestion(candidate.a.id, candidate.b.id);
    } on Object catch (error) {
      debugPrint(
        'weft: turning a suggestion down failed: ${error.runtimeType}',
      );
      if (mounted) showWeftMessage(context, l10n.mergeFailed('$error'));
      return;
    }
    if (!mounted) return;
    setState(() {});
    showWeftMessage(
      context,
      l10n.mergeKeptSeparate(
        handleLabel(l10n, candidate.a),
        handleLabel(l10n, candidate.b),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final repository = ref.watch(chatRepositoryProvider);
    final chats = ref.watch(chatsProvider).value ?? const <Chat>[];
    final chatOfRoom = {
      for (final chat in chats)
        for (final room in chat.roomIds) room: chat,
    };
    Chat? chatOf(NetworkHandle handle) => chatOfRoom[handle.roomId];
    MergeSide sideOf(NetworkHandle handle) => switch (chatOf(handle)) {
      final chat? => MergeSide.ofChat(chat, handle),
      null => MergeSide(
        handle: handle,
        title: handle.displayName ?? handle.remoteId,
        networks: [handle.network],
        avatarUrl: handle.avatarUrl,
      ),
    };

    final suggestions = [
      for (final candidate in repository.identityGraph.suggestions())
        if ((sideOf(candidate.a), sideOf(candidate.b)) case (
          final a,
          final b,
        ) when obstacleBetween(a, b) == null)
          (candidate: candidate, a: a, b: b),
    ];
    // By the name the inbox has for them, which is the one being looked for.
    final people =
        [
            for (final contact in repository.identityGraph.contacts())
              if (contact.isMerged)
                (
                  contact: contact,
                  chat: contact.handles.map(chatOf).nonNulls.firstOrNull,
                ),
          ].map((p) {
            final name = p.chat?.title ?? p.contact.displayName;
            return (contact: p.contact, chat: p.chat, name: name);
          }).toList()
          ..sort(
            (a, b) => foldForSearch(a.name).compareTo(foldForSearch(b.name)),
          );
    final searchable = people.length >= _searchFrom;
    final wanted = searchable ? foldForSearch(_query) : '';
    final shown = [
      for (final person in people)
        if (wanted
            .split(' ')
            .every(
              foldForSearch(
                [
                  person.name,
                  for (final handle in person.contact.handles) ...[
                    handle.displayName ?? '',
                    handle.remoteId,
                    handle.phoneE164 ?? '',
                    handle.network.label,
                  ],
                ].join('\n'),
              ).contains,
            ))
          person,
    ];

    void add() => ref.read(mergeStarterProvider)(context);
    final bare = people.isEmpty && suggestions.isEmpty;

    return Scaffold(
      appBar: WeftAppBar(
        title: Text(l10n.commonMergedChats),
        actions: [
          // In the bar rather than floating: there it stood over the last
          // person of the list.
          if (!bare)
            IconButton(
              tooltip: l10n.mergeTwoChats,
              icon: const Icon(Icons.add_rounded),
              onPressed: add,
            ),
        ],
      ),
      body: WeftReadingPane(
        maxWidth: 640,
        child: bare
            ? _NothingMerged(onAdd: add)
            : ListView(
                padding: EdgeInsets.only(
                  bottom: MediaQuery.paddingOf(context).bottom + WeftSpace.xl,
                ),
                children: [
                  if (searchable)
                    Padding(
                      padding: const EdgeInsets.all(WeftSpace.lg),
                      child: Semantics(
                        label: l10n.mergeSearchLabel,
                        child: TextField(
                          inputFormatters: const [TabMovesFocusFormatter()],
                          onChanged: (value) => setState(() => _query = value),
                          textInputAction: TextInputAction.search,
                          decoration: InputDecoration(
                            isDense: true,
                            hintText: l10n.mergeSearchHint,
                            prefixIcon: const Icon(
                              Icons.search_rounded,
                              size: 20,
                            ),
                          ),
                        ),
                      ),
                    ),
                  if (suggestions.isNotEmpty && wanted.isEmpty) ...[
                    _SectionTitle(l10n.mergeSuggestions),
                    for (final (:candidate, :a, :b) in suggestions)
                      _SuggestionRow(
                        candidate: candidate,
                        a: a,
                        b: b,
                        onMerge: () => ref.read(mergeStarterProvider)(
                          context,
                          anchor: a,
                          other: b,
                        ),
                        onReject: () => _reject(candidate),
                      ),
                    if (people.isNotEmpty)
                      _SectionTitle(l10n.commonMergedChats),
                  ],
                  for (final person in shown)
                    ListTile(
                      key: ValueKey('merged-${person.contact.id}'),
                      leading: WeftAvatar(
                        label: person.name,
                        imageUrl:
                            person.chat?.avatarUrl ?? person.contact.avatarUrl,
                        imageHeaders: ref.watch(mediaHeadersProvider),
                        size: 44,
                        semanticsLabel: '',
                      ),
                      title: Text(
                        person.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: ConstrainedBox(
                        // Somebody on every network must not push the name
                        // out of the row.
                        constraints: const BoxConstraints(maxWidth: 132),
                        child: NetworkGlyphs(person.contact.networks.toList()),
                      ),
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) =>
                              MergedPersonScreen(contactId: person.contact.id),
                        ),
                      ),
                    ),
                  if (shown.isEmpty && wanted.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.all(WeftSpace.xl),
                      child: Text(
                        l10n.settingsChatsNoMatch,
                        textAlign: TextAlign.center,
                        style: context.text.bodyMedium?.copyWith(
                          color: context.colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                ],
              ),
      ),
    );
  }
}

/// Two chats that may be one person, and why.
class _SuggestionRow extends ConsumerWidget {
  const _SuggestionRow({
    required this.candidate,
    required this.a,
    required this.b,
    required this.onMerge,
    required this.onReject,
  });

  final MergeCandidate candidate;
  final MergeSide a;
  final MergeSide b;
  final VoidCallback onMerge;
  final VoidCallback onReject;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final first = handleLabel(l10n, candidate.a);
    final second = handleLabel(l10n, candidate.b);
    final reason = candidate.signals.isEmpty
        ? null
        : l10n.mergeSignal(candidate.signals.first);
    return ListTile(
      onTap: onMerge,
      leading: WeftAvatar(
        label: a.title,
        imageUrl: a.avatarUrl ?? b.avatarUrl,
        imageHeaders: ref.watch(mediaHeadersProvider),
        size: 44,
        semanticsLabel: '',
      ),
      title: Text(
        {a.title, b.title}.join(l10n.listSeparator),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        semanticsLabel: l10n.mergeSuggestionSemantics(first, second),
      ),
      subtitle: Row(
        children: [
          NetworkGlyphs([...a.networks, ...b.networks]),
          if (reason != null) ...[
            const SizedBox(width: WeftSpace.sm),
            Flexible(
              child: Text(reason, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
          ],
        ],
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: l10n.mergeRejectSemantics(first, second),
            icon: const Icon(Icons.close_rounded),
            onPressed: onReject,
          ),
          IconButton.filledTonal(
            tooltip: l10n.mergeAcceptSemantics(first, second),
            icon: const Icon(Icons.merge_rounded),
            onPressed: onMerge,
          ),
        ],
      ),
    );
  }
}

class _NothingMerged extends StatelessWidget {
  const _NothingMerged({required this.onAdd});

  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(WeftSpace.xl),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 340),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.merge_rounded, size: 48, color: context.colors.primary),
            const SizedBox(height: WeftSpace.lg),
            Text(
              context.l10n.mergeNothingMerged,
              textAlign: TextAlign.center,
              style: context.text.titleLarge,
            ),
            const SizedBox(height: WeftSpace.sm),
            Text(
              context.l10n.mergeEmptyBody,
              textAlign: TextAlign.center,
              style: context.text.bodyMedium?.copyWith(
                color: context.colors.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: WeftSpace.xl),
            FilledButton(
              onPressed: onAdd,
              child: Text(context.l10n.mergeTwoChats),
            ),
          ],
        ),
      ),
    ),
  );
}

/// A section title that a screen reader can jump between.
class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.title);

  final String title;

  @override
  Widget build(BuildContext context) => Semantics(
    header: true,
    child: Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(
        WeftSpace.lg,
        WeftSpace.lg,
        WeftSpace.lg,
        WeftSpace.xs,
      ),
      child: Text(
        title,
        style: context.text.labelLarge?.copyWith(color: context.colors.primary),
      ),
    ),
  );
}
