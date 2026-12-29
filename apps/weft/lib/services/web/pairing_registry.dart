import 'dart:convert';
import 'dart:math';

import 'package:weft_store/weft_store.dart';

/// A browser this device serves Sennit Web to.
class PairedBrowser {
  const PairedBrowser({
    required this.key,
    required this.name,
    required this.pairedAt,
    this.lastSeen,
    this.twoPlaces,
  });

  /// Its static public key, base64url — what the handshake authenticates.
  final String key;
  final String name;
  final DateTime pairedAt;
  final DateTime? lastSeen;

  /// When it was last connected from two places at once, until the user has
  /// taken note of it.
  final DateTime? twoPlaces;

  PairedBrowser seen(DateTime at) => PairedBrowser(
    key: key,
    name: name,
    pairedAt: pairedAt,
    lastSeen: at,
    twoPlaces: twoPlaces,
  );

  PairedBrowser inTwoPlaces(DateTime? at) => PairedBrowser(
    key: key,
    name: name,
    pairedAt: pairedAt,
    lastSeen: lastSeen,
    twoPlaces: at,
  );

  Map<String, Object?> toJson() => {
    'key': key,
    'name': name,
    'paired': pairedAt.millisecondsSinceEpoch,
    'seen': ?lastSeen?.millisecondsSinceEpoch,
    'twoPlaces': ?twoPlaces?.millisecondsSinceEpoch,
  };

  static PairedBrowser? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final key = raw['key'];
    final paired = raw['paired'];
    if (key is! String || paired is! int) return null;
    return PairedBrowser(
      key: key,
      name: (raw['name'] as String?) ?? '',
      pairedAt: DateTime.fromMillisecondsSinceEpoch(paired),
      lastSeen: raw['seen'] is int
          ? DateTime.fromMillisecondsSinceEpoch(raw['seen']! as int)
          : null,
      twoPlaces: raw['twoPlaces'] is int
          ? DateTime.fromMillisecondsSinceEpoch(raw['twoPlaces']! as int)
          : null,
    );
  }
}

/// The paired browsers and the pairing tokens that may add another: the one
/// in the QR code, and the one handed to a browser matched by number.
///
/// The list is public keys and names — nothing secret — so it lives in the
/// settings table, under a `web.` key that device sync never shares: a browser
/// is paired to the device serving it. The token lives only in memory, is
/// good once, and only for [tokenLifetime] after the QR code was shown.
class PairingRegistry {
  PairingRegistry(this._settings, {DateTime Function()? now, Random? random})
    : _now = now ?? DateTime.now,
      _random = random ?? Random.secure();

  static const String settingsKey = 'web.paired';
  static const Duration tokenLifetime = Duration(minutes: 5);

  final SettingsStore _settings;
  final DateTime Function() _now;
  final Random _random;
  String? _token;
  DateTime? _tokenIssued;
  ({String key, String token, DateTime issued})? _bound;

  List<PairedBrowser> get browsers {
    final raw = _settings.getJson(settingsKey)?['browsers'];
    if (raw is! List) return const [];
    return [for (final b in raw) ?PairedBrowser.fromJson(b)];
  }

  void _save(List<PairedBrowser> list) => _settings.setJson(settingsKey, {
    'browsers': [for (final b in list) b.toJson()],
  });

  bool isPaired(String key) => browsers.any((b) => b.key == key);

  /// A fresh one-time token for the next QR code; the previous one dies.
  String issueToken() {
    final bytes = List<int>.generate(18, (_) => _random.nextInt(256));
    _tokenIssued = _now();
    return _token = base64Url.encode(bytes).replaceAll('=', '');
  }

  /// A token for the one browser whose key was just matched by number on
  /// this device: good once, for that key only, for [boundTokenLifetime].
  String issueTokenFor(String browserKey) {
    final bytes = List<int>.generate(18, (_) => _random.nextInt(256));
    final token = base64Url.encode(bytes).replaceAll('=', '');
    _bound = (key: browserKey, token: token, issued: _now());
    return token;
  }

  /// The browser reconnects at once with the token it was handed.
  static const Duration boundTokenLifetime = Duration(minutes: 1);

  /// Whether [token] is the live one — compared in constant time.
  bool tokenMatches(String? token) {
    final live = _token;
    final issued = _tokenIssued;
    if (token == null || live == null || issued == null) return false;
    if (_now().difference(issued) > tokenLifetime) return false;
    return _same(live, token);
  }

  /// Whether [token] is the one handed to [browserKey] by number matching.
  bool boundTokenMatches(String? token, String browserKey) {
    final bound = _bound;
    if (token == null || bound == null || bound.key != browserKey) {
      return false;
    }
    if (_now().difference(bound.issued) > boundTokenLifetime) return false;
    return _same(bound.token, token);
  }

  static bool _same(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }

