import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show DateFormat, Intl;
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/a11y.dart';
import '../../app/chat_mute.dart';
import '../../app/companion_providers.dart' show companionServiceProvider;
import '../../app/companion_row.dart';
import '../../app/draft_providers.dart';
import '../../app/inbox_shortcuts.dart';
import '../../app/labels.dart';
import '../../app/localisation.dart';
import '../../app/merge_actions.dart';
import '../../services/contacts/device_contacts.dart';
import '../../app/message_scheduler.dart';
import '../../app/outgoing_waiting_entry.dart';
import '../../services/todo/todo_groups.dart';
import '../../app/providers.dart';
import '../../app/session_providers.dart';
import '../../app/shortcuts.dart';
import '../../app/chat_pins.dart';
import '../../app/snooze.dart';
import '../../app/tip_providers.dart';
import '../../app/todo_providers.dart' show todoListProvider;
import '../bridges/network_connection.dart';
import '../chat/chat_preview.dart';
import '../chat/chat_view.dart';
import '../companion/companion_chat_screen.dart'
    show CompanionEntry, CompanionRow;
import '../contact/block_flow.dart';
import '../status/status_bar.dart';
import 'chat_rows_sliver.dart';
import 'inbox_notes.dart';
import 'empty_chat_list.dart';
import 'home_tabs.dart';
import 'inbox_layout.dart';
import 'inbox_menu_badges.dart';
import 'inbox_shortcut_bar.dart';
import 'inbox_split.dart';
import 'pinned_chats_sliver.dart';
import 'label_sheet.dart';
import 'mac_shell.dart';
import 'mute_sheet.dart';
import 'new_chat_sheet.dart';
import 'requests_screen.dart';
import 'snooze_sheet.dart';
import 'unread_threads_screen.dart';
import '../search/search_screen.dart';
import '../settings/labels_screen.dart' show openLabelSchedule;
import '../settings/sennit_web_screen.dart'
    show SennitWebIndicator, sennitWebIndicatorShownProvider;

part 'inbox_filter_tabs.dart';
part 'inbox_header.dart';

/// The conversation's verbs, at the cursor.
///
/// Public because both shells raise the same menu: right-clicking a row means
/// the same thing whichever layout drew it, and a second copy of these seven
/// actions would drift from this one.
Future<void> showChatContextMenu(
  BuildContext context,
  WidgetRef ref,
  Chat chat,
  Offset position,
) async {
  final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;
  final repository = ref.read(chatRepositoryProvider);
  // The menu's words, in the reader's language: these seven were English
  // literals, in an app that is otherwise translated into six.
  final l10n = context.l10n;
  final muted = isChatMuted(ref, chat);
  final snoozed = ref.read(snoozeViewProvider).isSnoozed(chat.id);
  final canPin = repository.canPin(chat.id);
  final mergeSide = mergeSideOf(repository, chat);
  // Up and down among the pins as the inbox shows them; the keyboard's and
  // the mouse's way to do what a drag does.
  final shownPins = chat.pinned
      ? [
          for (final c in ref.read(visibleChatsProvider))
            if (c.pinned) c.id,
        ]
      : const <String>[];
  final pinIndex = shownPins.indexOf(chat.id);

  PopupMenuItem<String> item(
    String value,
    IconData icon,
    String label, {
    Color? color,
  }) => PopupMenuItem(
    value: value,
    height: MacMetrics.menuItemHeight,
    child: Row(
      children: [
        Icon(icon, size: 16, color: color),
        const SizedBox(width: WeftSpace.sm),
        Flexible(
          child: Text(
            label,
            style: color == null ? null : TextStyle(color: color),
          ),
        ),
      ],
    ),
  );

  final choice = await showMenu<String>(
    context: context,
    position: RelativeRect.fromRect(
      position & Size.zero,
      Offset.zero & overlay.size,
    ),
    items: [
      // First, because it is the one verb here that changes nothing — and the
      // reason it exists is that every other way of looking at a conversation
      // marks it read.
      item('peek', Icons.visibility_outlined, l10n.inboxMenuPeek),
      if (chat.unreadCount > 0)
        item('read', Icons.mark_email_read_outlined, l10n.inboxMarkRead)
      else
        item('unread', Icons.mark_email_unread_outlined, l10n.inboxMarkUnread),
      if (muted)
        item('unmute', Icons.notifications_active_outlined, l10n.commonUnmute)
      else
        // "Mute…": the ellipsis says a choice of how long follows.
        item('mute', Icons.notifications_off_outlined, l10n.inboxMenuMuteFor),
      if (snoozed)
        item('unsnooze', Icons.alarm_off_rounded, l10n.snoozeUnsnooze)
      else
        // "Snooze…": a choice of until when follows.
        item('snooze', Icons.snooze_rounded, l10n.snoozeMenuItem),
      if (chat.pinned)
        item('unpin', Icons.push_pin_outlined, l10n.inboxMenuUnpin)
      else if (canPin)
        item('pin', Icons.push_pin_rounded, l10n.inboxMenuPin),
      if (pinIndex > 0)
        item('pinUp', Icons.arrow_upward_rounded, l10n.inboxMenuMoveUp),
      if (pinIndex >= 0 && pinIndex < shownPins.length - 1)
        item('pinDown', Icons.arrow_downward_rounded, l10n.inboxMenuMoveDown),
      if (chat.archived)
        item('unarchive', Icons.unarchive_outlined, l10n.inboxUnarchive)
      else
        item('archive', Icons.archive_outlined, l10n.inboxArchive),
      item('label', Icons.label_outline_rounded, l10n.inboxMenuLabels),
      if (mergeSide != null)
        item('merge', Icons.merge_rounded, l10n.chatMergeWith),
      item(
        'select',
        Icons.check_circle_outline_rounded,
        l10n.inboxMenuSelectChat,
      ),
      if (chatCanBeBlocked(chat) && ref.read(personBlockerProvider) != null)
        item(
          'block',
          Icons.block_rounded,
          l10n.blockAction,
          color: Theme.of(context).colorScheme.error,
        ),
      item(
        'delete',
        Icons.delete_outline_rounded,
        l10n.commonDelete,
        color: Theme.of(context).colorScheme.error,
      ),
    ],
  );
  if (choice == null || !context.mounted) return;

  switch (choice) {
    case 'peek':
      await showChatPreview(context, chat.id);
    case 'read':
      await repository.markRead(chat.id);
    case 'unread':
      ref.read(tipSignsProvider)?.markedUnread(chat.id);
      await repository.markUnread(chat.id);
    case 'mute':
      await chooseAndMute(context, ref, [chat.id]);
    case 'unmute':
      await unmuteChatEverywhere(ref, chat.id, onServer: chat.muted);
    case 'snooze':
      await chooseAndSnooze(context, ref, [chat.id]);
    case 'unsnooze':
      unsnoozeChatsFrom(ref, [chat.id]);
    case 'pin':
      await ref.setChatPinned(chat.id, pinned: true);
    case 'unpin':
      await ref.setChatPinned(chat.id, pinned: false);
    case 'pinUp':
      await ref.movePin(chat.id, ref.read(visibleChatsProvider), by: -1);
    case 'pinDown':
      await ref.movePin(chat.id, ref.read(visibleChatsProvider), by: 1);
    case 'archive':
      ref.read(tipSignsProvider)?.archived(chat.id);
      await repository.setArchived(chat.id, archived: true);
    case 'unarchive':
      await repository.setArchived(chat.id, archived: false);
    case 'label':
      await showLabelSheet(context, ref, {chat.id});
    case 'merge':
      await ref.read(mergeStarterProvider)(context, anchor: mergeSide);
    case 'select':
      ref.read(chatSelectionProvider.notifier).toggle(chat.id);
    case 'block':
      if (await confirmAndBlock(context, ref, chat.id) &&
          ref.read(selectedChatProvider) == chat.id) {
        ref.read(selectedChatProvider.notifier).select(null);
      }
    case 'delete':
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: Text(dialog.l10n.inboxDeleteChatTitle(chat.title)),
          content: Text(dialog.l10n.inboxDeleteChatBody),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialog).pop(false),
              child: Text(dialog.l10n.commonCancel),
            ),
            TextButton(
              onPressed: () => Navigator.of(dialog).pop(true),
              style: TextButton.styleFrom(
                foregroundColor: Theme.of(dialog).colorScheme.error,
              ),
              child: Text(dialog.l10n.commonDelete),
            ),
          ],
        ),
      );
      if (confirmed == true) await repository.deleteChat(chat.id);
  }
}

