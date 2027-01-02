import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/a11y.dart';
import '../../app/l10n_labels.dart';
import '../../app/localisation.dart';
import '../../app/providers.dart';
import '../chat/chat_view.dart';

/// The row that leads into the requests screen, or nothing when there are none.
///
/// A row in the inbox list rather than a badge in the app bar, because the one
/// thing it has to survive is being ignored: a request nobody opens is a
/// message nobody reads, and a small dot in the corner of a toolbar is exactly
/// what a person scrolling their inbox does not see. It sits above the
/// conversations and disappears the moment the last request is answered.
class RequestsEntry extends ConsumerWidget {
  const RequestsEntry({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final requests = ref.watch(pendingRequestsProvider);
    if (requests.isEmpty) return const SizedBox.shrink();

    final l10n = context.l10n;
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: WeftSpace.lg,
        vertical: WeftSpace.xs,
      ),
      child: WeftFocusable(
        button: true,
        // One sentence: what the control is, and how many are waiting. Read as
        // two nodes it arrives as a heading followed by a bare number.
        label: semanticsSentence([
          l10n.requestsTitle,
          l10n.requestsWaiting(requests.length),
        ]),
        onTap: () => Navigator.of(
          context,
        ).push(MaterialPageRoute<void>(builder: (_) => const RequestsScreen())),
        borderRadius: WeftRadius.allMd,
        child: Container(
          padding: const EdgeInsets.symmetric(
            horizontal: WeftSpace.md,
            vertical: WeftSpace.sm,
          ),
          decoration: BoxDecoration(
            color: context.colors.surfaceContainerHigh,
            borderRadius: WeftRadius.allMd,
          ),
          child: Row(
            children: [
              Icon(
                Icons.mark_email_unread_outlined,
                size: 20,
                color: context.colors.primary,
              ),
              const SizedBox(width: WeftSpace.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      l10n.requestsTitle,
                      style: context.text.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      l10n.requestsWaiting(requests.length),
                      style: context.text.bodySmall?.copyWith(
                        color: context.colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.chevron_right_rounded,
                color: context.colors.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Every conversation waiting to be accepted, with the three answers.
///
/// A screen rather than a section inside the inbox, and the reason is the
/// reading. These conversations are from people the user does not know; putting
/// them among the ones they do — even under a heading — means a stranger's
/// message sits three pixels from a friend's and is answered with the same
/// reflex. Somewhere separate is what makes "who is this?" the first question
/// rather than an afterthought.
///
/// And a selection mode, for the person a bridge has just handed forty of them
/// to: *Select* or a long press picks requests, and the bar answers them all at
/// once. Only *Accept* and *Delete* are offered in bulk — blocking forty people
/// unread is a different decision from blocking one, and stays per card.
class RequestsScreen extends ConsumerStatefulWidget {
  const RequestsScreen({super.key});

  @override
  ConsumerState<RequestsScreen> createState() => _RequestsScreenState();
}

/// What the selection bar can do to every picked request.
enum _BulkAction { accept, delete }

class _RequestsScreenState extends ConsumerState<RequestsScreen> {
  /// The picked chat ids, or null when not selecting.
  Set<String>? _selection;

  /// How far a bulk answer has got, or null when none is running.
  (int done, int total)? _progress;

  final _focus = FocusNode(debugLabel: 'requests selection');

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  void _toggle(String chatId) {
    final selection = {...?_selection};
    if (!selection.remove(chatId)) selection.add(chatId);
    setState(() => _selection = selection);
    _focus.requestFocus();
  }

  void _startSelecting() {
    setState(() => _selection = {});
    _focus.requestFocus();
  }

  void _stopSelecting() => setState(() => _selection = null);

  void _selectAll(List<Chat> requests) =>
      setState(() => _selection = {for (final c in requests) c.id});

  Future<void> _confirmDelete(List<String> ids) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(dialog.l10n.requestsDeleteTitle(ids.length)),
        content: Text(dialog.l10n.requestsDeleteBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(false),
            child: Text(dialog.l10n.commonCancel),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: dialog.colors.error),
            onPressed: () => Navigator.of(dialog).pop(true),
            child: Text(dialog.l10n.commonDelete),
          ),
        ],
      ),
    );
    if (confirmed ?? false) await _run(_BulkAction.delete, ids);
  }

  /// Answers [ids] one after the other and says how it went.
  ///
  /// One at a time rather than all at once: each is a leave or a join on the
  /// homeserver, and forty in parallel is what gets an account rate-limited
  /// halfway through. A request that fails is counted and skipped, never the
  /// end of the run — it stays in the list, still pending, to be tried again.
  Future<void> _run(_BulkAction action, List<String> ids) async {
    final repository = ref.read(chatRepositoryProvider);
    final l10n = context.l10n;
    var succeeded = 0;
    setState(() => _progress = (0, ids.length));
    for (final (i, id) in ids.indexed) {
      try {
        switch (action) {
          case _BulkAction.accept:
            final state = await repository.answerChatRequest(
              id,
              ChatRequestAction.accept,
            );
            if (state == ChatRequestState.accepted) succeeded++;
          case _BulkAction.delete:
            // Leave and forget. Declining first would leave the room twice;
            // `deleteChat` already leaves, and sends no receipt either.
            await repository.deleteChat(id);
            succeeded++;
        }
      } on Object catch (error) {
        debugPrint('weft: could not answer request $id: $error');
      }
      if (!mounted) return;
      setState(() => _progress = (i + 1, ids.length));
    }
    if (!mounted) return;
    setState(() {
      _progress = null;
      _selection = null;
    });

    final failed = ids.length - succeeded;
    showWeftMessage(
      context,
      [
        if (succeeded > 0 || failed == 0)
          switch (action) {
            _BulkAction.accept => l10n.requestsBulkAccepted(succeeded),
            _BulkAction.delete => l10n.requestsBulkDeleted(succeeded),
          },
        if (failed > 0) l10n.requestsBulkFailed(failed),
      ].join(' · '),
    );
  }

  @override
  Widget build(BuildContext context) {
    final requests = ref.watch(pendingRequestsProvider);
    final l10n = context.l10n;

    // Read against what is still waiting: a request answered elsewhere — on
    // another device, or by its own card — drops out of the selection with it.
    final selecting = _selection != null && requests.isNotEmpty;
    final picked = selecting
        ? [
            for (final c in requests)
              if (_selection!.contains(c.id)) c.id,
          ]
        : const <String>[];
    final allPicked = picked.length == requests.length;
    final progress = _progress;
    final busy = progress != null;

    final appBar = WeftAppBar(
      leading: selecting
          ? IconButton(
              tooltip: l10n.commonCancel,
              icon: const Icon(Icons.close_rounded),
              onPressed: busy ? null : _stopSelecting,
            )
          : null,
      title: Text(
        selecting ? l10n.inboxSelectedCount(picked.length) : l10n.requestsTitle,
      ),
      actions: [
        if (selecting) ...[
          IconButton(
            tooltip: allPicked ? l10n.inboxSelectNone : l10n.inboxSelectAll,
            icon: Icon(
              allPicked ? Icons.deselect_rounded : Icons.select_all_rounded,
            ),
            onPressed: busy
                ? null
                : () => allPicked
                      ? setState(() => _selection = {})
                      : _selectAll(requests),
          ),
          IconButton(
            tooltip: l10n.commonDelete,
            icon: Icon(Icons.delete_outline, color: context.colors.error),
            onPressed: busy || picked.isEmpty
                ? null
                : () => _confirmDelete(picked),
          ),
          TextButton(
            onPressed: busy || picked.isEmpty
                ? null
                : () => _run(_BulkAction.accept, picked),
            child: Text(l10n.requestAccept),
          ),
        ] else if (requests.isNotEmpty)
          TextButton(
            onPressed: _startSelecting,
            child: Text(l10n.requestsSelect),
          ),
        const SizedBox(width: WeftSpace.xs),
      ],
      bottom: progress == null
          ? null
          : PreferredSize(
              preferredSize: const Size.fromHeight(4),
              child: Semantics(
                label: l10n.requestsBulkProgress(progress.$1, progress.$2),
                child: LinearProgressIndicator(
                  value: progress.$2 == 0 ? null : progress.$1 / progress.$2,
                ),
              ),
            ),
    );

    final body = requests.isEmpty
        ? Center(
            child: Padding(
              padding: const EdgeInsets.all(WeftSpace.xl),
              child: Text(
                l10n.requestsEmpty,
                textAlign: TextAlign.center,
                style: context.text.bodyMedium?.copyWith(
                  color: context.colors.onSurfaceVariant,
                ),
              ),
            ),
          )
        : ListView.builder(
            padding: const EdgeInsets.symmetric(vertical: WeftSpace.sm),
            itemCount: requests.length + 1,
            itemBuilder: (context, i) {
              if (i == 0) {
                return Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(
                    WeftSpace.lg,
                    WeftSpace.sm,
                    WeftSpace.lg,
                    WeftSpace.md,
                  ),
                  child: Text(
                    l10n.requestsExplainer,
                    style: context.text.bodySmall?.copyWith(
                      color: context.colors.onSurfaceVariant,
                    ),
                  ),
                );
              }
              final chat = requests[i - 1];
              return _RequestCard(
                chat: chat,
                checked: selecting ? picked.contains(chat.id) : null,
                onToggle: busy ? null : () => _toggle(chat.id),
              );
            },
          );

    // Cmd/Ctrl+A picks every request and Escape leaves the mode, but only
    // while selecting — outside it there is nothing on this screen for either
    // to mean. Bound as intents so the macOS Edit menu's Select All, which
    // invokes the same intent on the focus, lands here as well.
    return Shortcuts(
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.keyA, control: true):
            SelectAllTextIntent(SelectionChangedCause.keyboard),
        SingleActivator(LogicalKeyboardKey.keyA, meta: true):
            SelectAllTextIntent(SelectionChangedCause.keyboard),
      },
      child: Actions(
        actions: {
          if (selecting && !busy) ...{
            SelectAllTextIntent: CallbackAction<SelectAllTextIntent>(
              onInvoke: (_) => _selectAll(requests),
            ),
            DismissIntent: CallbackAction<DismissIntent>(
              onInvoke: (_) => _stopSelecting(),
            ),
          },
        },
        child: Focus(
          focusNode: _focus,
          autofocus: true,
          child: Scaffold(appBar: appBar, body: body),
        ),
      ),
    );
  }
}

