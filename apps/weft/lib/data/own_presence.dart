import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:matrix/matrix.dart' as sdk;

/// The presence this user shows others, from where the app is and what the
/// privacy switch says.
///
/// Sharing off is `offline` always. Otherwise `online` while Sennit is on
/// screen and `unavailable` once it is not, so a sync running in the
/// background no longer reads as the user being there.
sdk.PresenceType ownPresenceFor({required bool share, required bool inFront}) {
  if (!share) return sdk.PresenceType.offline;
  return inFront ? sdk.PresenceType.online : sdk.PresenceType.unavailable;
}

/// Whether [state] counts as the user being in Sennit.
///
/// `inactive` does: on a phone it is the app switcher or a call sheet passing
/// over, on a desktop a window that lost focus but is still in view.
bool isInFront(AppLifecycleState? state) =>
    state == null ||
    state == AppLifecycleState.resumed ||
    state == AppLifecycleState.inactive;

/// Follows the app in and out of the background and tells the homeserver.
///
/// Going back to the front is announced at once. Going away waits [awayAfter]
/// first — on a desktop a window minimised for a moment should not flicker
/// the user's status — and is dropped if the app returns before then.
class OwnPresence with WidgetsBindingObserver {
  OwnPresence({
    required this.announce,
    required this.share,
    this.awayAfter = Duration.zero,
    AppLifecycleState? initialState,
  }) : _inFront = isInFront(initialState);

  /// Sets the presence; called only when it changes.
  final Future<void> Function(sdk.PresenceType presence) announce;

  /// Whether the user shares their online status (the privacy switch).
  final bool Function() share;

  /// How long the app is away before the status follows.
  final Duration awayAfter;

  bool _inFront;
  Timer? _away;
  sdk.PresenceType? _announced;

  /// What is currently announced, null before [start].
  sdk.PresenceType? get announced => _announced;

  /// What the presence should be right now.
  sdk.PresenceType get wanted =>
      ownPresenceFor(share: share(), inFront: _inFront);

  /// Announces the current presence and starts following the app. A second
  /// call — the session bootstrap retried — changes nothing.
  void start() {
    if (_started) return;
    _started = true;
    WidgetsBinding.instance.addObserver(this);
    refresh();
  }

  bool _started = false;

  /// Announces again after the privacy switch changed.
  void refresh() {
    if (!_started) return;
    final presence = wanted;
    if (presence == _announced) return;
    _announced = presence;
    unawaited(announce(presence));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) =>
      appInFront(inFront: isInFront(state));

  /// The app came to the front or went away.
  void appInFront({required bool inFront}) {
    if (inFront) {
      _away?.cancel();
      _away = null;
      _inFront = true;
      refresh();
      return;
    }
    if (!_inFront || _away != null) return;
    if (awayAfter == Duration.zero) {
      _inFront = false;
      refresh();
      return;
    }
    _away = Timer(awayAfter, () {
      _away = null;
      _inFront = false;
      refresh();
    });
  }

  void dispose() {
    _away?.cancel();
    _away = null;
    if (_started) WidgetsBinding.instance.removeObserver(this);
    _started = false;
  }
}
