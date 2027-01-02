import 'package:flutter/foundation.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart';

/// A contact whose chats were merged without asking, and with nothing but the
/// name to say that they are one person's.
@immutable
class NameMerge {
  const NameMerge({
    required this.contactId,
    required this.name,
    required this.parts,
    required this.decisions,
    this.renamed = const {},
    this.unanswered = const {},
  });

  final String contactId;
  final String name;

  /// Everybody in the contact who has a chat here, in the groups that more
  /// than the name holds together. At least two.
  final List<List<NetworkHandle>> parts;

  List<NetworkHandle> get chats => [for (final part in parts) ...part];

  /// What those of [chats] who go by another name now were called when the
  /// user first answered them, by handle id.
  final Map<String, String> renamed;

  /// Those of [chats] the user certainly never answered, by handle id. An
  /// answer typed in the merged chat went to one of them only, so it does not
  /// say who is a stranger.
  final Set<String> unanswered;

  /// The merges it is about; others may hold the rest of [chats] together.
  final List<MergeDecision> decisions;
}

/// What a [NameMergeSource] needs to take back an answer.
class NameMergeUndo {
  NameMergeUndo(this.decisions, {this.pairs = const {}});

  /// The verdicts as they were.
  final List<MergeDecision> decisions;

  /// Those that came apart.
  final Set<String> pairs;

  /// The rooms of the chats that left.
  final Set<String> rooms = {};

  /// The settings that were changed for that, each with what it was before
  /// and what it is since.
  final Map<String, ({String? before, String? after})> settings = {};

  void note(Map<String, String> before, Map<String, String> after) {
    for (final key in {...before.keys, ...after.keys}) {
      if (before[key] == after[key]) continue;
      final known = settings[key];
      settings[key] = (
        before: known == null ? before[key] : known.before,
        after: after[key],
      );
    }
  }
}

/// A repository the user can tell who a contact is that came apart on a device
/// that did not say.
abstract interface class SeparationAnswerer {
  /// The chat with [rooms] is the one the merged chat [mergedId] goes on as;
  /// whoever else was in it has left.
  void sayWhoStays(String mergedId, Set<String> rooms);
}

/// A repository that knows a separation by hand from taking back a merge.
abstract interface class HandSeparator {
  /// The user says that [handleId] does not belong to its contact. What was
  /// given to the contact stays there, and nothing meant for it goes to them
  /// any more.
  ///
  /// [verdicts] are those to go back to. Answers what to give
  /// [NameMergeSource.restoreNameMerge] for that, or null where merging again
  /// is the way.
  Future<NameMergeUndo?> separateByHand(
    String handleId,
    List<MergeDecision> verdicts,
  );
}

/// Every [NameMerge], and whether that is all of them: while the homeserver is
/// still being asked about some, or the address book is being read, it is not.
typedef NameMerges = ({List<NameMerge> merges, bool complete});

/// What the chat was called when the user first answered it, where that is
/// another name than now, and whether they certainly never did.
typedef NameDoubts = ({String? renamedFrom, bool unanswered});

/// A repository that merges chats by itself, and lets the user look at those
/// it once merged by name alone.
abstract interface class NameMergeSource {
  NameMerges get nameMerges;

  /// They are one person: as if the user had merged them.
  NameMergeUndo keepNameMerge(NameMerge merge);

  /// Those of [leaving] do not belong to the contact, each with its part of
  /// [NameMerge.parts]. What was the contact's goes from their chats, and the
  /// rest stays together. Without any the user cannot say who it is: then all
  /// parts come apart, and nothing is taken from anybody.
  NameMergeUndo separateNameMerge(
    NameMerge merge, {
    Set<NetworkHandle> leaving = const {},
  });

  /// The newest message in [chat] alone.
  WeftMessage? lastMessageIn(NetworkHandle chat);

  /// The user name of [chat]'s account on its network, where its bridge knows
  /// one.
  Future<String?> usernameOf(NetworkHandle chat);

  /// Takes back an answer, so that the contact is up for one again.
  void restoreNameMerge(NameMergeUndo answer);

  /// Whether more than the name says that [a] and [b] are one person's: one
  /// number, or the numbers of one entry in the address book. A name, a
  /// nickname and a picture anybody can take on.
  bool isMoreThanName(NetworkHandle a, NetworkHandle b);

  /// What speaks against [chat] being with whom its name says, as far as that
  /// is known by now.
  NameDoubts doubtsAbout(NetworkHandle chat);
}
