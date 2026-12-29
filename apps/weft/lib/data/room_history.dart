/// What a repository knows about rooms beyond the chats it lists: which one
/// came after which.
///
/// Its own interface so that the fakes that `implements ChatRepository` need
/// not each grow members they have nothing to say to.
abstract interface class RoomHistory {
  /// The rooms known to have been replaced, each with the room that is there
  /// instead: the chat with the same account in a room the bridge made anew,
  /// or a group whose old room points to the new one, which confirms it.
  Map<String, String> get replacedRooms;
}
