import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart';

import '../data/chat_repository.dart';
import '../data/name_merges.dart';
import '../services/contacts/separated_chats.dart';
import '../services/status/status_feed.dart' show isStatusBroadcastChat;
import 'chat_state_carrier.dart';
import 'drafts_apart.dart';
import 'localisation.dart';
import 'nickname_providers.dart';
import 'phone_search.dart';
import 'providers.dart';
import 'stores.dart';
import 'taken_out.dart';

/// One side of a merge: a conversation, or somebody from a group who has none
/// with the user yet.
@immutable
class MergeSide {
  const MergeSide({
    required this.handle,
    required this.title,
    required this.networks,
    this.avatarUrl,
    this.chat,
  });

  factory MergeSide.ofChat(Chat chat, NetworkHandle handle) => MergeSide(
    handle: handle,
    title: chat.title,
    networks: chat.networks,
    avatarUrl: chat.avatarUrl,
    chat: chat,
  );

  /// The account the merge is recorded against: one of the conversation's.
  final NetworkHandle handle;
  final String title;
  final List<ChatNetwork> networks;
  final String? avatarUrl;
  final Chat? chat;

  bool get isMerged => networks.length > 1 || (chat?.isMerged ?? false);
}

/// Why a conversation cannot be one side of a merge.
enum MergeObstacle {
  /// Several people. Merging is about one.
  group,

  /// A bridge's own account, or the statuses of a network: nobody.
  notAPerson,

  /// Nobody the user has answered yet. Merging would accept them, and under a
  /// contact's name.
  request,

  /// Both sides are already several chats in one. Which of them would then be
  /// the same person is a question for a separation first.
  alreadyMerged,
}

/// The conversation as one side of a merge, or null when it cannot be one.
MergeSide? mergeSideOf(ChatRepository repository, Chat chat) {
  if (obstacleOf(repository, chat) != null || chat.isNoteToSelf) return null;
  final rooms = chat.roomIds.toSet();
  final handle = repository.identityGraph.handles
      .where((h) => rooms.contains(h.roomId))
      .firstOrNull;
  return handle == null ? null : MergeSide.ofChat(chat, handle);
}

/// What keeps [chat] from being merged with anything, whatever the other side.
MergeObstacle? obstacleOf(ChatRepository repository, Chat chat) {
  if (repository.serviceChatIds.contains(chat.id) ||
      isStatusBroadcastChat(chat)) {
    return MergeObstacle.notAPerson;
  }
  if (chat.isGroup) return MergeObstacle.group;
  return chat.isPendingRequest ? MergeObstacle.request : null;
}

/// Whether more than a name says that somebody of [a] and somebody of [b] are
/// one person: one number, or one entry of the address book.
///
/// Anybody can take on a name, a nickname or a picture, so only this may be
/// called "the same person", on any way to a merge.
bool isMoreThanName(
  ChatRepository repository,
  Iterable<NetworkHandle> a,
  Iterable<NetworkHandle> b,
) => a.any(
  (mine) => b.any(
    (theirs) => switch (repository) {
      final NameMergeSource source => source.isMoreThanName(mine, theirs),
      _ =>
        repository.identityGraph
            .resemblances(mine, theirs)
            .contains(MergeSignal.phoneExact),
    },
  ),
);

/// Two conversations Sennit says may be one person's.
typedef MergeSuggestion = ({
  MergeCandidate candidate,
  MergeSide a,
  MergeSide b,
});

