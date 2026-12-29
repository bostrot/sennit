import 'dart:async';
import 'dart:convert';

import 'package:weft_remote/weft_remote.dart' show RemoteException;
import 'package:weft_store/weft_store.dart' show SecretStore;

import '../remote/remote_protocol.dart';
import 'relay_connection.dart';
import 'sennit_web_server.dart';

/// Where a new relay address stands, for the settings screen.
class RelayMove {
  const RelayMove({
    this.isBusy = false,
    this.hasFailed = false,
    this.oldUntil,
    this.needCode = const {},
  });

  /// The new address is being set up; the old one is still the address.
  final bool isBusy;

  /// The last try came to nothing, and the address is the one it was.
  final bool hasFailed;

  /// How long the address before this one still works, if it does.
  final DateTime? oldUntil;

  /// The keys of connected browsers that cannot move by themselves.
  final Set<String> needCode;
}

/// The phone's lines to its relay: the one at its address, and for a while
/// after [newAddress] the one at the address before.
///
/// An address comes from a secret this phone makes up, so a new secret is a
/// new address and the relay needs to know nothing of it. The new line is up
/// before anything changes, and the new secret is kept before anybody hears of
/// the new address: whenever the app ends, it comes back with an address that
/// works.
///
/// Only a browser that is paired and has proved its key is told, over its
/// encrypted connection, and only while the new line is up.
class RelayLines {
  RelayLines({
    required this.relay,
    required this.server,
    required this.onChange,
    required SecretStore secrets,
    RelayConnection Function(String secret)? connect,
    DateTime Function()? now,
    this.patience = const Duration(seconds: 20),
    this.goodbye = const Duration(seconds: 15),
    this.gap = const Duration(minutes: 1),
  }) : _secrets = secrets,
       _connect =
           connect ??
           ((secret) =>
               RelayConnection(relay: relay, secret: secret, server: server)),
       _now = now ?? DateTime.now;

  final Uri relay;
  final SennitWebServer server;
  final void Function() onChange;
  final SecretStore _secrets;
  final RelayConnection Function(String secret) _connect;
  final DateTime Function() _now;

  /// How long the new address may take to answer.
  final Duration patience;

  /// How long an address that is dropped for a newer one stays open, so that
  /// the pages there still hear where to go.
  final Duration goodbye;

  /// How often the time is checked, and pages that are still at the old
  /// address are told again.
  final Duration gap;

  /// How long the old address works, unless it ends at once.
  static const Duration handover = Duration(days: 7);

  RelayConnection? _current;
  StreamSubscription<RelayStatus>? _statuses;
  StreamSubscription<void>? _browsers;
  final List<_OldLine> _old = [];
  Timer? _timer;
  bool _isStopped = false;
  bool _isBusy = false;
  bool _hasFailed = false;

  /// An old address that is over could not be removed from the keychain yet.
  bool _isLeftOver = false;
  Set<String> _needCode = const {};

  final _asked = Expando<Uri>();
  final _isAsking = Expando<bool>();
  final _cannotMove = Expando<bool>();

  void _changed() {
    if (!_isStopped) onChange();
  }

  RelayStatus get status => _current?.status ?? RelayStatus.off;
  Uri? get address => _current?.address;

  RelayMove get move => RelayMove(
    isBusy: _isBusy,
    hasFailed: _hasFailed,
    oldUntil: _old.where((old) => !old.isLeaving).lastOrNull?.until,
    needCode: _needCode,
  );

  /// Opens the line, and the one before it if its time is not over.
  Future<void> start() async {
    var secret = await _secrets.read(SecretStore.sennitWebRelaySecret);
    if (secret == null) {
      secret = RelayConnection.newSecret();
      await _secrets.write(SecretStore.sennitWebRelaySecret, secret);
    }
    final old = await _oldAddress(secret);
    if (_isStopped) return;
    _browsers = server.changes.listen((_) => _tell());
    _follow(_connect(secret)..start());
    if (old != null) {
      _old.add(_OldLine(_connect(old.secret)..start(), old.until));
    }
    _arm();
  }

