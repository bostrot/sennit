import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha1;
import 'package:weft_remote/weft_remote.dart' show FrameSocket;

/// The places for connections that are not known yet.
///
/// When they are all taken, the connection that has waited longest makes room
/// for the new one: among those from the same address when that has its share,
/// otherwise among those from the address with the most.
class Places<T extends Object> {
  Places({required this.most, required this.mostFrom});

  /// In all, and from one address.
  final int most;
  final int mostFrom;

  final Map<T, String> _taken = {};

  /// Gives [one] a place. Returns the connection that made room, to be ended.
  T? take(T one, String from) {
    final counts = <String, int>{};
    for (final address in _taken.values) {
      counts[address] = (counts[address] ?? 0) + 1;
    }
    T? leaves;
    if ((counts[from] ?? 0) >= mostFrom) {
      leaves = _taken.keys.firstWhere((other) => _taken[other] == from);
    } else if (_taken.length >= most) {
      final fullest = counts.values.reduce(max);
      leaves = _taken.keys.firstWhere(
        (other) => counts[_taken[other]] == fullest,
      );
    }
    _taken
      ..remove(leaves)
      ..[one] = from;
    return leaves;
  }

  bool has(T one) => _taken.containsKey(one);

  void leave(T one) => _taken.remove(one);
}

/// Takes the connections for a web server, and limits them from the start:
/// how many there are, and how much each may send for one request.
class LimitedListener extends StreamView<Socket> implements ServerSocket {
  LimitedListener._(this._server, super.connections, this._open);

  static Future<LimitedListener> bind(
    Object address,
    int port, {
    required int limit,
    required Places<LimitedSocket> places,
  }) async {
    final server = await ServerSocket.bind(address, port);
    final open = <String, LimitedSocket>{};
    final connections = server.expand<Socket>((socket) {
      // Closed by the web server.
      // ignore: close_sinks
      late final LimitedSocket limited;
      try {
        limited = LimitedSocket(
          socket,
          limit,
          onEnd: () {
            places.leave(limited);
            if (identical(open[limited._id], limited)) open.remove(limited._id);
          },
        );
      } on Object {
        // Gone already. Some systems say so with an OSError, which is no
        // SocketException.
        socket.destroy();
        return const [];
      }
      open[limited._id] = limited;
      places.take(limited, limited.remoteAddress.address)?.destroy();
      return [limited];
    });
    return LimitedListener._(server, connections, open).._places = places;
  }

  final ServerSocket _server;
  final Map<String, LimitedSocket> _open;
  late final Places<LimitedSocket> _places;

  /// The connection [request] came over, or null when it has ended.
  LimitedSocket? connectionOf(HttpRequest request) {
    final info = request.connectionInfo;
    return info == null
        ? null
        : _open['${info.remoteAddress.address}:${info.remotePort}'];
  }

  /// The connection [request] came over, which becomes a WebSocket: it gives
  /// its place back and is counted as a whole from here on.
  LimitedSocket upgrade(HttpRequest request) {
    final connection = connectionOf(request)!;
    _places.leave(connection);
    return connection.._isCountedAsWhole = true;
  }

  @override
  InternetAddress get address => _server.address;
  @override
  int get port => _server.port;
  @override
  Future<ServerSocket> close() => _server.close();
}

/// A connection that ends once more than [limit] bytes came in: for one
/// request, or once it is a WebSocket in all, until [lift] is called.
class LimitedSocket extends StreamView<Uint8List> implements Socket {
  /// Throws when [socket] has ended already.
  factory LimitedSocket(Socket socket, int limit, {void Function()? onEnd}) {
    final ends = (
      address: socket.address,
      port: socket.port,
      remoteAddress: socket.remoteAddress,
      remotePort: socket.remotePort,
    );
    // Closed by whoever uses the connection.
    // ignore: close_sinks
    late final LimitedSocket limited;
    final incoming = socket.transform(
      StreamTransformer<Uint8List, Uint8List>.fromHandlers(
        handleData: (data, sink) {
          limited._seen += data.length;
          if (!limited._isLifted && limited._seen > limit) {
            limited.destroy();
            sink.close();
          } else {
            sink.add(data);
          }
        },
      ),
    );
    limited = LimitedSocket._(socket, incoming, ends, onEnd);
    unawaited(
      socket.done.then<void>(
        (_) => onEnd?.call(),
        onError: (_) => onEnd?.call(),
      ),
    );
    return limited;
  }

