import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:weft_remote/weft_remote.dart';
import 'package:web/web.dart' as web;

import '../../data/remote_chat_repository.dart';
import 'one_browser.dart';
import 'phone_connection_errors.dart';
import 'phone_watch.dart';

// Per path as well as per origin: on a relay every phone shares the origin
// and has its own path, and each pairing belongs to one phone.
String get _phoneKey => 'sennit.web.phone${_scope()}';
String get _browserSeed => 'sennit.web.browser${_scope()}';
String get _noteKey => 'sennit.web.note${_scope()}';
String _scope() {
  final path = web.window.location.pathname;
  return path == '/' ? '' : path;
}

/// Reads the pairing from the address, connects to the phone that served
/// this page, and hands back its repository.
///
/// A browser paired by number matching brings the token the phone handed it
/// in [pairWithPhone]. The QR code's address carries the phone's key and a one-time token in the
/// fragment, which browsers never send to a server — so neither the tunnel
/// nor the relay ever sees them. They are taken out of the address bar as soon
/// as they are read, so the token is not left in history or a bookmark.
Future<RemoteChatRepository> connectToPhone() async {
  final storage = web.window.localStorage;
  final fragment = Uri.splitQueryString(
    web.window.location.hash.replaceFirst('#', ''),
  );
  String? token = _matchedToken;
  _matchedToken = null;
  if (fragment['p'] case final phone?) {
    storage.setItem(_phoneKey, phone);
    token = fragment['t'];
    // Flutter's router keeps its own entry in the state; keep it.
    web.window.history.replaceState(
      web.window.history.state,
      '',
      web.window.location.pathname + web.window.location.search,
    );
  }
  final phone = storage.getItem(_phoneKey);
  if (phone == null) {
    throw const PhoneConnectionException(PhoneConnectionProblem.notPaired);
  }

  final self = await _browserKey();
  final socket = await _openSocket();

  final initiator = HandshakeInitiator(
    self: self,
    phonePublicKey: _decode(phone, url: true),
    name: _browserName(),
    pairingToken: token,
  );
  final frames = StreamIterator(socket.incoming);
  socket.add(await initiator.start());
  final SecureSession session;
  try {
    if (!await frames.moveNext().timeout(const Duration(seconds: 15)) ||
        frames.current is! String) {
      throw PhoneConnectionException(socket.whyClosed);
    }
    session = await initiator.finish(frames.current! as String);
  } on PhoneConnectionException {
    // Not used up: good for the next try.
    _matchedToken = token;
    rethrow;
  } on HandshakeException {
    await socket.close();
    throw const PhoneConnectionException(PhoneConnectionProblem.notPaired);
  } on TimeoutException {
    await socket.close();
    throw const PhoneConnectionException(PhoneConnectionProblem.unreachable);
  }

  final rest = StreamController<Object?>();
  unawaited(() async {
    while (await frames.moveNext()) {
      rest.add(frames.current);
    }
    await rest.close();
  }());
  final repository = RemoteChatRepository(
    SecureLink(socket, session, incoming: rest.stream),
    handlers: _browserNotes().handlers,
  );
  try {
    // The phone can also hang up halfway: Sennit Web was switched off there.
    await Future.any([
      repository.connect(),
      repository.done.then<void>(
        (_) => throw const RemoteException(RemoteException.disconnected),
      ),
    ]);
  } on RemoteException catch (e) {
    if (e.code == RemoteException.disconnected) _matchedToken = token;
    throw PhoneConnectionException(
      e.code == RemoteException.disconnected
          ? socket.whyClosed
          : PhoneConnectionProblem.versionMismatch,
    );
  }
  watchPhone(repository, pageWakes);
  return repository;
}

/// Each time this page may have missed something: it is visible again, the
/// browser is online again, or the computer slept.
Stream<void> get pageWakes => _wakes ??= () {
  // As long as the page.
  // ignore: close_sinks
  final wakes = StreamController<void>.broadcast();
  void wake([web.Event? _]) => wakes.add(null);
  web.document
    ..addEventListener(
      'visibilitychange',
      ((web.Event _) {
        if (web.document.visibilityState == 'visible') wake();
      }).toJS,
    )
    ..addEventListener('resume', wake.toJS);
  web.window
    ..addEventListener('online', wake.toJS)
    ..addEventListener('pageshow', wake.toJS);
  // A computer can sleep with the page in view, and nothing says so. In the
  // background a timer comes only once a minute.
  var last = DateTime.now();
  Timer.periodic(const Duration(seconds: 15), (_) {
    final now = DateTime.now();
    if (now.difference(last) > const Duration(seconds: 90)) wake();
    last = now;
  });
  return wakes.stream;
}();
Stream<void>? _wakes;

/// The token the phone handed over after number matching, for the next
/// [connectToPhone]. In memory only: it is good once and for a minute.
String? _matchedToken;

/// This browser's static key, made on first use and kept in this origin's
/// storage.
Future<StaticKey> _browserKey() async {
  final storage = web.window.localStorage;
  if (storage.getItem(_browserSeed) case final seed?) {
    return StaticKey.fromSeed(_decode(seed));
  }
  final self = await StaticKey.generate();
  storage.setItem(_browserSeed, await self.exportSeed());
  return self;
}

/// The notes of this page, made once: a reconnection keeps what it heard.
BrowserNotes _browserNotes() => _notes ??= () {
  final storage = web.window.localStorage;
  final key = storage.getItem(_browserSeed);
  web.BroadcastChannel? channel;
  try {
    channel = web.BroadcastChannel(_noteKey);
  } on Object {
    // An older browser: the storage has to do.
  }
  final notes = BrowserNotes(
    hasKey: () => key != null && storage.getItem(_browserSeed) == key,
    write: (note) => storage.setItem(_noteKey, note),
    read: () => storage.getItem(_noteKey),
    tell: (note) => channel?.postMessage(note.toJS),
  );
  channel?.onmessage = ((web.MessageEvent event) {
    final note = event.data;
    if (note.isA<JSString>()) notes.heard((note! as JSString).toDart);
  }).toJS;
  return notes;
}();
BrowserNotes? _notes;

