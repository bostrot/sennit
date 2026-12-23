import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';

import '../../../app/inbox_shortcuts.dart';
import '../../../app/labels.dart';
import '../../../app/localisation.dart';
import '../../../app/providers.dart';
import '../../../app/snooze.dart';
import '../inbox_layout.dart';
import 'bold_unread_cards.dart';

/// Large type, then what is unread as cards, and pills for the filters, with
/// the networks behind one of them: there is no rail.
class BoldInboxLayout extends InboxLayout {
  const BoldInboxLayout();

  @override
  bool get rail => false;

  @override
  bool get tabs => true;

  @override
  List<InboxShortcut> get places => const [
    InboxShortcut.calendar,
    InboxShortcut.todo,
    InboxShortcut.companion,
  ];

  /// The networks come where a phone still shows them: behind every other
  /// filter nobody would find them.
  @override
  List<Widget> filters(List<Widget> chips) => [
    const _AllPill(),
    ...chips.take(2),
    const _NetworksPill(),
    ...chips.skip(2),
  ];

  @override
  List<Widget> above(BuildContext context, InboxParts parts) => [
    parts.header,
    Padding(
      padding: const EdgeInsetsDirectional.only(top: WeftSpace.xs),
      child: parts.status,
    ),
    BoldUnreadCards(chats: parts.chats, open: parts.open, peek: parts.peek),
    _Pills(child: parts.filters),
    _Networks(child: _Pills(child: parts.networks)),
    parts.archiveNote,
    parts.requests,
    parts.threads,
    parts.companion,
  ];
}

/// Filter chips as outlined pills, the chosen one inverted.
class _Pills extends StatelessWidget {
  const _Pills({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    // The loudest pair of the theme: ink on paper in the light, and the
    // accent in the dark, like the user's own messages.
    final fill = context.palette.ownBubble;
    final ink = context.palette.ownBubbleText;
    final label = context.text.labelLarge?.copyWith(
      fontSize: 13,
      fontWeight: FontWeight.w600,
    );
    return ChipTheme(
      data: ChipTheme.of(context).copyWith(
        color: WidgetStateProperty.resolveWith(
          (states) =>
              states.contains(WidgetState.selected) ? fill : colors.surface,
        ),
        labelStyle: label?.copyWith(
          color: WidgetStateColor.resolveWith(
            (states) =>
                states.contains(WidgetState.selected) ? ink : colors.onSurface,
          ),
        ),
        iconTheme: IconThemeData(size: 16, color: colors.onSurface),
        checkmarkColor: ink,
        showCheckmark: false,
        shape: const StadiumBorder(),
        side: WidgetStateBorderSide.resolveWith(
          (states) => BorderSide(
            color: states.contains(WidgetState.selected)
                ? fill
                : MediaQuery.highContrastOf(context)
                ? colors.onSurface
                : colors.outlineVariant,
          ),
        ),
      ),
      child: child,
    );
  }
}

/// Everything, which is what is shown while no other filter is chosen.
class _AllPill extends ConsumerWidget {
  const _AllPill();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return FilterChip(
      label: Text(context.l10n.inboxFilterAll),
      selected: isInboxUnfiltered(ref),
      visualDensity: VisualDensity.compact,
      onSelected: (_) {
        if (ref.read(inboxQuickFilterProvider) case final quick?) {
          ref.read(inboxQuickFilterProvider.notifier).toggle(quick);
        }
        if (ref.read(labelFilterProvider) case final label?) {
          ref.read(labelFilterProvider.notifier).select(label);
        }
        if (ref.read(showArchivedProvider)) {
          ref.read(showArchivedProvider.notifier).toggle();
        }
        if (ref.read(showSnoozedProvider)) {
          ref.read(showSnoozedProvider.notifier).toggle();
        }
        ref.read(networkFilterProvider.notifier).clear();
      },
    );
  }
}

/// Whether the row of networks is open.
class _NetworksOpen extends Notifier<bool> {
  @override
  bool build() => false;

  void toggle() => state = !state;
}

final _networksOpenProvider = NotifierProvider<_NetworksOpen, bool>(
  _NetworksOpen.new,
);

/// Opens the networks in a row under the filters. Named after the ones
/// chosen, so a closed row does not hide that there is a filter.
class _NetworksPill extends ConsumerWidget {
  const _NetworksPill();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(availableNetworksProvider).length < 2) {
      return const SizedBox.shrink();
    }
    final chosen = ref.watch(networkFilterProvider);
    final open = ref.watch(_networksOpenProvider);
    final ink = chosen.isEmpty
        ? context.colors.onSurface
        : context.palette.ownBubbleText;
    return Semantics(
      expanded: open,
      child: FilterChip(
        label: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              chosen.isEmpty
                  ? context.l10n.inboxFilterNetworks
                  : chosen.map((n) => n.label).join(', '),
            ),
            const SizedBox(width: WeftSpace.xxs),
            Icon(
              open ? Icons.expand_less_rounded : Icons.expand_more_rounded,
              size: 16,
              color: ink,
            ),
          ],
        ),
        selected: chosen.isNotEmpty,
        visualDensity: VisualDensity.compact,
        onSelected: (_) => ref.read(_networksOpenProvider.notifier).toggle(),
      ),
    );
  }
}

class _Networks extends ConsumerWidget {
  const _Networks({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) => AnimatedSize(
    duration: context.motion.fast,
    curve: context.motion.standard,
    alignment: AlignmentDirectional.topStart,
    child: ref.watch(_networksOpenProvider)
        ? Padding(
            padding: const EdgeInsetsDirectional.only(bottom: WeftSpace.sm),
            child: child,
          )
        : const SizedBox(width: double.infinity),
  );
}

/// Whether the inbox shows everything it has.
bool isInboxUnfiltered(WidgetRef ref) =>
    ref.watch(inboxQuickFilterProvider) == null &&
    ref.watch(labelFilterProvider) == null &&
    !ref.watch(showArchivedProvider) &&
    !ref.watch(showSnoozedProvider) &&
    ref.watch(networkFilterProvider).isEmpty;
