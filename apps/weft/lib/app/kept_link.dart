import 'package:clock/clock.dart';

import 'intents.dart';

/// A link that came before there was an inbox to open it in.
///
/// Held in memory only, for [patience] at most, and for one account: the one
/// it came to, or, when nobody was signed in, whoever signs in next. A newer
/// link takes its place.
class KeptLink {
  KeptLink({this.patience = const Duration(hours: 1)});

  /// Long enough to create an account on the way.
  final Duration patience;

  WeftLink? _link;
  String? _account;
  DateTime? _since;
  bool _fromNobody = false;
  bool _told = false;

  /// What is held now, without taking it.
  WeftLink? get link => _link;

  /// Whether the link came while nobody was signed in, so that it may name a
  /// chat of some other account.
  bool get fromNobody => _fromNobody;

  /// Holds [link] for [account], or for whoever [claim]s it.
  void keep(WeftLink link, {String? account}) {
    _link = link;
    _account = account;
    _since = clock.now();
    _fromNobody = false;
    _told = false;
  }

  /// Somebody is signed in: from now on the link is theirs.
  void claim(String? account) => _account ??= account;

  /// Nobody is signed in. What was somebody's goes; true when a link is left
  /// that the user was not told about yet, which is said once.
  bool signedOut() {
    if (_account != null) drop();
    return _waits();
  }

  /// The server ended the session of [account], which can go on.
  bool sessionEnded(String? account) {
    claim(account);
    return _waits(fromNobody: false);
  }

  bool _waits({bool fromNobody = true}) {
    if (_link == null) return false;
    _fromNobody = fromNobody;
    final untold = !_told;
    _told = true;
    return untold;
  }

  /// The link for [account], once; null when there is none, it was for
  /// another account, or it is too old.
  WeftLink? take(String? account) {
    final link = _link;
    final since = _since;
    final mine = _account == null || account == null || _account == account;
    drop();
    if (link == null || since == null || !mine) return null;
    return clock.now().difference(since) > patience ? null : link;
  }

  void drop() {
    _link = null;
    _account = null;
    _since = null;
    _fromNobody = false;
    _told = false;
  }
}
