part of 'inbox_shell.dart';

/// What the header says to someone opening the app at [now].
String inboxGreeting(AppL10n l10n, DateTime now) => switch (now.hour) {
  >= 5 && < 12 => l10n.greetingMorning,
  >= 12 && < 18 => l10n.greetingAfternoon,
  _ => l10n.greetingEvening,
};

/// Every greeting, for a header that stays as it is through the day.
List<String> inboxGreetings(AppL10n l10n) => [
  l10n.greetingMorning,
  l10n.greetingAfternoon,
  l10n.greetingEvening,
];

/// The to-dos that are late or due soon.
int _dueTodos(WidgetRef ref) {
  final now = ref.watch(clockProvider)();
  return ref.watch(
    todoListProvider.select(
      (items) => items
          .where(
            (item) =>
                !item.done &&
                switch (todoGroupOf(item.due, now: now)) {
                  TodoGroup.overdue || TodoGroup.soon => true,
                  TodoGroup.later || TodoGroup.noDate => false,
                },
          )
          .length,
    ),
  );
}

/// How much waits: the messages, and the to-dos that are late or due soon.
String inboxSummary(AppL10n l10n, WidgetRef ref) {
  final unread = unreadMessageCount(ref);
  final due = _dueTodos(ref);
  if (unread == 0 && due == 0) return l10n.inboxHeaderNothing;
  return [
    if (unread > 0) l10n.inboxHeaderUnread(unread),
    if (due > 0) l10n.inboxHeaderTodos(due),
  ].join(' · ');
}

/// The card over the chat list: a greeting, what waits, the shortcuts and
/// search.
class _InboxHeader extends ConsumerWidget {
  const _InboxHeader({super.key, required this.activeFilter});

  final Set<InboxNetwork> activeFilter;

  /// The doors the header always offers, as an icon or else in the menu —
  /// the menu's from before shortcuts, and the palette that used to sit
  /// beside it — in the order the menu lists them.
  static const _menuDestinations = [
    InboxShortcut.todo,
    InboxShortcut.calendar,
    InboxShortcut.merge,
    InboxShortcut.bridges,
    InboxShortcut.appearance,
    InboxShortcut.settings,
  ];

  /// The menu under a floating bar, where every door that is in neither bar
  /// is in here.
  static const _menuBesideBar = [
    InboxShortcut.search,
    InboxShortcut.todo,
    InboxShortcut.calendar,
    InboxShortcut.companion,
    InboxShortcut.saved,
    InboxShortcut.scheduled,
    InboxShortcut.merge,
    InboxShortcut.bridges,
    InboxShortcut.appearance,
    InboxShortcut.settings,
  ];

  /// How wide [text] draws on one line in [style], at the reader's text size
  /// and in their language's script.
  static double _textWidth(
    BuildContext context,
    String text,
    TextStyle? style,
  ) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      maxLines: 1,
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final badges = ref.watch(inboxMenuBadgesProvider);
    // Once the first sync is in, ask the bridges how their sign-ins are, so
    // the menu can say which networks need attention.
    ref.listen(catchingUpProvider, (previous, next) {
      if (next.value == false && previous?.value != false) {
        unawaited(ref.read(signedOutNetworksProvider.notifier).checkAll());
      }
    });
    final titleSetting = ref.watch(inboxTitleProvider);
    // A network filter is state the reader set and has to be able to see, so
    // it names itself over a custom title; "icons only" means only icons.
    final String? title = switch (titleSetting.mode) {
      InboxTitleMode.hidden => null,
      _ when activeFilter.isNotEmpty =>
        activeFilter.map((n) => n.label).join(' · '),
      InboxTitleMode.custom => titleSetting.text,
      InboxTitleMode.standard => inboxGreeting(
        context.l10n,
        ref.watch(clockProvider)(),
      ),
    };
    final titleStyle = context.text.headlineSmall?.copyWith(
      color: WeftHeroCard.inkOf(context).ink,
      fontWeight: FontWeight.w700,
      letterSpacing: -0.5,
    );
    final largeType = WeftHeroCard.largeType(context);
    final search = context.design.hero.search;
    final bar = ref.watch(inboxLayoutProvider).bar;
    final places = bar == null
        ? const <String, HomeTab>{}
        : {for (final tab in homeTabs(ref)) tab.id: tab};
    final pinned = [
      for (final s
          in bar == null
              ? ref.watch(inboxShortcutsProvider)
              : ref.watch(homeBarProvider(bar)).top)
        if (s.availableIn(ref)) s,
    ];
    // Large type has a round button of its own for search, at the end.
    final roundSearch =
        largeType != null &&
        (bar == null || pinned.contains(InboxShortcut.search));
    if (largeType != null) pinned.remove(InboxShortcut.search);
    // Search is found where it was, however many icons are beside it.
    final keepsSearch =
        largeType == null &&
        search == WeftHeroSearch.button &&
        pinned.contains(InboxShortcut.search);
    final webShown = ref.watch(sennitWebIndicatorShownProvider);
    // The inbox draws from the local database the moment the app opens; until
    // the first sync of this run lands, what it shows is last run's state.
    // This is the only thing that says so.
    final catchingUp = ref.watch(catchingUpProvider).value ?? false;
    final String? line = catchingUp
        ? context.l10n.inboxCatchingUp
        : titleSetting.mode == InboxTitleMode.hidden
        ? null
        : largeType == null
        ? inboxSummary(context.l10n, ref)
        : switch (_dueTodos(ref)) {
            0 => null,
            final due => context.l10n.inboxHeaderTodos(due),
          };
    // Large type says what waits rather than greet; words and networks the
    // reader chose still come first.
    final List<String> lines = largeType == null || title == null
        ? const []
        : _largeLines(
            context.l10n,
            ref,
            own:
                titleSetting.mode == InboxTitleMode.standard &&
                    activeFilter.isEmpty
                ? null
                : title,
          );

