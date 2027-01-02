import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_core/weft_core.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/inbox_shortcuts.dart';
import '../../app/localisation.dart';
import '../../app/providers.dart';
import '../../app/shortcuts.dart' show kTwoPaneBreakpoint;
import '../../sennit_features.dart';
import 'inbox_layout.dart';
import 'inbox_menu_badges.dart';
import 'inbox_shortcut_bar.dart';
import 'new_chat_sheet.dart';

/// The icon of the chats, in the bar and in its settings.
const IconData kChatsIcon = Icons.chat_bubble_outline_rounded;

/// A place in the floating bar.
@immutable
class HomeTab {
  const HomeTab({
    required this.id,
    required this.icon,
    required this.label,
    this.name,
    this.page,
    this.badgeKey,
  });

  final String id;
  final IconData icon;

  /// As short as the bar needs it.
  final String Function(BuildContext context) label;

  /// The whole name, for a screen reader and a tooltip. Null for [label].
  final String Function(BuildContext context)? name;

  /// Null for the chats, and for a place that is not one: the archive is the
  /// chat list seen another way, the appearance a sheet.
  final WidgetBuilder? page;

  /// Its count among [inboxMenuBadgesProvider]'s.
  final String? badgeKey;
}

/// A place a feature of this build has.
HomePlace? featurePlace(ProviderReader read, String id) =>
    read(featureRegistryProvider).homePlace(featureContext(read), id);

/// The places features have before the chats in a Mac's sidebar.
List<HomePlace> leadingPlaces(WidgetRef ref) => [
  for (final id in ref.watch(inboxLayoutProvider).leading)
    ?featurePlace(ref.watch, id),
];

/// Where the app starts, and where Back leads before it leaves the app: a
/// feature's place while it stands before the chats, otherwise the chats.
String _start(ProviderReader read) {
  final layout = read(inboxLayoutProvider);
  final bar = layout.bar;
  final ids = bar == null ? layout.leading : read(homeBarProvider(bar)).bottom;
  for (final id in ids) {
    if (id == kChatsTab) break;
    if (layout.leading.contains(id) && featurePlace(read, id) != null) {
      return id;
    }
  }
  return kChatsTab;
}

/// The tab in view. Whoever wants to show the chats selects [kChatsTab].
class HomeTabNotifier extends Notifier<String> {
  /// The design's start, read once: choosing another design leaves the user
  /// where they are.
  @override
  String build() => _start(ref.read);

  void select(String id) => state = id;
}

final homeTabProvider = NotifierProvider<HomeTabNotifier, String>(
  HomeTabNotifier.new,
);

/// The places in the bar, in the user's order, that this device has now; none
/// without a bar.
List<HomeTab> homeTabs(WidgetRef ref) {
  final bar = ref.watch(inboxLayoutProvider).bar;
  if (bar == null) return const [];
  return [
    for (final id in ref.watch(homeBarProvider(bar)).bottom)
      if (id == kChatsTab)
        HomeTab(
          id: id,
          icon: kChatsIcon,
          label: (context) => context.l10n.homeTabChats,
        )
      else if (InboxShortcut.byId(id) case final shortcut?) ...[
        if (shortcut.availableIn(ref))
          HomeTab(
            id: id,
            icon: shortcut.icon,
            label: shortcut.shortLabel,
            name: shortcut == InboxShortcut.todo ? null : shortcut.label,
            page: shortcut.page == null ? null : (_) => shortcut.page!,
            badgeKey: shortcut.badgeKey,
          ),
      ] else if (featurePlace(ref.watch, id) case final place?)
        HomeTab(id: id, icon: place.icon, label: place.label, page: place.page),
  ];
}

/// The floating bar, for whichever page is under it.
class HomeNavBar extends ConsumerWidget {
  const HomeNavBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final tabs = homeTabs(ref);
    final current = _current(ref, tabs);
    final badges = ref.watch(inboxMenuBadgesProvider);