  /// What is kept of an address before this one, if it still works.
  Future<_OldAddress?> _oldAddress(String secret) async {
    final _OldAddress? old;
    try {
      old = _OldAddress.parse(
        await _secrets.read(SecretStore.sennitWebRelayOldSecret),
      );
    } on Object {
      // This time without it.
      return null;
    }
    if (old == null) return null;
    // The app ended before the new address was kept: nobody heard of it.
    if (old.secret == secret || !old.until.isAfter(_now())) {
      await _forgetOld();
      return null;
    }
    // Kept for when this relay is the one in use again.
    if (old.relay != '$relay') return null;
    // The clock was set back.
    final latest = _now().add(handover);
    return old.until.isAfter(latest)
        ? _OldAddress(old.relay, old.secret, latest)
        : old;
  }

  void _follow(RelayConnection line) {
    unawaited(_statuses?.cancel());
    _current = line;
    _statuses = line.statuses.listen((status) {
      _changed();
      if (status == RelayStatus.connected) _tell();
    });
    _changed();
  }

  /// Moves to a new address. The one before works for [handover] more, or
  /// ends [atOnce]. False when nothing changed: the new address could not be
  /// reached or kept, or another call is under way.
  Future<bool> newAddress({required bool atOnce}) async {
    final before = _current;
    if (_isBusy || _isStopped || before == null) return false;
    _isBusy = true;
    _hasFailed = false;
    _changed();
    final next = _connect(RelayConnection.newSecret());
    final until = _now().add(handover);
    var isKept = false;
    try {
      isKept =
          await next.startWithin(patience) &&
          !_isStopped &&
          await _keep(next.secret, before.secret, atOnce ? null : until);
    } on Object {
      // The keychain does not answer. The old address stays.
    }
    _isBusy = false;
    if (!isKept || _isStopped) {
      _hasFailed = !isKept;
      unawaited(next.stop());
      _changed();
      return isKept;
    }
    _follow(next);
    _needCode = const {};
    if (atOnce) {
      _endOld();
      unawaited(before.stop());
    } else {
      final soon = _now().add(goodbye);
      for (final old in _old) {
        old.isLeaving = true;
        if (old.until.isAfter(soon)) old.until = soon;
      }
      _old.add(_OldLine(before, until));
      _tell();
    }
    _arm();
    _changed();
    return true;
  }

  /// Keeps [secret] as the address, and [before] until [until]. The old one
  /// first: with both the same after a restart, nothing had changed yet.
  Future<bool> _keep(String secret, String before, DateTime? until) async {
    final earlier = await _secrets.read(SecretStore.sennitWebRelayOldSecret);
    try {
      await _secrets.write(
        SecretStore.sennitWebRelayOldSecret,
        until == null ? null : _OldAddress('$relay', before, until).encode(),
      );
      await _secrets.writeSaved(SecretStore.sennitWebRelaySecret, secret);
      _isLeftOver = false;
      return true;
    } on Object {
      // Whatever of it was kept: back to what was. When that does not work
      // either, both addresses are kept, and the next start opens both.
      if (await _secrets.read(SecretStore.sennitWebRelaySecret) != before) {
        await _secrets.write(SecretStore.sennitWebRelaySecret, before);
      }
      await _secrets.write(SecretStore.sennitWebRelayOldSecret, earlier);
      return false;
    }
  }

  /// Ends the old address now.
  Future<void> endOldAddress() async {
    if (_isBusy) return;
    _endOld();
    _changed();
    await _forgetOld();
    _arm();
  }

  void _endOld() {
    for (final old in _old) {
      unawaited(old.line.stop());
    }
    _old.clear();
  }

  Future<void> _forgetOld() async {
    try {
      await _secrets.write(SecretStore.sennitWebRelayOldSecret, null);
      _isLeftOver = false;
    } on Object {
      // Tried again: after a restart it would work once more.
      _isLeftOver = true;
    }
  }