    return WeftHeroCard(
      key: const ValueKey('inbox-header'),
      builder: (_, hero) => LayoutBuilder(
        builder: (_, constraints) {
          // Like a browser's extension icons: as many as the row has room
          // for, in the user's order, and the rest wait in "More".
          final titleWidth = title == null
              ? null
              : lines.isEmpty
              ? _textWidth(context, title, titleStyle)
              : lines
                    .map((line) => _textWidth(context, line, largeType))
                    .reduce(math.max);
          // The greeting changes with the hour, the icons beside it must not:
          // they get the room the shortest leaves, and a longer one draws a
          // little smaller.
          final greets =
              lines.isEmpty &&
              titleSetting.mode == InboxTitleMode.standard &&
              activeFilter.isEmpty;
          final greetings = greets
              ? [
                  for (final words in inboxGreetings(context.l10n))
                    _textWidth(context, words, titleStyle),
                ]
              : null;
          // In large text a greeting is wider than its share of the row: it
          // then goes under the icons, where it can wrap.
          final under =
              titleWidth != null &&
              MediaQuery.textScalerOf(context).scale(10) > 13 &&
              (greetings?.reduce(math.max) ?? titleWidth) >
                  constraints.maxWidth * kInboxTitleMaxShare;
          final fit = inboxShortcutsThatFit(
            width: constraints.maxWidth,
            count: pinned.length - (keepsSearch ? 1 : 0),
            titleWidth: under
                ? null
                : greetings?.reduce(math.min) ?? titleWidth,
            reserved:
                (webShown ? kInboxShortcutExtent : 0) +
                (keepsSearch ? kInboxShortcutExtent : 0) +
                (roundSearch ? kInboxShortcutExtent + WeftSpace.xs : 0),
          );
          bool kept(InboxShortcut s) =>
              keepsSearch && s == InboxShortcut.search;
          final fitting = pinned.where((s) => !kept(s)).take(fit).toSet();
          final shown = [
            for (final s in pinned)
              if (kept(s) || fitting.contains(s)) s,
          ];
          final destinations = bar == null ? _menuDestinations : _menuBesideBar;
          bool inMenu(InboxShortcut s) =>
              !shown.contains(s) &&
              !places.containsKey(s.id) &&
              !(roundSearch && s == InboxShortcut.search);
          final menuDoors = <InboxShortcut>[
            for (final s in destinations)
              if (inMenu(s) && s.availableIn(ref)) s,
            for (final s in pinned)
              if (inMenu(s) &&
                  !destinations.contains(s) &&
                  s != InboxShortcut.archived)
                s,
          ];
          final archiveInMenu = inMenu(InboxShortcut.archived);
          final pending =
              (archiveInMenu &&
                  !ref.watch(showArchivedProvider) &&
                  (badges['archived'] ?? 0) > 0) ||
              menuDoors.any(
                (s) => s.badgeKey != null && (badges[s.badgeKey] ?? 0) > 0,
              );
          final type = lines.isEmpty
              ? null
              : _LargeTitle(lines: lines, style: largeType!);
          final row = Row(
            crossAxisAlignment: type == null
                ? CrossAxisAlignment.center
                : CrossAxisAlignment.start,
            children: [
              if (type != null && !under)
                Expanded(child: type)
              else if (title != null && !under)
                Expanded(
                  child: greets
                      ? FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: AlignmentDirectional.centerStart,
                          child: Text(title, style: titleStyle, maxLines: 1),
                        )
                      : Text(
                          title,
                          style: titleStyle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                )
              else
                const Spacer(),
              SennitWebIndicator(color: hero.ink),
              for (final s in shown)
                InboxShortcutButton(
                  shortcut: s,
                  color: hero.ink,
                  tooltip: kept(s) ? context.l10n.inboxSearchAll : null,
                  // In both bars it is one place, not a page over it.
                  onPressed: switch (places[s.id]) {
                    final tab? => () => HomeTabs.open(context, ref, tab),
                    null => null,
                  },
                ),
              PopupMenuButton<String>(
                tooltip: context.l10n.commonMore,
                iconColor: hero.ink,
                icon: InboxMenuIcon(pending: pending, dot: hero.ink),
                onOpened: () => unawaited(
                  ref.read(signedOutNetworksProvider.notifier).checkAll(),
                ),
                onSelected: (choice) {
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
                    case 'archived':
                      ref.read(showArchivedProvider.notifier).toggle();
                    default:
                      InboxShortcut.byId(choice)?.open(context, ref);
                  }
                },
                // The things you do *to the inbox*, then the doors not
                // pinned to the header — every one of them, so a shortcut
                // the row has no room for is still one tap behind "More".
                // Configuration has a screen of its own.
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: 'select',
                    child: Text(context.l10n.inboxMenuSelect),
                  ),
                  PopupMenuItem(
                    value: 'read_all',
                    child: Text(context.l10n.inboxMenuMarkAllRead),
                  ),
                  if (archiveInMenu)
                    PopupMenuItem(
                      value: 'archived',
                      // The one entry in this menu that is a *state* rather
                      // than a destination. Its label changes between two
                      // sentences and nothing said which of them was
                      // currently true, so a reader could not tell "you are
                      // looking at archived chats" from "you can look at
                      // archived chats".
                      child: Semantics(
                        checked: ref.watch(showArchivedProvider),
                        child: InboxMenuLabel(
                          label: ref.watch(showArchivedProvider)
                              ? context.l10n.inboxMenuShowActive
                              : context.l10n.inboxMenuShowArchived,
                          // Looking at the archive already shows its unread.
                          count: ref.watch(showArchivedProvider)
                              ? 0
                              : badges['archived']!,
                        ),
                      ),
                    ),
                  for (final s in menuDoors)
                    PopupMenuItem(
                      value: s.id,
                      child: InboxMenuLabel(
                        label: s.label(context),
                        count: s.badgeKey == null ? 0 : badges[s.badgeKey]!,
                        urgent: s == InboxShortcut.bridges,
                      ),
                    ),
                ],
              ),
              if (roundSearch) ...[
                const SizedBox(width: WeftSpace.xs),
                _SearchField(hero: hero, round: true),
              ],
            ],
          );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              row,
              if (under && type != null)
                type
              else if (under)
                Text(
                  title!,
                  style: titleStyle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              if (line != null)
                Padding(
                  padding: EdgeInsetsDirectional.only(
                    end: WeftSpace.sm,
                    top: largeType == null ? 0 : WeftSpace.xs,
                  ),
                  child: Text(
                    line,
                    style: context.text.bodyMedium?.copyWith(color: hero.ink),
                  ),
                ),
              if (search == WeftHeroSearch.field && largeType == null) ...[
                const SizedBox(height: WeftSpace.md),
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: WeftSpace.sm),
                  child: _SearchField(hero: hero),
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}

/// The header as it is on the chat list, for the settings' picture of it.
class InboxHeaderPreview extends StatelessWidget {
  const InboxHeaderPreview({super.key});

