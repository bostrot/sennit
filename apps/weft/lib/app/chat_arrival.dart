import 'dart:async';

/// Opens the chat of a tapped push once the inbox has it.
///
/// A push can be ahead of the inbox: the first message of a new chat, or
/// Sennit opened after a day with the sync still running. The inbox is shown
/// meanwhile, and the chat opens by itself only if nothing else was opened
/// since and it does not take longer than [patience].
class ChatArrival {
  ChatArrival({
    required bool Function(String roomId) isThere,
    required bool Function() atInbox,
    required void Function(String roomId) open,
    this.patience = const Duration(minutes: 1),
  }) : _isThere = isThere,
       _atInbox = atInbox,
       _open = open;

  final bool Function(String roomId) _isThere;
  final bool Function() _atInbox;
  final void Function(String roomId) _open;
  final Duration patience;

  String? _roomId;
  Timer? _limit;

  /// Opens [roomId] now, or when [onChats] finds it.
  void open(String roomId) {
    cancel();
    if (_isThere(roomId)) return _open(roomId);
    _roomId = roomId;
    _limit = Timer(patience, cancel);
  }

  /// The inbox changed.
  void onChats() {
    final roomId = _roomId;
    if (roomId == null) return;
    if (!_atInbox()) return cancel();
    if (!_isThere(roomId)) return;
    cancel();
    _open(roomId);
  }

  void cancel() {
    _roomId = null;
    _limit?.cancel();
    _limit = null;
  }
}
