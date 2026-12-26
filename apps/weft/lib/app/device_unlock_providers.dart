import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'session_providers.dart';

/// Moves when the trust between the account's own devices has changed, for
/// what draws it to look again.
final ownTrustRevisionProvider = NotifierProvider<OwnTrustRevision, int>(
  OwnTrustRevision.new,
);

class OwnTrustRevision extends Notifier<int> {
  @override
  int build() {
    if (kNoMatrix) return 0;
    final changes = ref
        .watch(matrixSessionProvider)
        .ownTrustChanges
        .listen((_) => state++);
    ref.onDispose(changes.cancel);
    return 0;
  }
}

/// Whether this device is confirmed and still waits for the other one to hand
/// over the account's secrets.
final unlockWaitingProvider = NotifierProvider<UnlockWaiting, bool>(
  UnlockWaiting.new,
);

class UnlockWaiting extends Notifier<bool> {
  @override
  bool build() {
    if (kNoMatrix) return false;
    // The session has nothing to wait with before somebody is signed in.
    ref.watch(sessionSignedInProvider);
    final waiting = ref.watch(matrixSessionProvider).unlock?.waiting;
    if (waiting == null) return false;
    void update() => state = waiting.value;
    waiting.addListener(update);
    ref.onDispose(() => waiting.removeListener(update));
    return waiting.value;
  }
}

/// Whether to say so above the chats. Not at once: mostly it takes a second,
/// and a note that comes and goes is only a flicker.
final unlockNoteProvider = NotifierProvider<UnlockNote, bool>(UnlockNote.new);

class UnlockNote extends Notifier<bool> {
  static const Duration patience = Duration(seconds: 20);

  @override
  bool build() {
    if (!ref.watch(unlockWaitingProvider)) return false;
    final timer = Timer(patience, () => state = true);
    ref.onDispose(timer.cancel);
    return false;
  }

  /// Until the app is started again, or the wait begins anew.
  void close() => state = false;
}