  @override
  Widget build(BuildContext context) => const _InboxHeader(activeFilter: {});
}

/// The header's lines in large type: the first loud, the others quieter.
List<String> _largeLines(AppL10n l10n, WidgetRef ref, {String? own}) {
  final unread = unreadMessageCount(ref);
  final fresh = unread == 0
      ? l10n.inboxHeaderNothingNew
      : l10n.inboxHeaderNew(unread);
  return [
    ?own,
    fresh,
    if (own == null && unread > 0)
      l10n.inboxHeaderInChats(
        ref.watch(unreadChatCountProvider) +
            (ref.watch(companionUnreadProvider) > 0 ? 1 : 0),
      ),
  ];
}

class _LargeTitle extends StatelessWidget {
  const _LargeTitle({required this.lines, required this.style});

  final List<String> lines;
  final TextStyle style;

  @override
  Widget build(BuildContext context) => MergeSemantics(
    child: Semantics(
      header: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (i, line) in lines.indexed)
            Text(
              line,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: i == 0
                  ? style
                  : style.copyWith(color: context.colors.onSurfaceVariant),
            ),
        ],
      ),
    ),
  );
}

class _SearchField extends StatelessWidget {
  const _SearchField({this.hero, this.round = false});

  /// A round button with only the magnifier, beside a header in large type.
  final bool round;