  /// Adds the browser and spends the token. Called once the browser has
  /// proven its key, not when it merely named one.
  void pair(String key, String name) {
    _token = null;
    _tokenIssued = null;
    _bound = null;
    _save([
      for (final b in browsers)
        if (b.key != key) b,
      PairedBrowser(key: key, name: name, pairedAt: _now(), lastSeen: _now()),
    ]);
  }

  void touch(String key) =>
      _save([for (final b in browsers) b.key == key ? b.seen(_now()) : b]);

  /// The browser was connected from two places at once.
  void noteTwoPlaces(String key) => _save([
    for (final b in browsers) b.key == key ? b.inTwoPlaces(_now()) : b,
  ]);

  /// The user has taken note of it.
  void clearTwoPlaces(String key) =>
      _save([for (final b in browsers) b.key == key ? b.inTwoPlaces(null) : b]);

  void revoke(String key) => _save([
    for (final b in browsers)
      if (b.key != key) b,
  ]);

  void cancelToken() {
    _token = null;
    _tokenIssued = null;
    _bound = null;
  }
}

/// How often browsers may make the phone ask.
///
/// Every request that comes to nothing makes its address wait longer, and
/// after [mostInARow] of them, from wherever, all wait. Over once a browser
/// was paired, Sennit Web was switched off and on, or nothing came to nothing
/// for [forgottenAfter]. The QR code works throughout.
///
/// The phone also answers only [mostStarts] requests in [startsWithin] from
/// one address, and [mostStartsInAll] from all of them.
class PairingGuard {
  PairingGuard({DateTime Function()? now}) : _now = now ?? DateTime.now;

  static const List<Duration> pauses = [
    Duration(seconds: 15),
    Duration(minutes: 1),
    Duration(minutes: 5),
    Duration(minutes: 30),
  ];
  static const int mostInARow = 3;
  static const Duration pauseForAll = Duration(minutes: 5);
  static const Duration forgottenAfter = Duration(hours: 1);
  static const Duration startsWithin = Duration(minutes: 1);
  static const int mostStarts = 5;
  static const int mostStartsInAll = 12;

  final DateTime Function() _now;
  final Map<String, ({int times, DateTime until})> _waiting = {};
  int _inARow = 0;
  int _wrongPicks = 0;
  DateTime? _last;
  List<({String address, DateTime at})> _starts = [];

  /// Counts a request the phone is about to answer. How long [address] has to
  /// wait instead, or null when it may go on.
  Duration? start(String address) {
    final now = _now();
    _starts = [
      for (final start in _starts)
        if (now.difference(start.at) < startsWithin) start,
    ];
    Duration? until(List<({String address, DateTime at})> starts, int most) =>
        starts.length < most
        ? null
        : startsWithin - now.difference(starts[starts.length - most].at);
    final pause =
        until([
          for (final start in _starts)
            if (start.address == address) start,
        ], mostStarts) ??
        _forAll(until(_starts, mostStartsInAll));
    if (pause == null) _starts.add((address: address, at: now));
    return pause;
  }

  /// How long [address] still has to wait after requests that came to nothing;
  /// null when it may ask.
  Duration? pauseOf(String address) {
    final now = _now();
    final last = _last;
    if (last == null) return null;
    if (now.difference(last) > forgottenAfter) {
      allow();
      return null;
    }
    var until = _waiting[address]?.until ?? last;
    if (_inARow >= mostInARow) {
      final all = last.add(pauseForAll);
      if (all.isAfter(until)) until = all;
      // Wrong picks on this phone make browsers wait too, but they are not
      // many requests.
      if (_inARow - _wrongPicks >= mostInARow) {
        _forAll(all.isAfter(now) ? all.difference(now) : null);
      }
    }
    return until.isAfter(now) ? until.difference(now) : null;
  }

  /// How long the phone still says that pairing by number was held up.
  static const Duration heldUpFor = Duration(minutes: 10);
  DateTime? _heldUp;

  /// Whether a browser was lately told to wait because of the others.
  bool get isHeldUp =>
      _heldUp != null && _now().difference(_heldUp!) < heldUpFor;

  Duration? _forAll(Duration? pause) {
    if (pause != null) _heldUp = _now();
    return pause;
  }

  /// A question came to nothing; [wrongPick] when the user picked a number,
  /// just not the right one.
  void failed(String address, {bool wrongPick = false}) {
    final now = _now();
    final times = (_waiting[address]?.times ?? 0) + 1;
    _waiting[address] = (
      times: times,
      until: now.add(pauses[min(times, pauses.length) - 1]),
    );
    _inARow++;
    if (wrongPick) _wrongPicks++;
    _last = now;
  }

  void allow() {
    _waiting.clear();
    _starts.clear();
    _inARow = 0;
    _wrongPicks = 0;
    _last = null;
    _heldUp = null;
  }
}
