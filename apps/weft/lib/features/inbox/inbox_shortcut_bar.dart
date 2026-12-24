import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/companion_providers.dart';
import '../../app/inbox_shortcuts.dart';
import '../../app/localisation.dart';
import '../../app/providers.dart';
import '../../app/session_providers.dart';
import '../../services/agenda/native_calendar.dart' show nativeCalendarPlatform;
import '../bridges/bridges_screen.dart';
import '../calendar/calendar_screen.dart';
import '../chat/saved_messages_screen.dart';
import '../companion/companion_chat_screen.dart'
    show CompanionChatScreen, openCompanionChat;
import '../merge/merge_screen.dart';
import '../schedule/scheduled_screen.dart';
import '../search/search_screen.dart';
import '../settings/appearance_sheet.dart';
import '../settings/settings_screen.dart';
import '../todo/todo_screen.dart';
import 'inbox_menu_badges.dart';

/// The width one shortcut takes in the header: a standard icon button, whose
/// 48-point square is also the smallest target a finger should be given.
const double kInboxShortcutExtent = 48;

/// The least room the header's title keeps before shortcuts give way to the
/// "More" menu: enough for a word and an ellipsis.
const double kInboxTitleReserve = 112;

/// The share of the header a title may keep whole before icons are placed;
/// past it a long title ellipsizes rather than push every icon into "More".
const double kInboxTitleMaxShare = 0.6;

/// How a shortcut looks and what it opens.
extension InboxShortcutLook on InboxShortcut {
  IconData get icon => switch (this) {
    InboxShortcut.todo => Icons.checklist_rounded,
    InboxShortcut.calendar => Icons.calendar_today_outlined,
    InboxShortcut.search => Icons.search_rounded,
    InboxShortcut.appearance => Icons.palette_outlined,
    InboxShortcut.settings => Icons.settings_outlined,
    InboxShortcut.archived => Icons.archive_outlined,
    InboxShortcut.companion => Icons.auto_awesome_outlined,
    InboxShortcut.saved => Icons.bookmark_border_rounded,
    InboxShortcut.scheduled => Icons.schedule_send_outlined,
    InboxShortcut.merge => Icons.call_merge_rounded,
    InboxShortcut.bridges => Icons.hub_outlined,
  };

  /// The shortcut's name, as its tooltip, its menu entry and its row in
  /// settings say it.
  String label(BuildContext context) {
    final l10n = context.l10n;
    return switch (this) {
      InboxShortcut.todo => l10n.todoTitle,
      InboxShortcut.calendar => l10n.calendarTitle,
      InboxShortcut.search => l10n.inboxShortcutSearch,
      InboxShortcut.appearance => l10n.commonAppearance,
      InboxShortcut.settings => l10n.commonSettings,
      InboxShortcut.archived => l10n.inboxShortcutArchived,
      InboxShortcut.companion => l10n.companionTitle,
      InboxShortcut.saved => l10n.savedMessagesTitle,
      InboxShortcut.scheduled => l10n.settingsScheduledTitle,
      InboxShortcut.merge => l10n.commonMergedChats,
      InboxShortcut.bridges => l10n.commonBridges,
    };
  }

  /// The key of [inboxMenuBadgesProvider] that counts what waits behind this
  /// shortcut, where something does.
  String? get badgeKey => switch (this) {
    InboxShortcut.todo => 'todo',
    InboxShortcut.calendar => 'calendar',
    InboxShortcut.settings => 'settings',
    InboxShortcut.archived => 'archived',
    InboxShortcut.merge => 'merge',
    InboxShortcut.bridges => 'bridges',
    _ => null,
  };

  /// Whether this shortcut can open anything on this device, now.
  bool availableIn(WidgetRef ref) => switch (this) {
    // Phones only: desktop and the web have no device calendar.
    InboxShortcut.calendar => nativeCalendarPlatform,
    InboxShortcut.companion => ref.watch(companionOnProvider),
    // Sennit Web: sending later and the bridges are the phone's.
    InboxShortcut.scheduled || InboxShortcut.bridges => !kRemoteClient,
    _ => true,
  };

  /// The screen behind a shortcut that can also stand beside the chats, as a
  /// tab. Null for the others.
  Widget? get page => switch (this) {
    InboxShortcut.todo => const TodoScreen(),
    InboxShortcut.calendar => const CalendarScreen(),
    InboxShortcut.companion => const CompanionChatScreen(),
    _ => null,
  };