  /// The card the field is set into. Null for the page.
  final WeftHeroInk? hero;

  @override
  Widget build(BuildContext context) {
    // A tap-through rather than an inline field: search deserves its own
    // screen, with filters and result provenance.
    //
    // Which is exactly why it must not *announce* itself as a text field. An
    // `InputDecorator` is a field's clothing with no field inside it, so a
    // reader was told to type somewhere that cannot take typing. It is a
    // button, and what it does is open a screen.
    void open() => Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => const SearchScreen()));

    // `WeftFocusable` rather than a bare `Semantics`, because excluding the
    // subtree — which is what removes the phantom text field — takes the
    // `InkWell`'s *focus* semantics with it as well as its tap. Tab still
    // stopped here and the node it stopped on had no name, so the one control
    // between the rail and the list was a silent stop on the way past. The
    // shared widget carries the label, the focus node, the ring and
    // Enter/Space together, which is the point of it.
    final hero = this.hero;
    if (round) {
      return WeftFocusable(
        onTap: open,
        label: context.l10n.inboxSearchAll,
        shape: BoxShape.circle,
        child: Tooltip(
          message: context.l10n.inboxSearchAll,
          excludeFromSemantics: true,
          child: Container(
            width: kInboxShortcutExtent,
            height: kInboxShortcutExtent,
            decoration: BoxDecoration(
              color: hero?.field,
              shape: BoxShape.circle,
              border: MediaQuery.highContrastOf(context)
                  ? Border.all(color: context.colors.onSurface)
                  : null,
            ),
            child: Icon(Icons.search_rounded, size: 22, color: hero?.ink),
          ),
        ),
      );
    }
    return WeftFocusable(
      onTap: open,
      ringColor: hero?.ink,
      label: context.l10n.inboxSearchAll,
      borderRadius: WeftRadius.allMd,
      child: Tooltip(
        message: context.l10n.inboxSearchAll,
        excludeFromSemantics: true,
        child: InkWell(
          borderRadius: WeftRadius.allMd,
          // The ripple stays; the focus does not. Two focusables over the same
          // box would be two Tab stops on one control, and the ring belongs to
          // the one that carries the name.
          canRequestFocus: false,
          onTap: open,
          child: InputDecorator(
            decoration: InputDecoration(
              hintText: context.l10n.inboxSearchAll,
              hintMaxLines: 1,
              // The fill alone does not set it off from a flat card.
              enabledBorder: hero != null && MediaQuery.highContrastOf(context)
                  ? OutlineInputBorder(
                      borderRadius: WeftRadius.allMd,
                      borderSide: BorderSide(color: hero.ink),
                    )
                  : null,
              hintStyle: hero == null ? null : TextStyle(color: hero.ink),
              fillColor: hero?.field,
              prefixIcon: Icon(
                Icons.search_rounded,
                size: 20,
                color: hero?.ink,
              ),
            ),
            // Without this the hint is never painted: `isEmpty` defaults to
            // false, which tells the decorator the field it is dressing has
            // content, and a hint over content would be unreadable. There is no
            // field and no content, so the box drew a magnifier and nothing
            // else — the placeholder was in the tree at zero opacity, which is
            // why the contrast sweep found a run of 16dp text at 1:1.
            isEmpty: true,
            child: const SizedBox(height: 20),
          ),
        ),
      ),
    );
  }
}

