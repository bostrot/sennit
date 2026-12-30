import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:weft_remote/weft_remote.dart';
import 'package:web/web.dart' as web;

import '../../data/remote_chat_repository.dart';
import '../remote/remote_protocol.dart';
import 'one_browser.dart';
import 'page_addresses.dart';
import 'page_move.dart';
import 'phone_connection_errors.dart';
import 'phone_watch.dart';

/// Per path as well as per origin: on a relay every phone shares the origin
/// and has its own path, and each pairing belongs to one phone.
final _addresses = PageAddresses(_LocalStorage());

String get _here => web.window.location.pathname;

/// Whether this page came over a relay.
bool get isOnRelay => PageAddresses.isOnRelay(_here);

/// Reads the pairing from the address, connects to the phone that served
/// this page, and hands back its repository.
///
/// A browser paired by number matching brings the token the phone handed it
/// in [pairWithPhone]. The QR code's address carries the phone's key and a
/// one-time token in the fragment, which browsers never send to a server — so
/// neither the tunnel nor the relay ever sees them. They are taken out of the
/// address bar as soon as they are read, so the token is not left in history
/// or a bookmark.
///
/// When the phone has moved to a new address, the page goes there; the one
/// before is tried only when the new one does not answer.
Future<RemoteChatRepository> connectToPhone() async {
  final moved = _moved;
  _moved = null;
  if (moved != null) {
    if (!moved.line.isOver) {
      _settleAt(moved.path);
      return moved.line;
    }
    // Gone in the last moment. The pairing here is still there.
    unawaited(moved.line.dispose());
  }

  final fragment = Uri.splitQueryString(
    web.window.location.hash.replaceFirst('#', ''),
  );
  String? token = _matchedToken;
  _matchedToken = null;
  if (fragment['p'] case final phone?) {
    _addresses.pair(_here, phone);
    token = fragment['t'];
    // Flutter's router keeps its own entry in the state; keep it.
    web.window.history.replaceState(
      web.window.history.state,
      '',
      web.window.location.pathname + web.window.location.search,
    );
  }
  var problem = const PhoneConnectionException(
    PhoneConnectionProblem.notPaired,
  );
  for (final path in _addresses.from(_here)) {
    try {
      final repository = await _connectAt(
        path,
        token: path == _here ? token : null,
      );
      _settleAt(path);
      return repository;
    } on PhoneConnectionException catch (e) {
      problem = e;
      _giveUpAt(path, e);
    }
  }
  throw problem;
}

/// A page connected at the phone's new address, for the next [connectToPhone].
({String path, RemoteChatRepository line})? _moved;
bool _isMoving = false;

/// This page is at [path] from now on, without loading it all again: the
/// phone serves the same files at every address it has.
void _settleAt(String path) {
  if (path != _here) {
    final location = web.window.location;
    web.window.history.replaceState(
      web.window.history.state,
      '',
      path + location.search + location.hash,
    );
    web.document.querySelector('base')?.setAttribute('href', path);
  }
  _addresses.settle(path);
}

/// The phone does not know the key kept for [path], where it moved: the one
/// this page has here is copied again when the phone says so again.
void _giveUpAt(String path, PhoneConnectionException e) {
  if (path != _here &&
      e.problem == PhoneConnectionProblem.notPaired &&
      _addresses.phoneAt(_here) != null) {
    _addresses.drop(path);
  }
}

/// Goes to the phone's new address, once it works and nobody is in the middle
/// of something here. Until then everything stays as it is; the phone says it
/// again.
Future<void> _moveTo(
  String path,
  RemoteChatRepository current,
  Future<void> ready,
) async {
  if (_isMoving) return;
  _isMoving = true;
  try {
    // Before that, the page still waits for its chats.
    await Future.any([ready, current.done]);
    if (current.isOver) return;
    final next = await _connectAt(path);
    // When this one is over, the page is connecting again by itself, and goes
    // there first.
    if (!await mayLeave(
      current,
      next,
      isInUse: () => _isInUse,
      letGo: _letGo,
    )) {
      return await next.dispose();
    }
    _moved = (path: path, line: next);
    await current.hangUp();
  } on PhoneConnectionException catch (e) {
    _giveUpAt(path, e);
  } on Object {
    // Whatever it was, this page is still connected where it is.
  } finally {
    _isMoving = false;
  }
}

/// A field that keeps the caret while the screens are built anew comes back
/// empty when a screen reader is in use.
Future<void> _letGo() async {
  final field = web.document.activeElement;
  if (field == null || !field.isA<web.HTMLElement>()) return;
  (field as web.HTMLElement).blur();
  await Future<void>.delayed(const Duration(milliseconds: 200));
}

/// Whether somebody typed or clicked here just now.
bool get _isInUse {
  final last = _lastInput;
  return last != null &&
      web.document.visibilityState == 'visible' &&
      DateTime.now().difference(last) < const Duration(seconds: 10);
}

DateTime? _lastInput;
bool _isWatchingInput = false;

void _watchInput() {
  if (_isWatchingInput) return;
  _isWatchingInput = true;
  final note = ((web.Event _) {
    _lastInput = DateTime.now();
  }).toJS;
  for (final kind in ['keydown', 'input', 'pointerdown', 'wheel']) {
    web.window.addEventListener(
      kind,
      note,
      web.AddEventListenerOptions(capture: true, passive: true),
    );
  }
}

/// The key of the phone this page is connected with. Another tab can take the
/// pairing at this page's address away.
String? _phone;
bool _isWatchingPairing = false;

