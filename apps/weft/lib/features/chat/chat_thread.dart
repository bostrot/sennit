import 'dart:async';

import 'package:flutter/material.dart';
// `SelectionArea` reports what it holds as a `SelectedContent`, which lives in
// the rendering layer and is not re-exported by `material.dart`.
import 'package:flutter/rendering.dart' show SelectedContent;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:url_launcher/url_launcher.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_richtext/weft_richtext.dart';
import 'package:weft_search/weft_search.dart';

import '../../app/a11y.dart';
import '../../app/l10n_labels.dart';
import '../../app/localisation.dart';
import '../../app/shortcuts.dart';
import 'chat_composer.dart';
import 'chat_search.dart';
import 'chat_body.dart';
import 'chat_timeline.dart';
import 'copied_formatting.dart';
import 'jump_to_date.dart';
import 'jump_to_latest_button.dart';
import 'link_actions_sheet.dart';
import 'rich_text_view.dart';
import 'thread_scroll.dart';

/// What every conversation on screen does the same way, whoever is on the
/// other side: the reversed list and its way back to the newest message,
/// selecting and copying, search with its arrows, the keys, and links.
///
/// [ChatView] mixes it in for a chat that lives in a repository, and
/// `TargetChatView` for one that is kept on this device and is no room at all.
/// What differs between the two is behind the members in the first section; it
/// reaches for no repository, so a conversation that has none cannot end up in
/// one through here.
mixin ChatThread<T extends ConsumerStatefulWidget> on ConsumerState<T> {
  // ---- what the conversation answers ---------------------------------------

  /// Everything loaded so far, newest first.
  List<WeftMessage> get loadedMessages;

  /// What the messages were loaded from; a jump under way stops when it
  /// changes.
  Object? get threadIdentity;

  /// A look rather than a place to act: no replies, no edits.
  bool get previewing => false;

  /// Loads history until [eventId] is there, and says whether it is.
  Future<bool> loadUntil(String eventId, {int maxRounds = 40}) async =>
      loadedMessages.any((m) => m.eventId == eventId);

  /// Loads the next older page; nothing where everything is loaded.
  Future<void> loadOlder() async {}

  /// Loads history back past [day], and says whether this is still the same
  /// conversation. Bounded: a day before it began ends on its oldest message
  /// instead of paging for ever.
  Future<bool> loadBackTo(DateTime day) async => true;

  /// Whether search looks at the senders' names too.
  bool get searchesSenders => false;

  /// Hits from an index that reaches further back than [loadedMessages].
  Future<List<SearchResult>> searchIndexed(String query) async => const [];

  /// The row that shows [eventId]: another one when it is folded away.
  String searchTargetFor(String eventId) => eventId;

  void enterComposerContext(ComposerContext context);
  void cancelComposerContext();

  bool canEdit(WeftMessage message) => false;
  void editMessage(WeftMessage message) {}
  bool canDelete(WeftMessage message);
  Future<void> deleteMessage(WeftMessage message);

  /// Whether messages can be reacted to here.
  bool get reactions => false;
  Future<void> pickReaction(
    WeftMessage message, {
    BuildContext? anchor,
  }) async {}

  // ---- shared state ---------------------------------------------------------

  final composer = TextEditingController();

  /// The composer's focus, held here rather than left to the `TextField` for
  /// one reason: `FocusComposerIntent` is pressed while the user is in the
  /// inbox list, which on a two-pane window is a *sibling* of this widget. The
  /// registry in `shortcuts.dart` is how the shortcut reaches across.
  final composerFocus = FocusNode(debugLabel: 'Sennit composer');

  final threadScroll = ThreadScrollController();

  /// What of the list lies under the bar and the composer.
  EdgeInsets _threadInsets = EdgeInsets.zero;

  /// Whether the reader has scrolled far enough from the newest message for
  /// the jump-to-latest button to be worth showing. A notifier rather than
  /// `setState`: it is decided on every scroll frame, and only the button
  /// depends on it.
  final awayFromLatest = ValueNotifier<bool>(false);

  /// Messages from others that landed at the bottom while the reader was up
  /// in the history — the count on the jump-to-latest button, so the reader
  /// knows there is something to go back down for. Cleared once they are
  /// back near the newest message, where they can see the arrivals.
  final arrivedWhileAway = ValueNotifier<int>(0);

  /// The newest drawn message [arrivedWhileAway] has counted up to.
  String? countedEventId;

  /// The newest message a screen reader has already been told about.
  ///
  /// Set without announcing on the first populated frame — the opening load is
  /// the whole visible history, and announcing it would read the conversation
  /// aloud from the top the moment it opens.
  String? announcedEventId;

  /// Keys for built bubbles, so a jump can scroll to one that is on screen.
  final Map<String, GlobalKey> messageKeys = {};

  /// Highlighted bubble, cleared shortly after the jump.
  String? highlightEventId;

  /// Whether the bar is this conversation's search rather than its name.
  bool searchOpen = false;

  final searchQuery = TextEditingController();

  final searchFocus = FocusNode(debugLabel: 'Sennit chat search');

  Timer? searchDebounce;

  /// The answer to the query in [searchQuery], newest first; null while
  /// nothing has been asked, which the bar draws differently from "no matches".
  List<String>? searchMatches;

  /// Which of [searchMatches] is on screen. 0 is the newest.
  int searchPosition = 0;

  bool searchBusy = false;

  /// Bumped per query, so an answer that arrives after the reader typed on
  /// does not overwrite the newer one.
  int searchGeneration = 0;

  /// Where the current match is highlighted — the match itself, or the root
  /// of the thread it was folded into — so the highlight can go with it.
  String? searchTarget;

  /// What is selected across the thread, on a machine that can select.
  ///
  /// Held rather than read on demand because `SelectableRegion` has no public
  /// way to ask; the callback is the API. Deliberately not `setState` — this
  /// changes on every pointer move during a drag, and rebuilding the whole
  /// conversation at that rate would be a dropped frame per message. Nothing
  /// on screen depends on it; only ⌘C reads it, and it reads it late.
  SelectedContent? threadSelection;

  bool get hasSelection =>
      (threadSelection?.plainText.trim().isNotEmpty ?? false);

  /// What the composer is answering or rewriting, or null for a plain message.
  ComposerContext? composerContext;

  /// The bubble under the pointer, for the message keys when no bubble has the
  /// focus. Not state: nothing is drawn from it.
  WeftMessage? hoveredMessage;

  /// The rows the list draws, newest first, as of the last build.
  ///
  /// Kept for [scrollToward], which runs between frames and has to know
  /// which way an unbuilt row lies from the ones on screen.
  List<WeftMessage> drawnMessages = const [];

  /// Keeps what is being read where it is while the next rows are drawn: a
  /// hole that is filled can lie further down than the reader is.
  void holdReader() => threadScroll.holdPlace([
    for (final message in drawnMessages) message.eventId,
  ]);

  void jumpToLatest() {
    if (!mounted) return;
    unawaited(scrollToLatest(threadScroll, duration: context.motion.normal));
  }

  void onScrolled() {
    if (!threadScroll.hasClients) return;
    final away = isAwayFromLatest(threadScroll.position);
    awayFromLatest.value = away;
    if (!away) arrivedWhileAway.value = 0;
  }

  /// Adds to [arrivedWhileAway] what is new at the bottom of [drawn] since
  /// the last frame, while the reader is away from it.
  ///
  /// Counted from what the list draws rather than from the timeline: a reply
  /// folded into a thread, or a message the user hid, never appears at the
  /// bottom, so a number promising it would send them down for nothing. The
  /// user's own messages — sent from another device — are not news to them.
  ///
  /// `drawn` is newest-first, matching the reversed list.
  void countArrivals(List<WeftMessage> drawn) {
    final newest = drawn.firstOrNull;
    if (newest == null) return;
    final previous = countedEventId;
    countedEventId = newest.eventId;
    if (previous == null || previous == newest.eventId) return;
    if (!awayFromLatest.value) return;
    final seen = drawn.indexWhere((m) => m.eventId == previous);
    // The old newest is gone — deleted and hidden, or the list was replaced.
    // Nothing says how much arrived, and a guess too high is worse than none.
    if (seen < 0) return;
    final fresh = drawn
        .take(seen)
        .where((m) => !m.isOwn && !m.isMembershipChange)
        .length;
    if (fresh > 0) arrivedWhileAway.value += fresh;
  }

  /// Scrolls a loaded [eventId] into view and highlights it — briefly, or for
  /// as long as it stays the [hold]ing search match. With [at], that part of
  /// the row is what comes into view.
  void showEvent(String eventId, {bool hold = false, GlobalKey? at}) {
    final timeline = threadIdentity;
    setState(() => highlightEventId = eventId);
    // Scrolls to the widget itself rather than to an index: index-anchored
    // scrolling is what made the list snap back whenever an image finished
    // loading and changed a row's height.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      for (var attempt = 0; attempt < 40 && mounted; attempt++) {
        if (!identical(timeline, threadIdentity)) return;
        final target =
            at?.currentContext ?? messageKeys[eventId]?.currentContext;
        if (target != null && target.mounted) {
          await Scrollable.ensureVisible(
            target,
            alignment: 0.4,
            duration: WeftMotion.normal,
          );
          return;
        }
        // Not built yet. The list builds only around what is on screen, so a
        // bubble a dozen screens away has no widget to scroll to until the
        // list is somewhere near it: move a screen toward it, or, with
        // nowhere left to move, let the list extend.
        if (scrollToward(eventId)) {
          await WidgetsBinding.instance.endOfFrame;
          continue;
        }
        await loadOlder();
        await Future<void>.delayed(WeftMotion.fast);
      }
    });
    if (hold) return;
    Future<void>.delayed(const Duration(seconds: 3), () {
      if (mounted && highlightEventId == eventId) {
        setState(() => highlightEventId = null);
      }
    });
  }

  /// Moves the list one screen toward [eventId], and says whether it moved.
  bool scrollToward(String eventId) {
    if (!threadScroll.hasClients) return false;
    final at = drawnMessages.indexWhere((m) => m.eventId == eventId);
    if (at < 0) return false;
    var newestBuilt = -1;
    for (final (i, message) in drawnMessages.indexed) {
      if (messageKeys[message.eventId]?.currentContext == null) continue;
      newestBuilt = i;
      break;
    }
    if (newestBuilt < 0) return false;
    // Reversed: further down the list is further back in time.
    final position = threadScroll.position;
    final step = position.viewportDimension * (at > newestBuilt ? 1 : -1);
    final to = (position.pixels + step).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (to == position.pixels) return false;
    position.jumpTo(to);
    return true;
  }

  /// Asks for a day and scrolls to the first message sent on it.
  ///
  /// A day nobody wrote on lands on the next one that has messages, and says
  /// so — a jump that quietly arrives somewhere else reads as a wrong one.
  Future<void> jumpToDate(DateTime shown) async {
    final l10n = context.l10n;
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: shown.isAfter(now) ? now : shown,
      firstDate: DateTime(2000),
      lastDate: now,
      helpText: l10n.chatJumpToDate,
    );
    final thread = threadIdentity;
    if (picked == null || thread == null || !mounted) return;
    if (!await loadBackTo(picked)) return;
    // [drawnMessages] is what the list shows — thread replies folded away —
    // and is only current once the backfilled rows have been through a build.
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || !identical(thread, threadIdentity)) return;
    final target = firstMessageOnOrAfter(drawnMessages, picked);
    if (target == null) return;
    if (!DateUtils.isSameDay(target.timestamp.toLocal(), picked)) {
      showMessage(
        l10n.chatJumpToDateNearest(
          DateFormat.yMMMd().format(target.timestamp.toLocal()),
        ),
      );
    }
    showEvent(target.eventId);
  }

  /// Announces a message that arrived while the conversation was open.
  ///
  /// A live region on the list itself would be wrong twice over: the list's
  /// label is the whole timeline, and backfilling older history changes it just
  /// as much as a new message does. What a reader needs is the one sentence
  /// that the sighted user got for free by watching a bubble appear, so this
  /// announces only when the *newest* message changed and it is not the user's
  /// own — a send the user just made is not news to them.
  ///
  /// [messages] is newest-first, matching the reversed list.
  void announceIncoming(
    List<WeftMessage> messages, {
    bool merged = false,
    Chat? chat,
  }) {
    final newest = messages.firstOrNull;
    if (newest == null) return;

    final previous = announcedEventId;
    announcedEventId = newest.eventId;
    if (previous == null || previous == newest.eventId || newest.isOwn) return;
    // Somebody joining is not a message from them.
    if (newest.isMembershipChange) return;

    final body = newest.kind == MessageKind.text && !newest.redacted
        ? messageDocument(newest).plainText
        : context.l10n.messageKind(newest.kind);
    announce(
      context,
      semanticsSentence([
        context.l10n.chatNewMessageFrom(newest.senderName),
        if (merged)
          context.l10n.chatOnNetwork(
            chat?.entryFor(newest.network, roomId: newest.roomId).label ??
                newest.network.label,
          ),
        body,
      ]),
    );
  }

  void openSearch() => setState(() => searchOpen = true);

  void closeSearch() {
    if (!searchOpen) return;
    searchDebounce?.cancel();
    searchGeneration++;
    setState(() {
      searchOpen = false;
      searchQuery.clear();
      searchMatches = null;
      searchPosition = 0;
      searchBusy = false;
      dropSearchHighlight();
    });
  }

  /// Takes down the highlight the last match left, inside a `setState`.
  void dropSearchHighlight() {
    if (searchTarget != null && highlightEventId == searchTarget) {
      highlightEventId = null;
    }
    searchTarget = null;
  }

  void onSearchChanged(String _) {
    searchDebounce?.cancel();
    // Debounced for the index's sake, which is SQLite on this isolate; the
    // loaded messages alone would keep up with every keystroke.
    searchDebounce = Timer(const Duration(milliseconds: 250), runSearch);
  }

  Future<void> runSearch() async {
    final query = searchQuery.text;
    final generation = ++searchGeneration;
    if (chatSearchTerms(query).isEmpty) {
      setState(() {
        searchMatches = null;
        searchBusy = false;
        dropSearchHighlight();
      });
      return;
    }
    setState(() => searchBusy = true);

    final matchSenders = searchesSenders;
    final indexed = await searchIndexed(query);
    if (!mounted || generation != searchGeneration) return;

    final matches = chatSearchMatches(
      query: query,
      indexed: indexed,
      loaded: loadedMessages,
      matchSenders: matchSenders,
    );
    setState(() {
      searchMatches = matches;
      searchPosition = 0;
      searchBusy = false;
      if (matches.isEmpty) dropSearchHighlight();
    });
    if (matches.isNotEmpty) await showSearchMatch();
  }

  void stepSearch(int delta) {
    final matches = searchMatches;
    if (matches == null) return;
    final next = searchPosition + delta;
    if (next < 0 || next >= matches.length) return;
    setState(() => searchPosition = next);
    unawaited(showSearchMatch());
  }

  /// Brings the current match into view, paging history back to it if the
  /// index found it further back than the timeline has loaded.
  Future<void> showSearchMatch() async {
    final matches = searchMatches;
    if (matches == null || matches.isEmpty) return;
    final eventId = matches[searchPosition];
    final generation = searchGeneration;
    if (!await loadUntil(eventId)) {
      if (mounted && generation == searchGeneration) {
        showMessage(context.l10n.chatSearchNotLoaded);
      }
      return;
    }
    if (!mounted || !searchOpen || generation != searchGeneration) return;
    final target = searchTargetFor(eventId);
    searchTarget = target;
    showEvent(target, hold: true);
  }

  void hoverOn(WeftMessage message, {required bool inside}) {
    if (inside) {
      hoveredMessage = message;
    } else if (hoveredMessage?.eventId == message.eventId) {
      hoveredMessage = null;
    }
  }

  /// Scrolls the thread a screen towards [older] messages or back down.
  void scrollPage({required bool older}) {
    if (!threadScroll.hasClients) return;
    final position = threadScroll.position;
    // The list is reversed: the past is up, and up is the larger offset.
    final page = position.viewportDimension - _threadInsets.vertical;
    final step = page * 0.85 * (older ? 1 : -1);
    unawaited(
      threadScroll.animateTo(
        (position.pixels + step).clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        ),
        duration: context.motion.normal,
        curve: Curves.easeOutCubic,
      ),
    );
  }

  /// The message list's own keys — R, E, Delete — for the bubble under the
  /// pointer. A focused bubble answers for itself first (see
  /// [MessageBubble.onEdit]); this is what is left when the focus is
  /// elsewhere in the list, which is where a click in the thread puts it.
  Widget messageKeyHandlers(Widget list) {
    if (previewing) return list;
    WeftMessage? hovered() =>
        hoveredMessage?.redacted ?? true ? null : hoveredMessage;
    return Shortcuts(
      shortcuts: messageKeyShortcuts,
      child: Actions(
        actions: messageKeyActions(
          reply: () {
            final message = hovered();
            if (message != null) {
              enterComposerContext(ComposerContext.reply(message));
            }
          },
          replyEnabled: () => hovered() != null,
          edit: () => editMessage(hovered()!),
          editEnabled: () {
            final message = hovered();
            return message != null && canEdit(message);
          },
          delete: () => unawaited(deleteMessage(hovered()!)),
          deleteEnabled: () {
            final message = hovered();
            return message != null && canDelete(message);
          },
        ),
        child: list,
      ),
    );
  }

  /// The plain-text projection, never the markup.
  ///
  /// Copying a formatted message has to put "meet at six" on the clipboard, not
  /// `<p>meet at <b>six</b></p>` — the same projection the search index and the
  /// notification bodies take.
  ///
  /// Its formatting is remembered beside it, so pasting it back into the
  /// composer brings the bold and the mentions back — see
  /// [rememberCopiedFormatting].
  Future<void> copyMessage(WeftMessage message) async {
    final copied = context.l10n.chatCopiedToClipboard;
    // As sent: pasted into the composer it may go to somebody.
    final document = sentDocument(message);
    final text = document.plainText;
    await Clipboard.setData(ClipboardData(text: text));
    rememberCopiedFormatting(text, composerMarkdown(document));
    showMessage(copied);
  }

  /// ⌘C, which is one key meaning two things.
  ///
  /// A selection wins wherever the focus happens to be: someone who has just
  /// dragged across three messages and pressed Copy means those three, not the
  /// one bubble the focus ring is on. With nothing selected it falls back to
  /// [copyMessage] — the same whole-message copy the actions sheet has always
  /// offered, and the only thing ⌘C can sensibly mean when [message] is the
  /// only thing the reader has pointed at.
  ///
  /// The selection's own text, not a re-projection of it: `SelectedContent`
  /// carries what the renderer laid out, so a mention pill copies as "Anna" —
  /// its `Text` holds the display name and never the mxid — and a code block
  /// copies with its indentation intact.
  ///
  /// [selected] is for a caller that read the selection earlier and has since
  /// done something that may have cleared it — see the message menu.
  Future<void> copySelectionOr(WeftMessage? message, {String? selected}) async {
    selected ??= threadSelection?.plainText.trim() ?? '';
    if (selected.isEmpty) {
      if (message != null) await copyMessage(message);
      return;
    }
    final copied = context.l10n.chatCopiedToClipboard;
    await Clipboard.setData(ClipboardData(text: selected));
    rememberCopiedFormatting(selected, null);
    showMessage(copied);
  }

  /// The message list, made selectable on a machine that has a pointer.
  ///
  /// A [SelectionArea] around the *list* rather than a `SelectableText` per
  /// bubble, because the thing desktop users actually do is drag across an
  /// exchange and copy both halves of it — a per-bubble selectable cannot span
  /// two messages, and would also break the moment a message held a link, a
  /// mention pill or a code block, none of which are plain text.
  ///
  /// The keyboard wrapper goes outside the area, not inside: `SelectableRegion`
  /// takes focus when a selection starts, so its node has to be *under* the
  /// [Shortcuts] for ⌘C to be seen at all. It is scoped to the list and not to
  /// the screen so the composer keeps the framework's own copy for its caret.
  ///
  /// The message keys go outside both, for the same reason.
  Widget selectableMessages(Widget list) {
    if (!context.hasPointer) return messageKeyHandlers(list);
    return messageKeyHandlers(
      Shortcuts(
        shortcuts: messageCopyShortcuts,
        child: Actions(
          actions: <Type, Action<Intent>>{
            // Disabled with nothing selected, so the key carries on to the
            // focused bubble's own handler — or, failing that, out of the chat
            // entirely — rather than being swallowed here.
            CopyMessageIntent: WeftGuardedAction<CopyMessageIntent>(
              onInvoke: () => unawaited(copySelectionOr(null)),
              enabled: () => hasSelection,
            ),
          },
          child: SelectionArea(
            onSelectionChanged: (content) => threadSelection = content,
            child: list,
          ),
        ),
      ),
    );
  }

  /// Whether what opens from here covers the whole window.
  bool get useRootNavigator => true;

  /// The message in a view where a *part* of it can be selected and copied —
  /// long-press on the bubble acts on the whole message, so partial copy
  /// lives here.
  Future<void> selectText(WeftMessage message) async {
    final text = messageDocument(message).plainText;
    await showDialog<void>(
      context: context,
      useRootNavigator: useRootNavigator,
      builder: (context) => AlertDialog(
        title: Text(context.l10n.messageActionSelectText),
        content: SingleChildScrollView(
          child: SelectableText(text, style: context.text.bodyMedium),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(context.l10n.commonDone),
          ),
        ],
      ),
    );
  }

  /// Opens a link a message carried.
  ///
  /// [label] is what the sender wrote as the anchor text, and the reason this
  /// is not a bare `launchUrl`. The parser guarantees the *scheme* is safe; it
  /// cannot guarantee the sender was honest, and an anchor reading
  /// `bank.example` that points at `bank.example.evil.test` is the oldest trick
  /// there is. Formatted bodies arrive from bridged networks and from anyone
  /// who can get an event into a room, so a label that names a different host
  /// asks first. A label that is not pretending to be a url — the ordinary case
  /// — opens straight away.
  Future<void> openLink(String url, String label) async {
    final l10n = context.l10n;
    final uri = Uri.tryParse(url);
    if (uri == null) return;

    // A number has more than one thing it could mean; the sheet asks which.
    if (uri.scheme.toLowerCase() == 'tel') {
      await showLinkActions(context, url: url, label: label, onOpen: () {});
      return;
    }

    if (linkLabelMisleads(label, uri) && !await confirmLink(url)) return;

    try {
      final launched = await launchUrl(
        uri,
        mode: LaunchMode.externalApplication,
      );
      if (!launched) showMessage(l10n.chatLinkNoHandler);
    } on Object catch (error) {
      // Deliberately Object: a platform with no handler registered throws out
      // of the method channel rather than answering false.
      debugPrint('weft: could not open $url: $error');
      showMessage(l10n.chatLinkNoHandler);
    }
  }

  Future<bool> confirmLink(String url) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.l10n.chatConfirmLinkTitle),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(context.l10n.chatConfirmLinkBody),
            const SizedBox(height: WeftSpace.sm),
            SelectableText(url, style: context.text.bodySmall),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(context.l10n.commonCancel),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(context.l10n.commonOpen),
          ),
        ],
      ),
    );
    return confirmed ?? false;
  }

  /// ⌘V with words on the clipboard.
  Future<void> pasteText() async {
    // A message copied in Sennit comes back with its formatting.
    if (await pasteCopiedFormatting(
      composer.value,
      (value) => composer.value = value,
    )) {
      return;
    }
    if (!mounted) return;
    // Resolved from the caret rather than from here: the actions that
    // implement a text paste are registered by `EditableText`, below this
    // widget, and only a context inside it can reach them.
    final caret = primaryFocus?.context;
    if (caret != null && caret.mounted) {
      Actions.maybeInvoke(
        caret,
        const PasteTextIntent(SelectionChangedCause.keyboard),
      );
    }
  }

  void insertIntoComposer(String text) {
    final value = composer.value;
    final selection = value.selection;
    final start = selection.isValid ? selection.start : value.text.length;
    final end = selection.isValid ? selection.end : value.text.length;
    composer.value = TextEditingValue(
      text: value.text.replaceRange(start, end, text),
      selection: TextSelection.collapsed(offset: start + text.length),
    );
  }

  /// [child] with Escape wired to leaving reply or edit mode, or else to
  /// closing the conversation's search — as Back on a phone is too.
  ///
  /// Here rather than in the app-wide map, and *disabled* rather than absent
  /// when there is no mode to leave. Escape belongs to whatever is on top: a
  /// dialog over a conversation with a reply half-typed has to close on the
  /// first press, and an action that reports itself disabled lets `Shortcuts`
  /// pass the key on to the `DismissIntent` that does it.
  ///
  /// Back closes a search before it closes the conversation. A reader who has
  /// stepped a month into the history and presses Back means "stop
  /// searching", and leaving the conversation instead loses their place in it.
  Widget escapeCancels({required Widget child}) {
    return PopScope(
      canPop: !searchOpen,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) closeSearch();
      },
      child: Shortcuts(
        shortcuts: {
          const SingleActivator(LogicalKeyboardKey.escape):
              const CancelComposerContextIntent(),
          ...conversationShortcuts(),
        },
        child: Actions(
          actions: <Type, Action<Intent>>{
            ScrollConversationIntent: CallbackAction<ScrollConversationIntent>(
              onInvoke: (intent) {
                scrollPage(older: intent.older);
                return null;
              },
            ),
            // The bubble the reader is on answers first; this is the hovered
            // one, or else the newest message — "react to the last thing
            // said", which is what the key is for most of the time.
            ReactToMessageIntent: WeftGuardedAction<ReactToMessageIntent>(
              onInvoke: () {
                final message = hoveredMessage ?? loadedMessages.firstOrNull;
                if (message != null) unawaited(pickReaction(message));
              },
              enabled: () =>
                  reactions &&
                  !previewing &&
                  (hoveredMessage != null || loadedMessages.isNotEmpty),
            ),
            CancelComposerContextIntent:
                WeftGuardedAction<CancelComposerContextIntent>(
                  onInvoke: () => composerContext != null
                      ? cancelComposerContext()
                      : closeSearch(),
                  // Disabled rather than absent: with nothing to cancel the
                  // key has to reach the `DismissIntent` above, or a dialog
                  // over a conversation would need two presses to close.
                  enabled: () => composerContext != null || searchOpen,
                ),
          },
          child: child,
        ),
      ),
    );
  }

  bool needsDayDivider(WeftMessage current, WeftMessage? older) {
    if (older == null) return true;
    return !DateUtils.isSameDay(current.timestamp, older.timestamp);
  }

  void showMessage(String message) {
    if (!mounted) return;
    showWeftMessage(context, message);
  }

  /// Whether [message] continues the run of bubbles that [older] ends.
  ///
  /// Same *person*, not merely the same side of the thread. Without the
  /// sender check a group ran two people's messages together whenever they
  /// landed within five minutes, and the second one lost its name — so a reply
  /// from someone else read as a second line from whoever spoke first, which
  /// is the one thing a group chat must never get wrong.
  bool groupsWith(WeftMessage message, WeftMessage? older) =>
      older != null &&
      older.senderId == message.senderId &&
      older.isOwn == message.isOwn &&
      older.network == message.network &&
      message.timestamp.difference(older.timestamp).inMinutes < 5;

  /// The conversation: a list built from the bottom, in the reading column,
  /// with the button back to the newest message over it, and [jumpUp] above
  /// that one.
  ///
  /// [indexOfKey] finds the row a message moved to, so that it keeps its
  /// row when one arrives below it. Every arrival moves every index by one,
  /// and matched by position each row on screen was handed its neighbour's
  /// message and rebuilt from scratch — pictures, link cards and all.
  Widget messageList({
    required int itemCount,
    required NullableIndexedWidgetBuilder itemBuilder,
    required int? Function(String eventId) indexOfKey,
    Widget? jumpUp,
  }) {
    threadScroll.rowOf = indexOfKey;
    return
    // A window is not a phone, and a bubble run to the full width of one is
    // unreadable: the eye has to travel back across a 27" display for every
    // line. Every desktop messenger caps this, and the cap is what stops a
    // wide window from looking like a stretched phone screen.
    ChatReadingColumn(
      enabled: context.isMac,
      // Part of the reading column, so on a wide window the button sits at
      // the edge of the messages rather than out at the edge of the glass.
      overlay: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ?jumpUp,
          JumpToLatestButton(
            visible: awayFromLatest,
            arrived: arrivedWhileAway,
            onPressed: jumpToLatest,
          ),
        ],
      ),
      child: selectableMessages(
        Builder(
          builder: (context) {
            final insets = _threadInsets = ChatInsets.of(context);
            return ListView.builder(
              controller: threadScroll,
              reverse: true,
              // Half a screen built past each edge — a screen of bubbles in all
              // beyond what is showing, which is what a fling reaches before
              // the next frame. More is rows nobody sees decoded and laid out on
              // every open; the default's flat 250px was less than one photo on
              // a tall window.
              // ignore: deprecated_member_use
              cacheExtent: MediaQuery.sizeOf(context).height / 2,
              padding: EdgeInsetsDirectional.fromSTEB(
                WeftSpace.lg,
                WeftSpace.md + insets.top,
                WeftSpace.lg,
                WeftSpace.md + insets.bottom,
              ),
              findChildIndexCallback: (key) =>
                  key is ValueKey<String> ? indexOfKey(key.value) : null,
              itemCount: itemCount,
              itemBuilder: itemBuilder,
            );
          },
        ),
      ),
    );
  }

  /// This conversation's search, in place of its bar.
  PreferredSizeWidget searchBar() => macSizedToolbar(
    context,
    ChatSearchBar(
      mac: context.isMac,
      controller: searchQuery,
      focusNode: searchFocus,
      matchSenders: searchesSenders,
      matches: searchMatches,
      position: searchPosition,
      searching: searchBusy,
      onChanged: onSearchChanged,
      onOlder: () => stepSearch(1),
      onNewer: () => stepSearch(-1),
      onClose: closeSearch,
    ),
  );

  @override
  void initState() {
    super.initState();
    threadScroll.addListener(onScrolled);
  }

  @override
  void dispose() {
    searchDebounce?.cancel();
    composerFocus.dispose();
    composer.dispose();
    threadScroll.dispose();
    awayFromLatest.dispose();
    arrivedWhileAway.dispose();
    searchQuery.dispose();
    searchFocus.dispose();
    super.dispose();
  }
}