/// Today shows a clock; this week a weekday; older a date. Matches how people
/// actually reason about when a message arrived.
///
/// [now] is required rather than defaulted, and that is the whole fix: it used
/// to be a constant instant in the body of this function — the one the demo
/// fixtures are dated against, put there so goldens would settle. Every real
/// message is newer than that instant, so every real conversation came out as
/// "Now". A default here would be a place for the same mistake to be made
/// again quietly; a required argument makes each caller say which clock it
/// means.
String? formatInboxTime(
  DateTime? ts, {
  required DateTime now,
  required String justNow,
}) {
  if (ts == null) return null;
  if (now.difference(ts).inMinutes < 1) return justNow;
  return formatLastSeen(ts, now: now);
}

/// [formatInboxTime] without its "Now": the clock, weekday or date that goes
/// after "last seen", where a minute ago is still a time of day.
String formatLastSeen(DateTime ts, {required DateTime now}) {
  final delta = now.difference(ts);
  final formats = _InboxTimeFormats.current();
  if (delta.inHours < 24) return formats.clock.format(ts);
  if (delta.inDays < 7) return formats.weekday.format(ts);
  return formats.date.format(ts);
}

/// The three formatters [formatInboxTime] chooses between, built once per
/// locale and clock rather than once per row per frame.
///
/// A `DateFormat` parses its pattern and looks up its locale's symbols when
/// it is constructed, and the label is asked for by every visible row on
/// every rebuild. Keyed on `Intl`'s current locale and the 12/24-hour setting,
/// the two a new formatter would have read, so changing either reformats.
class _InboxTimeFormats {
  _InboxTimeFormats._(this.locale, this.use24Hour)
    : clock = clockFormat(),
      weekday = DateFormat.E(),
      date = DateFormat.yMd();

  final String locale;
  final bool use24Hour;
  final DateFormat clock;
  final DateFormat weekday;
  final DateFormat date;

  static _InboxTimeFormats? _cached;

  static _InboxTimeFormats current() {
    final locale = Intl.getCurrentLocale();
    final cached = _cached;
    if (cached != null &&
        cached.locale == locale &&
        cached.use24Hour == uses24HourClock) {
      return cached;
    }
    return _cached = _InboxTimeFormats._(locale, uses24HourClock);
  }
}

/// Remembers the widget built for each conversation's row.
///
/// Flutter skips a subtree whose widget is the *same object* it already has,
/// and only then. A list rebuilt because one conversation moved hands every
/// visible row a new widget — equal in every field, but new — and so rebuilds
/// all of them: a dozen rows of a hundred widgets each, for one changed badge.
/// Handing back the widget from last time, when nothing it was built from has
/// changed, is what makes the list's rebuild cost the rows that differ.
///
/// [inputs] is everything the row is built from besides the chat — a record,
/// so it compares by value. Anything the builder closes over must be in it or
/// be stable for the life of the list, and must not be the row's own
/// `BuildContext`: the widget is reused after that element is gone. Its
/// position is deliberately not an input — see [indexOf].
class ChatRowMemo {
  final Map<String, (Chat, Object, Widget)> _rows = {};

  /// Where the row keyed [key] is in [chats] now, for a list's
  /// `findChildIndexCallback`. Rows are keyed `ValueKey(chat.id)`.
  int? indexOf(Key key, List<Chat> chats, {int offset = 0}) {
    if (key is! ValueKey<String>) return null;
    if (!identical(chats, _indexedChats)) {
      _indexedChats = chats;
      _indexById = {for (var i = 0; i < chats.length; i++) chats[i].id: i};
    }
    final index = _indexById[key.value];
    return index == null ? null : index + offset;
  }

