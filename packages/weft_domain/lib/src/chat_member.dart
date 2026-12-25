import 'package:collection/collection.dart' show ListEquality;
import 'package:meta/meta.dart';

import 'network.dart';

/// One person in a group conversation, as the group's info screen lists them.
///
/// A bridged group's members are the bridge's ghosts, so [displayName] is
/// the name the ghost carries on the remote network — "Anna", not
/// `@whatsapp_4915112345678:example.org` — and [userId] is the Matrix id it
/// rides on, which is what a profile, a direct chat or a merge is keyed by.
@immutable
class ChatMember {
  const ChatMember({
    required this.userId,
    required this.roomId,
    required this.network,
    required this.displayName,
    this.avatarUrl,
    this.isAdmin = false,
    this.isSelf = false,
    this.invited = false,
    this.memberCount = 1,
    this.otherUserIds = const [],
  });

  final String userId;

  /// The leg the member was found in. A merged group lists each leg's people.
  final String roomId;
  final ChatNetwork network;
  final String displayName;
  final String? avatarUrl;

  /// May change the group's settings: a Matrix power level of 50 or more,
  /// which is where every bridge puts the network's own group admins.
  final bool isAdmin;

  /// The local user.
  final bool isSelf;

  /// Asked to join and has not yet.
  final bool invited;

  /// How many of the group's members this row stands for, as the network
  /// counts them. More than one when a merged contact is in the group with
  /// several accounts.
  final int memberCount;

  /// The merged contact's other accounts in the same group, folded into this
  /// row.
  final List<String> otherUserIds;

  /// How many members [members] stand for, which is the group's size.
  static int countOf(Iterable<ChatMember> members) =>
      members.fold(0, (sum, member) => sum + member.memberCount);

  /// Members in the order a member list shows them: the user first, then the
  /// admins, then everyone else, each by name.
  static int compare(ChatMember a, ChatMember b) {
    if (a.isSelf != b.isSelf) return a.isSelf ? -1 : 1;
    if (a.invited != b.invited) return a.invited ? 1 : -1;
    if (a.isAdmin != b.isAdmin) return a.isAdmin ? -1 : 1;
    final byName = a.displayName.toLowerCase().compareTo(
      b.displayName.toLowerCase(),
    );
    return byName != 0 ? byName : a.userId.compareTo(b.userId);
  }

  /// Whether a search for [query] should keep this member: a word of the
  /// name, or the id, starting with it, ignoring case.
  bool matches(String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return true;
    final name = displayName.toLowerCase();
    if (name.startsWith(q) || name.contains(' $q')) return true;
    return userId.toLowerCase().contains(q) ||
        otherUserIds.any((id) => id.toLowerCase().contains(q));
  }

  @override
  bool operator ==(Object other) =>
      other is ChatMember &&
      other.userId == userId &&
      other.roomId == roomId &&
      other.network == network &&
      other.displayName == displayName &&
      other.avatarUrl == avatarUrl &&
      other.isAdmin == isAdmin &&
      other.isSelf == isSelf &&
      other.invited == invited &&
      other.memberCount == memberCount &&
      const ListEquality<String>().equals(other.otherUserIds, otherUserIds);

  @override
  int get hashCode => Object.hash(
    userId,
    roomId,
    network,
    displayName,
    avatarUrl,
    isAdmin,
    isSelf,
    invited,
    memberCount,
    const ListEquality<String>().hash(otherUserIds),
  );
}