  LimitedSocket._(this._socket, super.incoming, this._ends, this._onEnd);

  final Socket _socket;

  /// Read once: a connection that has ended has no addresses any more.
  final ({
    InternetAddress address,
    int port,
    InternetAddress remoteAddress,
    int remotePort,
  })
  _ends;
  String get _id => '${remoteAddress.address}:$remotePort';

  final void Function()? _onEnd;
  int _seen = 0;
  bool _isCountedAsWhole = false;
  bool _isLifted = false;

  /// The browser proved who it is: no limit from here on.
  void lift() => _isLifted = true;

  /// An answer goes out: the next request starts from nothing.
  void _answers() {
    if (!_isCountedAsWhole) _seen = 0;
  }

  @override
  Encoding get encoding => _socket.encoding;
  @override
  set encoding(Encoding value) => _socket.encoding = value;
  @override
  InternetAddress get address => _ends.address;
  @override
  InternetAddress get remoteAddress => _ends.remoteAddress;
  @override
  int get port => _ends.port;
  @override
  int get remotePort => _ends.remotePort;
  @override
  Future<void> get done => _socket.done;
  @override
  void add(List<int> data) {
    _answers();
    _socket.add(data);
  }

  @override
  void addError(Object error, [StackTrace? stackTrace]) =>
      _socket.addError(error, stackTrace);
  @override
  Future<void> addStream(Stream<List<int>> stream) {
    _answers();
    return _socket.addStream(stream);
  }

  @override
  void write(Object? object) => _socket.write(object);
  @override
  void writeAll(Iterable<dynamic> objects, [String separator = '']) =>
      _socket.writeAll(objects, separator);
  @override
  void writeCharCode(int charCode) => _socket.writeCharCode(charCode);
  @override
  void writeln([Object? object = '']) => _socket.writeln(object);
  @override
  Future<void> flush() => _socket.flush();
  @override
  Future<void> close() => _socket.close();
  @override
  void destroy() {
    _socket.destroy();
    _onEnd?.call();
  }

  @override
  bool setOption(SocketOption option, bool enabled) {
    try {
      return _socket.setOption(option, enabled);
    } on Object {
      // Ended in the meantime; whoever reads from it finds out.
      return false;
    }
  }

  @override
  Uint8List getRawOption(RawSocketOption option) =>
      _socket.getRawOption(option);
  @override
  void setRawOption(RawSocketOption option) => _socket.setRawOption(option);
}

/// Answers a browser's upgrade [request], which came through [listener].
///
/// Without compression: what travels is encrypted and does not get smaller.
Future<LimitedWebSocket> upgradeWithLimit(
  HttpRequest request,
  LimitedListener listener,
) async {
  final key = request.headers.value('Sec-WebSocket-Key') ?? '';
  final accept = base64.encode(
    sha1
        .convert(ascii.encode('${key}258EAFA5-E914-47DA-95CA-C5AB0DC85B11'))
        .bytes,
  );
  // Ends with the WebSocket.
  // ignore: close_sinks
  final connection = listener.upgrade(request);
  // Ends with the connection it is detached from.
  // ignore: close_sinks
  final response = request.response
    ..statusCode = HttpStatus.switchingProtocols
    ..headers.set(HttpHeaders.connectionHeader, 'Upgrade')
    ..headers.set(HttpHeaders.upgradeHeader, 'websocket')
    ..headers.set('Sec-WebSocket-Accept', accept)
    ..headers.contentLength = 0;
  return LimitedWebSocket(
    WebSocket.fromUpgradedSocket(
      await response.detachSocket(),
      serverSide: true,
      compression: CompressionOptions.compressionOff,
    ),
    connection,
  );
}

/// A browser's WebSocket on such a connection.
class LimitedWebSocket implements FrameSocket {
  LimitedWebSocket(this._socket, this.connection);
  final WebSocket _socket;
  final LimitedSocket connection;

  @override
  Stream<Object?> get incoming => _socket;

  @override
  void add(Object frame) {
    if (_socket.readyState == WebSocket.open) _socket.add(frame);
  }

  @override
  Future<void> close() {
    // The last message has this long to arrive.
    Timer(const Duration(seconds: 2), connection.destroy);
    return _socket.close();
  }
}