  void _arm() {
    _timer?.cancel();
    if (_isStopped || (_old.isEmpty && !_isLeftOver)) return;
    var wait = gap;
    for (final old in _old) {
      final left = old.until.difference(_now());
      if (left < wait) wait = left;
    }
    // By the clock, not by one long timer: a phone that sleeps stops those.
    _timer = Timer(
      wait.isNegative ? Duration.zero : wait,
      () => unawaited(_check()),
    );
  }

  Future<void> _check() async {
    final now = _now();
    final over = [
      for (final old in _old)
        if (!old.until.isAfter(now)) old,
    ];
    for (final old in over) {
      _old.remove(old);
      unawaited(old.line.stop());
    }
    if (over.isNotEmpty) _changed();
    // What is kept is the address before this one, not those before that. A
    // new address on its way writes there itself.
    if (!_isBusy && (_isLeftOver || over.any((old) => !old.isLeaving))) {
      await _forgetOld();
    } else if (over.any((old) => !old.isLeaving)) {
      _isLeftOver = true;
    }
    _tell(again: true);
    _arm();
  }

  /// Tells the pages at an old address where this phone is now. Each one once
  /// per address, or [again].
  void _tell({bool again = false}) {
    final current = _current;
    if (current == null || _isStopped) return;
    for (final page in server.sessions) {
      if (!page.isIn) continue;
      if (identical(page.line, current)) {
        _setNeedsCode(page.browser.key, needs: false);
      } else if (current.status == RelayStatus.connected &&
          _old.any((old) => identical(old.line, page.line)) &&
          _cannotMove[page] != true &&
          _isAsking[page] != true &&
          (again || _asked[page] != current.address)) {
        unawaited(_ask(page, current));
      }
    }
  }

  Future<void> _ask(WebSession page, RelayConnection current) async {
    final key = page.browser.key;
    if (!server.registry.isPaired(key)) return;
    _asked[page] = current.address;
    _isAsking[page] = true;
    try {
      final goes = await page.host
          .ask(RemoteMethods.addressMove, {'path': current.address.path})
          .timeout(const Duration(seconds: 30));
      _setNeedsCode(key, needs: goes != true);
    } on RemoteException catch (e) {
      // A page from before this change.
      if (e.code == RemoteException.unknownMethod) {
        _cannotMove[page] = true;
        _setNeedsCode(key, needs: true);
      }
    } on TimeoutException {
      // Asleep. It is told again, or when it comes back.
    } finally {
      _isAsking[page] = null;
    }
  }

  void _setNeedsCode(String key, {required bool needs}) {
    if (_isStopped || _needCode.contains(key) == needs) return;
    _needCode = needs ? {..._needCode, key} : ({..._needCode}..remove(key));
    _changed();
  }

  /// Closes all lines. An old address goes on with the next [start].
  Future<void> stop() async {
    _isStopped = true;
    _timer?.cancel();
    await _statuses?.cancel();
    await _browsers?.cancel();
    _endOld();
    await _current?.stop();
    _current = null;
  }
}

class _OldLine {
  _OldLine(this.line, this.until);
  final RelayConnection line;
  DateTime until;

  /// Dropped for a newer one, and open only for its pages to hear of it.
  bool isLeaving = false;
}

/// The address before this one, as kept in the keychain.
class _OldAddress {
  const _OldAddress(this.relay, this.secret, this.until);
  final String relay;
  final String secret;
  final DateTime until;

  static _OldAddress? parse(String? raw) {
    if (raw == null) return null;
    try {
      return switch (jsonDecode(raw)) {
        {
          'relay': final String relay,
          'secret': final String secret,
          'until': final int until,
        } =>
          _OldAddress(
            relay,
            secret,
            DateTime.fromMillisecondsSinceEpoch(until),
          ),
        _ => null,
      };
    } on FormatException {
      return null;
    }
  }

  String encode() => jsonEncode({
    'relay': relay,
    'secret': secret,
    'until': until.millisecondsSinceEpoch,
  });
}