/// The merges to suggest without being asked: only what more than a name
/// speaks for, and only where a merge is possible. [among] are the graph's
/// own, for whoever has them already.
List<MergeSuggestion> mergeSuggestions(
  ChatRepository repository,
  List<Chat> chats, {
  List<MergeCandidate>? among,
}) {
  final candidates = among ?? repository.identityGraph.suggestions();
  if (candidates.isEmpty) return const [];
  final chatOfRoom = {
    for (final chat in chats)
      for (final room in chat.roomIds) room: chat,
  };
  MergeSide? sideOf(NetworkHandle handle) {
    final chat = chatOfRoom[handle.roomId];
    if (chat == null) {
      return MergeSide(
        handle: handle,
        title: handle.displayName ?? handle.remoteId,
        networks: [handle.network],
        avatarUrl: handle.avatarUrl,
      );
    }
    return obstacleOf(repository, chat) == null
        ? MergeSide.ofChat(chat, handle)
        : null;
  }

  return [
    for (final candidate in candidates)
      if (isMoreThanName(repository, [candidate.a], [candidate.b]))
        if ((sideOf(candidate.a), sideOf(candidate.b)) case (
          final a?,
          final b?,
        ) when obstacleBetween(a, b) == null)
          (candidate: candidate, a: a, b: b),
  ];
}

/// A conversation offered to be merged with another, and why it could be the
/// same person.
typedef MergeOffer = ({MergeSide side, List<MergeSignal> reasons});

/// The conversations [anchor] could be merged with.
///
/// First the [likely] ones, which more than a name speaks for. Then those with
/// a [similar] name, which is no proof of anything and is not called one. Both
/// with the best reason on top, and the [others] by their last activity.
///
/// Requests are left out until they are answered, and so is what has no
/// account behind it to record a merge against.
typedef MergeOffers = ({
  List<MergeOffer> likely,
  List<MergeOffer> similar,
  List<MergeOffer> others,
});

const _nameSignals = {
  MergeSignal.nameExact,
  MergeSignal.nameMiddleDropped,
  MergeSignal.nameSimilar,
  MergeSignal.nameShared,
};

/// See [MergeOffers].
MergeOffers mergeOffers(
  ChatRepository repository,
  List<Chat> chats, {
  MergeSide? anchor,
}) {
  final graph = repository.identityGraph;
  final own = anchor == null ? null : graph.contactIdOf(anchor.handle.id);
  final byRoom = {for (final handle in graph.handles) ?handle.roomId: handle};
  final ownHandles = own == null
      ? const <NetworkHandle>[]
      : graph.handlesInContact(own);

  final likely = <MergeOffer>[];
  final similar = <MergeOffer>[];
  final others = <MergeOffer>[];
  for (final chat in chats) {
    if (chat.isNoteToSelf) continue;
    if (obstacleOf(repository, chat) != null) continue;
    final handles = [for (final room in chat.roomIds) ?byRoom[room]];
    if (handles.isEmpty) continue;
    if (own != null && graph.contactIdOf(handles.first.id) == own) continue;
    final reasons = <MergeSignal>{
      for (final mine in ownHandles)
        for (final theirs in handles) ...graph.resemblances(mine, theirs),
    }.toList()..sort((a, b) => b.weight.compareTo(a.weight));
    final group = isMoreThanName(repository, ownHandles, handles)
        ? likely
        : reasons.any(_nameSignals.contains)
        ? similar
        : others;
    group.add((side: MergeSide.ofChat(chat, handles.first), reasons: reasons));
  }
  int byActivity(MergeOffer a, MergeOffer b) =>
      Chat.byActivity(a.side.chat!, b.side.chat!);
  double weight(MergeOffer offer) =>
      offer.reasons.fold(0, (sum, reason) => sum + reason.weight);
  others.sort(byActivity);
  for (final group in [likely, similar]) {
    group.sort((a, b) {
      final order = weight(b).compareTo(weight(a));
      return order != 0 ? order : byActivity(a, b);
    });
  }
  return (likely: likely, similar: similar, others: others);
}

/// Why these two cannot be merged with each other, although each could be.
MergeObstacle? obstacleBetween(MergeSide a, MergeSide b) =>
    a.isMerged && b.isMerged ? MergeObstacle.alreadyMerged : null;

/// [obstacle] in one line.
String mergeObstacleLabel(AppL10n l10n, MergeObstacle obstacle) =>
    switch (obstacle) {
      MergeObstacle.group => l10n.mergeObstacleGroup,
      MergeObstacle.notAPerson => l10n.mergeObstacleNotAPerson,
      MergeObstacle.request => l10n.mergeObstacleRequest,
      MergeObstacle.alreadyMerged => l10n.mergeObstacleMerged,
    };

