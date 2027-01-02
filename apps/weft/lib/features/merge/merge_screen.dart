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
import '../../app/single_chat.dart';
import '../../services/account/account_deletion.dart' show ownUserIdProvider;
import 'merge_look.dart';
import 'merged_person_screen.dart';
import 'name_merges_screen.dart';
import 'person_networks.dart';

export 'merge_sheet.dart' show openMergeSheet;
export 'person_networks.dart' show PersonNetworks, handleLabel;

/// The people who are one chat across several networks, each on a card of
/// their own, and who else is.
///
/// A suggestion says why it is one, because a merge the user can't understand
/// is a merge they won't trust, and it takes more than a name to be one (see
/// [mergeSuggestions]). Nothing merges without the button of the preview; what
/// was turned down or separated is not suggested again.
class MergeScreen extends ConsumerStatefulWidget {
  const MergeScreen({super.key});

  static const nameMergesKey = ValueKey('merge-name-merges');

  /// Opens the contacts merged by name alone, for the user to look through.
  static void openNameMerges(BuildContext context) => Navigator.of(
    context,
  ).push(MaterialPageRoute<void>(builder: (_) => const NameMergesScreen()));

  @override
  ConsumerState<MergeScreen> createState() => _MergeScreenState();
}

/// From this many people on, the page can be searched.
const _searchFrom = 9;

/// From this width on, two cards stand side by side.
const _twoFrom = 620.0;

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
    final nameMerges = ref.watch(nameMergesProvider).merges;
    final suggestions = mergeSuggestions(repository, chats);
    // By the name the inbox has for them, which is the one being looked for.
    final people = [
      for (final contact in repository.identityGraph.contacts())
        if (contact.isMerged)
          switch (contact.handles
              .map((handle) => chatOfRoom[handle.roomId])
              .nonNulls
              .firstOrNull) {
            final chat => (
              contact: contact,
              name: chat?.title ?? contact.displayName,
              avatarUrl: chat?.avatarUrl ?? contact.avatarUrl,
            ),
          },
    ]..sort((a, b) => foldForSearch(a.name).compareTo(foldForSearch(b.name)));
    // Before searching: a card keeps its colour while others go.
    final hues = mergeHues(context, [
      for (final person in people) person.contact.networks.toList(),
    ]);

    final searchable = people.length >= _searchFrom;
    final wanted = searchable ? foldForSearch(_query) : '';
    final cards = [
      for (final (index, person) in people.indexed)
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
          _PersonCard(
            key: ValueKey('merged-${person.contact.id}'),
            name: person.name,
            avatarUrl: person.avatarUrl,
            networks: person.contact.networks.toList(),
            hue: hues[index],
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => MergedPersonScreen(
                  contactId: person.contact.id,
                  hue: hues[index],
                ),
              ),
            ),
          ),
    ];

    void add() => ref.read(mergeStarterProvider)(context);
    final bare = people.isEmpty && suggestions.isEmpty && nameMerges.isEmpty;
    final asked = [
      if (nameMerges.isNotEmpty) _NameMergesCard(count: nameMerges.length),
      if (suggestions.isNotEmpty) ...[
        _SectionTitle(l10n.mergeSuggestions),
        for (final (index, suggestion) in suggestions.indexed)
          _SuggestionCard(
            suggestion: suggestion,
            // Counted from the other end, away from the first person's.
            hue: (index: 2 + index, hue: context.colors.primary),
            onMerge: () => ref.read(mergeStarterProvider)(
              context,
              anchor: suggestion.a,
              other: suggestion.b,
            ),
            onReject: () => _reject(suggestion.candidate),
          ),
      ],
      if (people.isNotEmpty &&
          (suggestions.isNotEmpty || nameMerges.isNotEmpty))
        _SectionTitle(l10n.commonMergedChats),
    ];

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
        maxWidth: 880,
        child: bare
            ? _NothingMerged(onAdd: add)
            : LayoutBuilder(
                builder: (context, constraints) {
                  final across = constraints.maxWidth >= _twoFrom ? 2 : 1;
                  return ListView(
                    padding: EdgeInsetsDirectional.fromSTEB(
                      WeftSpace.lg,
                      WeftSpace.sm,
                      WeftSpace.lg,
                      MediaQuery.paddingOf(context).bottom + WeftSpace.xl,
                    ),
                    children: [
                      if (searchable)
                        Padding(
                          padding: const EdgeInsets.only(
                            top: WeftSpace.sm,
                            bottom: WeftSpace.md,
                          ),
                          child: _SearchField(
                            onChanged: (value) =>
                                setState(() => _query = value),
                          ),
                        ),
                      if (wanted.isEmpty) ...asked,
                      for (var i = 0; i < cards.length; i += across)
                        IntrinsicHeight(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              for (var j = i; j < i + across; j++) ...[
                                if (j > i) const SizedBox(width: WeftSpace.md),
                                Expanded(
                                  child: j < cards.length
                                      ? Padding(
                                          padding: const EdgeInsets.only(
                                            bottom: WeftSpace.md,
                                          ),
                                          child: cards[j],
                                        )
                                      : const SizedBox.shrink(),
                                ),
                              ],
                            ],
                          ),
                        ),
                      if (cards.isEmpty && wanted.isNotEmpty)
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
                  );
                },
              ),
      ),
    );
  }
}

class _SearchField extends StatelessWidget {
  const _SearchField({required this.onChanged});

  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) => Semantics(
    label: context.l10n.mergeSearchLabel,
    child: TextField(
      inputFormatters: const [TabMovesFocusFormatter()],
      onChanged: onChanged,
      textInputAction: TextInputAction.search,
      decoration: InputDecoration(
        isDense: true,
        hintText: context.l10n.mergeSearchHint,
        prefixIcon: const Icon(Icons.search_rounded, size: 20),
      ),
    ),
  );
}

