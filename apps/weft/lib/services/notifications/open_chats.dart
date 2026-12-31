import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// Which conversations are on screen right now.
///
/// The one thing the notification path could not know: a message that arrives
/// in the conversation the user is reading was being announced over the top of
/// itself — a banner, a sound and a row in the shade for a line that had just
/// been drawn in front of them.
///
/// Counted rather than held as a set, because one conversation can be on
/// screen twice — a thread is the same chat pushed over itself — and leaving
/// the thread must not make the conversation underneath stop counting.
///
/// "On screen" needs more than an open chat. One left open in a backgrounded
/// app, in a desktop window behind another one, or under the app lock is not
/// being read, and that is exactly when the notification is wanted.
class OpenChats {
  OpenChats({
    bool Function()? isForeground,
    bool Function()? isLocked,
    this.onChanged,
  }) : _isForeground = isForeground ?? _appIsResumed,
       _isLocked = isLocked ?? _neverLocked;

  final bool Function() _isForeground;

  /// Whether the app lock is over everything, asked each time.
  final bool Function() _isLocked;

  /// Called with the chats open now, whenever that changes: none while the
  /// app lock is up. Whether the app is in the foreground is not part of it.
  final void Function(Set<String> chatIds)? onChanged;
  final Map<String, int> _open = {};
  Set<String> _told = const {};

  /// A screen showing [chatId] came up.
  void enter(String chatId) {
    _open[chatId] = (_open[chatId] ?? 0) + 1;
    _tell();
  }

  /// A screen showing [chatId] went away. Leaving a chat that was never
  /// entered does nothing.
  void leave(String chatId) {
    final count = _open[chatId];
    if (count == null) return;
    if (count <= 1) {
      _open.remove(chatId);
      _tell();
    } else {
      _open[chatId] = count - 1;
    }
  }

  /// The app lock came up or went away.
  void lockChanged() => _tell();

  void _tell() {
    final now = _isLocked() ? const <String>{} : _open.keys.toSet();
    if (setEquals(now, _told)) return;
    _told = now;
    onChanged?.call(now);
  }

  /// Whether the user is looking at [chatId].
  bool isOpen(String chatId) =>
      _open.containsKey(chatId) && _isForeground() && !_isLocked();

  static bool _neverLocked() => false;

  // Only `resumed`: `inactive` is a desktop window that lost focus and a phone
  // with the shade pulled down over it, and an unknown state is not evidence
  // of anyone looking. Erring towards a notification is the safe direction.
  static bool _appIsResumed() =>
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
}