  void open(BuildContext context, WidgetRef ref) {
    void push(Widget screen) => Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => screen));
    switch (this) {
      case InboxShortcut.todo || InboxShortcut.calendar:
        push(page!);
      case InboxShortcut.search:
        push(const SearchScreen());
      case InboxShortcut.appearance:
        showAppearanceSheet(context);
      case InboxShortcut.settings:
        push(const SettingsScreen());
      case InboxShortcut.archived:
        ref.read(showArchivedProvider.notifier).toggle();
      case InboxShortcut.companion:
        openCompanionChat(context);
      case InboxShortcut.saved:
        push(const SavedMessagesScreen());
      case InboxShortcut.scheduled:
        push(const ScheduledScreen());
      case InboxShortcut.merge:
        push(const MergeScreen());
      case InboxShortcut.bridges:
        push(const BridgesScreen());
    }
  }
}

/// Opens the choice of designs and colours.
void openAppearance(BuildContext context) => showAppearanceSheet(context);

/// The pinned shortcuts this device can open, in the user's order.
List<InboxShortcut> availableInboxShortcuts(WidgetRef ref) => [
  for (final s in ref.watch(inboxShortcutsProvider))
    if (s.availableIn(ref)) s,
];

/// How many of [count] shortcuts fit in a header [width] wide, beside the
/// "More" button and [reserved] for whatever else the row holds.
///
/// A title [titleWidth] wide (null: none shown) keeps its whole width first,
/// so the default header still reads "Conversations" in full on a phone and
/// the icons that do not fit wait in "More"; a title wider than
/// [kInboxTitleMaxShare] of the row only keeps that share, and never less
/// than [kInboxTitleReserve].
int inboxShortcutsThatFit({
  required double width,
  required int count,
  double? titleWidth,
  double reserved = 0,
}) {
  final title = titleWidth == null
      ? 0.0
      : titleWidth.clamp(
          kInboxTitleReserve,
          math.max(kInboxTitleReserve, width * kInboxTitleMaxShare),
        );
  final room =
      width -
      kInboxShortcutExtent - // "More"
      reserved -
      title;
  final fit = (room / kInboxShortcutExtent).floor();
  return fit.clamp(0, count);
}

/// One shortcut as an icon button, with what waits behind it as a badge.
class InboxShortcutButton extends ConsumerWidget {
  const InboxShortcutButton({super.key, required this.shortcut, this.color});

  final InboxShortcut shortcut;

  /// The icon's colour. Null for the theme's.
  final Color? color;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final key = shortcut.badgeKey;
    final count = key == null
        ? 0
        : ref.watch(inboxMenuBadgesProvider.select((b) => b[key] ?? 0));
    final archived =
        shortcut == InboxShortcut.archived && ref.watch(showArchivedProvider);
    // The archive is a state, not a door: its name says which way the tap
    // goes, as the menu's entry did.
    final label = shortcut == InboxShortcut.archived
        ? (archived
              ? context.l10n.inboxMenuShowActive
              : context.l10n.inboxMenuShowArchived)
        : shortcut.label(context);
    final urgent = shortcut == InboxShortcut.bridges;
    // Looking at the archive already shows its unread.
    final shown = archived ? 0 : count;
    return IconButton(
      key: ValueKey('inbox-shortcut-${shortcut.id}'),
      tooltip: shown > 0
          ? context.l10n.inboxMenuItemPending(label, shown)
          : label,
      isSelected: shortcut == InboxShortcut.archived ? archived : null,
      color: color,
      onPressed: () => shortcut.open(context, ref),
      // The chat row's pill, in the quiet tone like the menu's counts; a
      // network in trouble is the one in the error colour.
      icon: Badge(
        isLabelVisible: shown > 0,
        padding: EdgeInsets.zero,
        backgroundColor: Colors.transparent,
        label: WeftUnreadBadge(
          count: shown,
          color: urgent
              ? context.colors.error
              : context.colors.secondaryContainer,
          ink: urgent
              ? context.colors.onError
              : context.colors.onSecondaryContainer,
          extent: 16,
          fontSize: 10,
          horizontalPadding: WeftSpace.xs,
        ),
        child: Icon(archived ? Icons.unarchive_outlined : shortcut.icon),
      ),
    );
  }
}
