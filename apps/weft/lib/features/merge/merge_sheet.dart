import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart';

import '../../app/a11y.dart';
import '../../app/chat_mute.dart';
import '../../app/chat_search.dart';
import '../../app/l10n_labels.dart';
import '../../app/localisation.dart';
import '../../app/merge_actions.dart';
import '../../app/names_alike.dart';
import '../../app/phone_search.dart';
import '../../app/providers.dart';
import '../../app/retention_providers.dart';
import '../../app/single_chat.dart';
import '../../data/name_merges.dart';
import '../../services/account/account_deletion.dart' show ownUserIdProvider;

/// Merges [anchor] with a conversation the user picks, or with [other] when
/// that is settled, and offers to undo it. Answers whether they merged.
///
/// One sheet the whole way: the pick, what comes out of it, one button. Only
/// that button merges.
Future<bool> openMergeSheet(
  BuildContext context, {
  MergeSide? anchor,
  MergeSide? other,
  double lift = 0,
}) async {
  // The bar outlives what opened the sheet: a selection bar goes with its
  // selection, and an open chat becomes another one.
  final host = Navigator.of(context, rootNavigator: true).context;
  // Wherever it was opened from: somebody who is still asking, for one, is
  // also a member of a group.
  final container = ProviderScope.containerOf(context, listen: false);
  final repository = container.read(chatRepositoryProvider);
  final chats = container.read(chatsProvider).value ?? const <Chat>[];
  for (final side in [?anchor, ?other]) {
    final chat =
        chats
            .where((c) => c.roomIds.contains(side.handle.roomId))
            .firstOrNull ??
        side.chat;
    final obstacle = chat == null ? null : obstacleOf(repository, chat);
    if (obstacle == null) continue;
    showWeftMessage(context, mergeObstacleLabel(context.l10n, obstacle));
    return false;
  }
  // A sheet opened over the keyboard keeps to the half screen it left.
  FocusManager.instance.primaryFocus?.unfocus();
  for (var i = 0; i < 20 && View.of(host).viewInsets.bottom > 0; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 25));
    if (!context.mounted) return false;
  }
  final done = await showWeftPanel<({MergeUndo undo, String name})>(
    context: context,
    showDragHandle: true,
    builder: (_) => _MergeSheet(anchor: anchor, other: other),
  );
  if (done == null) return false;
  if (host.mounted) {
    showMergeUndo(host, host.l10n.mergeDone(done.name), done.undo, lift: lift);
  }
  return true;
}

/// Says what was merged or separated, with the way back.
void showMergeUndo(
  BuildContext host,
  String message,
  MergeUndo undo, {
  double lift = 0,
}) {
  ScaffoldMessenger.maybeOf(host)?.hideCurrentSnackBar();
  showWeftMessage(
    host,
    message,
    // Longer than a plain message, and then gone.
    duration: const Duration(seconds: 8),
    persist: MediaQuery.accessibleNavigationOf(host),
    lift: lift,
    action: SnackBarAction(
      label: host.l10n.mergeUndo,
      onPressed: () => unawaited(
        undo().onError<Object>((error, _) {
          debugPrint('weft: undoing a merge failed: ${error.runtimeType}');
          if (host.mounted) {
            showWeftMessage(host, host.l10n.mergeFailed('$error'));
          }
        }),
      ),
    ),
  );
}

class _MergeSheet extends ConsumerStatefulWidget {
  const _MergeSheet({this.anchor, this.other});

  final MergeSide? anchor;
  final MergeSide? other;

  @override
  ConsumerState<_MergeSheet> createState() => _MergeSheetState();
}

class _MergeSheetState extends ConsumerState<_MergeSheet> {
  late MergeSide? _anchor = widget.anchor;
  late MergeSide? _other = widget.other;
  final _search = TextEditingController();
  bool _merging = false;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  /// Whether Back leads to an earlier choice rather than out of the sheet.
  bool get _hasStepBack =>
      (_other != null && widget.other == null) ||
      (_other == null && _anchor != null && widget.anchor == null);

  void _back() => setState(() {
    if (_other != null) {
      _other = null;
    } else {
      _anchor = null;
    }
  });