/// The socket to the phone that served this page.
Future<_BrowserSocket> _openSocket() async {
  final location = web.window.location;
  final scheme = location.protocol == 'https:' ? 'wss' : 'ws';
  final socket = _BrowserSocket(
    web.WebSocket('$scheme://${location.host}${location.pathname}ws'),
  );
  try {
    await socket.opened.timeout(const Duration(seconds: 10));
  } on Object {
    throw const PhoneConnectionException(PhoneConnectionProblem.unreachable);
  }
  return socket;
}

/// Pairs this browser by number matching with the phone that served the
/// page: [onCode] gets the code to show while the user picks it on the
/// phone. Completes once the phone accepted; [connectToPhone] then finishes
/// the pairing. Throws [PairingException] when the phone said no, or the
/// [PhoneConnectionException] when it cannot be reached.
Future<void> pairWithPhone({required void Function(String code) onCode}) async {
  final self = await _browserKey();
  final socket = await _openSocket();
  final frames = StreamIterator(socket.incoming);
  try {
    Future<String> next(Duration wait) async {
      if (!await frames.moveNext().timeout(wait) || frames.current is! String) {
        throw PhoneConnectionException(socket.whyClosed);
      }
      return frames.current! as String;
    }

    final initiator = PairingInitiator(self: self, name: _browserName());
    socket.add(await initiator.start());
    socket.add(await initiator.answer(await next(const Duration(seconds: 15))));
    onCode(NumberPairing.format(initiator.code));
    final result = await initiator.finish(
      // The phone's user has a while to answer.
      await next(const Duration(minutes: 3)),
    );
    web.window.localStorage.setItem(
      _phoneKey,
      base64Url.encode(initiator.phonePublicKey).replaceAll('=', ''),
    );
    _matchedToken = result.token;
  } on TimeoutException {
    throw const PairingException(PairingFailure.timeout);
  } finally {
    await frames.cancel();
    await socket.close();
  }
}

/// Drops this browser's pairing and reloads to the connect screen; the next
/// connection needs a fresh QR code from the phone.
void forgetPhone() {
  web.window.localStorage
    ..removeItem(_phoneKey)
    ..removeItem(_browserSeed)
    ..removeItem(_noteKey);
  web.window.location.reload();
}

List<int> _decode(String s, {bool url = false}) {
  final normalized = url ? s.replaceAll('-', '+').replaceAll('_', '/') : s;
  final padded = normalized.padRight((normalized.length + 3) ~/ 4 * 4, '=');
  return Uri.parse('data:;base64,$padded').data!.contentAsBytes();
}

/// A name the phone lists this browser under: the browser and the platform,
/// nothing that identifies the person.
String _browserName() {
  final ua = web.window.navigator.userAgent;
  final browser = ua.contains('Firefox/')
      ? 'Firefox'
      : ua.contains('Edg/')
      ? 'Edge'
      : ua.contains('Chrome/')
      ? 'Chrome'
      : ua.contains('Safari/')
      ? 'Safari'
      : 'Browser';
  final platform = ua.contains('Mac OS')
      ? 'macOS'
      : ua.contains('Windows')
      ? 'Windows'
      : ua.contains('Android')
      ? 'Android'
      : ua.contains('Linux')
      ? 'Linux'
      : ua.contains('iPhone') || ua.contains('iPad')
      ? 'iOS'
      : '';
  return platform.isEmpty ? browser : '$browser · $platform';
}

class _BrowserSocket implements FrameSocket {
  _BrowserSocket(this._socket) {
    _socket.binaryType = 'arraybuffer';
    _socket.onopen = ((web.Event _) {
      if (!_open.isCompleted) _open.complete();
    }).toJS;
    _socket.onerror = ((web.Event _) {
      if (!_open.isCompleted) _open.completeError(StateError('socket error'));
    }).toJS;
    _socket.onmessage = ((web.MessageEvent event) {
      final data = event.data;
      if (data.isA<JSString>()) {
        _in.add((data! as JSString).toDart);
      } else if (data.isA<JSArrayBuffer>()) {
        _in.add((data! as JSArrayBuffer).toDart.asUint8List());
      }
    }).toJS;
    _socket.onclose = ((web.CloseEvent event) {
      _closeCode = event.code;
      if (!_open.isCompleted) _open.completeError(StateError('closed'));
      unawaited(_in.close());
    }).toJS;
  }

  final web.WebSocket _socket;
  final _open = Completer<void>();
  final _in = StreamController<Object?>();

  int? _closeCode;

  /// Why the phone hung up before this browser was in. Without a goodbye
  /// (1006), or over the relay with a plain one (1000), its place went to
  /// another connection.
  PhoneConnectionProblem get whyClosed => switch (_closeCode) {
    kTryAgainLater || 1006 || 1000 => PhoneConnectionProblem.crowded,
    _ => PhoneConnectionProblem.unreachable,
  };

  Future<void> get opened => _open.future;

  @override
  Stream<Object?> get incoming => _in.stream;

  @override
  void add(Object frame) {
    if (_socket.readyState != web.WebSocket.OPEN) return;
    if (frame is String) {
      _socket.send(frame.toJS);
    } else if (frame is List<int>) {
      _socket.send(Uint8List.fromList(frame).toJS);
    }
  }

  @override
  Future<void> close() async => _socket.close();
}
