/// A repository that is told what counts as unread instead of working it out.
///
/// Sennit Web has the chats but not their threads, nor the phone's mutes as
/// they stand this minute. The phone, which has both, says which rooms count
/// for less than they hold.
abstract interface class CountedUnread {
  /// Unread messages that count, by room, for the rooms where that is fewer
  /// than `ChatSource.unread`: the replies in threads the user turned
  /// notifications off for are left out.
  Map<String, int> get countedUnread;
}
