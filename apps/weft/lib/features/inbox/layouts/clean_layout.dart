import 'package:flutter/material.dart';
import 'package:weft_design/weft_design.dart';

import '../../../app/inbox_shortcuts.dart';
import '../inbox_layout.dart';
import 'clean_favourites.dart';

/// No rail: the greeting, the favourites and the networks on the page, and
/// the conversations on a sheet of their own that scrolls up over it.
class CleanInboxLayout extends InboxLayout {
  const CleanInboxLayout();

  @override
  bool get rail => false;

  @override
  HomeBar get bar =>
      const HomeBar(id: 'clean', places: [kChatsTab, 'calendar', 'todo']);

  /// On the page.
  @override
  List<Widget> above(BuildContext context, InboxParts parts) => [
    parts.header,
    CleanFavourites(parts: parts),
    parts.networks,
    const SizedBox(height: WeftSpace.md),
  ];

  /// At the head of the sheet, in the order the rail's layout has them.
  List<Widget> _onSheet(InboxParts parts) => [
    parts.filters,
    parts.archiveNote,
    parts.requests,
    parts.threads,
    parts.companion,
  ];

  @override
  List<Widget> slivers(
    BuildContext context,
    InboxParts? parts,
    List<Widget> chats,
  ) {
    final sheet = context.colors.surfaceContainerLowest;
    // Where the sheet is as black as the page, or nearly, its edge shows it.
    final edged =
        MediaQuery.highContrastOf(context) || sheet == context.colors.surface;
    return [
      if (parts != null) ...super.slivers(context, parts, const []),
      WeftGround(
        color: sheet,
        child: DecoratedSliver(
          decoration: BoxDecoration(
            color: sheet,
            borderRadius: const BorderRadius.vertical(top: WeftRadius.xl),
            border: edged ? Border.all(color: context.palette.border) : null,
          ),
          sliver: SliverMainAxisGroup(
            slivers: [
              const SliverToBoxAdapter(child: SizedBox(height: WeftSpace.sm)),
              if (parts != null)
                for (final part in _onSheet(parts))
                  SliverToBoxAdapter(child: part),
              ...chats,
              // Down to the window's edge under a short list.
              const SliverFillRemaining(
                hasScrollBody: false,
                child: SizedBox.shrink(),
              ),
            ],
          ),
        ),
      ),
    ];
  }
}
