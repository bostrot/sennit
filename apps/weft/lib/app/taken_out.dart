import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/contacts/separated_chats.dart';

/// The rooms that were taken out of a contact on this run: by the user, or by
/// Sennit because nothing but the name had put them there.
///
/// Filled before the inbox shows them on their own, so that nothing of the
/// contact's is handed to them on the way.
class TakenOut {
  final Set<String> _rooms = {};
  final Set<String> _unsure = {};

  bool contains(String room) => _rooms.contains(room);

  /// Whether [room] came apart from others, and nobody can say which of them
  /// is the contact's.
  bool isUnsure(String room) => _unsure.contains(room);

  /// Nobody knows who of two is the contact when both were taken out: then
  /// both keep what they had together.
  void add(List<Separation> separated) {
    final all = {for (final chat in separated) ...chat.rooms};
    final open = [...separated];
    final gone = <String>{};
    // Whoever hung on one of them has left along with it.
    bool left(Separation chat) => chat.contactRooms.any(
      (room) => !all.contains(room) || gone.contains(room),
    );
    for (;;) {
      final found = open.where(left).toList();
      if (found.isEmpty) break;
      for (final chat in found) {
        gone.addAll(chat.rooms);
        open.remove(chat);
      }
    }
    _rooms.addAll(gone);
    for (final chat in open) {
      _unsure.addAll(chat.rooms);
    }
  }

  /// The user took [rooms] out of a contact.
  void addRooms(Iterable<String> rooms) => _rooms.addAll(rooms);

  /// [rooms] are in the contact again.
  void remove(Iterable<String> rooms) {
    _rooms.removeAll(rooms);
    _unsure.removeAll(rooms);
  }
}

final takenOutProvider = Provider<TakenOut>((ref) => TakenOut());