/// Starts this page over when the browser is unpaired in another tab,
/// whichever of the phone's addresses the two are at.
void _watchPairing() {
  if (_isWatchingPairing) return;
  _isWatchingPairing = true;
  // Only what other tabs change is told here.
  web.window.addEventListener(
    'storage',
    ((web.Event _) => _lookForPairing()).toJS,
  );
  // A page that slept is not told.
  pageWakes.listen((_) => _lookForPairing());
}

void _lookForPairing() {
  if (_phone case final phone? when !_addresses.isPairedWith(phone)) {
    _phone = null;
    web.window.location.reload();
  }
}

/// Connects at [path], one of this phone's addresses on this website.
Future<RemoteChatRepository> _connectAt(String path, {String? token}) async {
  final phone = _addresses.phoneAt(path);
  if (phone == null) {
    throw const PhoneConnectionException(PhoneConnectionProblem.notPaired);
  }
  final self = await _browserKey(path);
  // As it is kept: a key that was loaded is written out in another way than
  // the same key when it was made.
  final seed = _addresses.browserAt(path) ?? await self.exportSeed();
  final socket = await _openSocket(path);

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
      await socket.close();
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
  final ready = Completer<void>();
  late final RemoteChatRepository repository;
  repository = RemoteChatRepository(
    SecureLink(
      socket,
      session,
      incoming: rest.stream,
      mostInPieces: SecureLink.mostForPage,
    ),
    handlers: {
      ..._browserNotes(path, seed).handlers,
      // Comes from the phone this page is paired with: nobody else has the
      // keys of this connection.
      RemoteMethods.addressMove: (p) async {
        final to = p['path'];
        if (to is! String ||
            !_addresses.move(from: path, to: to, phone: phone, seed: seed)) {
          return false;
        }
        unawaited(_moveTo(to, repository, ready.future));
        return true;
      },
    },
  );
  try {
    await connectAndWatch(repository, pageWakes);
  } on RemoteException catch (e) {
    if (e.code == RemoteException.disconnected) _matchedToken = token;
    unawaited(repository.dispose());
    throw PhoneConnectionException(
      e.code == RemoteException.disconnected
          ? socket.whyClosed
          : PhoneConnectionProblem.versionMismatch,
    );
  }
  _watchInput();
  _phone = phone;
  _watchPairing();
  // It may have been unpaired while this page was still connecting.
  _lookForPairing();
  ready.complete();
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

/// This browser's static key at [path], made on first use and kept in this
/// origin's storage.
Future<StaticKey> _browserKey(String path) async {
  if (_addresses.browserAt(path) case final seed?) {
    return StaticKey.fromSeed(_decode(seed));
  }
  final self = await StaticKey.generate();
  _addresses.keepBrowser(path, await self.exportSeed());
  return self;
}

/// The notes of this page at [path], made once: a reconnection keeps what it
/// heard. They are left at every address the phone has, since the tabs of one
/// browser do not move all at once.
BrowserNotes _browserNotes(String path, String seed) => _notes[path] ??= () {
  final storage = web.window.localStorage;
  final name = PageAddresses.noteKey(path);
  web.BroadcastChannel? channel;
  try {
    channel = web.BroadcastChannel(name);
  } on Object {
    // An older browser: the storage has to do.
  }
  final notes = BrowserNotes(
    hasKey: () => _addresses
        .all(path)
        .any((address) => _addresses.browserAt(address) == seed),
    write: (note) {
      for (final address in _addresses.all(path)) {
        storage.setItem(PageAddresses.noteKey(address), note);
      }
    },
    read: () => storage.getItem(name),
    tell: (note) {
      channel?.postMessage(note.toJS);
      for (final address in _addresses.all(path)) {
        if (address == path) continue;
        try {
          web.BroadcastChannel(PageAddresses.noteKey(address))
            ..postMessage(note.toJS)
            ..close();
        } on Object {
          // As above.
        }
      }
    },
  );
  channel?.onmessage = ((web.MessageEvent event) {
    final note = event.data;
    if (note.isA<JSString>()) notes.heard((note! as JSString).toDart);
  }).toJS;
  return notes;
}();
final Map<String, BrowserNotes> _notes = {};

/// This website's storage. On its own, so that what is done with it can be
/// tested without a browser.
class _LocalStorage implements PageStorage {
  web.Storage get _storage => web.window.localStorage;

  @override
  Iterable<String> get keys => [
    for (var i = 0; i < _storage.length; i++) ?_storage.key(i),
  ];

  @override
  String? read(String key) => _storage.getItem(key);

  @override
  void write(String key, String value) => _storage.setItem(key, value);

  @override
  void remove(String key) => _storage.removeItem(key);
}

/// The socket to the phone at [path] on the website this page came from.
Future<_BrowserSocket> _openSocket(String path) async {
  final location = web.window.location;
  final scheme = location.protocol == 'https:' ? 'wss' : 'ws';
  final socket = _BrowserSocket(
    web.WebSocket('$scheme://${location.host}${path}ws'),
  );
  try {
    await openWithin(const Duration(seconds: 10), socket, socket.opened);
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
  final self = await _browserKey(_here);
  final socket = await _openSocket(_here);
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
    _addresses.pair(
      _here,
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

/// Drops this browser's pairing, at every address of the phone, and reloads to the connect screen; the next
/// connection needs a fresh QR code from the phone.
void forgetPhone() {
  _addresses.forget(_here, phone: _phone);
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