  void _pick(MergeSide side) {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      if (_anchor == null) {
        _anchor = side;
        _search.clear();
      } else {
        _other = side;
      }
    });
  }

  Future<void> _merge(MergeSide a, MergeSide b, String name) async {
    setState(() => _merging = true);
    final navigator = Navigator.of(context);
    final host = navigator.context;
    try {
      final undo = await ref.read(mergeActionsProvider).merge(a, b);
      if (mounted) navigator.pop((undo: undo, name: name));
    } on Object catch (error) {
      debugPrint('weft: merging failed: ${error.runtimeType}');
      if (mounted) navigator.pop();
      if (!host.mounted) return;
      showWeftMessage(host, host.l10n.mergeFailed('$error'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final anchor = _anchor;
    final other = _other;
    return PopScope(
      canPop: !_hasStepBack && !_merging,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && !_merging) _back();
      },
      child: anchor != null && other != null
          ? _MergePreview(
              a: anchor,
              b: other,
              busy: _merging,
              onBack: _hasStepBack ? _back : null,
              onMerge: (name) => _merge(anchor, other, name),
            )
          : _MergePicker(
              // A list of its own per step, so the second starts at its top.
              key: ValueKey(anchor == null),
              anchor: anchor,
              search: _search,
              onBack: _hasStepBack ? _back : null,
              onPick: _pick,
            ),
    );
  }
}

/// Title of a step, with the way back to the one before it.
class _StepTitle extends StatelessWidget {
  const _StepTitle(this.title, {this.onBack});

  final String title;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      if (onBack != null)
        IconButton(
          tooltip: MaterialLocalizations.of(context).backButtonTooltip,
          icon: const BackButtonIcon(),
          onPressed: onBack,
        )
      else
        const SizedBox(width: WeftSpace.lg),
      Expanded(
        child: Semantics(
          header: true,
          child: Text(
            title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: context.text.titleMedium?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ),
      const SizedBox(width: WeftSpace.lg),
    ],
  );
}

class _MergePicker extends ConsumerStatefulWidget {
  const _MergePicker({
    super.key,
    required this.anchor,
    required this.search,
    required this.onPick,
    this.onBack,
  });

  final MergeSide? anchor;
  final TextEditingController search;
  final ValueChanged<MergeSide> onPick;
  final VoidCallback? onBack;

  @override
  ConsumerState<_MergePicker> createState() => _MergePickerState();
}

class _MergePickerState extends ConsumerState<_MergePicker> {
  /// Every chat weighed against the anchor, kept for as long as the inbox has
  /// the same ones: that is a comparison of names per chat, this builds on
  /// every key typed, and a message coming in must not move the row under a
  /// finger.
  MergeOffers? _offers;
  Set<String>? _offersOf;

  /// The names two or more of them go by, in any script.
  Set<String> _sharedNames = const {};

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final repository = ref.watch(chatRepositoryProvider);
    final chats = ref.watch(chatsProvider).value ?? const <Chat>[];
    final anchor = widget.anchor;
    final ids = {for (final chat in chats) chat.id};
    if (!setEquals(ids, _offersOf)) {
      _offersOf = ids;
      final offers = _offers = mergeOffers(repository, chats, anchor: anchor);
      _sharedNames = sharedNames([
        ?anchor?.title,
        for (final group in [offers.likely, offers.similar, offers.others])
          for (final offer in group) offer.side.title,
      ]);
    }
    final offers = _offers!;
    final query = widget.search.text;
    final searching = query.trim().isNotEmpty;
    final phones = ref.watch(phoneMatchesProvider(query));
    bool found(Chat chat) =>
        chatMatchesQuery(chat, query) || phones.containsKey(chat.id);
    bool blocked(MergeOffer offer) =>
        anchor != null && obstacleBetween(anchor, offer.side) != null;

    // What cannot be merged takes no room in the list; somebody who looks for
    // it by name is told why.
    List<MergeOffer> shown(List<MergeOffer> group) => [
      for (final offer in group)
        if (found(offer.side.chat!) && !blocked(offer)) offer,
    ];
    final groups = [
      (l10n.mergeLikely, shown(offers.likely)),
      (l10n.mergeSimilarName, shown(offers.similar)),
      (l10n.mergeRecent, shown(offers.others)),
    ].where((group) => group.$2.isNotEmpty).toList();
    final barred = <(Chat, MergeObstacle)>[
      if (searching) ...[
        for (final offer in [
          ...offers.likely,
          ...offers.similar,
          ...offers.others,
        ])
          if (blocked(offer) && found(offer.side.chat!))
            (offer.side.chat!, MergeObstacle.alreadyMerged),
        for (final chat in chats)
          if (chat.id != anchor?.chat?.id && found(chat))
            if (chat.isNoteToSelf)
              (chat, MergeObstacle.notAPerson)
            else if (obstacleOf(repository, chat) case final obstacle?)
              (chat, obstacle),
      ],
    ];