/// Takes back a merge or a separation.
typedef MergeUndo = Future<void> Function();

/// Merges and separates conversations, and takes either back.
class MergeActions {
  MergeActions(this._ref);

  final Ref _ref;

  /// Makes [a] and [b] one conversation and answers how to undo it.
  ///
  /// A conversation that is merged already keeps its id, so what is open
  /// under it stays open; between two single ones [a] leads.
  Future<MergeUndo> merge(MergeSide a, MergeSide b) async {
    final (kept, added) = b.isMerged && !a.isMerged ? (b, a) : (a, b);
    final repository = _ref.read(chatRepositoryProvider);
    final carrier = _ref.read(chatStateCarrierProvider);
    final before = _statesOf([kept, added]);
    final addedRooms = {...?added.chat?.roomIds, ?added.handle.roomId};
    // What a chat on its own has now counts, and nothing kept from an earlier
    // merge.
    carrier.keepOwnBefore({
      for (final side in [a, b])
        if (!side.isMerged)
          ?side.handle.roomId: side.chat == null
              ? null
              : carrier.ownNow(side.handle.roomId!),
    });
    // One of the two silenced on the server: the whole conversation is, and
    // shows it. Left alone, the row would say nothing about the network that
    // stays quiet.
    final loud = [
      for (final side in [a, b])
        if (side.chat case final chat? when !chat.muted) side,
    ];
    final mute = loud.length == 1 && a.chat != null && b.chat != null;

    // The user's word goes before what Sennit once thought of them.
    _ref.read(takenOutProvider).remove([
      for (final side in [a, b]) ...?side.chat?.roomIds,
    ]);
    await repository.mergeHandles(kept.handle.id, added.handle.id);
    final merged = await _chatWith({kept.handle.roomId, added.handle.roomId});
    if (mute && merged != null) {
      await repository.setMuted(merged.id, muted: true);
    }
    return () async {
      carrier.saveTyped();
      final now = switch (_chatOf(kept.handle.roomId)) {
        final chat? => carrier.read(chat.id).draft ?? '',
        null => '',
      };
      _ref.read(takenOutProvider).addRooms(addedRooms);
      _hold([
        for (final room in addedRooms) '${SeparatedChats.onlyMerged}$room',
      ]);
      await _ref.read(chatRepositoryProvider).unmergeHandle(added.handle.id);
      await _chatWith({added.handle.roomId}, apartFrom: kept.handle.roomId);
      if (mute) {
        for (final room in loud.single.chat!.roomIds) {
          final chat = _chatOf(room);
          if (chat != null) {
            await _ref
                .read(chatRepositoryProvider)
                .setMuted(chat.id, muted: false);
          }
        }
      }
      // Each has its own again. What was typed since was for the merged chat,
      // and stays with the side that had it before.
      final drafts = DraftsApart(now, [for (final (_, s) in before) s.draft]);
      _restore([
        for (final (i, (rooms, state)) in before.indexed)
          (
            rooms,
            state.withDraft(
              _textOrNull([
                if (state.draft != null) drafts.restored(i),
                if (i == 0) drafts.rest,
              ]),
            ),
          ),
      ]);
      carrier.keepOwnBefore({for (final room in addedRooms) room: null});
    };
  }

  static String? _textOrNull(List<String> parts) {
    final text = [
      for (final part in parts)
        if (part.isNotEmpty) part,
    ].join('\n');
    return text.isEmpty ? null : text;
  }

  void _release(Iterable<String> rooms) {
    final settings = storesOrNull(_ref)?.settings;
    if (settings == null) return;
    final chats = SeparatedChats(settings);
    chats
      ..held = chats.held.difference(rooms.toSet())
      ..released = {...chats.released, ...rooms};
    _ref.read(settingsRevisionProvider.notifier).bump();
  }

  /// Nothing scheduled for a merged chat goes to [rooms] by itself any more.
  void _hold(Iterable<String> rooms) {
    final settings = storesOrNull(_ref)?.settings;
    if (settings == null) return;
    final chats = SeparatedChats(settings);
    chats.held = {...chats.held, ...rooms};
    _ref.read(settingsRevisionProvider.notifier).bump();
  }