    WeftNavItem item(HomeTab tab) {
      final name = (tab.name ?? tab.label)(context);
      final count = switch (tab.id) {
        kChatsTab => unreadMessageCount(ref),
        // Looking at the archive already shows its unread.
        final id when id == current && tab.page == null => 0,
        _ => badges[tab.badgeKey] ?? 0,
      };
      return WeftNavItem(
        icon: tab.icon,
        label: tab.label(context),
        name: switch (count) {
          0 => name,
          _ when tab.id == kChatsTab => semanticsSentence([
            name,
            l10n.inboxHeaderUnread(count),
          ]),
          _ => l10n.inboxMenuItemPending(name, count),
        },
        badge: count,
        // A network in trouble is the one count that is a warning.
        urgent: tab.id == InboxShortcut.bridges.id,
        selected: tab.id == current,
        onTap: () => HomeTabs.open(context, ref, tab),
      );
    }

    return WeftNavBar(
      items: [for (final tab in tabs) item(tab)],
      actionIcon: Icons.add_rounded,
      actionLabel: l10n.inboxNewChatTooltip,
      onAction: () => showNewChatSheet(context, ref),
      onHold: () {
        Feedback.forLongPress(context);
        openMainScreenSettings(context);
      },
      holdHint: l10n.mainScreenBarHoldHint,
    );
  }

  /// The id of the place in view. A tab this device or design does not have
  /// is the chats.
  static String _current(WidgetRef ref, List<HomeTab> tabs) {
    final wanted = ref.watch(homeTabProvider);
    if (tabs.any((tab) => tab.id == wanted && tab.page != null)) return wanted;
    final archived = InboxShortcut.archived.id;
    return ref.watch(showArchivedProvider) && tabs.any((t) => t.id == archived)
        ? archived
        : kChatsTab;
  }
}

/// The chats, or the tab chosen in the bar in their place. A tab is built
/// when it is first opened and kept from then on, and so are the chats: a
/// list stays where it was scrolled to.
class HomeTabs extends ConsumerStatefulWidget {
  const HomeTabs({super.key, required this.chats});

  /// The chats, with their own [HomeNavBar] over the list.
  final Widget chats;

  /// What a tap on [tab] in the bar does. On the place in view, it goes back
  /// to the top of its list.
  static void open(BuildContext context, WidgetRef ref, HomeTab tab) {
    if (tab.id == InboxShortcut.appearance.id) {
      openAppearance(context);
      return;
    }
    final home = context.findAncestorStateOfType<_HomeTabsState>();
    // The archive is the chat list seen another way, so its place and the
    // chats' are one tab and a switch between them.
    final id = tab.page == null ? kChatsTab : tab.id;
    final archive = InboxShortcut.archived.id;
    final switches =
        tab.page == null &&
        (home?._tabs.any((t) => t.id == archive) ?? false) &&
        ref.read(showArchivedProvider) != (tab.id == archive);
    if (switches) ref.read(showArchivedProvider.notifier).toggle();
    if (home?._view == id) {
      // Another list starts at its top too.
      home!._scrollToTop();
    } else {
      ref.read(homeTabProvider.notifier).select(id);
    }
  }

  @override
  ConsumerState<HomeTabs> createState() => _HomeTabsState();
}

class _HomeTabsState extends ConsumerState<HomeTabs> {
  final _opened = <String>{};

  /// One for each place, so that a page is still itself after the user has
  /// put the places in another order.
  final _pages = <String, GlobalKey>{};

  List<HomeTab> _tabs = const [];
  String _view = kChatsTab;

  GlobalKey _page(String id) => _pages.putIfAbsent(id, GlobalKey.new);

  /// Moves the list of the place in view to its start.
  void _scrollToTop() {
    final position = _firstList(_page(_view).currentContext)?.position;
    if (position == null || position.pixels == position.minScrollExtent) return;
    final duration = context.motion.slow;
    if (duration == Duration.zero) {
      position.jumpTo(position.minScrollExtent);
    } else {
      unawaited(
        position.animateTo(
          position.minScrollExtent,
          duration: duration,
          curve: Curves.easeOutCubic,
        ),
      );
    }
  }