/// One request: who, on what, what they said, and the three answers.
class _RequestCard extends ConsumerWidget {
  const _RequestCard({required this.chat, this.checked, this.onToggle});

  final Chat chat;

  /// Whether the card is picked, or null outside selection mode. While
  /// selecting, the card is a checkbox and its own buttons step aside: a tap
  /// that answered one request in the middle of picking several is the mistake
  /// the mode exists to prevent.
  final bool? checked;

  /// Picks or unpicks the card; a long press starts selecting with it.
  final VoidCallback? onToggle;

  Future<void> _answer(
    BuildContext context,
    WidgetRef ref,
    ChatRequestAction action,
  ) async {
    final l10n = context.l10n;
    final title = chat.title;
    ChatRequestState? state;
    try {
      state = await ref
          .read(chatRepositoryProvider)
          .answerChatRequest(chat.id, action);
    } on Object catch (error) {
      debugPrint('weft: could not answer request ${chat.id}: $error');
    }
    if (!context.mounted) return;

    // Announced rather than left to the row vanishing. Decline and Block look
    // identical from the outside — the row goes — and which one happened is the
    // difference between "they can write again" and "they cannot".
    showWeftMessage(context, switch (state) {
      ChatRequestState.accepted => l10n.requestAccepted(title),
      ChatRequestState.declined => l10n.requestDeclined(title),
      ChatRequestState.blocked => l10n.requestBlocked(title),
      _ => l10n.chatActionFailed,
    });
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final preview = switch (chat.lastMessage?.body.trim()) {
      final body? => l10n.withSpoilerWord(body),
      null => null,
    };
    final selecting = checked != null;

    return Card(
      margin: const EdgeInsets.symmetric(
        horizontal: WeftSpace.lg,
        vertical: WeftSpace.xs,
      ),
      color: context.colors.surfaceContainerHigh,
      elevation: 0,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: selecting ? onToggle : null,
        onLongPress: onToggle,
        child: Semantics(
          checked: checked,
          child: Padding(
            padding: const EdgeInsets.all(WeftSpace.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    if (selecting)
                      Padding(
                        padding: const EdgeInsetsDirectional.only(
                          end: WeftSpace.xs,
                        ),
                        child: ExcludeSemantics(
                          child: Checkbox(
                            value: checked,
                            onChanged: onToggle == null
                                ? null
                                : (_) => onToggle!(),
                          ),
                        ),
                      ),
                    WeftAvatar(
                      label: chat.title,
                      imageUrl: chat.avatarUrl,
                      imageHeaders: ref.watch(mediaHeadersProvider),
                      networks: chat.networks,
                      bridge: chat.soleBridge,
                      size: 40,
                      semanticsLabel: '',
                    ),
                    const SizedBox(width: WeftSpace.sm),
                    Expanded(
                      child: MergeSemantics(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              chat.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: context.text.bodyLarge?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              l10n.requestFrom(
                                chat.inboxNetworks.firstOrNull?.label ??
                                    ChatNetwork.unknown.label,
                              ),
                              style: context.text.bodySmall?.copyWith(
                                color: context.colors.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
                if (preview != null && preview.isNotEmpty) ...[
                  const SizedBox(height: WeftSpace.sm),
                  // Two lines and no more. The preview is here so the user can tell
                  // a person from a spammer without opening anything — which is the
                  // point of a request — and a message long enough to argue its own
                  // case is exactly what a spammer sends.
                  Text(
                    preview,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: context.text.bodyMedium,
                  ),
                ],
                if (!selecting) ...[
                  const SizedBox(height: WeftSpace.sm),
                  // A `Wrap` rather than a `Row` with a `Spacer`, which is what this
                  // was until the Phase 10 walk photographed it at 2.0× text: four
                  // buttons whose labels have all doubled in width do not fit a phone,
                  // and a `Row` answers that by painting stripes over the last one.
                  // *Accept* — the only one of the four that is not undoable and the
                  // only one most people ever press — was the button that went under
                  // them, clipped and untappable.
                  //
                  // The two groups stay two groups. `spaceBetween` puts *Read* at the
                  // start and the three verdicts at the end exactly as the `Spacer`
                  // did while they fit, and drops the verdicts onto their own line
                  // rather than off the card when they do not.
                  // `spaceBetween` needs a full-width box to have any space to
                  // distribute — a `Wrap` sizes to its widest run, and a shrink-wrapped
                  // one would sit the verdicts flush against *Read* instead of at the
                  // card's trailing edge, which is what happened to the same swap in
                  // `merge_screen.dart`. Here the `Column` above is
                  // `CrossAxisAlignment.stretch`, so the width already arrives tight
                  // and no `SizedBox` is needed. Written down because the two cards
                  // look identical and only one of them needs the wrapper.
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    runSpacing: WeftSpace.xs,
                    children: [
                      // Reading it does not accept it, and does not send a receipt:
                      // `markRead` and `setTyping` both refuse a pending request. The
                      // preview here is one line; the conversation may be several.
                      TextButton(
                        onPressed: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) =>
                                ChatView(chatId: chat.id, preview: true),
                          ),
                        ),
                        child: Text(l10n.requestRead),
                      ),
                      Wrap(
                        alignment: WrapAlignment.end,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: WeftSpace.xs,
                        runSpacing: WeftSpace.xs,
                        children: [
                          TextButton(
                            onPressed: () =>
                                _answer(context, ref, ChatRequestAction.block),
                            style: TextButton.styleFrom(
                              foregroundColor: context.colors.error,
                            ),
                            child: Text(l10n.requestBlock),
                          ),
                          TextButton(
                            onPressed: () => _answer(
                              context,
                              ref,
                              ChatRequestAction.decline,
                            ),
                            child: Text(l10n.requestDecline),
                          ),
                          FilledButton(
                            onPressed: () =>
                                _answer(context, ref, ChatRequestAction.accept),
                            child: Text(l10n.requestAccept),
                          ),
                        ],
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