  /// Gives [handle] a conversation of its own again and answers how to undo
  /// it.
  ///
  /// It gets back what it had itself before the merge. What was set for the
  /// merged chat stays with the others, and nothing scheduled for that one
  /// goes to [handle] by itself.
  Future<MergeUndo> separate(NetworkHandle handle) async {
    final repository = _ref.read(chatRepositoryProvider);
    final graph = repository.identityGraph;
    final contact = graph.handlesInContact(graph.contactIdOf(handle.id)!);
    final other = contact.firstWhere((h) => h.id != handle.id);
    final verdicts = _verdictsAmong(contact);
    final carrier = _ref.read(chatStateCarrierProvider)
      ..follow()
      ..saveTyped();
    final chat = _chatOf(handle.roomId);
    final state = chat == null ? null : carrier.read(chat.id);
    final own = carrier.ownBefore({...?chat?.roomIds});
    final room = handle.roomId;
    final takenOut = _ref.read(takenOutProvider);
    if (room != null) {
      if (chat != null && chat.isMerged) carrier.giveBack(room, chat.id);
      takenOut.addRooms([room]);
      _hold([room]);
    }
    NameMergeUndo? answer;
    try {
      switch (repository) {
        case final HandSeparator source:
          answer = await source.separateByHand(handle.id, verdicts);
        case _:
          await repository.unmergeHandle(handle.id);
      }
    } on Object {
      // Sennit Web without its phone: everything is as it was.
      if (room != null) {
        takenOut.remove([room]);
        _release([room]);
      }
      if (chat != null && state != null) carrier.write(chat.id, state);
      carrier.keepOwnBefore(own);
      rethrow;
    }
    await _chatWith({room}, apartFrom: other.roomId);
    return () async {
      carrier.saveTyped();
      if (room != null) {
        takenOut.remove([room]);
        _release([room]);
      }
      switch (_ref.read(chatRepositoryProvider)) {
        // As it was before: a merge nobody was asked about does not become the
        // user's word by taking back a separation.
        case final NameMergeSource source:
          source.restoreNameMerge(answer ?? NameMergeUndo(verdicts));
        case final repository:
          await repository.mergeHandles(other.id, handle.id);
      }
      final merged = await _chatWith({other.roomId, room});
      if (chat == null || state == null) return;
      // With what was typed since, in either of them.
      final drafts = DraftsApart(
        merged == null ? '' : carrier.read(merged.id).draft ?? '',
        [state.draft],
      );
      _restore([
        (
          chat.roomIds.toSet(),
          state.withDraft(
            _textOrNull([
              if (state.draft != null) drafts.restored(0),
              drafts.rest,
            ]),
          ),
        ),
      ]);
      carrier.keepOwnBefore(own);
    };
  }

  /// What holds [contact] together, for [NameMergeSource.restoreNameMerge].
  ///
  /// Two that were only merged by way of a third have no verdict of their own.
  /// They get one, or the separation's would stand; the user's only where
  /// nothing in the contact was merged without asking.
  List<MergeDecision> _verdictsAmong(List<NetworkHandle> contact) {
    final graph = _ref.read(chatRepositoryProvider).identityGraph;
    final known = {for (final d in graph.decisions) d.pair: d};
    final pairs = [
      for (final (i, a) in contact.indexed)
        for (final b in contact.skip(i + 1)) pairKey(a.id, b.id),
    ];
    final asked = !pairs.any(
      (pair) =>
          known[pair]?.source == MergeDecisionSource.auto &&
          known[pair]?.verdict == MergeVerdict.merged,
    );
    return [
      for (final pair in pairs)
        known[pair] ??
            MergeDecision(
              pair: pair,
              verdict: MergeVerdict.merged,
              source: asked
                  ? MergeDecisionSource.user
                  : MergeDecisionSource.auto,
              decidedAt: clock.now(),
            ),
    ];
  }