  List<Chat>? _indexedChats;
  Map<String, int> _indexById = const {};

  Widget row(Chat chat, Object inputs, Widget Function() build) {
    final cached = _rows[chat.id];
    if (cached != null &&
        cached.$2 == inputs &&
        cached.$1.sameContentAs(chat)) {
      return cached.$3;
    }
    // Bounded by forgetting everything now and then rather than by tracking
    // use: a row that is asked for again is rebuilt once, which is what
    // happened on every build before there was a memo at all.
    if (_rows.length > 400) _rows.clear();
    final built = build();
    _rows[chat.id] = (chat, inputs, built);
    return built;
  }
}

/// An inbox row that keeps *itself* current.
///
/// Three things on a row change without the conversation changing: whether
/// someone in it is typing, whether its person is online, and what "12:04"
/// has become now that a minute has passed. None of them is in the [Chat], so
/// the list used to pick them up the only way it could — by rebuilding every
/// visible row after every sync. This asks the same three questions on the
/// same heartbeat, one row at a time, and rebuilds the row whose answer moved.
class LiveChatTile extends ConsumerWidget {
  const LiveChatTile({
    super.key,
    required this.chat,
    required this.onTap,
    this.selected = false,
    this.onLongPress,
    this.avatarHeaders,
    this.leading,
    this.checked,
  });

  final Chat chat;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final bool selected;
  final Map<String, String>? avatarHeaders;
  final Widget? leading;
  final bool? checked;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Rewrites the row's times when the device's 12/24-hour setting changes.
    MediaQuery.alwaysUse24HourFormatOf(context);
    final justNow = context.l10n.inboxTimeNow;
    final now = ref.watch(clockProvider);
    // Selected *off* the chat list so it is re-asked whenever the repository
    // has synced; the list itself is not what is being read.
    final (typing, online, timeLabel) = ref.watch(
      chatsProvider.select((_) {
        final repository = ref.read(chatRepositoryProvider);
        return (
          repository.typingIn(chat.id).isNotEmpty,
          repository.presenceFor(chat.id)?.online ?? false,
          formatInboxTime(chat.lastActivityAt, now: now(), justNow: justNow),
        );
      }),
    );
    final draft = ref.watch(draftsProvider.select((d) => d[chat.id]));
    // Marked muted for a mute the server does not know about too — "Mute for
    // 1 hour" from a notification — and unmarked again when its hour is up.
    final policyMuted = ref.watch(policyMutedProvider(chat.id));
    // A timed mute names its end to the glyph's tooltip and the screen reader
    // ("Muted until 15:30"), as the open chat's bar does. A push-rule mute
    // outlasts any timed one laid over it, so that stays plain "muted".
    final until = chat.muted ? null : ref.watch(timedMuteEndProvider(chat.id));
    // Snoozed — seen only in the snoozed view — or just back from it.
    final (snoozedUntil, returned) = ref.watch(
      snoozeViewProvider.select(
        (v) => (v.active[chat.id], v.returned.containsKey(chat.id)),
      ),
    );
    final l10n = context.l10n;
    return ChatTile(
      chat: policyMuted && !chat.muted ? chat.copyWith(muted: true) : chat,
      // A snooze's mute is the snooze itself, which the row already says.
      mutedLabel: until == null ? null : mutedUntilLabel(l10n, until),
      snoozeLabel: snoozedUntil != null
          ? snoozedUntilLabel(l10n, snoozedUntil)
          : returned
          ? l10n.snoozeReturned
          : null,
      snoozeReturned: snoozedUntil == null && returned,
      avatarHeaders: avatarHeaders,
      typing: typing,
      draft: draft,
      online: online,
      selected: selected,
      checked: checked,
      leading: leading,
      onLongPress: onLongPress,
      timeLabel: timeLabel,
      onTap: onTap,
    );
  }
}

