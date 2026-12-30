/// Where a page keeps things: this website's storage, shared by all its tabs.
abstract interface class PageStorage {
  Iterable<String> get keys;
  String? read(String key);
  void write(String key, String value);
  void remove(String key);
}

/// This browser's pairings, one for each address of a phone.
///
/// On a relay every phone has a path of its own on the same website, so
/// everything is kept per path. A phone that moves to a new address says so to
/// its paired pages: the pairing is copied there, and a note at the old
/// address says where it went, for the other tabs and for a page that is
/// opened there later. The old pairing goes once the new address worked.
class PageAddresses {
  PageAddresses(this._storage);

  final PageStorage _storage;

  static const String _phone = 'sennit.web.phone';
  static const String _browser = 'sennit.web.browser';
  static const String _note = 'sennit.web.note';
  static const String _moved = 'sennit.web.moved';

  static String _scope(String path) => path == '/' ? '' : path;

  /// Whether [path] is a phone's address on a relay. Only a path: it cannot
  /// name another website.
  static bool isOnRelay(String path) =>
      RegExp(r'^/[A-Za-z0-9_-]{22}/$').hasMatch(path);

  /// The phone's public key, base64url.
  String? phoneAt(String path) => _storage.read('$_phone${_scope(path)}');

  /// This browser's key at [path], as a base64 seed.
  String? browserAt(String path) => _storage.read('$_browser${_scope(path)}');

  void keepBrowser(String path, String seed) =>
      _storage.write('$_browser${_scope(path)}', seed);

  static String noteKey(String path) => '$_note${_scope(path)}';

  /// Pairs [path] with [phone]: here, whatever was moved from here before.
  void pair(String path, String phone) {
    _storage
      ..remove('$_moved${_scope(path)}')
      ..write('$_phone${_scope(path)}', phone);
  }

  /// The addresses with a pairing.
  List<String> get _paired => [
    for (final key in _storage.keys)
      if (key == _phone)
        '/'
      else if (key.startsWith('$_phone/'))
        key.substring(_phone.length),
  ];

  /// Whether this browser has a pairing with [phone] at any address. Not once
  /// it was unpaired in one of its tabs.
  bool isPairedWith(String phone) =>
      _paired.any((address) => phoneAt(address) == phone);

  /// Unpairs this browser from the phone of the page at [path], at every
  /// address the phone had or has: a move that has begun left a pairing at the
  /// next one too, and an address that ended at once may have left one that
  /// leads nowhere.
  ///
  /// [phone] is the one the page is connected with. Another tab that moved took
  /// the pairing at [path] away, so without it the phone is looked up where it
  /// went. Other phones keep their pairings.
  void forget(String path, {String? phone}) {
    final known = all(path);
    final forgotten =
        phone ??
        [
          path,
          ...known,
        ].map(phoneAt).firstWhere((there) => there != null, orElse: () => null);
    for (final address in {...known, ..._paired}) {
      final there = phoneAt(address);
      if (there == null || there == forgotten) drop(address);
    }
  }

  /// Forgets what is kept for [path] alone.
  void drop(String path) {
    for (final kind in [_phone, _browser, _note, _moved]) {
      _storage.remove('$kind${_scope(path)}');
    }
  }

  /// Takes the news that the phone with the key [phone] moved from [from] to
  /// [to]. [seed] is the key this page is connected with at [from]: another
  /// tab may have moved already and taken it along. False when it cannot go, or
  /// when this browser was unpaired meanwhile: a tab that is still open does
  /// not bring the pairing back.
  bool move({
    required String from,
    required String to,
    required String phone,
    required String seed,
  }) {
    if (!isOnRelay(from) || !isOnRelay(to) || from == to) return false;
    final there = phoneAt(to);
    // Paired there with another phone. Nothing of that is touched.
    if (there != null && there != phone) return false;
    try {
      if (there == null || browserAt(to) == null) {
        final isPaired = all(from).any(
          (address) => phoneAt(address) == phone && browserAt(address) == seed,
        );
        if (!isPaired) return false;
        _storage
          ..write('$_browser$to', seed)
          ..write('$_phone$to', phone);
      }
      final before = _storage.read('$_moved$from');
      _storage.write('$_moved$from', to);
      // Moved again before it got there.
      if (before != null && before != to) _storage.write('$_moved$before', to);
      return phoneAt(to) == phone &&
          browserAt(to) != null &&
          _storage.read('$_moved$from') == to;
    } on Object {
      // The storage is full or closed.
      return false;
    }
  }

  /// The paired addresses a page at [path] can go to, the newest first.
  List<String> from(String path) => [
    for (final address in _way(path).reversed)
      if (phoneAt(address) != null) address,
  ];

  /// [path], and where the phone went from there.
  List<String> _way(String path) {
    final way = [path];
    while (true) {
      final next = _storage.read('$_moved${_scope(way.last)}');
      if (next == null || !isOnRelay(next) || way.contains(next)) return way;
      way.add(next);
    }
  }

  /// [path] works: the pairings at the addresses before it can go. What says
  /// where the phone went stays, and so do the phone's notes, which other tabs
  /// may still be looking for there.
  void settle(String path) {
    for (final before in _before(path)) {
      for (final kind in [_phone, _browser]) {
        _storage.remove('$kind$before');
      }
    }
  }

  List<String> _before(String path) => [
    for (final key in [..._storage.keys])
      if (key.startsWith('$_moved/'))
        if (key.substring(_moved.length) case final before
            when before != path && _way(before).contains(path))
          before,
  ];

  /// All addresses the phone at [path] had or has, as far as this browser
  /// knows. While it moves, its tabs are at more than one of them.
  Set<String> all(String path) {
    final way = _way(path);
    return {...way, ..._before(way.last)};
  }
}