/// Somebody who is one chat on several networks.
class _PersonCard extends ConsumerWidget {
  const _PersonCard({
    super.key,
    required this.name,
    required this.avatarUrl,
    required this.networks,
    required this.hue,
    required this.onTap,
  });

  final String name;
  final String? avatarUrl;
  final List<ChatNetwork> networks;
  final MergeHue hue;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tone = mergeTone(context, hue);
    return MergeCard(
      tone: tone,
      onTap: onTap,
      child: Row(
        children: [
          WeftAvatar(
            label: name,
            imageUrl: avatarUrl,
            imageHeaders: ref.watch(mediaHeadersProvider),
            size: 56,
            fill: tone.strong,
            ink: tone.onStrong,
            semanticsLabel: '',
          ),
          const SizedBox(width: WeftSpace.lg),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: context.text.titleMedium?.copyWith(
                    color: tone.ink,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: WeftSpace.sm),
                NetworkGlyphs(networks),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The way to those merged by name alone.
class _NameMergesCard extends StatelessWidget {
  const _NameMergesCard({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tone = mergeTone(context, (index: 1, hue: context.colors.tertiary));
    return Padding(
      padding: const EdgeInsets.only(bottom: WeftSpace.md),
      child: MergeCard(
        key: MergeScreen.nameMergesKey,
        tone: tone,
        onTap: () => MergeScreen.openNameMerges(context),
        child: Row(
          children: [
            Icon(Icons.people_outline_rounded, size: 32, color: tone.strong),
            const SizedBox(width: WeftSpace.lg),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.nameMergesTitle,
                    style: context.text.titleMedium?.copyWith(
                      color: tone.ink,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    l10n.nameMergesCount(count),
                    style: context.text.bodyMedium?.copyWith(
                      color: tone.mutedInk,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: WeftSpace.sm),
            Icon(Icons.chevron_right_rounded, color: tone.ink),
          ],
        ),
      ),
    );
  }
}

/// Two chats that are one person's, by more than the name, and why.
class _SuggestionCard extends ConsumerWidget {
  const _SuggestionCard({
    required this.suggestion,
    required this.hue,
    required this.onMerge,
    required this.onReject,
  });

  final MergeSuggestion suggestion;
  final MergeHue hue;
  final VoidCallback onMerge;
  final VoidCallback onReject;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final (:candidate, :a, :b) = suggestion;
    final tone = mergeTone(context, hue);
    final ownId = ref.watch(ownUserIdProvider);
    final first = handleLabel(l10n, candidate.a);
    final second = handleLabel(l10n, candidate.b);
    final reason = candidate.signals.isEmpty
        ? null
        : l10n.mergeSignal(candidate.signals.first);
    final quiet = context.text.bodyMedium?.copyWith(color: tone.mutedInk);
    final addresses = [
      for (final handle in [candidate.a, candidate.b])
        networkAddress(handle.network, accountAddress(handle, ownId: ownId)),
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: WeftSpace.md),
      child: MergeCard(
        tone: tone,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // One statement, not seven nodes, and the buttons act on all of
            // it.
            Semantics(
              container: true,
              excludeSemantics: true,
              label: semanticsSentence([
                l10n.mergeSuggestionSemantics(first, second),
                ?reason,
                ...addresses,
              ]),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  WeftAvatar(
                    label: a.title,
                    imageUrl: a.avatarUrl ?? b.avatarUrl,
                    imageHeaders: ref.watch(mediaHeadersProvider),
                    size: 56,
                    fill: tone.strong,
                    ink: tone.onStrong,
                    semanticsLabel: '',
                  ),
                  const SizedBox(width: WeftSpace.lg),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          {a.title, b.title}.join(l10n.listSeparator),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: context.text.titleMedium?.copyWith(
                            color: tone.ink,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        if (reason != null)
                          Text(
                            reason,
                            style: context.text.bodyMedium?.copyWith(
                              color: tone.ink,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        // Whole, on as many lines as it takes: the end is what
                        // tells one server from another.
                        for (final address in addresses)
                          Text(address, style: quiet),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: WeftSpace.md),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: WeftSpace.sm,
              runSpacing: WeftSpace.xs,
              children: [
                // Both name whom they act on: with four suggestions, four
                // buttons reading "Merge" are four ways to merge the wrong two.
                NamedButton(
                  label: l10n.mergeRejectSemantics(first, second),
                  onPressed: onReject,
                  child: TextButton(
                    style: TextButton.styleFrom(
                      foregroundColor: tone.ink,
                      minimumSize: const Size(48, 48),
                    ),
                    onPressed: onReject,
                    child: Text(l10n.mergeNotSamePerson),
                  ),
                ),
                NamedButton(
                  label: l10n.mergeAcceptSemantics(first, second),
                  onPressed: onMerge,
                  child: FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: tone.strong,
                      foregroundColor: tone.onStrong,
                      minimumSize: const Size(48, 48),
                    ),
                    onPressed: onMerge,
                    child: Text(l10n.mergeAccept),
                  ),
                ),
              ],
            ),
          ],
        ),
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
      padding:
          const EdgeInsets.all(WeftSpace.xl) +
          EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom),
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
      padding: const EdgeInsets.only(top: WeftSpace.md, bottom: WeftSpace.sm),
      child: Text(
        title,
        style: context.text.labelLarge?.copyWith(color: context.colors.primary),
      ),
    ),
  );
}
