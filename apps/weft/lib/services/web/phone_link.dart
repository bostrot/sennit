import 'dart:convert';

import 'page_addresses.dart';
import 'phone_connection_errors.dart';

/// Connects at [path] to the phone with the key [phone], with [token] if there
/// is one. Calls [onProved] as soon as the phone has proved that key.
typedef ConnectAt<T> =
    Future<T> Function(
      String path, {
      required String phone,
      String? token,
      required void Function() onProved,
    });

/// Finds a page's way to its phone: with the pairings kept in this browser, and
/// with the link from the phone's QR code.
///
/// The key from a link is kept only once the phone at that address has proved
/// it. Until then it is in memory, and the pairing that is kept stays as it is
/// and is used when the link leads nowhere.
class PhoneLinks<T> {
  PhoneLinks(this._addresses, {required this.connectAt});

  final PageAddresses _addresses;
  final ConnectAt<T> connectAt;

  _Link? _link;

  /// A link was opened. It is tried with the next [connect], and again after
  /// that while the phone does not answer. One without a key leads nowhere.
  void open(String phone, String? token) {
    final key = _keyText(phone);
    _link = key == null ? null : _Link(key, token);
  }

  /// Whether a link still waits for the phone.
  bool get isOpen => _link != null;

  /// This browser was paired in another way.
  void close() => _link = null;

  /// [link] is done with. One that was opened meanwhile still waits.
  void _finish(_Link? link) {
    if (identical(_link, link)) _link = null;
  }

  /// The key in [text] the way a phone writes it, as kept keys are compared by
  /// their text. Null when it is not a key.
  static String? _keyText(String text) {
    try {
      final key = base64Url.decode(base64Url.normalize(text));
      return key.length == 32
          ? base64Url.encode(key).replaceAll('=', '')
          : null;
    } on FormatException {
      return null;
    }
  }

  /// Connects a page at [here]: with the link first, then at the addresses the
  /// phone moved to, the newest first. [token] is for the pairing kept for
  /// [here]. Gives the address that worked as well.
  Future<({String path, T line})> connect(String here, {String? token}) async {
    PhoneConnectionException? later;
    final link = _link;
    if (link != null) {
      var isProved = false;
      try {
        final line = await connectAt(
          here,
          phone: link.phone,
          token: link.token,
          onProved: () {
            isProved = true;
            _addresses.pair(here, link.phone);
            _finish(link);
          },
        );
        return (path: here, line: line);
      } on PhoneConnectionException catch (e) {
        // Paired with it now, whatever came after that.
        if (isProved) rethrow;
        if (e.problem == PhoneConnectionProblem.notPaired) {
          _finish(link);
        } else {
          later = e;
        }
      }
    }
    var problem = const PhoneConnectionException(
      PhoneConnectionProblem.notPaired,
    );
    for (final path in _addresses.from(here)) {
      final phone = _addresses.phoneAt(path);
      if (phone == null) continue;
      try {
        final line = await connectAt(
          path,
          phone: phone,
          token: path == here ? token : null,
          onProved: () {},
        );
        _finish(link);
        return (path: path, line: line);
      } on PhoneConnectionException catch (e) {
        problem = e;
        giveUp(here, path, e);
      }
    }
    throw later ?? problem;
  }

  /// The phone does not know the key kept for [path], where it moved: the one
  /// this page has [here] is copied again when the phone says so again.
  void giveUp(String here, String path, PhoneConnectionException e) {
    if (path != here &&
        e.problem == PhoneConnectionProblem.notPaired &&
        _addresses.phoneAt(here) != null) {
      _addresses.drop(path);
    }
  }
}

/// What a phone's QR code says. Each one that is opened is another.
class _Link {
  _Link(this.phone, this.token);

  final String phone;
  final String? token;
}
