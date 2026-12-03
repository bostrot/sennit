import 'dart:async';

import 'package:flutter/foundation.dart';

/// Stops the UI engine's Matrix sync loop while the app is in the background
/// and a push gateway is doing that job.
///
/// The loop is a 30-second long-poll that never ends: every message, receipt,
/// typing notice and presence change in every bridged room answers it early,
/// and each answer is a radio wake-up, a JSON parse and a database write. With
/// the app in front that is the inbox staying live. Behind other apps, with
/// Sennit's gateway or the user's own registered, it is the same work done a
/// second time — the gateway already wakes the phone for every message that
/// would notify.
///
/// So once the app has been out of sight for [grace], the loop is paused, and
/// each push that arrives runs one catch-up sync before it is handled
/// ([beforePush]). That sync is what carries the room keys an encrypted event
/// needs and the call invites the call service rings for, so nothing the loop
/// used to deliver in the background goes missing; it just arrives when the
/// gateway says there is something, rather than every few seconds.
///
/// Not paused when [pushCovers] says no: no registered gateway, or the
/// built-in connection is on — there the UI engine *is* the connection until
/// the task is swiped away and the daemon takes over.
class BackgroundSyncGate {
  BackgroundSyncGate({
    required void Function({required bool enabled}) setSyncing,
    required Future<void> Function() catchUp,
    required Future<bool> Function() pushCovers,
    this.grace = const Duration(seconds: 30),
  }) : _setSyncing = setSyncing,
       _catchUp = catchUp,
       _pushCovers = pushCovers;

  final void Function({required bool enabled}) _setSyncing;
  final Future<void> Function() _catchUp;
  final Future<bool> Function() _pushCovers;

  /// How long the app has to be out of sight before the loop stops. Switching
  /// to the camera and back is not leaving.
  final Duration grace;

  Timer? _pending;
  bool _paused = false;
  bool _inFront = true;

  /// Whether the loop is stopped right now.
  @visibleForTesting
  bool get paused => _paused;

  /// The app came to the front, or left it.
  void appInFront({required bool inFront}) {
    if (inFront == _inFront) return;
    _inFront = inFront;
    _pending?.cancel();
    _pending = null;
    if (inFront) {
      if (_paused) {
        _paused = false;
        _setSyncing(enabled: true);
      }
      return;
    }
    _pending = Timer(grace, () => unawaited(_pauseIfCovered()));
  }

  Future<void> _pauseIfCovered() async {
    _pending = null;
    bool covered;
    try {
      covered = await _pushCovers();
    } on Object {
      covered = false;
    }
    if (!covered || _inFront || _paused) return;
    _paused = true;
    _setSyncing(enabled: false);
  }

  /// Run before a push is handled: with the loop stopped, one sync first.
  Future<void> beforePush() async {
    if (!_paused) return;
    try {
      await _catchUp();
    } on Object catch (error) {
      // Offline, or the server is restarting. The push is still handled, with
      // whatever the local store has.
      debugPrint('weft: catch-up sync before a push failed: $error');
    }
  }

  /// Leaves the loop as it is: a gate goes away with its session, and the
  /// client goes with it.
  void dispose() {
    _pending?.cancel();
    _pending = null;
  }
}
