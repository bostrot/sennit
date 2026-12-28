/// Opening a message where it came from: in the messenger's own app.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_domain/weft_domain.dart';

import '../data/messenger_place_source.dart';
import '../services/messenger_link/messenger_opener.dart';
import 'providers.dart';

/// The message a way is looked for.
typedef MessengerRouteKey = ({
  String roomId,
  String eventId,
  ChatNetwork network,
});

MessengerRouteKey messengerRouteKeyOf(WeftMessage message) => (
  roomId: message.roomId,
  eventId: message.eventId,
  network: message.network,
);

/// The way to a message in its own messenger, or null when there is none on
/// this device. Looking opens nothing.
final messengerRouteProvider = FutureProvider.autoDispose
    .family<MessengerRoute?, MessengerRouteKey>((ref, key) async {
      final repository = ref.watch(chatRepositoryProvider);
      if (repository is! MessengerPlaceSource) return null;
      final opener = ref.watch(messengerOpenerProvider);
      final place = await (repository as MessengerPlaceSource).messengerPlaceOf(
        key.roomId,
        key.eventId,
      );
      return place == null ? null : opener.find(key.network, place);
    });
