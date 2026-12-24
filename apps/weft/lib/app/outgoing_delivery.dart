import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_domain/weft_domain.dart';

import '../services/broadcast/broadcast_sender.dart';
import '../services/schedule/outgoing_person.dart';
import 'broadcast_lists.dart';
import 'providers.dart';

/// Sends [text] to each of [people] in their own chat, one after the other
/// and paced as "Message several chats" is, and returns the
/// [OutgoingPerson.key] of everybody it did not go to.
///
/// The one way out for a message that waited: scheduled, or confirmed on a
/// card. [before] is asked for each person right before theirs leaves, and
/// can still stop it; [after] hears how it went. Nobody is tried twice.
///
/// With [broadcast] each gets it under their own first name, and it is kept
/// under "Sent recently" as [id], together with those in [already].
Future<Set<String>> deliverToPeople(
  Ref ref, {
  required String id,
  required List<OutgoingPerson> people,
  required String text,
  required bool broadcast,
  String listName = '',
  Map<OutgoingPerson, bool> already = const {},
  bool Function(OutgoingPerson person)? before,
  void Function(OutgoingPerson person, {required bool sent})? after,
}) async {
  final chats = ref.read(chatsProvider).value ?? const <Chat>[];
  final repository = ref.read(chatRepositoryProvider);
  final failed = <String>{};
  void settle(OutgoingPerson person, {required bool sent}) {
    if (!sent) failed.add(person.key);
    after?.call(person, sent: sent);
  }

  final reachable = <OutgoingPerson, BroadcastRecipient>{};
  for (final person in people) {
    if (person.resolve(chats) case (:final chat, :final via)) {
      reachable[person] = BroadcastRecipient(chat, via: via);
    } else {
      settle(person, sent: false);
    }
  }
  final order = reachable.keys.toList();
  final recipients = reachable.values.toList();
  final run = BroadcastRun(
    recipients: recipients,
    parts: [BroadcastText(text)],
    pause: ref.read(broadcastPauseProvider),
    send: (recipient, part) async {
      final person = order[recipients.indexOf(recipient)];
      if (before != null && !before(person)) return 'stopped';
      try {
        await repository.send(
          recipient.chat.id,
          broadcast ? (part as BroadcastText).textFor(recipient) : text,
          via: recipient.via,
        );
      } on Object catch (error) {
        debugPrint('weft: a prepared message failed (${error.runtimeType})');
        settle(person, sent: false);
        return 'failed';
      }
      settle(person, sent: true);
      return null;
    },
  );
  final sentAt = clock.now();
  try {
    await run.start();
  } finally {
    run.dispose();
  }
  if (broadcast && ref.mounted) {
    final went = {
      ...already,
      for (final person in people) person: !failed.contains(person.key),
      // Stopped before their turn.
      for (final (i, state) in run.states.indexed)
        if (state != BroadcastState.sent) order[i]: false,
    };
    ref
        .read(broadcastListStoreProvider)
        .record(
          BroadcastRecord(
            id: id,
            listName: listName.isEmpty ? null : listName,
            text: text,
            sentAt: sentAt,
            deliveries: [
              for (final MapEntry(key: person, value: sent) in went.entries)
                BroadcastDelivery(
                  name: person.name,
                  room: person.key,
                  sent: sent,
                ),
            ],
          ),
        );
  }
  return failed;
}
