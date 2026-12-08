import 'package:meta/meta.dart';

/// What happened to somebody's place in a group.
enum MembershipChangeKind {
  /// They joined on their own: an invite link, a public room, a bridge
  /// putting a contact into the portal it just made.
  joined,

  /// They left on their own.
  left,

  /// Somebody else put them in. A bridged network has no invitations to
  /// accept — the person is simply in the group — so a ghost invited by
  /// someone reads as "added", the way the network itself says it.
  added,

  /// Somebody invited them and they have yet to answer.
  invited,

  /// They turned the invitation down.
  declined,

  /// Somebody else took them out.
  removed,

  /// Somebody else took them out and barred them from coming back.
  banned,

  /// They changed the name they go by in the group.
  renamed,
}

/// A change to who is in a group, as the timeline tells it.
///
/// Names are resolved at mapping time — a bridged ghost already reads as the
/// contact's name — and the wording is the UI's: this carries what happened
/// and to whom, never a sentence in one language.
@immutable
class MembershipChange {
  const MembershipChange({
    required this.kind,
    required this.targetId,
    required this.targetName,
    this.actorId,
    this.actorName,
    this.newName,
  });

  final MembershipChangeKind kind;

  /// Whose membership changed.
  final String targetId;
  final String targetName;

  /// Who changed it, when that was somebody other than [targetId]: the one
  /// who added, invited, removed or banned. Null for a join, a leave, a
  /// declined invitation and a rename.
  final String? actorId;
  final String? actorName;

  /// The name [targetId] goes by now, for [MembershipChangeKind.renamed].
  final String? newName;

  @override
  bool operator ==(Object other) =>
      other is MembershipChange &&
      other.kind == kind &&
      other.targetId == targetId &&
      other.targetName == targetName &&
      other.actorId == actorId &&
      other.actorName == actorName &&
      other.newName == newName;

  @override
  int get hashCode =>
      Object.hash(kind, targetId, targetName, actorId, actorName, newName);

  @override
  String toString() => 'MembershipChange(${kind.name} $targetId by $actorId)';
}
