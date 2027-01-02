import 'dart:async';

import 'package:weft_remote/weft_remote.dart' show FrameSocket;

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

/// Connects [repository] and watches it from the start: the line can also die
/// before the first chats are here.
Future<void> connectAndWatch(
  RemoteChatRepository repository,
  Stream<void> wakes,
) {
  watchPhone(repository, wakes);
  return repository.connect();
}

/// Waits until [socket] is [opened], and closes it when that fails or takes
/// longer than [patience]: a browser opens one connection to an address at a
/// time, so one left hanging would hold up every later one.
Future<void> openWithin(
  Duration patience,
  FrameSocket socket,
  Future<void> opened,
) async {
  try {
    await opened.timeout(patience);
  } on Object {
    unawaited(socket.close());
    rethrow;
  }
}
