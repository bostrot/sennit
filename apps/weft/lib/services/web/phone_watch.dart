import 'dart:async';

import '../../data/remote_chat_repository.dart';

/// Asks the phone whether it is still there each time the page [wakes], and
/// closes [repository] when it does not answer.
///
/// The phone hangs up on a computer that sleeps, and what it says then is
/// lost: without this the page would go on showing the chats of before. Closed,
/// it connects again.
void watchPhone(RemoteChatRepository repository, Stream<void> wakes) {
  var isAsking = false;
  final listening = wakes.listen((_) async {
    if (isAsking) return;
    isAsking = true;
    try {
      if (!await repository.isPhoneThere()) await repository.hangUp();
    } finally {
      isAsking = false;
    }
  });
  unawaited(repository.done.then((_) => listening.cancel()));
}
