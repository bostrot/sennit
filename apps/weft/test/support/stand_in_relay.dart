import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:weft/services/web/relay_connection.dart';

/// A relay on this machine that does what `tooling/relay/src/index.js` does:
/// files every phone under the id of its secret and passes its browsers on.
class StandInRelay {
  StandInRelay._(this._server) {
    _server.listen((request) => unawaited(_handle(request)));
  }

  static Future<StandInRelay> start({int port = 0}) async =>
      StandInRelay._(await HttpServer.bind(InternetAddress.loopbackIPv4, port));

  final HttpServer _server;
  final Map<String, _Phone> _phones = {};
  final _random = Random();

  /// Turns away phones it does not have yet.
  bool takesNoNew = false;

  /// Does not answer them at all.
  bool ignoresNew = false;

  /// Takes them and hangs up on them.
  bool dropsNew = false;

  /// The id of a phone it turns away.
  String? refuses;

  Uri get url => Uri.parse('http://127.0.0.1:${_server.port}');

  /// The addresses, as paths, that a phone answers at.
  Set<String> get paths => {for (final id in _phones.keys) '/$id/'};

  /// Hands out the page, but no page gets through to its phone.
  bool holdsPages = false;

  /// Hangs up on the phone with [id].
  void drop(String id) => _phones.remove(id)?.end();

  /// How often phones dialled in.
  int dialled = 0;

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    if (request.uri.path == '/phone') {
      final secret = request.headers
          .value('authorization')!
          .substring('Bearer '.length);
      final id = RelayConnection.phoneId(secret);
      if (id == refuses) {
        response.statusCode = HttpStatus.badGateway;
        return response.close();
      }
      if (!_phones.containsKey(id)) {
        if (ignoresNew) return;
        if (takesNoNew) {
          response.statusCode = HttpStatus.badGateway;
          return response.close();
        }
      }
      if (!WebSocketTransformer.isUpgradeRequest(request)) {
        response.statusCode = HttpStatus.upgradeRequired;
        return response.close();
      }
      dialled++;
      final phone = _Phone(await WebSocketTransformer.upgrade(request));
      final isNew = !_phones.containsKey(id);
      _phones.remove(id)?.end();
      if (isNew && dropsNew) {
        phone
          ..listen(() {})
          ..end();
        return;
      }
      _phones[id] = phone;
      phone.listen(() {
        if (identical(_phones[id], phone)) _phones.remove(id);
      });
      return;
    }
    final match = RegExp(
      r'^/([A-Za-z0-9_-]{22})(/.*)$',
    ).firstMatch(request.uri.path);
    final phone = _phones[match?.group(1)];
    if (phone == null) {
      response.statusCode = match == null
          ? HttpStatus.notFound
          : HttpStatus.badGateway;
      response.write('This phone is not connected.');
      return response.close();
    }
    final path = match!.group(2)!;
    if (path == '/ws' && WebSocketTransformer.isUpgradeRequest(request)) {
      if (holdsPages) {
        response.statusCode = HttpStatus.badGateway;
        return response.close();
      }
      final id = _random.nextInt(1 << 32);
      phone.addBrowser(id, await WebSocketTransformer.upgrade(request));
      return;
    }
    await phone.get(path, request);
  }

  Future<void> stop() async {
    for (final phone in [..._phones.values]) {
      phone.end();
    }
    await _server.close(force: true);
  }
}

class _Phone {
  _Phone(this._socket);

  final WebSocket _socket;
  final Map<int, WebSocket> _browsers = {};
  final Map<int, HttpResponse> _pending = {};
  int _next = 1;
  bool _isOver = false;

  void listen(void Function() onGone) => _socket.listen(
    _receive,
    onDone: () {
      onGone();
      end();
    },
    onError: (Object _) {},
  );

  void _send(Object message) {
    if (!_isOver) _socket.add(message);
  }

  void _tell(Map<String, Object?> message) => _send(jsonEncode(message));

  void addBrowser(int id, WebSocket browser) {
    _browsers[id] = browser;
    _tell({'t': 'open', 'c': id});
    browser.listen(
      (data) => data is String
          ? _tell({'t': 'text', 'c': id, 'd': data})
          : _send(RelayConnection.frame(1, id, data as List<int>)),
      onDone: () {
        if (_browsers.remove(id) != null) _tell({'t': 'close', 'c': id});
      },
      onError: (Object _) {},
    );
  }

  Future<void> get(String path, HttpRequest request) {
    final id = _next++;
    _pending[id] = request.response;
    _tell({
      't': 'get',
      'r': id,
      'p': path,
      'e': request.headers.value('if-none-match'),
    });
    return request.response.done.then<void>((_) {}, onError: (Object _) {});
  }

  void _receive(Object? data) {
    if (data is! String) {
      final bytes = data! as Uint8List;
      final id = ByteData.sublistView(bytes).getUint32(1);
      final body = bytes.sublist(5);
      if (bytes[0] == 1) _browsers[id]?.add(body);
      if (bytes[0] == 2) _pending[id]?.add(body);
      return;
    }
    if (data == 'ping') return _send('pong');
    final m = jsonDecode(data) as Map;
    switch (m['t']) {
      case 'res':
        // Closed when the phone says that this was all.
        // ignore: close_sinks
        final response = _pending[m['r']]!..statusCode = m['s'] as int;
        ((m['h'] as Map?) ?? const {}).forEach(
          (name, value) => response.headers.set(name as String, '$value'),
        );
      case 'end':
        unawaited(_pending.remove(m['r'])?.close());
      case 'text':
        _browsers[m['c']]?.add(m['d'] as String);
      case 'close':
        unawaited(_browsers.remove(m['c'])?.close(1000));
    }
  }

  void end() {
    if (_isOver) return;
    _isOver = true;
    final browsers = [..._browsers.values];
    _browsers.clear();
    for (final browser in browsers) {
      unawaited(browser.close(4001));
    }
    for (final response in _pending.values) {
      unawaited(response.close());
    }
    _pending.clear();
    unawaited(_socket.close());
  }
}
