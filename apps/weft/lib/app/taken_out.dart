import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/contacts/separated_chats.dart';

/// The rooms Sennit took out of a contact on this run because nothing but the
/// name had put them there.
///
/// Filled before the inbox shows them on their own, so that nothing of the
/// contact's is handed to them on the way.
class TakenOut {
  final Set<String> _rooms = {};

  bool contains(String room) => _rooms.contains(room);

  /// Nobody knows who of two is the contact when both were taken out: then
  /// both keep what they had together.
  void add(List<Separation> separated) {
    final all = {for (final chat in separated) ...chat.rooms};
    for (final chat in separated) {
      if (!chat.contactRooms.every(all.contains)) _rooms.addAll(chat.rooms);
    }
  }

  /// [rooms] are in the contact again.
  void remove(Iterable<String> rooms) => _rooms.removeAll(rooms);
}

final takenOutProvider = Provider<TakenOut>((ref) => TakenOut());