  List<(Set<String>, ChatState)> _statesOf(List<MergeSide> sides) {
    final carrier = _ref.read(chatStateCarrierProvider)
      ..follow()
      ..saveTyped();
    return [
      for (final side in sides)
        if (side.chat case final chat?)
          (chat.roomIds.toSet(), carrier.read(chat.id)),
    ];
  }

  /// Puts back what each conversation had, found again by its rooms.
  void _restore(List<(Set<String>, ChatState)> states) {
    final carrier = _ref.read(chatStateCarrierProvider)..follow();
    for (final (rooms, state) in states) {
      final chat = _chatOf(rooms.first);
      // Changed again since, on another device: what it has now is right.
      if (chat == null || !rooms.containsAll(chat.roomIds)) continue;
      carrier.write(chat.id, state);
    }
    carrier.restored.value++;
  }

  Chat? _chatOf(String? room) => _ref
      .read(chatsProvider)
      .value
      ?.where((c) => c.roomIds.contains(room))
      .firstOrNull;

  /// The inbox's conversation with all of [rooms] in it, once it shows it.
  ///
  /// The repository answers before the inbox has heard. Sennit Web's asks the
  /// phone, which takes as long as the network does.
  Future<Chat?> _chatWith(Set<String?> rooms, {String? apartFrom}) async {
    final wanted = rooms.nonNulls.toSet();
    if (wanted.isEmpty) return null;
    Chat? look() => _ref
        .read(chatsProvider)
        .value
        ?.where(
          (c) =>
              c.roomIds.toSet().containsAll(wanted) &&
              !c.roomIds.contains(apartFrom),
        )
        .firstOrNull;
    final done = Completer<Chat?>();
    void check() {
      final chat = look();
      if (chat != null && !done.isCompleted) done.complete(chat);
    }

    final watching = _ref.listen(chatsProvider, (_, _) => check());
    final timeout = Timer(const Duration(seconds: 3), () {
      if (!done.isCompleted) done.complete(null);
    });
    check();
    final chat = await done.future;
    timeout.cancel();
    watching.close();
    _ref.read(chatStateCarrierProvider).follow();
    return chat;
  }
}

final mergeActionsProvider = Provider<MergeActions>(MergeActions.new);

/// The name and picture a merge of [a] and [b] will have: the user's own for
/// either, the address book's, else the better of the two profiles'.
({String name, String? avatarUrl, List<ChatNetwork> networks}) mergeOutcome(
  WidgetRef ref,
  MergeSide a,
  MergeSide b,
) {
  final graph = ref.read(chatRepositoryProvider).identityGraph;
  final contact = graph.mergedPreview(a.handle.id, b.handle.id);
  final own = ref.read(chatNicknamesProvider).ofRooms([
    ...?a.chat?.roomIds,
    ...?b.chat?.roomIds,
  ]);
  // Only a name the address book has goes before the profiles': the title of
  // a chat can also be its room's, which a merged chat does not take.
  final book = ref.read(addressBookNumbersProvider).values.toSet();
  final fromAddressBook = [
    for (final side in [a, b])
      if (side.chat != null && book.contains(side.title)) side.title,
  ].firstOrNull;
  return (
    name: own.name ?? fromAddressBook ?? contact.displayName,
    avatarUrl: own.photo ?? contact.avatarUrl ?? a.avatarUrl ?? b.avatarUrl,
    networks: {...a.networks, ...b.networks}.toList(),
  );
}

/// Opens the way to merge [anchor] with another conversation: with [other]
/// when that is settled, else after a choice. Without [anchor] both are
/// chosen. Answers whether something was merged. The bar with Undo then floats
/// [lift] above the bottom edge.
typedef MergeStarter =
    Future<bool> Function(
      BuildContext context, {
      MergeSide? anchor,
      MergeSide? other,
      double lift,
    });

/// A port, so the inbox and the menus do not import the merge feature: the app
/// puts it behind this (`main.dart`).
final mergeStarterProvider = Provider<MergeStarter>(
  (ref) =>
      (_, {anchor, other, lift = 0}) async => false,
);