  /// The outermost list that scrolls up and down in [page].
  static ScrollableState? _firstList(BuildContext? page) {
    ScrollableState? found;
    void visit(Element element) {
      if (found != null || element.widget is EditableText) return;
      if (element case StatefulElement(:final ScrollableState state)
          when state.axisDirection == AxisDirection.down ||
              state.axisDirection == AxisDirection.up) {
        found = state;
        return;
      }
      element.visitChildElements(visit);
    }

    page?.visitChildElements(visit);
    return found;
  }

  @override
  Widget build(BuildContext context) {
    _tabs = homeTabs(ref);
    final pages = [
      for (final tab in _tabs)
        if (tab.page != null) tab,
    ];
    final wanted = ref.watch(homeTabProvider);
    // A tab this device or design does not have is the chats.
    final index = pages.indexWhere((tab) => tab.id == wanted);
    _view = index < 0 ? kChatsTab : wanted;
    if (index >= 0) _opened.add(wanted);
    if (index < 0 && wanted != kChatsTab && _tabs.isNotEmpty) {
      // Its feature was turned off, or it was taken out of the bar. Coming
      // back later, it must not pull the user out of their chats.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && ref.read(homeTabProvider) == wanted) {
          ref.read(homeTabProvider.notifier).select(kChatsTab);
        }
      });
    }
    final start = _start(ref.watch);
    // Beside the list there is a place for the chat, and it is under the tab:
    // one opened from a notification or a shortcut has to come into view.
    ref.listen(selectedChatProvider, (_, id) {
      if (id != null &&
          MediaQuery.sizeOf(context).width >= kTwoPaneBreakpoint) {
        ref.read(homeTabProvider.notifier).select(kChatsTab);
      }
    });
    return PopScope(
      // Back goes to where the app starts before it leaves it.
      canPop: _view == start,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) ref.read(homeTabProvider.notifier).select(start);
      },
      child: IndexedStack(
        index: index + 1,
        sizing: StackFit.expand,
        children: [
          TickerMode(
            key: _page(kChatsTab),
            enabled: index < 0,
            child: ExcludeFocus(
              excluding: index >= 0,
              child: _MessagesOverBar(
                // The chats know of the bar themselves.
                room: _tabs.isEmpty ? null : WeftNavBar.extent,
                child: widget.chats,
              ),
            ),
          ),
          for (final (i, tab) in pages.indexed)
            _opened.contains(tab.id)
                ? TickerMode(
                    key: _page(tab.id),
                    enabled: i == index,
                    child: ExcludeFocus(
                      excluding: i != index,
                      child: _MessagesOverBar(
                        room: 0,
                        child: _TabPage(tab: tab),
                      ),
                    ),
                  )
                : const SizedBox.shrink(),
        ],
      ),
    );
  }
}

/// Short messages stand over the bar, not across it. [room] is what a page
/// does not know it has to keep free for it; null where there is no bar.
class _MessagesOverBar extends StatelessWidget {
  const _MessagesOverBar({required this.room, required this.child});

  final double? room;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Theme(
      data: switch (room) {
        null => theme,
        final room => theme.copyWith(
          snackBarTheme: theme.snackBarTheme.copyWith(
            behavior: SnackBarBehavior.floating,
            insetPadding:
                const EdgeInsets.symmetric(
                  horizontal: WeftSpace.lg,
                  vertical: WeftSpace.xs,
                ) +
                EdgeInsets.only(bottom: room),
          ),
        ),
      },
      child: child,
    );
  }
}

class _TabPage extends StatelessWidget {
  const _TabPage({required this.tab});

  final HomeTab tab;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    // The page runs on behind the bar and is told of it as of the system's
    // own: lists end above it, and so do buttons and fields at the bottom.
    // The keyboard gets the bar's room while something is typed.
    final typing = media.viewInsets.bottom > 0;
    final bar = EdgeInsets.only(bottom: typing ? 0 : WeftNavBar.extent);
    return ColoredBox(
      color: context.colors.surface,
      child: Stack(
        children: [
          Positioned.fill(
            child: MediaQuery(
              data: media.copyWith(
                padding: media.padding + bar,
                viewPadding: media.viewPadding + bar,
              ),
              child: Builder(builder: tab.page!),
            ),
          ),
          if (!typing)
            const Align(alignment: Alignment.bottomCenter, child: HomeNavBar()),
        ],
      ),
    );
  }
}
