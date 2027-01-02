import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/inbox_shortcuts.dart';
import '../../app/settings.dart';
import '../../services/status/status_feed.dart';
import 'layouts/layouts.dart';

/// The parts of the inbox, made once by its shell. A layout places them and
/// does not build its own.
@immutable
class InboxParts {
  const InboxParts({
    required this.header,
    required this.status,
    required this.statusAfter,
    required this.statusMenu,
    required this.filters,
    required this.networks,
    required this.archiveNote,
    required this.requests,
    required this.threads,
    required this.companion,
    required this.chats,
    required this.open,
    required this.peek,
  });

  /// The greeting, what waits, the shortcuts, the menu and search.
  final Widget header;

  /// The rings of people with a status.
  final Widget status;

  /// The same rings behind others in one row, which scrolls as a whole. The
  /// row is there while either is.
  /// Whoever's chat is in `except` is left out, for a layout that shows their
  /// status some other way.
  final Widget Function(List<Widget> before, {Set<String> except}) statusAfter;

  /// What holding someone with a status offers: the status, a look into the
  /// chat, and hiding their statuses. It opens at the given context's box.
  final void Function(BuildContext at, Chat chat, StatusEntry status)
  statusMenu;

  /// The quick filters and the labels.
  final Widget filters;

  /// The networks as chips, for a layout without the rail.
  final Widget networks;

  /// What the update moved to the archive, until it is closed.
  final Widget archiveNote;

  /// The rows for message requests, waiting threads and the AI companion.
  /// Each draws nothing while it has nothing.
  final Widget requests;
  final Widget threads;
  final Widget companion;

  /// The conversations below, as filtered, for something drawn from them.
  final List<Chat> chats;

  /// Opens one, as a tap on its row does.
  final ValueChanged<Chat> open;

  /// Shows one without reading it, as holding its row does.
  final ValueChanged<Chat> peek;
}

/// How a design arranges the inbox on a touch surface. The Mac's window is
/// the platform's and has none.
///
/// Everything the inbox can do is in [InboxParts]; a layout has to place all
/// of it, and `design_matrix_test.dart` checks that it did.
abstract class InboxLayout {
  const InboxLayout();

  /// Whether the networks stand in the rail at the window's edge. A layout
  /// without it places [InboxParts.networks].
  bool get rail => true;

  /// The floating bar with the app's places and the button for a new chat.
  /// Null for a layout without one. The user arranges what is in it; see
  /// [homeBarProvider].
  HomeBar? get bar => null;

  /// Whether there is a floating bar.
  bool get tabs => bar != null;

  /// The ids of features' places before the chats, in a Mac's sidebar. The
  /// app starts there.
  List<String> get leading => bar?.features ?? const [];

  /// The row of quick filters from its [chips]: unread, groups, people and
  /// so on. A layout may add its own between them and has to keep them all.
  List<Widget> filters(List<Widget> chips) => chips;

  /// What scrolls above the conversations, from the top.
  List<Widget> above(BuildContext context, InboxParts parts);

  /// The whole of what scrolls: [above] and the conversations, [chats], under
  /// it. [parts] is null while conversations are being selected, when only
  /// they are shown.
  List<Widget> slivers(
    BuildContext context,
    InboxParts? parts,
    List<Widget> chats,
  ) => [
    if (parts != null)
      for (final part in above(context, parts)) SliverToBoxAdapter(child: part),
    ...chats,
  ];
}

/// The layout of the design in use.
final inboxLayoutProvider = Provider<InboxLayout>(
  (ref) => inboxLayoutOf(ref.watch(appearanceProvider.select((a) => a.design))),
);