    final rows = <Widget>[
      for (final (title, offers) in groups) ...[
        // Alone, the recent ones are simply the list.
        if (groups.length > 1 || title != l10n.mergeRecent) _ListTitle(title),
        for (final offer in offers)
          _offerRow(offer, phones[offer.side.chat!.id]),
      ],
      for (final (chat, obstacle) in barred)
        _ChatRow(chat: chat, detail: mergeObstacleLabel(l10n, obstacle)),
      if (groups.isEmpty && barred.isEmpty)
        Padding(
          padding: const EdgeInsets.all(WeftSpace.xl),
          child: Text(
            searching ? l10n.settingsChatsNoMatch : l10n.mergeNothingToMerge,
            textAlign: TextAlign.center,
            style: context.text.bodyMedium?.copyWith(
              color: context.colors.onSurfaceVariant,
            ),
          ),
        ),
    ];

    return WeftDraggableSheet(
      initialSize: 0.8,
      builder: (context, controller) => Column(
        children: [
          _StepTitle(
            anchor == null
                ? l10n.mergePickFirstTitle
                : l10n.mergePickSecondTitle(anchor.title),
            onBack: widget.onBack,
          ),
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(
              WeftSpace.lg,
              WeftSpace.sm,
              WeftSpace.lg,
              WeftSpace.sm,
            ),
            child: Semantics(
              label: l10n.mergeSearchLabel,
              child: TextField(
                controller: widget.search,
                inputFormatters: const [TabMovesFocusFormatter()],
                // On a phone the keyboard would cover the likely ones, which
                // are what most people came for.
                autofocus: context.isDesktop,
                onChanged: (_) => setState(() {}),
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  hintText: l10n.mergeSearchHint,
                  prefixIcon: const Icon(Icons.search_rounded, size: 20),
                  suffixIcon: searching
                      ? IconButton(
                          tooltip: l10n.shareClearSearch,
                          icon: const Icon(Icons.close_rounded, size: 18),
                          onPressed: () => setState(widget.search.clear),
                        )
                      : null,
                  isDense: true,
                ),
              ),
            ),
          ),
          Expanded(
            child: ListView.builder(
              controller: controller,
              padding: EdgeInsets.only(
                bottom: MediaQuery.paddingOf(context).bottom + WeftSpace.sm,
              ),
              itemCount: rows.length,
              itemBuilder: (_, index) => rows[index],
            ),
          ),
        ],
      ),
    );
  }

  Widget _offerRow(MergeOffer offer, KnownPhone? phone) {
    final l10n = context.l10n;
    final chat = offer.side.chat!;
    final proven = offer.reasons.contains(MergeSignal.phoneExact);
    return _ChatRow(
      chat: chat,
      detail: [
        ?chatNetworkHint(l10n, chat),
        ?phoneMatchNote(l10n, phone, chat.title),
        if (offer.reasons.firstOrNull case final reason?)
          l10n.mergeSignal(reason),
      ].join(' · '),
      // Two of one name are told apart by this, and by nothing else. A merged
      // chat has several; the preview lists them all.
      address:
          proven ||
              chat.isMerged ||
              offer.reasons.isEmpty &&
                  !_sharedNames.contains(nameAsSeen(offer.side.title))
          ? null
          : accountAddress(
              offer.side.handle,
              ownId: ref.watch(ownUserIdProvider),
            ),
      onTap: () => widget.onPick(offer.side),
    );
  }
}

class _ListTitle extends StatelessWidget {
  const _ListTitle(this.title);

  final String title;

