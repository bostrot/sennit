import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/inbox_shortcuts.dart';
import '../../app/settings.dart';
import 'layouts/layouts.dart';

/// The parts of the inbox, made once by its shell. A layout places them and
/// does not build its own.
@immutable
class InboxParts {
  const InboxParts({
    required this.header,
    required this.status,
    required this.filters,
    required this.networks,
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

  /// The quick filters and the labels.
  final Widget filters;

  /// The networks as chips, for a layout without the rail.
  final Widget networks;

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

  /// Whether the app's places are in a floating bar, which then also holds
  /// the button for a new chat.
  bool get tabs => false;

  /// The places in that bar beside the chats, where this device has them.
  List<InboxShortcut> get places => const [
    InboxShortcut.calendar,
    InboxShortcut.todo,
  ];

  /// The row of quick filters from its [chips]: unread, groups, people and
  /// so on. A layout may add its own between them and has to keep them all.
  List<Widget> filters(List<Widget> chips) => chips;

  /// What scrolls above the conversations, from the top.
  List<Widget> above(BuildContext context, InboxParts parts);
}

/// The layout of the design in use.
final inboxLayoutProvider = Provider<InboxLayout>(
  (ref) => inboxLayoutOf(ref.watch(appearanceProvider.select((a) => a.design))),
);
