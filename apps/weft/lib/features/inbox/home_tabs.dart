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
import 'inbox_shortcut_bar.dart';
import 'new_chat_sheet.dart';

/// The id of the tab with the chats.
const String kChatsTab = 'chats';

/// A place in the floating bar beside the chats.
@immutable
class HomeTab {
  const HomeTab({
    required this.id,
    required this.icon,
    required this.label,
    required this.page,
    this.leading = false,
  });

  final String id;
  final IconData icon;
  final String Function(BuildContext context) label;
  final WidgetBuilder page;

  /// Whether it is before the chats.
  final bool leading;
}

/// The places features have before the chats, as the layout names them.
List<HomePlace> leadingPlaces(WidgetRef ref) =>
    _leading(ref.read, ref.watch(inboxLayoutProvider), ref.watch);

List<HomePlace> _leading(
  ProviderReader read,
  InboxLayout layout,
  ProviderReader watch,
) => [
  for (final id in layout.leading)
    ?watch(featureRegistryProvider).homePlace(featureContext(read), id),
];

/// Where the app starts, and where Back leads before it leaves the app.
String _startOf(List<HomePlace> leading) =>
    leading.firstOrNull?.id ?? kChatsTab;

/// The tab in view. Whoever wants to show the chats selects [kChatsTab].
class HomeTabNotifier extends Notifier<String> {
  /// The design's start, read once: choosing another design leaves the user
  /// where they are.
  @override
  String build() {
    final layout = ref.read(inboxLayoutProvider);
    return _startOf(_leading(ref.read, layout, ref.read));
  }

  void select(String id) => state = id;
}

final homeTabProvider = NotifierProvider<HomeTabNotifier, String>(
  HomeTabNotifier.new,
);

/// The places beside the chats that this device has; none without a bar.
List<HomeTab> homeTabs(WidgetRef ref) => [
  if (ref.watch(inboxLayoutProvider).tabs)
    for (final place in leadingPlaces(ref))
      HomeTab(
        id: place.id,
        icon: place.icon,
        label: place.label,
        page: place.page,
        leading: true,
      ),
  for (final shortcut in ref.watch(inboxLayoutProvider).places)
    if (ref.watch(inboxLayoutProvider).tabs && shortcut.availableIn(ref))
      HomeTab(
        id: shortcut.id,
        icon: shortcut.icon,
        label: shortcut == InboxShortcut.todo
            ? (context) => context.l10n.homeTabTodos
            : shortcut.label,
        page: (_) => shortcut.page!,
      ),
];

/// The floating bar, for whichever page is under it.
class HomeNavBar extends ConsumerWidget {
  const HomeNavBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final current = ref.watch(homeTabProvider);
    WeftNavItem item(String id, IconData icon, String label) => WeftNavItem(
      icon: icon,
      label: label,
      selected: id == current,
      onTap: () => ref.read(homeTabProvider.notifier).select(id),
    );
    final tabs = homeTabs(ref);
    return WeftNavBar(
      items: [
        for (final tab in tabs)
          if (tab.leading) item(tab.id, tab.icon, tab.label(context)),
        item(
          kChatsTab,
          Icons.chat_bubble_outline_rounded,
          context.l10n.homeTabChats,
        ),
        for (final tab in tabs)
          if (!tab.leading) item(tab.id, tab.icon, tab.label(context)),
      ],
      actionIcon: Icons.add_rounded,
      actionLabel: context.l10n.inboxNewChatTooltip,
      onAction: () => showNewChatSheet(context, ref),
    );
  }
}

/// The chats, or the tab chosen in the bar in their place. A tab is built
/// when it is first opened and kept from then on, and so are the chats: a
/// list stays where it was scrolled to.
class HomeTabs extends ConsumerStatefulWidget {
  const HomeTabs({super.key, required this.chats});

  /// The chats, with their own [HomeNavBar] over the list.
  final Widget chats;

  @override
  ConsumerState<HomeTabs> createState() => _HomeTabsState();
}

class _HomeTabsState extends ConsumerState<HomeTabs> {
  final _opened = <String>{};

  @override
  Widget build(BuildContext context) {
    final tabs = homeTabs(ref);
    final wanted = ref.watch(homeTabProvider);
    // A tab this device or design does not have is the chats.
    final index = tabs.indexWhere((tab) => tab.id == wanted);
    if (index >= 0) _opened.add(wanted);
    final start = _startOf(leadingPlaces(ref));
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
      canPop: (index < 0 ? kChatsTab : wanted) == start,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) ref.read(homeTabProvider.notifier).select(start);
      },
      child: IndexedStack(
        index: index + 1,
        sizing: StackFit.expand,
        children: [
          TickerMode(
            enabled: index < 0,
            child: ExcludeFocus(excluding: index >= 0, child: widget.chats),
          ),
          for (final (i, tab) in tabs.indexed)
            _opened.contains(tab.id)
                ? TickerMode(
                    enabled: i == index,
                    child: ExcludeFocus(
                      excluding: i != index,
                      child: _TabPage(tab: tab),
                    ),
                  )
                : const SizedBox.shrink(),
        ],
      ),
    );
  }
}

class _TabPage extends StatelessWidget {
  const _TabPage({required this.tab});

  final HomeTab tab;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    // The page ends above the bar, as its own buttons and fields sit at its
    // bottom edge. The keyboard gets the bar's room while something is typed.
    final typing = media.viewInsets.bottom > 0;
    return ColoredBox(
      color: context.colors.surface,
      child: Stack(
        children: [
          Positioned.fill(
            bottom: typing ? 0 : media.padding.bottom + WeftNavBar.extent,
            child: MediaQuery.removePadding(
              context: context,
              removeBottom: !typing,
              child: Builder(builder: tab.page),
            ),
          ),
          if (!typing)
            const Align(alignment: Alignment.bottomCenter, child: HomeNavBar()),
        ],
      ),
    );
  }
}