  @override
  Widget build(BuildContext context) => Semantics(
    header: true,
    child: Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(
        WeftSpace.lg,
        WeftSpace.md,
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

/// A conversation to pick, or without [onTap] one that cannot be picked.
class _ChatRow extends ConsumerWidget {
  const _ChatRow({
    required this.chat,
    required this.detail,
    this.address,
    this.onTap,
  });

  final Chat chat;
  final String detail;

  /// Their number or id, whole.
  final String? address;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) => ListTile(
    enabled: onTap != null,
    onTap: onTap,
    leading: Opacity(
      opacity: onTap == null ? 0.5 : 1,
      child: WeftAvatar(
        label: chat.title,
        imageUrl: chat.avatarUrl,
        imageHeaders: ref.watch(mediaHeadersProvider),
        networks: chat.networks,
        size: 44,
        semanticsLabel: '',
      ),
    ),
    title: Text(chat.title, maxLines: 1, overflow: TextOverflow.ellipsis),
    subtitle: detail.isEmpty && address == null
        ? null
        : Text(
            [if (detail.isNotEmpty) detail, ?address].join('\n'),
            maxLines: address == null ? 2 : 4,
            overflow: TextOverflow.ellipsis,
            // Why it cannot be picked is there to be read.
            style: TextStyle(color: context.colors.onSurfaceVariant),
          ),
  );
}

/// What the two become: one name, one picture, both networks.
class _MergePreview extends ConsumerWidget {
  const _MergePreview({
    required this.a,
    required this.b,
    required this.busy,
    required this.onMerge,
    this.onBack,
  });

  final MergeSide a;
  final MergeSide b;
  final bool busy;
  final ValueChanged<String> onMerge;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final outcome = mergeOutcome(ref, a, b);
    final repository = ref.watch(chatRepositoryProvider);
    // Whether somebody was renamed or never answered is looked up once asked.
    ref.watch(chatsProvider);
    final ownId = ref.watch(ownUserIdProvider);
    List<NetworkHandle> accountsOf(MergeSide side) =>
        repository.identityGraph.handlesInContact(
          repository.identityGraph.contactIdOf(side.handle.id) ?? '',
        );
    final accounts = [accountsOf(a), accountsOf(b)];
    final proven = isMoreThanName(repository, accounts.first, accounts.last);
    final chats = [?a.chat, ?b.chat];
    final mutes = {for (final chat in chats) isChatMuted(ref, chat)};
    final policies = ref.watch(retentionPoliciesProvider);
    final retentions = {for (final chat in chats) policies.forChat(chat.id)};
    final notes = [
      if (!proven) (Icons.person_search_outlined, l10n.mergePreviewUnproven),
      if (mutes.length > 1)
        (Icons.notifications_off_outlined, l10n.mergePreviewMuted),
      if (retentions.length > 1)
        (Icons.timer_off_outlined, l10n.mergePreviewKeeps),
    ];

    return SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _StepTitle(l10n.mergePreviewTitle, onBack: onBack),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsetsDirectional.fromSTEB(
                WeftSpace.lg,
                WeftSpace.xl,
                WeftSpace.lg,
                WeftSpace.sm,
              ),
              child: Column(
                children: [
                  WeftAvatar(
                    label: outcome.name,
                    imageUrl: outcome.avatarUrl,
                    imageHeaders: ref.watch(mediaHeadersProvider),
                    networks: outcome.networks,
                    size: 88,
                    semanticsLabel: '',
                  ),
                  const SizedBox(height: WeftSpace.md),
                  Text(
                    outcome.name,
                    key: const ValueKey('merge-preview-name'),
                    textAlign: TextAlign.center,
                    style: context.text.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: WeftSpace.lg),
                  // Which two these are: the names alone are often the same.
                  for (final (index, side) in [a, b].indexed)
                    _SideRow(
                      side: side,
                      accounts: accounts[index],
                      ownId: ownId,
                      doubts: [
                        if (repository case final NameMergeSource source)
                          for (final account in accounts[index])
                            source.doubtsAbout(account),
                      ],
                    ),
                  for (final (icon, note) in notes)
                    Padding(
                      padding: const EdgeInsets.only(top: WeftSpace.sm),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            icon,
                            size: 18,
                            color: context.colors.onSurfaceVariant,
                          ),
                          const SizedBox(width: WeftSpace.sm),
                          Flexible(
                            child: Text(
                              note,
                              style: context.text.bodyMedium?.copyWith(
                                color: context.colors.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(WeftSpace.lg),
            child: FilledButton(
              key: const ValueKey('merge-confirm'),
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(48),
              ),
              onPressed: busy ? null : () => onMerge(outcome.name),
              child: Text(l10n.mergeAccept),
            ),
          ),
        ],
      ),
    );
  }
}

/// One of the two that become one chat, with every number or id it has: the
/// names alone are often the same, and anybody can choose theirs.
class _SideRow extends StatelessWidget {
  const _SideRow({
    required this.side,
    required this.accounts,
    required this.ownId,
    required this.doubts,
  });

  final MergeSide side;
  final List<NetworkHandle> accounts;
  final String? ownId;
  final List<NameDoubts> doubts;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final quiet = context.text.bodyMedium?.copyWith(
      color: context.colors.onSurfaceVariant,
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: WeftSpace.md),
      child: MergeSemantics(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: NetworkGlyph(network: side.networks.first, size: 20),
            ),
            const SizedBox(width: WeftSpace.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    side.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: context.text.bodyLarge,
                  ),
                  for (final account in accounts)
                    Text(
                      networkAddress(
                        account.network,
                        accountAddress(account, ownId: ownId),
                      ),
                      style: quiet,
                    ),
                  for (final doubt in doubts) ...[
                    if (doubt.renamedFrom case final before?)
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            Icons.warning_amber_rounded,
                            size: 20,
                            color: context.colors.error,
                          ),
                          const SizedBox(width: WeftSpace.xs),
                          Expanded(
                            child: Text(
                              l10n.nameMergesRenamed(before),
                              style: quiet?.copyWith(
                                color: context.colors.error,
                              ),
                            ),
                          ),
                        ],
                      ),
                    if (doubt.unanswered)
                      Text(l10n.nameMergesNeverAnswered, style: quiet),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
