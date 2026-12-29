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

  /// The merges it is about; others may hold the rest of [chats] together.
  final List<MergeDecision> decisions;
}

/// Every [NameMerge], and whether that is all of them: while the homeserver is
/// still being asked about some, or the address book is being read, it is not.
typedef NameMerges = ({List<NameMerge> merges, bool complete});

/// A repository that merges chats by itself, and lets the user look at those
/// it once merged by name alone.
abstract interface class NameMergeSource {
  NameMerges get nameMerges;

  /// They are one person: as if the user had merged them.
  void keepNameMerge(NameMerge merge);

  /// They are not. Returns what [restoreNameMerge] needs to take that back.
  List<MergeDecision> separateNameMerge(NameMerge merge);

  /// The newest message in [chat] alone.
  WeftMessage? lastMessageIn(NetworkHandle chat);

  /// The user name of [chat]'s account on its network, where its bridge knows
  /// one.
  Future<String?> usernameOf(NetworkHandle chat);

  /// Takes back an answer, so that the contact is up for one again.
  void restoreNameMerge(List<MergeDecision> before);
}
