import 'dart:async';
import 'dart:convert';

import 'package:web_socket_channel/web_socket_channel.dart';

/// Why Home Assistant did not do what was asked.
enum HomeAssistantFault {
  /// No answer: away from home, switched off, or the address is wrong.
  unreachable,

  /// The token is not, or no longer, accepted.
  refused,

  /// It answered, but said no to this one call.
  rejected,

  /// It does not know the command: a version from before it existed.
  unknownCommand,
}

class HomeAssistantFailure implements Exception {
  const HomeAssistantFailure(this.fault);

  final HomeAssistantFault fault;

  /// The kind only. What Home Assistant says can quote a title.
  @override
  String toString() => 'HomeAssistantFailure(${fault.name})';
}

/// One signed-in connection to Home Assistant's websocket API.
///
/// Opened while something needs it and closed again; it never reconnects by
/// itself.
class HomeAssistantSocket {
  HomeAssistantSocket._(this._channel, this._now);

  final WebSocketChannel _channel;
  final DateTime Function() _now;
  final Map<int, Completer<Object?>> _waiting = {};
  final Map<int, void Function(Object? event)> _events = {};
  final Completer<void> _closed = Completer();
  int _lastId = 0;
  Timer? _ping;

  /// When Home Assistant was last heard from.
  DateTime get lastHeard => _lastHeard;
  late DateTime _lastHeard = _now();

  bool get isOpen => !_closed.isCompleted;

  /// Completes when the connection is gone, whoever ended it.
  Future<void> get closed => _closed.future;

  static const Duration _patience = Duration(seconds: 10);

  /// A call may go on to a service on the internet before it answers.
  static const Duration _callPatience = Duration(seconds: 30);

  static Uri addressFor(Uri base) => base.replace(
    scheme: base.scheme == 'https' ? 'wss' : 'ws',
    path: '${base.path.replaceFirst(RegExp(r'/+$'), '')}/api/websocket',
  );

  /// Connects to the server at [base] and signs in with [token].
  static Future<HomeAssistantSocket> open(
    Uri base,
    String token, {
    WebSocketChannel Function(Uri address) connect = WebSocketChannel.connect,
    DateTime Function() now = DateTime.now,
    Duration pingEvery = const Duration(seconds: 45),
  }) async {
    HomeAssistantSocket? opening;
    final signedIn = Completer<void>();
    try {
      final channel = connect(addressFor(base));
      final socket = opening = HomeAssistantSocket._(channel, now);
      channel.stream.listen(
        (message) => socket._receive(message, token, signedIn),
        onDone: socket._end,
        onError: (Object _) => socket._end(),
        cancelOnError: true,
      );
      unawaited(
        socket.closed.then((_) {
          if (signedIn.isCompleted) return;
          signedIn.completeError(
            const HomeAssistantFailure(HomeAssistantFault.unreachable),
          );
        }),
      );
      // Listened to before anything is awaited, or a refusal has no listener.
      final ready = channel.ready.timeout(_patience);
      await Future.wait([
        ready,
        signedIn.future.timeout(_patience),
      ], eagerError: true);
      socket._ping = Timer.periodic(
        pingEvery,
        (_) => unawaited(socket._check()),
      );
      return socket;
    } on HomeAssistantFailure {
      opening?.close();
      rethrow;
    } on Object {
      opening?.close();
      throw const HomeAssistantFailure(HomeAssistantFault.unreachable);
    }
  }

  void _receive(Object? raw, String token, Completer<void> signedIn) {
    _lastHeard = _now();
    final Object? message;
    try {
      message = raw is String ? jsonDecode(raw) : null;
    } on FormatException {
      return;
    }
    // Several messages may come in one frame.
    for (final entry in message is List ? message : [message]) {
      if (entry is! Map) continue;
      switch (entry['type']) {
        case 'auth_required':
          _channel.sink.add(
            jsonEncode({'type': 'auth', 'access_token': token}),
          );
        case 'auth_ok':
          if (!signedIn.isCompleted) signedIn.complete();
        case 'auth_invalid':
          if (!signedIn.isCompleted) {
            signedIn.completeError(
              const HomeAssistantFailure(HomeAssistantFault.refused),
            );
          }
          close();
        case 'event':
          _events[entry['id']]?.call(entry['event']);
        case 'pong':
          _waiting.remove(entry['id'])?.complete(null);
        case 'result':
          final waiting = _waiting.remove(entry['id']);
          if (entry['success'] == true) {
            waiting?.complete(entry['result']);
          } else {
            final error = entry['error'];
            waiting?.completeError(
              HomeAssistantFailure(
                error is Map && error['code'] == 'unknown_command'
                    ? HomeAssistantFault.unknownCommand
                    : HomeAssistantFault.rejected,
              ),
            );
          }
      }
    }
  }

  /// Sends [command] and returns its result.
  Future<Object?> send(Map<String, Object?> command) =>
      _send(++_lastId, command);

  Future<Object?> _send(
    int id,
    Map<String, Object?> command, {
    Duration patience = _callPatience,
  }) async {
    if (!isOpen) {
      throw const HomeAssistantFailure(HomeAssistantFault.unreachable);
    }
    final answer = _waiting[id] = Completer<Object?>();
    _channel.sink.add(jsonEncode({'id': id, ...command}));
    try {
      return await answer.future.timeout(patience);
    } on TimeoutException {
      // A connection that does not answer is worth nothing.
      close();
      throw const HomeAssistantFailure(HomeAssistantFault.unreachable);
    } finally {
      _waiting.remove(id);
    }
  }

  /// Sends [command] and calls [onEvent] for every event it then brings.
  Future<void> subscribe(
    Map<String, Object?> command,
    void Function(Object? event) onEvent,
  ) async {
    final id = ++_lastId;
    _events[id] = onEvent;
    try {
      await _send(id, command);
    } on HomeAssistantFailure {
      _events.remove(id);
      rethrow;
    }
  }

  /// Finds out when the network went away without saying so.
  Future<void> _check() async {
    try {
      await _send(++_lastId, const {'type': 'ping'}, patience: _patience);
    } on HomeAssistantFailure {
      // Closed by then; [closed] tells.
    }
  }

  void close() {
    _end();
    unawaited(_channel.sink.close().then((_) {}, onError: (_) {}));
  }

  void _end() {
    if (_closed.isCompleted) return;
    _closed.complete();
    _ping?.cancel();
    _events.clear();
    for (final waiting in [..._waiting.values]) {
      if (waiting.isCompleted) continue;
      waiting.completeError(
        const HomeAssistantFailure(HomeAssistantFault.unreachable),
      );
    }
    _waiting.clear();
  }
}
