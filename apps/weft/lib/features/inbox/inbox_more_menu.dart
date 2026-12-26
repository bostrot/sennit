import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/companion_providers.dart' show companionServiceProvider;
import '../../app/companion_row.dart' show companionShownProvider;
import '../../app/inbox_shortcuts.dart';
import '../../app/localisation.dart';
import '../../app/providers.dart';
import '../bridges/network_connection.dart';
import 'inbox_menu_badges.dart';
import 'inbox_shortcut_bar.dart';

/// "More" over the chat list: what is done to the list, then the places
/// [doors] leads to, then how the app is set up.
class InboxMoreMenu extends ConsumerWidget {
  const InboxMoreMenu({
    super.key,
    required this.doors,
    required this.archive,
    required this.pending,
    required this.color,
    this.shape = WeftMenuShape.automatic,
  });

  /// The shortcuts that are nowhere else on the screen, in any order: the
  /// menu has one of its own, so an entry is always where it was.
  final List<InboxShortcut> doors;

  /// Whether the archive is reached from here.
  final bool archive;

  /// Whether anything in here waits, for the dot on the button.
  final bool pending;

  /// Of the button and its dot.
  final Color color;
  final WeftMenuShape shape;

  static const _places = [
    InboxShortcut.search,
    InboxShortcut.todo,
    InboxShortcut.calendar,
    InboxShortcut.companion,
    InboxShortcut.saved,
    InboxShortcut.scheduled,
    InboxShortcut.merge,
    InboxShortcut.bridges,
  ];

  static const _setup = [InboxShortcut.appearance, InboxShortcut.settings];

  void _chosen(BuildContext context, WidgetRef ref, String choice) {
    switch (choice) {
      case 'select':
        ref.read(chatSelectionProvider.notifier).begin();
      case 'read_all':
        final repository = ref.read(chatRepositoryProvider);
        final unread = ref
            .read(visibleChatsProvider)
            .where((c) => c.unreadCount > 0);
        for (final chat in unread) {
          unawaited(repository.markRead(chat.id));
        }
        if (ref.read(companionShownProvider)) {
          ref.read(companionServiceProvider).markRead();
        }
      default:
        InboxShortcut.byId(choice)?.open(context, ref);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    // Watched here, so the counts are there when the menu opens.
    final badges = ref.watch(inboxMenuBadgesProvider);
    final archived = ref.watch(showArchivedProvider);

    WeftMenuEntry<String> entry(
      String value,
      IconData icon,
      String label, {
      int count = 0,
      bool urgent = false,
      bool? checked,
    }) => WeftMenuEntry(
      value: value,
      icon: icon,
      label: label,
      count: count,
      urgent: urgent,
      checked: checked,
      semanticsLabel: count > 0
          ? l10n.inboxMenuItemPending(label, count)
          : null,
    );
    WeftMenuEntry<String> door(InboxShortcut s) => entry(
      s.id,
      s.icon,
      s.label(context),
      count: badges[s.badgeKey] ?? 0,
      urgent: s == InboxShortcut.bridges,
    );

    return WeftMenuButton<String>(
      tooltip: l10n.commonMore,
      iconColor: color,
      icon: InboxMenuIcon(pending: pending, dot: color),
      menuShape: shape,
      // Asked when the menu opens, so its counts are the ones of now.
      onOpened: () =>
          unawaited(ref.read(signedOutNetworksProvider.notifier).checkAll()),
      onSelected: (choice) => _chosen(context, ref, choice),
      groups: (_) => [
        [
          entry(
            'select',
            Icons.check_circle_outline_rounded,
            l10n.inboxMenuSelect,
          ),
          entry('read_all', Icons.done_all_rounded, l10n.inboxMenuMarkAllRead),
          if (archive)
            // A state rather than a place: its name says what a tap does, so
            // a reader is told which of the two is on.
            entry(
              InboxShortcut.archived.id,
              archived ? Icons.unarchive_outlined : InboxShortcut.archived.icon,
              archived ? l10n.inboxMenuShowActive : l10n.inboxMenuShowArchived,
              // Looking at the archive already shows its unread.
              count: archived ? 0 : badges['archived'] ?? 0,
              checked: archived,
            ),
        ],
        [
          for (final s in _places)
            if (doors.contains(s)) door(s),
        ],
        [
          for (final s in _setup)
            if (doors.contains(s)) door(s),
        ],
      ],
    );
  }
}