/// The rail's networks as a row of chips, with what is unread on each.
/// Nothing with fewer than two networks, where there is nothing to choose.
class InboxNetworkChips extends ConsumerWidget {
  const InboxNetworkChips({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final networks = ref.watch(availableNetworksProvider);
    if (networks.length < 2) return const SizedBox.shrink();
    final chosen = ref.watch(networkFilterProvider);
    final unread = ref.watch(unreadByNetworkProvider);
    final headers = ref.watch(mediaHeadersProvider);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: WeftSpace.lg),
      child: _ChipStrip(
        children: [
          for (final network in networks)
            FilterChip(
              avatar: ExcludeSemantics(
                child: NetworkGlyph.entry(
                  network,
                  size: 18,
                  imageHeaders: headers,
                ),
              ),
              label: Text(switch (unread[network] ?? 0) {
                0 => network.label,
                final count => '${network.label} $count',
              }),
              selected: chosen.contains(network),
              showCheckmark: false,
              visualDensity: VisualDensity.compact,
              onSelected: (_) =>
                  ref.read(networkFilterProvider.notifier).toggle(network),
            ),
        ],
      ),
    );
  }
}

/// The greeting and the counts on their own, for the Mac's list: there the
/// shortcuts and search are in the window's toolbar and sidebar.
class InboxGreetingCard extends ConsumerWidget {
  const InboxGreetingCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final setting = ref.watch(inboxTitleProvider);
    if (setting.mode == InboxTitleMode.hidden) return const SizedBox.shrink();
    final l10n = context.l10n;
    return WeftHeroCard(
      margin: const EdgeInsets.all(WeftSpace.sm),
      padding: const EdgeInsets.symmetric(
        horizontal: WeftSpace.md,
        vertical: WeftSpace.sm,
      ),
      builder: (_, hero) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            setting.mode == InboxTitleMode.custom
                ? setting.text
                : inboxGreeting(l10n, ref.watch(clockProvider)()),
            style: context.text.titleMedium?.copyWith(
              color: hero.ink,
              fontWeight: FontWeight.w700,
            ),
          ),
          Text(
            inboxSummary(l10n, ref),
            style: context.text.bodySmall?.copyWith(color: hero.ink),
          ),
        ],
      ),
    );
  }
}

/// Slides the search field back in over [child] while the reader scrolls up
/// and the header, which holds the real one, is out of sight.
class _FloatingSearch extends StatefulWidget {
  const _FloatingSearch({required this.header, required this.child});

  /// The header's key. Null while there is no header, and then no search.
  final GlobalKey? header;
  final Widget child;

  @override
  State<_FloatingSearch> createState() => _FloatingSearchState();
}

class _FloatingSearchState extends State<_FloatingSearch> {
  bool _shown = false;

  bool _onScroll(ScrollNotification notification) {
    if (notification.depth != 0 ||
        notification.metrics.axis != Axis.vertical ||
        widget.header == null) {
      return false;
    }
    // Scrolled out of the cache, the header has no size left to ask for.
    final header = widget.header!.currentContext?.size?.height ?? 0;
    final gone = notification.metrics.pixels > header;
    final shown = switch (notification) {
      UserScrollNotification(direction: ScrollDirection.reverse) => false,
      UserScrollNotification(direction: ScrollDirection.forward) => gone,
      _ => _shown && gone,
    };
    if (shown != _shown) setState(() => _shown = shown);
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final shown = _shown && widget.header != null;
    return NotificationListener<ScrollNotification>(
      onNotification: _onScroll,
      child: Stack(
        children: [
          widget.child,
          PositionedDirectional(
            top: 0,
            start: 0,
            end: 0,
            child: ClipRect(
              child: AnimatedSlide(
                offset: shown ? Offset.zero : const Offset(0, -1),
                duration: context.motion.fast,
                curve: Curves.easeOutCubic,
                // Off screen it is off the keyboard's path and a reader's too.
                child: ExcludeFocus(
                  excluding: !shown,
                  child: ExcludeSemantics(
                    excluding: !shown,
                    child: IgnorePointer(
                      ignoring: !shown,
                      child: ColoredBox(
                        color: context.colors.surface,
                        child: const Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: WeftSpace.lg,
                            vertical: WeftSpace.sm,
                          ),
                          child: _SearchField(),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
