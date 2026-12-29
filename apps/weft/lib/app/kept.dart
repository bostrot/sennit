import 'dart:async';

import 'package:clock/clock.dart';

/// Something from outside, a link or a share, that came before there was an
/// inbox to open it in.
///
/// Held in memory only, for [patience] at most, and for one account: the one
/// it came to, or, when nobody was signed in, whoever signs in next. A newer
/// one takes its place.
class Kept<T extends Object> {
  Kept({
    this.patience = const Duration(hours: 1),
    void Function(T item)? onDrop,
  }) : _onDrop = onDrop;

  /// Long enough to create an account on the way.
  final Duration patience;

  /// Told what is thrown away without having been opened.
  final void Function(T item)? _onDrop;

  T? _item;
  String? _account;
  DateTime? _since;
  Timer? _limit;
  bool _fromNobody = false;
  bool _told = false;

  /// What is held now, without taking it.
  T? get item => _item;

  /// Whether it came while nobody was signed in, so that it may name a chat
  /// of some other account.
  bool get fromNobody => _fromNobody;

  /// Whether the user was told that it waits for a sign-in.
  bool get told => _told;

  /// Holds [item] for [account], or for whoever [claim]s it. [since] is when
  /// the user sent it here, where that was earlier than now.
  void keep(
    T item, {
    String? account,
    DateTime? since,
    bool fromNobody = false,
  }) {
    drop();
    final came = since ?? clock.now();
    _item = item;
    _account = account;
    _since = came;
    _fromNobody = fromNobody;
    if (_tooOld) return drop();
    // The timer lets go of it; the clock is what decides, because a timer
    // stands still while the device sleeps.
    _limit = Timer(patience - clock.now().difference(came), drop);
  }

  bool get _tooOld => switch (_since) {
    final since? => clock.now().difference(since) > patience,
    null => true,
  };

  /// Somebody is signed in: from now on it is theirs.
  void claim(String? account) => _account ??= account;

  /// Nobody is signed in. What was somebody's goes; true when something is
  /// left that the user was not told about yet, which is said once.
  bool signedOut() {
    if (_account != null) drop();
    return _waits(fromNobody: true);
  }

  /// The server ended the session of [account], which can go on.
  bool sessionEnded(String? account) {
    claim(account);
    return _waits(fromNobody: false);
  }

  bool _waits({required bool fromNobody}) {
    if (_item == null) return false;
    _fromNobody = fromNobody;
    final untold = !_told;
    _told = true;
    return untold;
  }

  /// What is held for [account], once; null when there is nothing, it was for
  /// another account, or it is too old.
  T? take(String? account) {
    final item = _item;
    final mine = _account == null || account == null || _account == account;
    if (item == null || !mine || _tooOld) {
      drop();
      return null;
    }
    _forget();
    return item;
  }

  /// Throws it away unopened.
  void drop() {
    final item = _item;
    _forget();
    if (item != null) _onDrop?.call(item);
  }

  void _forget() {
    _limit?.cancel();
    _limit = null;
    _item = null;
    _account = null;
    _since = null;
    _fromNobody = false;
    _told = false;
  }
}
