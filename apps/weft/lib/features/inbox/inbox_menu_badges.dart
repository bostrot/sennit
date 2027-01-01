import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart' show MergeCandidate;

import '../../app/companion_row.dart' show companionUnreadProvider;
import '../../app/localisation.dart';
import '../../app/merge_actions.dart';
import '../../app/native_calendar_providers.dart';
import '../../app/providers.dart';
import '../../app/thread_attention.dart';
import '../../app/todo_providers.dart';
import '../../app/update_providers.dart';
import '../../services/agenda/native_calendar.dart'
    show DeviceEvent, nativeCalendarPlatform;
import '../bridges/network_connection.dart';

/// To-dos not yet ticked off.
final openTodoCountProvider = Provider<int>(
  (ref) => ref.watch(todoListProvider).where((item) => !item.done).length,
);

/// The unread messages, the AI chat's among them, as the rail counts them.
int unreadMessageCount(WidgetRef ref) =>
    ref.watch(companionUnreadProvider) +
    ref.watch(
      unreadByNetworkProvider.select(
        (counts) => counts.values.fold(0, (sum, count) => sum + count),
      ),
    );

/// Archived conversations with something unread in them — the archive is
/// where a chat goes to be out of the way, not where messages go unseen.
final archivedUnreadCountProvider = Provider<int>((ref) {
  final chats = watchAttentionChats(ref) ?? const <Chat>[];
  final service = ref.watch(chatRepositoryProvider).serviceChatIds;
  return chats
      .where((c) => c.archived && c.unreadCount > 0 && !service.contains(c.id))
      .length;
});

/// Merge suggestions waiting for a decision.
///
/// Scoring every handle is real work, and the chat list changes with every
/// message; the answer can only change when a handle arrives or a decision
/// is made, so it is recounted only then.
final mergeSuggestionCountProvider = Provider<int>((ref) {
  final chats = ref.watch(chatsProvider).value ?? const <Chat>[];
  final repository = ref.watch(chatRepositoryProvider);
  final graph = repository.identityGraph;
  final key = (graph.handles.length, graph.decisions.length);
  final cache = ref.read(_mergeCountCache);
  if (cache.key != key) {
    cache
      ..key = key
      ..among = graph.suggestions();
  }
  return mergeSuggestions(repository, chats, among: cache.among).length;
});

final _mergeCountCache = Provider((ref) => _MergeCountCache());

class _MergeCountCache {
  (int, int)? key;
  List<MergeCandidate> among = const [];
}

/// Events still to come today, from the calendars the user chose. All-day
/// events are left out: they are the day itself, not something coming up.
final todayEventsLeftProvider = Provider.autoDispose<int>((ref) {
  if (!nativeCalendarPlatform) return 0;
  final now = DateTime.now();
  final from = DateTime(now.year, now.month, now.day);
  final to = DateTime(now.year, now.month, now.day + 1);
  final events =
      ref.watch(deviceEventsProvider((from: from, to: to))).value ??
      const <DeviceEvent>[];
  return events.where((e) => !e.allDay && e.end.isAfter(now)).length;
});

/// What each entry of the inbox's overflow menu has waiting, by its value.
final inboxMenuBadgesProvider = Provider.autoDispose<Map<String, int>>(
  (ref) => {
    'archived': ref.watch(archivedUnreadCountProvider),
    'todo': ref.watch(openTodoCountProvider),
    'calendar': ref.watch(todayEventsLeftProvider),
    'merge': ref.watch(mergeSuggestionCountProvider),
    'bridges': ref.watch(networksNeedingAttentionProvider).length,
    // A new version waiting, which Settings → Updates offers.
    'settings': switch (ref.watch(updateControllerProvider)) {
      UpdateAvailable() || UpdateReady() || UpdateInAppStore() => 1,
      _ => 0,
    },
  },
);

/// A menu entry's label with its count beside it, or alone at zero.
///
/// The chat row's pill, smaller and in the quiet tone so a menu of counts
/// does not shout; a network in trouble is the one exception, in the error
/// colour, because it is the one that stops messages arriving.
class InboxMenuLabel extends StatelessWidget {
  const InboxMenuLabel({
    super.key,
    required this.label,
    this.count = 0,
    this.urgent = false,
  });

  final String label;
  final int count;
  final bool urgent;

  @override
  Widget build(BuildContext context) {
    final text = Text(label);
    if (count <= 0) return text;
    return Semantics(
      label: context.l10n.inboxMenuItemPending(label, count),
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(child: text),
          const SizedBox(width: WeftSpace.md),
          WeftUnreadBadge(
            count: count,
            color: urgent
                ? context.colors.error
                : context.colors.secondaryContainer,
            ink: urgent
                ? context.colors.onError
                : context.colors.onSecondaryContainer,
            extent: 18,
            fontSize: 10,
            horizontalPadding: WeftSpace.xs,
          ),
        ],
      ),
    );
  }
}

/// The overflow button's icon, with a small dot while any entry behind it
/// has something waiting.
class InboxMenuIcon extends StatelessWidget {
  const InboxMenuIcon({super.key, required this.pending, this.dot});

  final bool pending;

  /// The dot's colour. Null for the unread dot's.
  final Color? dot;

  @override
  Widget build(BuildContext context) => Semantics(
    // Read after the button's own "More", which stays put so the button is
    // always found by the same name.
    label: pending ? context.l10n.inboxMenuMorePending : null,
    child: Badge(
      isLabelVisible: pending,
      smallSize: 8,
      backgroundColor: dot ?? context.palette.unreadDot,
      child: const Icon(Icons.more_vert),
    ),
  );
}
