part of 'inbox_shell.dart';

/// The quick filters and the labels as words in one line, with a line under
/// the ones that apply: [_FilterRows] for a design that has them so.
class InboxFilterTabs extends ConsumerWidget {
  const InboxFilterTabs({
    super.key,
    required this.activeFilter,
    required this.arrange,
  });

  final Set<InboxNetwork> activeFilter;

  /// The layout's say in the row: [InboxLayout.filters].
  final List<Widget> Function(List<Widget> tabs) arrange;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final quick = ref.watch(inboxQuickFilterProvider);
    final archived = ref.watch(showArchivedProvider);
    final snoozed = ref.watch(showSnoozedProvider);
    final snoozedCount = ref.watch(
      snoozeViewProvider.select((v) => v.active.length),
    );
    ref.watch(chatLabelsProvider);
    final labels = ref.read(chatLabelsProvider.notifier).all;
    final label = ref.watch(labelFilterProvider);
    final offDuty = ref.watch(hiddenLabelsProvider);

    void showAll() {
      if (quick != null) {
        ref.read(inboxQuickFilterProvider.notifier).toggle(quick);
      }
      if (label != null) ref.read(labelFilterProvider.notifier).select(label);
      if (archived) ref.read(showArchivedProvider.notifier).toggle();
      if (snoozed) ref.read(showSnoozedProvider.notifier).toggle();
      ref.read(networkFilterProvider.notifier).clear();
    }

    final tabs = arrange([
      _FilterTab(
        label: l10n.inboxFilterAll,
        // The networks have chips of their own, which say so themselves.
        selected: quick == null && label == null && !archived && !snoozed,
        onTap: showAll,
      ),
      for (final (value, name) in [
        (InboxQuickFilter.unread, l10n.inboxFilterUnread),
        (InboxQuickFilter.groups, l10n.inboxFilterGroups),
        (InboxQuickFilter.people, l10n.inboxFilterPeople),
        (InboxQuickFilter.needsReply, l10n.inboxFilterNeedsReply),
        (InboxQuickFilter.drafts, l10n.inboxFilterDrafts),
      ])
        _FilterTab(
          label: name,
          selected: quick == value,
          onTap: () =>
              ref.read(inboxQuickFilterProvider.notifier).toggle(value),
        ),
      _FilterTab(
        label: l10n.inboxFilterArchived,
        icon: Icons.archive_outlined,
        selected: archived,
        onTap: () => ref.read(showArchivedProvider.notifier).toggle(),
      ),
      if (snoozedCount > 0 || snoozed)
        _FilterTab(
          label: l10n.inboxFilterSnoozed,
          icon: Icons.snooze_rounded,
          selected: snoozed,
          onTap: () => ref.read(showSnoozedProvider.notifier).toggle(),
        ),
      for (final name in labels)
        _FilterTab(
          label: name,
          icon: offDuty.contains(name) ? Icons.bedtime_outlined : null,
          iconLabel: l10n.labelOffDutyHint,
          selected: label == name,
          onTap: () => ref.read(labelFilterProvider.notifier).select(name),
          // The label's active hours, as on its chip.
          onLongPress: () => openLabelSchedule(context, name),
        ),
      if (activeFilter.isNotEmpty)
        _FilterTab(
          label: l10n.inboxClearNetworkFilter,
          icon: Icons.close_rounded,
          selected: false,
          onTap: () => ref.read(networkFilterProvider.notifier).clear(),
        ),
    ]);

    const padding = EdgeInsets.symmetric(horizontal: WeftSpace.sm);
    // As with the chips: no sideways strip for a mouse, which cannot swipe it.
    if (context.hasPointer) {
      return Padding(
        padding: padding,
        child: Wrap(children: tabs),
      );
    }
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: padding,
      child: Row(children: tabs),
    );
  }
}

class _FilterTab extends StatefulWidget {
  const _FilterTab({
    required this.label,
    this.icon,
    this.iconLabel,
    required this.selected,
    required this.onTap,
    this.onLongPress,
  });

  final String label;
  final IconData? icon;

  /// What the icon says that the word does not.
  final String? iconLabel;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  State<_FilterTab> createState() => _FilterTabState();
}

class _FilterTabState extends State<_FilterTab> {
  @override
  void initState() {
    super.initState();
    if (widget.selected) _reveal();
  }

  @override
  void didUpdateWidget(_FilterTab old) {
    super.didUpdateWidget(old);
    if (widget.selected && !old.selected) _reveal();
  }

  /// Scrolls the strip, and only it, until the chosen word is in view: the
  /// last filter comes back with the app, and may be past the edge.
  void _reveal() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!mounted) return;
    final strip = Scrollable.maybeOf(context, axis: Axis.horizontal);
    final box = context.findRenderObject();
    if (strip == null || box == null) return;
    unawaited(
      strip.position.ensureVisible(
        box,
        alignment: 0.5,
        duration: context.motion.fast,
      ),
    );
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final selected = widget.selected;
    final ink = selected ? colors.onSurface : colors.onSurfaceVariant;
    return WeftFocusable(
      label: semanticsSentence([
        widget.label,
        if (widget.icon != null) ?widget.iconLabel,
      ]),
      selected: selected,
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      ringInset: 0,
      borderRadius: WeftRadius.allSm,
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          minWidth: kWeftMinTapTarget,
          minHeight: kWeftMinTapTarget,
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: WeftSpace.sm),
          child: Center(
            widthFactor: 1,
            heightFactor: 1,
            child: IntrinsicWidth(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (widget.icon case final icon?) ...[
                        Icon(icon, size: 16, color: ink),
                        const SizedBox(width: WeftSpace.xs),
                      ],
                      Text(
                        widget.label,
                        style: context.text.titleSmall?.copyWith(
                          color: ink,
                          fontWeight: selected
                              ? FontWeight.w700
                              : FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: WeftSpace.xxs),
                  AnimatedContainer(
                    duration: context.motion.fast,
                    height: 3,
                    decoration: BoxDecoration(
                      color: selected
                          ? context.todoColors.heroEdgeOn(
                              WeftGround.of(context),
                            )
                          : Colors.transparent,
                      borderRadius: WeftRadius.pill,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
