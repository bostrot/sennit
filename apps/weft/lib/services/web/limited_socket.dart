import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha1;
import 'package:weft_remote/weft_remote.dart' show FrameSocket;

/// The places for open connections.
///
/// Those that are kept stay. When all places are taken, one of the others
/// makes room for a new connection, the one that has waited longest: among
/// those from the same address when that has its share, otherwise among those
/// from the address with the most.
class Places<T extends Object> {
  Places({required this.most, required this.mostFrom, int? mostKept})
    : mostKept = mostKept ?? most - 1,
      assert(mostKept == null || mostKept < most);

  /// In all.
  final int most;

  /// From one address, without those that are kept.
  final int mostFrom;

  /// So many are kept. The rest is always there for new ones.
  final int mostKept;

  final Map<T, String> _taken = {};
  final Set<T> _kept = {};

  int get length => _taken.length;

  /// Whether no more can be kept.
  bool get isFull => _kept.length >= mostKept;

  /// Gives [one] a place. Returns the connection that made room, to be ended.
  T? take(T one, String from) {
    final counts = <String, int>{};
    for (final MapEntry(key: other, value: address) in _taken.entries) {
      if (!_kept.contains(other)) counts[address] = (counts[address] ?? 0) + 1;
    }
    T longest(bool Function(String address) isFrom) => _taken.keys.firstWhere(
      (other) => !_kept.contains(other) && isFrom(_taken[other]!),
    );
    T? leaves;
    if ((counts[from] ?? 0) >= mostFrom) {
      leaves = longest((address) => address == from);
    } else if (_taken.length >= most) {
      final fullest = counts.values.reduce(max);
      leaves = longest((address) => counts[address] == fullest);
    }
    _taken
      ..remove(leaves)
      ..[one] = from;
    return leaves;
  }

  /// [one] stays from here on. False when it has no place, or too many are
  /// kept already.
  bool keep(T one) {
    if (_kept.contains(one)) return true;
    if (isFull || !_taken.containsKey(one)) return false;
    return _kept.add(one);
  }

  /// [one] is about to end, and makes room before all others.
  void release(T one) => _kept.remove(one);

  void leave(T one) {
    _taken.remove(one);
    _kept.remove(one);
  }
}

/// Takes the connections for a web server, and limits them from the start:
/// how many there are, and how much each may send for one request.
class LimitedListener extends StreamView<Socket> implements ServerSocket {
  LimitedListener._(this._server, super.connections, this._open);

  static Future<LimitedListener> bind(
    Object address,
    int port, {
    required int limit,
    required Places<Object> places,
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
      switch (places.take(limited, limited.remoteAddress.address)) {
        case final LimitedSocket other:
          other.destroy();
        case final FrameSocket other:
          unawaited(other.close());
      }
      return [limited];
    });
    return LimitedListener._(server, connections, open);
  }

  final ServerSocket _server;
  final Map<String, LimitedSocket> _open;

  /// The connection [request] came over, or null when it has ended.
  LimitedSocket? connectionOf(HttpRequest request) {
    final info = request.connectionInfo;
    return info == null
        ? null
        : _open['${info.remoteAddress.address}:${info.remotePort}'];
  }

  /// The connection [request] came over, which becomes a WebSocket: it keeps
  /// its place, and what it sends is counted as a whole from here on.
  LimitedSocket upgrade(HttpRequest request) =>
      connectionOf(request)!.._isCountedAsWhole = true;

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
          limited.onSign?.call();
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

  /// Whether the network has not taken all that was sent.
  bool get isBehind => _isBehind;
  bool _isBehind = false;

  /// Called when something came in, and when [isBehind] changes.
  void Function()? onSign;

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
    return _socket.addStream(_isCountedAsWhole ? _watched(stream) : stream);
  }

  /// [stream], noticing when the socket holds it up: it does as long as the
  /// network has not taken what came before.
  Stream<List<int>> _watched(Stream<List<int>> stream) {
    late final StreamSubscription<List<int>> from;
    // Closed when [stream] is over.
    // ignore: close_sinks
    late final StreamController<List<int>> to;
    void hold({required bool isBehind}) {
      isBehind ? from.pause() : from.resume();
      _isBehind = isBehind;
      onSign?.call();
    }

    return (to = StreamController(
      sync: true,
      onListen: () => from = stream.listen(
        to.add,
        onError: to.addError,
        onDone: () => unawaited(to.close()),
      ),
      onPause: () => hold(isBehind: true),
      onResume: () => hold(isBehind: false),
      onCancel: () => from.cancel(),
    )).stream;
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

  /// Asks the browser whether it is still there once nothing came from it for
  /// [every], and ends the connection when nothing comes for as long again.
  ///
  /// The browser answers by itself, also for a page that is quiet or in the
  /// background. The question waits behind what was sent before it, so none is
  /// asked while a slow line still has something to take.
  void watch(Duration every) {
    void look() => _socket.pingInterval = connection.isBehind ? null : every;
    connection.onSign = look;
    look();
  }

  @override
  void add(Object frame) {
    if (_socket.readyState == WebSocket.open) _socket.add(frame);
  }

  @override
  Future<void> close([int? code]) {
    // The last message has this long to arrive.
    Timer(const Duration(seconds: 2), connection.destroy);
    return _socket.close(code);
  }
}