/// The app's home: network rail, inbox, and — when there's room — the open
/// conversation beside it.
class InboxShell extends ConsumerWidget {
  const InboxShell({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Two shells, not one shell with thirty conditions in it. The desktop
    // layout shares this app's providers, its repository and its components,
    // and none of its chrome — a rail is not a narrow sidebar and a header
    // that scrolls away is not a toolbar, so expressing one as the other would
    // be a worse description of both.
    if (context.isMac) return const MacInboxShell();

    // Not used here — *held* here: the scheduler's timer only runs while
    // something watches it, and the shell is alive as long as the app is.
    ref.watch(messageSchedulerProvider);
    // Same shape: keeps address-book names applied while the app shows chats.
    ref.watch(contactNamesSyncProvider);
    final selectedChatId = ref.watch(selectedChatProvider);

    final wide = MediaQuery.sizeOf(context).width >= kTwoPaneBreakpoint;
    final layout = ref.watch(inboxLayoutProvider);

    // Ordered rather than reading order, which is what the default policy
    // gives: reading order is derived from where things are on screen, so it
    // flips with the text direction and would put the detail pane before the
    // inbox under Arabic. Rail, then list, then detail is the order the panes
    // *mean*, in any direction — and each pane is its own group, so Tab walks
    // one to the end before entering the next instead of zig-zagging between
    // them.
    final shell = Scaffold(
      // On a phone the whole window is the inbox and the FAB floats over it;
      // in two-pane layouts it would land on the chat pane's composer, so
      // there it lives inside the inbox pane instead (see below).
      // A floating bar has the button in it.
      floatingActionButton: wide || layout.tabs
          ? null
          : Consumer(
              builder: (context, ref, _) => FloatingActionButton(
                tooltip: context.l10n.inboxNewChatTooltip,
                onPressed: () => showNewChatSheet(context, ref),
                child: const Icon(Icons.edit_rounded),
              ),
            ),
      body: FocusTraversalGroup(
        policy: OrderedTraversalPolicy(),
        child: Row(
          children: [
            if (layout.rail)
              FocusTraversalOrder(
                order: const NumericFocusOrder(1),
                child: FocusTraversalGroup(
                  // The rail watches for itself. Its badges move with every
                  // message that arrives anywhere, and read from this build
                  // they took the whole shell — on a two-pane window, the open
                  // conversation included — round with them.
                  child: Consumer(
                    builder: (context, ref, _) => NetworkRail(
                      networks: ref.watch(availableNetworksProvider),
                      selected: ref.watch(networkFilterProvider),
                      unreadByNetwork: ref.watch(unreadByNetworkProvider),
                      unreadElsewhere: ref.watch(companionUnreadProvider),
                      imageHeaders: ref.watch(mediaHeadersProvider),
                      onToggle: (n) =>
                          ref.read(networkFilterProvider.notifier).toggle(n),
                      onShowAll: () =>
                          ref.read(networkFilterProvider.notifier).clear(),
                    ),
                  ),
                ),
              ),
            Expanded(
              // Stays the same with and without a rail before it.
              key: const ValueKey('panes'),
              child: wide
                  ? InboxSplit(
                      list: FocusTraversalOrder(
                        order: const NumericFocusOrder(2),
                        child: FocusTraversalGroup(
                          child: Stack(
                            children: [
                              const _InboxPane(),
                              if (!layout.tabs)
                                PositionedDirectional(
                                  end: WeftSpace.lg,
                                  bottom: WeftSpace.lg,
                                  child: Consumer(
                                    builder: (context, ref, _) =>
                                        FloatingActionButton(
                                          tooltip:
                                              context.l10n.inboxNewChatTooltip,
                                          onPressed: () =>
                                              showNewChatSheet(context, ref),
                                          child: const Icon(Icons.edit_rounded),
                                        ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                      detail: FocusTraversalOrder(
                        order: const NumericFocusOrder(3),
                        child: FocusTraversalGroup(
                          child: selectedChatId == null
                              ? const _EmptyDetail()
                              : _detail(ref, selectedChatId),
                        ),
                      ),
                    )
                  : FocusTraversalOrder(
                      order: const NumericFocusOrder(2),
                      child: FocusTraversalGroup(child: const _InboxPane()),
                    ),
            ),
          ],
        ),
      ),
    );
    // Whatever the layout, so that a change of design keeps the list and an
    // open conversation where they are.
    return HomeTabs(chats: shell);
  }
}

/// The detail pane's conversation — at the message a link asked for, when
/// one did. Keyed by that message, so a second tap on a reaction notification
/// for the chat already open still lands on its message.
Widget _detail(WidgetRef ref, String chatId) {
  final jump = ref.watch(chatJumpProvider);
  final eventId = jump?.chatId == chatId ? jump?.eventId : null;
  return ChatView(
    key: eventId == null ? null : ValueKey('$chatId@$eventId'),
    chatId: chatId,
    initialEventId: eventId,
  );
}

class _InboxPane extends ConsumerStatefulWidget {
  const _InboxPane();

  @override
  ConsumerState<_InboxPane> createState() => _InboxPaneState();
}

class _InboxPaneState extends ConsumerState<_InboxPane> {
  final _rows = ChatRowMemo();
  final _header = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final chats = ref.watch(visibleChatsProvider);
    final filter = ref.watch(networkFilterProvider);
    // As the inbox has it now: a chat merged while it is open keeps its row
    // marked.
    final selectedChatId = switch (ref.watch(selectedChatProvider)) {
      final id? => ref.read(chatRepositoryProvider).chatForRoom(id)?.id ?? id,
      null => null,
    };
    final mediaHeaders = ref.watch(mediaHeadersProvider);
    final wide = MediaQuery.sizeOf(context).width >= kTwoPaneBreakpoint;

    final selection = ref.watch(chatSelectionProvider);
    final selecting = ref.read(chatSelectionProvider.notifier).isActive;
    final layout = ref.watch(inboxLayoutProvider);

    // The rail handles its own insets and should keep painting behind the
    // status bar; only the inbox column must start below it — and the edge the
    // rail is on is the window's *starting* edge, which is the physical right
    // one in an RTL window. `SafeArea` takes physical edges only, so this is
    // one of the two places in the app where the direction is read rather than
    // expressed.
    final rtl = Directionality.of(context) == TextDirection.rtl;

    void open(Chat chat) {
      ref.read(selectedChatProvider.notifier).select(chat.id);
      ref.read(chatRepositoryProvider).markRead(chat.id);
      if (!wide) unawaited(pushChat(Navigator.of(context), chat.id));
    }

    // The row for `chats[i]`.
    Widget rowAt(int i, {bool holdToPeek = true}) {
      final chat = chats[i];
      final picked = selection.contains(chat.id);
      final selected = picked || (wide && chat.id == selectedChatId);
      return _rows.row(
        chat,
        (picked, selected, selecting, wide, mediaHeaders, holdToPeek),
        () => _StaggeredIn(
          key: ValueKey(chat.id),
          index: i,
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            // Silent to a screen reader, for the reason
            // `mac_shell.dart` gives: a right-click-only
            // detector exports an unnamed tappable node the
            // size of the row, over the named one.
            excludeFromSemantics: true,
            onSecondaryTapUp: context.hasPointer
                ? (details) => unawaited(
                    showChatContextMenu(
                      context,
                      ref,
                      chat,
                      details.globalPosition,
                    ),
                  )
                : null,
            child: LiveChatTile(
              chat: chat,
              avatarHeaders: mediaHeaders,
              selected: selected,
              // The tick's state has to reach the row's merged
              // node: the `Checkbox` below is inside it and
              // therefore silent, which is an improvement on
              // announcing "checkbox" with no conversation name.
              checked: selecting ? picked : null,
              leading: selecting
                  ? Checkbox(
                      value: picked,
                      onChanged: (_) => ref
                          .read(chatSelectionProvider.notifier)
                          .toggle(chat.id),
                    )
                  : null,
              // Hold to look, not to select. Reading a chat
              // marks it read, and holding was the only
              // gesture free to answer "who was that?"
              // without spending the unread marker; picking
              // several conversations is a rarer thing and now
              // has a button of its own in the inbox menu.
              onLongPress: selecting
                  ? () =>
                        ref.read(chatSelectionProvider.notifier).toggle(chat.id)
                  : holdToPeek
                  ? () => unawaited(showChatPreview(context, chat.id))
                  // A pinned row's hold belongs to its drag, which previews
                  // on a hold that does not move; see `PinnedChatsSliver`.
                  : null,
              onTap: () {
                // While selecting, a tap toggles rather than opens
                // — otherwise the mode is a trap you fall out of.
                if (selecting) {
                  ref.read(chatSelectionProvider.notifier).toggle(chat.id);
                  return;
                }
                open(chat);
              },
            ),
          ),
        ),
      );
    }

    final pinCount = selecting ? 0 : reorderablePinCount(chats);
    final slot = ref.watch(companionSlotProvider);

    final pane = SafeArea(
      left: rtl,
      right: !rtl,
      bottom: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // The action bar replaces the header rather than stacking under it,
          // so the row of destructive actions is never off screen.
          if (selecting)
            InboxSelectionBar(
              selected: selection,
              visible: chats,
              fades: layout.tabs,
            ),
          Expanded(
            // One scroll surface for everything above the chats too: the
            // header card, the stories and the filter rows ride away with the
            // list (they were a fixed third of a phone's height), while search
            // floats back in with the first downward gesture.
            child: _InboxEntrance(
              child: _FloatingSearch(
                header: selecting ? null : _header,
                child: CustomScrollView(
                  slivers: layout.slivers(
                    context,
                    selecting
                        ? null
                        : InboxParts(
                            header: _InboxHeader(
                              key: _header,
                              activeFilter: filter,
                            ),
                            status: const StatusBar(),
                            statusAfter: (before, {except = const {}}) =>
                                StatusBar(before: before, except: except),
                            statusMenu: (chat, entry) => unawaited(
                              showStatusMenu(
                                context,
                                ref,
                                entry,
                                onPeek: () => unawaited(
                                  showChatPreview(context, chat.id),
                                ),
                              ),
                            ),
                            filters: _FilterRows(
                              activeFilter: filter,
                              arrange: layout.filters,
                            ),
                            networks: const InboxNetworkChips(),
                            archiveNote: InboxNotes(
                              onSignIn: (loss) =>
                                  unawaited(reconnectLost(context, ref, loss)),
                              openerOf: (network) =>
                                  networkAppOpener(context, network),
                            ),
                            requests: const RequestsEntry(),
                            threads: const UnreadThreadsEntry(),
                            companion: const Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                OutgoingWaitingEntry(),
                                _StaggeredIn(
                                  index: 0,
                                  child: CompanionEntry(time: formatInboxTime),
                                ),
                              ],
                            ),
                            chats: chats,
                            open: open,
                            peek: (chat) =>
                                unawaited(showChatPreview(context, chat.id)),
                          ),
                    [
                      if (chats.isEmpty)
                        SliverFillRemaining(
                          hasScrollBody: false,
                          child: Padding(
                            padding: EdgeInsets.only(
                              bottom: layout.tabs
                                  ? WeftNavBar.extent +
                                        MediaQuery.paddingOf(context).bottom
                                  : 0,
                            ),
                            child: EmptyChatList(
                              filtered: _EmptyInbox(rail: layout.rail),
                            ),
                          ),
                        )
                      else ...[
                        if (pinCount > 0)
                          PinnedChatsSliver(
                            chats: chats,
                            count: pinCount,
                            indexOf: (key) => _rows.indexOf(key, chats),
                            rowBuilder: (i) => rowAt(i, holdToPeek: false),
                            onHold: (id) =>
                                unawaited(showChatPreview(context, id)),
                          ),
                        SliverPadding(
                          // Both layouts, because both float a compose button over
                          // this list: one pane hands it to `Scaffold` above, two
                          // panes position it into the pane's own `Stack` at the same
                          // 16pt inset. The second is easy to miss precisely because
                          // it is not in the `floatingActionButton` slot — and it
                          // covers the last conversation just as completely.
                          padding: EdgeInsetsDirectional.only(
                            bottom: layout.tabs
                                ? WeftNavBar.extent +
                                      MediaQuery.paddingOf(context).bottom
                                : WeftSpace.fabClearance,
                          ),
                          sliver: ChatRowsSliver(
                            count: chats.length,
                            first: pinCount,
                            indexOf: (key) => _rows.indexOf(key, chats),
                            rowBuilder: rowAt,
                            slot: slot,
                            extra: _StaggeredIn(
                              key: const ValueKey('companion-row'),
                              index: slot ?? 0,
                              child: const CompanionRow(time: formatInboxTime),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
    // The same tree with and without the bar, so that the list stays where it
    // was scrolled to when it comes and goes.
    return Stack(
      fit: StackFit.expand,
      children: [
        pane,
        if (layout.tabs && !selecting)
          const Align(alignment: Alignment.bottomCenter, child: HomeNavBar()),
      ],
    );
  }
}

/// Bulk actions for the selected chats.
class InboxSelectionBar extends ConsumerWidget {
  const InboxSelectionBar({
    super.key,
    required this.selected,
    required this.visible,
    this.fades = false,
  });

  final Set<String> selected;
  final List<Chat> visible;

  /// Whether actions past the edge fade out there. Cut off, the first of them
  /// reads as a part of the count.
  final bool fades;

  Future<void> _apply(
    WidgetRef ref,
    Future<void> Function(String chatId) action,
  ) async {
    for (final id in selected) {
      await action(id);
    }
    ref.read(chatSelectionProvider.notifier).clear();
  }

  /// Shows what the two selected chats would become, or says why they cannot
  /// be one.
  Future<void> _mergeBoth(BuildContext context, WidgetRef ref) async {
    final repository = ref.read(chatRepositoryProvider);
    final chosen = [
      for (final chat in ref.read(chatsProvider).value ?? const <Chat>[])
        if (selected.contains(chat.id)) chat,
    ];
    if (chosen.length != 2) return;
    final sides = [for (final chat in chosen) mergeSideOf(repository, chat)];
    if (sides case [final a?, final b?] when obstacleBetween(a, b) == null) {
      final selection = ref.read(chatSelectionProvider.notifier);
      if (await ref.read(mergeStarterProvider)(context, anchor: a, other: b)) {
        selection.clear();
      }
      return;
    }
    final obstacle =
        chosen.map((c) => obstacleOf(repository, c)).nonNulls.firstOrNull ??
        (sides.contains(null)
            ? MergeObstacle.notAPerson
            : MergeObstacle.alreadyMerged);
    showWeftMessage(context, mergeObstacleLabel(context.l10n, obstacle));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final repository = ref.read(chatRepositoryProvider);
    final archived = ref.watch(showArchivedProvider);
    final allSelected = selected.length == visible.length;

    return Material(
      color: context.palette.selection,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: WeftSpace.sm,
          vertical: WeftSpace.xs,
        ),
        child: Row(
          children: [
            IconButton(
              tooltip: l10n.commonCancel,
              icon: const Icon(Icons.close_rounded),
              onPressed: () => ref.read(chatSelectionProvider.notifier).clear(),
            ),
            Text(
              l10n.inboxSelectedCount(selected.length),
              maxLines: 1,
              softWrap: false,
              semanticsLabel: l10n.inboxSelectedSemantics(selected.length),
              style: context.text.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            // Beside the count rather than among the others: it is there for
            // two chats only, and on a phone the row's start is scrolled away.
            if (selected.length == 2)
              IconButton(
                tooltip: l10n.mergeTwoChats,
                icon: const Icon(Icons.merge_rounded),
                onPressed: () => _mergeBoth(context, ref),
              )
            else
              const SizedBox(width: WeftSpace.sm),
            // Seven actions no longer fit a phone across; the row scrolls
            // from its end so the count stays put and Delete — the one worth
            // being careful with — is where the thumb starts.
            Expanded(
              child: _StripFade(
                enabled: fades,
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  reverse: true,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: allSelected
                            ? l10n.inboxSelectNone
                            : l10n.inboxSelectAll,
                        icon: Icon(
                          allSelected
                              ? Icons.deselect_rounded
                              : Icons.select_all_rounded,
                        ),
                        onPressed: () {
                          final notifier = ref.read(
                            chatSelectionProvider.notifier,
                          );
                          if (allSelected) {
                            notifier.clear();
                          } else {
                            notifier.selectAll(visible.map((c) => c.id));
                          }
                        },
                      ),
                      IconButton(
                        tooltip: l10n.inboxMarkRead,
                        icon: const Icon(Icons.mark_email_read_outlined),
                        onPressed: () => _apply(ref, repository.markRead),
                      ),
                      IconButton(
                        tooltip: l10n.inboxMarkUnread,
                        icon: const Icon(Icons.mark_email_unread_outlined),
                        onPressed: () => _apply(ref, (id) {
                          ref.read(tipSignsProvider)?.markedUnread(id);
                          return repository.markUnread(id);
                        }),
                      ),
                      // One toggle, read off the selection: with every
                      // selected chat already muted the same button unmutes —
                      // there used to be no way back at all from here.
                      Builder(
                        builder: (context) {
                          final chosen = visible
                              .where((c) => selected.contains(c.id))
                              .toList();
                          final allMuted =
                              chosen.isNotEmpty &&
                              chosen.every((c) => isChatMuted(ref, c));
                          return IconButton(
                            tooltip: allMuted
                                ? l10n.commonUnmute
                                : l10n.commonMute,
                            icon: Icon(
                              allMuted
                                  ? Icons.notifications_active_outlined
                                  : Icons.notifications_off_outlined,
                            ),
                            onPressed: () async {
                              if (!allMuted) {
                                // Asks how long first; dismissing the sheet
                                // keeps the selection as it was.
                                if (await chooseAndMute(
                                  context,
                                  ref,
                                  selected,
                                )) {
                                  ref
                                      .read(chatSelectionProvider.notifier)
                                      .clear();
                                }
                                return;
                              }
                              await _apply(ref, (id) {
                                final onServer = chosen.any(
                                  (c) => c.id == id && c.muted,
                                );
                                return unmuteChatEverywhere(
                                  ref,
                                  id,
                                  onServer: onServer,
                                );
                              });
                            },
                          );
                        },
                      ),
                      if (ref.watch(showSnoozedProvider))
                        IconButton(
                          tooltip: l10n.snoozeUnsnooze,
                          icon: const Icon(Icons.alarm_off_rounded),
                          onPressed: () {
                            unsnoozeChatsFrom(ref, selected);
                            ref.read(chatSelectionProvider.notifier).clear();
                          },
                        )
                      else
                        IconButton(
                          tooltip: l10n.snoozeTooltip,
                          icon: const Icon(Icons.snooze_rounded),
                          onPressed: () async {
                            if (await chooseAndSnooze(context, ref, selected)) {
                              ref.read(chatSelectionProvider.notifier).clear();
                            }
                          },
                        ),
                      IconButton(
                        tooltip: l10n.inboxLabelTooltip,
                        icon: const Icon(Icons.label_outline_rounded),
                        onPressed: () async {
                          final label = await showLabelSheet(
                            context,
                            ref,
                            selected,
                          );
                          if (label != null) {
                            ref
                                .read(chatLabelsProvider.notifier)
                                .toggle(selected, label);
                            ref.read(chatSelectionProvider.notifier).clear();
                          }
                        },
                      ),
                      IconButton(
                        tooltip: archived
                            ? l10n.inboxUnarchive
                            : l10n.inboxArchive,
                        icon: Icon(
                          archived
                              ? Icons.unarchive_outlined
                              : Icons.archive_outlined,
                        ),
                        onPressed: () => _apply(ref, (id) {
                          if (!archived) {
                            ref.read(tipSignsProvider)?.archived(id);
                          }
                          return repository.setArchived(
                            id,
                            archived: !archived,
                          );
                        }),
                      ),
                      IconButton(
                        tooltip: l10n.inboxLeaveAndDelete,
                        icon: Icon(
                          Icons.delete_outline,
                          color: context.colors.error,
                        ),
                        onPressed: () async {
                          final confirmed = await showDialog<bool>(
                            context: context,
                            builder: (context) => AlertDialog(
                              title: Text(
                                l10n.inboxDeleteManyTitle(selected.length),
                              ),
                              content: Text(l10n.inboxDeleteManyBody),
                              actions: [
                                TextButton(
                                  onPressed: () =>
                                      Navigator.of(context).pop(false),
                                  child: Text(l10n.commonCancel),
                                ),
                                FilledButton(
                                  style: FilledButton.styleFrom(
                                    backgroundColor: context.colors.error,
                                  ),
                                  onPressed: () =>
                                      Navigator.of(context).pop(true),
                                  child: Text(l10n.commonDelete),
                                ),
                              ],
                            ),
                          );
                          if (confirmed ?? false) {
                            await _apply(ref, repository.deleteChat);
                          }
                        },
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Fades the leading edge of a strip that starts from its end, while there is
/// more of it past that edge.
class _StripFade extends StatefulWidget {
  const _StripFade({required this.enabled, required this.child});

  final bool enabled;
  final Widget child;

  @override
  State<_StripFade> createState() => _StripFadeState();
}

class _StripFadeState extends State<_StripFade> {
  bool _more = false;

  bool _update(ScrollMetrics metrics) {
    final more = metrics.extentAfter > 0;
    if (more != _more) setState(() => _more = more);
    return false;
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return widget.child;
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (n) => _update(n.metrics),
      child: NotificationListener<ScrollNotification>(
        onNotification: (n) => _update(n.metrics),
        child: ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (bounds) => LinearGradient(
            begin: AlignmentDirectional.centerStart,
            end: AlignmentDirectional.centerEnd,
            colors: [_more ? Colors.transparent : Colors.black, Colors.black],
            stops: [0, (kWeftMinTapTarget / bounds.width).clamp(0, 1)],
          ).createShader(bounds, textDirection: Directionality.of(context)),
          child: widget.child,
        ),
      ),
    );
  }
}

/// Everything that narrows the list, in one scrolling strip: labels, the
/// quick filters, and the way out of a network filter. Lives under the search
/// bar and scrolls away with the list, so on a phone the conversations own
/// the screen the moment the reader moves.
class _FilterRows extends ConsumerWidget {
  const _FilterRows({required this.activeFilter, required this.arrange});

  final Set<InboxNetwork> activeFilter;

  /// The layout's say in the row: [InboxLayout.filters].
  final List<Widget> Function(List<Widget> chips) arrange;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (context.design.filters == WeftFilterForm.tabs) {
      return InboxFilterTabs(activeFilter: activeFilter, arrange: arrange);
    }
    final quick = ref.watch(inboxQuickFilterProvider);
    final archived = ref.watch(showArchivedProvider);
    final snoozed = ref.watch(showSnoozedProvider);
    final snoozedCount = ref.watch(
      snoozeViewProvider.select((v) => v.active.length),
    );

    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(
        WeftSpace.lg,
        0,
        WeftSpace.md,
        WeftSpace.xs,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _ChipStrip(
            children: arrange([
              for (final (value, label) in [
                (InboxQuickFilter.unread, context.l10n.inboxFilterUnread),
                (InboxQuickFilter.groups, context.l10n.inboxFilterGroups),
                (InboxQuickFilter.people, context.l10n.inboxFilterPeople),
                (
                  InboxQuickFilter.needsReply,
                  context.l10n.inboxFilterNeedsReply,
                ),
                (InboxQuickFilter.drafts, context.l10n.inboxFilterDrafts),
              ]) ...[
                FilterChip(
                  label: Text(label),
                  selected: quick == value,
                  visualDensity: VisualDensity.compact,
                  onSelected: (_) =>
                      ref.read(inboxQuickFilterProvider.notifier).toggle(value),
                ),
              ],
              // Composes with the networks picked in the header, so the
              // archive of one network is two taps away.
              FilterChip(
                avatar: const Icon(Icons.archive_outlined, size: 16),
                label: Text(context.l10n.inboxFilterArchived),
                selected: archived,
                visualDensity: VisualDensity.compact,
                onSelected: (_) =>
                    ref.read(showArchivedProvider.notifier).toggle(),
              ),
              // Only once something is snoozed, or while looking at them:
              // an empty view is not worth a chip on every inbox.
              if (snoozedCount > 0 || snoozed)
                FilterChip(
                  avatar: const Icon(Icons.snooze_rounded, size: 16),
                  label: Text(context.l10n.inboxFilterSnoozed),
                  selected: snoozed,
                  visualDensity: VisualDensity.compact,
                  onSelected: (_) =>
                      ref.read(showSnoozedProvider.notifier).toggle(),
                ),
              if (activeFilter.isNotEmpty)
                ActionChip(
                  avatar: const Icon(Icons.close_rounded, size: 16),
                  label: Text(context.l10n.inboxClearNetworkFilter),
                  visualDensity: VisualDensity.compact,
                  onPressed: () =>
                      ref.read(networkFilterProvider.notifier).clear(),
                ),
            ]),
          ),
          const _LabelFilterRow(),
        ],
      ),
    );
  }
}

/// Fades and lifts a row into place as the inbox first appears.
///
/// *As the inbox appears*, and not after. The animation runs when a row's
/// element is created, and a lazy list creates one for every row that scrolls
/// into view — so every conversation below the fold used to arrive
/// transparent and twelve pixels low, on a 12-row delay, and spend a third of
/// a second drifting into place while the list was already moving under the
/// finger. That is a scroll that visibly lags its own content, and a
/// `saveLayer` per half-faded row per frame to draw it.
///
/// The rows built in the list's first moments march in as before; a row built
/// later simply is where it belongs.
class _StaggeredIn extends StatefulWidget {
  const _StaggeredIn({super.key, required this.index, required this.child});

  final int index;
  final Widget child;

  @override
  State<_StaggeredIn> createState() => _StaggeredInState();
}

class _StaggeredInState extends State<_StaggeredIn> {
  /// Decided once, when the row is created, and never revisited: a row that
  /// arrived by scrolling must not start animating because the list rebuilt.
  late final bool _animate = _InboxEntrance.of(context)?.admit() ?? false;

  @override
  Widget build(BuildContext context) {
    if (!_animate) return widget.child;
    // `context.motion`, not `WeftMotion`: the constants are the design
    // durations and this is the app's single most motion-y list. Under
    // `MediaQuery.disableAnimations` every duration below collapses to zero, so
    // the inbox appears rather than marching in — which is what the setting is
    // asking for.
    final motion = context.motion;
    final delay = motion.stagger * (widget.index.clamp(0, 12));
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: motion.normal + delay,
      curve: motion.enter,
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(
          offset: Offset(0, 12 * (1 - t)),
          child: child,
        ),
      ),
      child: widget.child,
    );
  }
}

/// The window in which rows of the inbox below it animate in.
///
/// Opens when the first row is built and closes a moment later, which is long
/// enough to take in everything the first frame lays out and short enough
/// that nothing a scroll reveals is inside it.
class _InboxEntrance extends StatefulWidget {
  const _InboxEntrance({required this.child});

  final Widget child;

  static _InboxEntranceState? of(BuildContext context) =>
      context.findAncestorStateOfType<_InboxEntranceState>();

  @override
  State<_InboxEntrance> createState() => _InboxEntranceState();
}

class _InboxEntranceState extends State<_InboxEntrance> {
  static const Duration _window = Duration(milliseconds: 120);

  Timer? _closing;
  bool _closed = false;

  /// Whether a row created now is part of the entrance.
  bool admit() {
    if (_closed) return false;
    _closing ??= Timer(_window, () => _closed = true);
    return true;
  }

  @override
  void dispose() {
    _closing?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _EmptyInbox extends StatelessWidget {
  const _EmptyInbox({required this.rail});

  /// Whether there is a rail the filter could be in.
  final bool rail;

  @override
  Widget build(BuildContext context) {
    // One node, not three. An empty state is a single sentence — a heading, a
    // reason and a way out — and reading it as an unlabelled glyph followed by
    // two unrelated fragments is how "there is nothing here" becomes "there is
    // something wrong here".
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(WeftSpace.xl),
        child: MergeSemantics(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ExcludeSemantics(
                child: Icon(
                  Icons.filter_alt_off_rounded,
                  size: 40,
                  color: context.colors.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: WeftSpace.md),
              Text(
                context.l10n.inboxEmptyTitle,
                style: context.text.titleMedium,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: WeftSpace.xs),
              Text(
                rail
                    ? context.l10n.inboxEmptyBody
                    : context.l10n.inboxEmptyBodyNoRail,
                style: context.text.bodySmall?.copyWith(
                  color: context.colors.onSurfaceVariant,
                ),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EmptyDetail extends StatelessWidget {
  const _EmptyDetail();

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: context.colors.surfaceContainerLowest,
      child: Center(
        child: MergeSemantics(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // The mark is decoration in the strictest sense: it repeats the
              // words underneath it and adds nothing a reader could act on.
              ExcludeSemantics(
                child: Container(
                  width: 64,
                  height: 64,
                  decoration: BoxDecoration(
                    borderRadius: WeftRadius.allXl,
                    gradient: LinearGradient(
                      // Directional so the sheen runs from the mark's leading
                      // corner in either direction. Cosmetic, but a gradient
                      // that lights the wrong corner is the sort of thing that
                      // makes a mirrored screen look subtly assembled wrong.
                      begin: AlignmentDirectional.topStart,
                      end: AlignmentDirectional.bottomEnd,
                      colors: [context.colors.primary, context.colors.tertiary],
                    ),
                  ),
                  child: Icon(
                    Icons.forum_rounded,
                    color: context.colors.onPrimary,
                    size: 30,
                  ),
                ),
              ),
              const SizedBox(height: WeftSpace.lg),
              Text(
                context.l10n.inboxEmptyDetailTitle,
                style: context.text.titleMedium,
              ),
              const SizedBox(height: WeftSpace.xs),
              Text(
                context.l10n.inboxEmptyDetailBody,
                style: context.text.bodySmall?.copyWith(
                  color: context.colors.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The label chips under the search field — drawn only once labels exist.
///
/// Single-select, like the rail in its default mode: a label answers "which
/// slice of my life", and slices of a life rarely intersect on purpose.
class _LabelFilterRow extends ConsumerWidget {
  const _LabelFilterRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(chatLabelsProvider);
    final labels = ref.read(chatLabelsProvider.notifier).all;
    if (labels.isEmpty) return const SizedBox.shrink();
    final selected = ref.watch(labelFilterProvider);
    final offDuty = ref.watch(hiddenLabelsProvider);

    return Padding(
      padding: const EdgeInsets.only(bottom: WeftSpace.sm),
      child: _ChipStrip(
        children: [
          for (final label in labels)
            // A long press opens the label's active hours — the one place
            // a label is already under the user's finger.
            GestureDetector(
              onLongPress: () => openLabelSchedule(context, label),
              child: FilterChip(
                // Off duty: its chats are out of the main list until the
                // hours start again, and the moon says why they went.
                avatar: offDuty.contains(label)
                    ? Icon(
                        Icons.bedtime_outlined,
                        semanticLabel: context.l10n.labelOffDutyHint,
                      )
                    : null,
                label: Text(label),
                selected: selected == label,
                visualDensity: VisualDensity.compact,
                onSelected: (_) =>
                    ref.read(labelFilterProvider.notifier).select(label),
              ),
            ),
        ],
      ),
    );
  }
}

/// A row of filter chips that never hides one.
///
/// Under a finger it is a strip swiped sideways, which keeps it one line high
/// under the search field and every chip a full-size tap target. With a mouse
/// a strip that runs off the edge gives no sign there is more and nothing to
/// grab, so there the chips wrap onto the next line instead.
class _ChipStrip extends StatelessWidget {
  const _ChipStrip({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    if (context.hasPointer) {
      return Wrap(
        spacing: WeftSpace.sm,
        runSpacing: WeftSpace.xs,
        children: children,
      );
    }
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final child in children) ...[
            child,
            const SizedBox(width: WeftSpace.sm),
          ],
        ],
      ),
    );
  }
}
