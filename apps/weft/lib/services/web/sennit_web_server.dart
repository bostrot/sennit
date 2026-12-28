import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:weft_remote/weft_remote.dart';

import '../../data/chat_repository.dart';
import '../remote/remote_chat_host.dart';
import 'limited_socket.dart';
import 'pairing_registry.dart';

/// One browser connected right now.
class WebSession {
  WebSession(this.browser, this.host, {this.relayed = false});
  final PairedBrowser browser;
  final RemoteChatHost host;

  /// Came through the relay rather than the LAN listener.
  final bool relayed;
}

/// A browser on this network asking to pair by number matching: what the
/// phone asks its user, and where the answer goes.
class PairingPrompt {
  PairingPrompt({
    required this.browserName,
    required this.choices,
    this.address,
    Future<void>? gone,
  }) : gone = gone ?? Completer<void>().future;

  /// What the browser calls itself, e.g. "Firefox · Windows", or nothing when
  /// it is no name this app's page sends. Unverified.
  final String browserName;

  /// The browser's address on this network, when it came over the LAN.
  final String? address;

  /// The codes to offer; one is what the browser shows.
  final List<int> choices;

  /// Completes when the browser leaves or the time is up: close the prompt.
  final Future<void> gone;

  final _answer = Completer<int?>();

  /// The code the user picked, or null for "Don't connect".
  Future<int?> get answer => _answer.future;

  bool get answered => _answer.isCompleted;

  void choose(int? code) {
    if (!_answer.isCompleted) _answer.complete(code);
  }
}

/// Serves Sennit Web from this device: the verified bundle's files over plain
/// HTTP, and the app's data over one end-to-end encrypted WebSocket per
/// browser.
///
/// The files are public — they are on the release page — so serving them in
/// the clear gives nothing away. Everything else goes through the handshake in
/// `weft_remote`'s `SecureChannel`, which only a paired browser, or one
/// holding the pairing token from the QR code on this screen, gets through.
class SennitWebServer {
  SennitWebServer({
    required this.bundle,
    required this.key,
    required this.registry,
    required this.repository,
    required this.deviceName,
    this.lan = true,
    this.port = 0,
    this.extraHandlers = const {},
    this.settings,
    this.countedUnread,
    this.askToPair,
    this.patience = const Duration(seconds: 15),
    PairingGuard? guard,
  }) : guard = guard ?? PairingGuard();

  /// The unpacked, verified bundle.
  final Directory bundle;
  final StaticKey key;
  final PairingRegistry registry;
  final ChatRepository Function() repository;
  final String deviceName;

  /// Every interface when true; loopback only otherwise (for a tunnel or a
  /// relay running on this machine).
  final bool lan;
  final int port;

  /// Calls beyond the chat repository — media, settings — wired by the app.
  final Map<String, RpcHandler> extraHandlers;

  /// The preferences each browser mirrors.
  final Map<String, String> Function()? settings;

  /// The rooms that count for less than they hold; see `CountedUnread`.
  final Map<String, int> Function()? countedUnread;

  /// Shows a pairing request to the user. Without it, a browser can only
  /// pair with the QR code.
  final void Function(PairingPrompt prompt)? askToPair;

  /// How long the user has to answer on the phone.
  static const Duration pairingTimeout = Duration(minutes: 2);

  /// How long a browser has for each step until the phone knows it.
  final Duration patience;

  /// How often browsers may ask to pair.
  final PairingGuard guard;

  /// What a browser may send, in bytes, for one request and before it proved
  /// who it is. The page waits for the answer to its first message, which is
  /// short, before it sends more.
  static const int mostAtFirst = 16 * 1024;

  bool _pairing = false;

  /// Every open connection, and whether it came through the relay.
  final Map<FrameSocket, bool> _open = {};

  /// Those that have not proved who they are. Enough for a browser that comes
  /// back with many tabs at once. All browsers on the relay look like one
  /// address, so they have places of their own.
  final _knocking = Places<FrameSocket>(most: 96, mostFrom: 32);
  final _knockingOnRelay = Places<FrameSocket>(most: 96, mostFrom: 96);

  HttpServer? _server;
  LimitedListener? _listener;
  Timer? _heldUpTimer;
  final List<WebSession> _sessions = [];
  final _changes = StreamController<void>.broadcast();

  /// Fires when a browser connects, disconnects or pairs.
  Stream<void> get changes => _changes.stream;

  List<WebSession> get sessions => List.unmodifiable(_sessions);

  int? get boundPort => _server?.port;

  bool get isRunning => _server != null;

  /// Opens the LAN listener. Relayed browsers need no listener; they arrive
  /// through [serveSocket] and [file].
  Future<void> start() async {
    if (_server != null) return;
    final listener = await LimitedListener.bind(
      lan ? InternetAddress.anyIPv4 : InternetAddress.loopbackIPv4,
      port,
      limit: mostAtFirst,
      places: Places(most: 256, mostFrom: 64),
    );
    // A connection without a whole request for this long is ended.
    final server = HttpServer.listenOn(listener)..idleTimeout = patience;
    server.listen((request) => unawaited(_handle(request, listener)));
    _server = server;
    _listener = listener;
    guard.allow();
    _changed();
  }

  /// Closes the LAN listener and ends the sessions that came through it.
  Future<void> stopListening() async {
    final server = _server;
    _server = null;
    for (final s in [..._sessions]) {
      if (!s.relayed) s.host.dispose();
    }
    _hangUp((relayed) => !relayed);
    guard.allow();
    await _closeListener(server);
    _changed();
  }

  /// Closes everything: the listener and every session, relayed or not.
  Future<void> stop() async {
    final server = _server;
    _server = null;
    for (final s in [..._sessions]) {
      s.host.dispose();
    }
    _sessions.clear();
    _hangUp((_) => true);
    _heldUpTimer?.cancel();
    await _closeListener(server);
    _changed();
  }

  Future<void> _closeListener(HttpServer? server) async {
    final listener = _listener;
    _listener = null;
    await listener?.close();
    await server?.close(force: true);
  }

  /// Whether browsers were lately told to wait because of many others.
  bool get isHeldUp => guard.isHeldUp;

  /// What [isHeldUp] was when the screen last heard from here.
  bool _saidHeldUp = false;

  void _changed() {
    _saidHeldUp = isHeldUp;
    if (!isHeldUp) _heldUpTimer?.cancel();
    _changes.add(null);
  }

  /// Lets the screen say so, and take it back when it is over.
  void _noteHeldUp() {
    if (isHeldUp != _saidHeldUp) _changed();
    if (!isHeldUp || (_heldUpTimer?.isActive ?? false)) return;
    _heldUpTimer = Timer(
      PairingGuard.heldUpFor + const Duration(seconds: 1),
      _noteHeldUp,
    );
  }

  /// Ends the connections of one kind, whatever they are in the middle of.
  void _hangUp(bool Function(bool relayed) which) {
    for (final MapEntry(key: socket, value: relayed) in [..._open.entries]) {
      if (!which(relayed)) continue;
      _forget(socket);
      unawaited(socket.close());
    }
  }

  void _forget(FrameSocket socket) {
    _open.remove(socket);
    _known(socket);
  }

  /// [socket] needs no place any more.
  void _known(FrameSocket socket) {
    _knocking.leave(socket);
    _knockingOnRelay.leave(socket);
  }

  /// Ends every live session of a browser whose pairing was just removed.
  void disconnect(String browserKey) {
    for (final s in [..._sessions]) {
      if (s.browser.key == browserKey) s.host.dispose();
    }
  }

  /// This device's addresses a browser on the same network can reach.
  static Future<List<String>> lanAddresses() async {
    final out = <String>[];
    for (final iface in await NetworkInterface.list(
      type: InternetAddressType.IPv4,
    )) {
      for (final a in iface.addresses) {
        if (!a.isLoopback && !a.isLinkLocal) out.add(a.address);
      }
    }
    return out;
  }

  Future<void> _handle(HttpRequest request, LimitedListener listener) async {
    try {
      if (request.uri.path == '/ws' &&
          WebSocketTransformer.isUpgradeRequest(request)) {
        final address = request.connectionInfo?.remoteAddress.address;
        final mayAsk = isOwnPage(
          host: request.headers.value('host'),
          origin: request.headers.value('origin'),
        );
        final socket = await upgradeWithLimit(request, listener);
        // Switched off in the meantime.
        if (!isRunning) return socket.connection.destroy();
        await serveSocket(socket, address: address, mayAsk: mayAsk);
        return;
      }
      // Answered once all of it is here. The page only asks for files this way;
      // whatever a browser sends goes over its encrypted connection, however
      // long that takes.
      try {
        await request.drain<void>().timeout(patience);
      } on Object {
        listener.connectionOf(request)?.destroy();
        return;
      }
      final response = request.response;
      if (request.method != 'GET' && request.method != 'HEAD') {
        response.statusCode = HttpStatus.methodNotAllowed;
        await response.close();
        return;
      }
      final file = await this.file(
        Uri.decodeComponent(request.uri.path),
        etag: request.headers.value('if-none-match'),
      );
      response.statusCode = file.status;
      file.headers.forEach(response.headers.set);
      if (file.body != null && request.method == 'GET') {
        await response.addStream(file.body!);
      }
      await response.close();
    } on Object {
      try {
        request.response.statusCode = HttpStatus.internalServerError;
        await request.response.close();
      } on Object {
        // The connection is already gone.
      }
    }
  }

  /// Whether a connection comes from the page this server hands out, opened
  /// under an address of this network: a number, or a name that means nothing
  /// outside it. Only such a page may ask to pair by number; under any other
  /// name the QR code is the way.
  static bool isOwnPage({String? host, String? origin}) {
    final page = Uri.tryParse(origin ?? '');
    if (host == null || page == null || page.host.isEmpty) return false;
    if (origin != '${page.scheme}://$host') return false;
    final name = page.host.toLowerCase();
    return InternetAddress.tryParse(name) != null ||
        !name.contains('.') ||
        const ['.local', '.lan', '.home.arpa', '.internal'].any(name.endsWith);
  }

  static const Map<String, String> _types = {
    '.html': 'text/html; charset=utf-8',
    '.js': 'text/javascript',
    '.mjs': 'text/javascript',
    '.json': 'application/json',
    '.wasm': 'application/wasm',
    '.png': 'image/png',
    '.ico': 'image/x-icon',
    '.svg': 'image/svg+xml',
    '.css': 'text/css',
    '.otf': 'font/otf',
    '.ttf': 'font/ttf',
    '.woff2': 'font/woff2',
    '.frag': 'application/octet-stream',
    '.bin': 'application/octet-stream',
    '.symbols': 'application/octet-stream',
  };

  /// One of the bundle's files, for a GET of [path] — over the LAN listener
  /// or through the relay.
  ///
  /// [base] is where the app lives on the host serving it: `/` here, the
  /// phone's own path on a relay. The page's `<base href>` is set to it, so
  /// every file the page loads resolves under the same path.
  Future<WebFile> file(String path, {String? etag, String base = '/'}) async {
    const common = {
      'X-Content-Type-Options': 'nosniff',
      'Referrer-Policy': 'no-referrer',
      'X-Robots-Tag': 'noindex',
    };
    if (path == '/' || path.isEmpty) path = '/index.html';
    final file = File(p.normalize(p.join(bundle.path, path.substring(1))));
    // Nothing outside the bundle, and nothing that is not a plain file.
    if (!p.isWithin(bundle.path, file.path) ||
        p.basename(file.path).startsWith('.') ||
        !file.existsSync()) {
      return const WebFile(HttpStatus.notFound, common);
    }
    // Revalidated on every load, answered with 304 while unchanged: a new
    // bundle — an app update — must never run against a cached old one, and
    // over a relay a 304 is all the second load costs.
    final stat = file.statSync();
    final tag =
        '"${stat.size.toRadixString(36)}-'
        '${stat.modified.millisecondsSinceEpoch.toRadixString(36)}"';
    final headers = {
      ...common,
      'Content-Type':
          _types[p.extension(file.path)] ?? 'application/octet-stream',
      'Cache-Control': 'no-cache',
      'ETag': tag,
    };
    if (etag == tag) return WebFile(HttpStatus.notModified, headers);
    if (p.basename(file.path) == 'index.html') {
      final html = (await file.readAsString()).replaceFirst(
        RegExp(r'<base href="[^"]*">'),
        '<base href="$base">',
      );
      return WebFile(HttpStatus.ok, headers, Stream.value(utf8.encode(html)));
    }
    return WebFile(HttpStatus.ok, headers, file.openRead());
  }

  /// Runs the handshake on a new browser socket — straight from the LAN
  /// listener or relayed — and, if the browser is let in, serves it.
  ///
  /// A first frame that asks to pair by number goes to [_pairByNumber]
  /// instead; [mayAsk] says whether this page may do that.
  Future<void> serveSocket(
    FrameSocket socket, {
    bool relayed = false,
    String? address,
    bool mayAsk = true,
  }) async {
    final leaves = (relayed ? _knockingOnRelay : _knocking).take(
      socket,
      address ?? '',
    );
    if (leaves != null) {
      _forget(leaves);
      unawaited(leaves.close());
    }
    _open[socket] = relayed;
    final frames = StreamIterator(socket.incoming);
    var letIn = false;
    try {
      final hello = await _nextText(frames);
      if (NumberPairing.isRequest(hello)) {
        await _pairByNumber(
          socket,
          frames,
          hello,
          mayAsk: mayAsk && !relayed,
          address: address,
        );
      } else {
        letIn = await _letIn(socket, frames, hello, relayed: relayed);
      }
    } on HandshakeException catch (e) {
      // Another key than this phone's is a pairing with another phone, or
      // with this one before it was set up anew.
      if (e.failure != HandshakeFailure.protocol) {
        socket.add(HandshakeResponder.notPairedReply());
      }
    } on Object {
      // Too slow, gone, or not one of our pages.
    } finally {
      if (!letIn) {
        _forget(socket);
        unawaited(frames.cancel());
        await socket.close();
      }
    }
  }
}

extension on SennitWebServer {
  Future<String> _nextText(StreamIterator<Object?> frames) async {
    if (await frames.moveNext().timeout(patience)) {
      if (frames.current case final String text
          when text.length <= SennitWebServer.mostAtFirst) {
        return text;
      }
    }
    throw const PairingException(PairingFailure.protocol);
  }

  bool _tokenMatches(String? token, String browserKey) =>
      registry.tokenMatches(token) ||
      registry.boundTokenMatches(token, browserKey);

  /// The handshake of a browser that is paired or brings a token. Whether it
  /// was let in. Switching off, or removing the browser, ends it.
  Future<bool> _letIn(
    FrameSocket socket,
    StreamIterator<Object?> frames,
    String hello, {
    required bool relayed,
  }) async {
    bool isWelcome(String browserKey, String? token) =>
        registry.isPaired(browserKey) || _tokenMatches(token, browserKey);

    final result = await HandshakeResponder(self: key, name: deviceName)
        .respond(
          hello,
          admit: (browserKey, _, token) async => isWelcome(browserKey, token),
        );
    final browserKey = result.session.peerKey;
    if (!_open.containsKey(socket) || !isWelcome(browserKey, result.token)) {
      return false;
    }
    socket.add(result.reply);
    final rest = StreamController<Object?>();
    unawaited(() async {
      while (await frames.moveNext()) {
        rest.add(frames.current);
      }
      await rest.close();
    }());

    // Paired only once the browser proved its key with a frame that opens.
    bool prove() {
      if (!_open.containsKey(socket)) return false;
      if (registry.isPaired(browserKey)) {
        registry.touch(browserKey);
      } else if (_tokenMatches(result.token, browserKey)) {
        registry.pair(browserKey, result.session.peerName);
        guard.allow();
      } else {
        return false;
      }
      _known(socket);
      if (socket is LimitedWebSocket) socket.connection.lift();
      _changed();
      return true;
    }

    final host = RemoteChatHost(
      repository(),
      SecureLink(
        socket,
        result.session,
        incoming: rest.stream,
        onProven: prove,
      ),
      extraHandlers: extraHandlers,
      settings: settings,
      countedUnread: countedUnread,
    );
    final browser = PairedBrowser(
      key: browserKey,
      name: result.session.peerName,
      pairedAt: DateTime.now(),
    );
    final session = WebSession(browser, host, relayed: relayed);
    _sessions.add(session);
    _changed();
    final silent = Timer(patience, () {
      if (_knocking.has(socket) || _knockingOnRelay.has(socket)) host.dispose();
    });
    unawaited(
      host.done.then((_) {
        silent.cancel();
        _forget(socket);
        _sessions.remove(session);
        _changed();
      }),
    );
    return true;
  }

  /// Number matching: agree on keys with the browser, ask the user to pick
  /// the code it shows, and hand it a token bound to its key if they do. The
  /// browser then reconnects with that token through the regular handshake.
  ///
  /// One question at a time, with a pause after one that came to nothing,
  /// only over this network — on the relay anyone who knew the address could
  /// make the phone ask — and only when the app has somewhere to ask.
  Future<void> _pairByNumber(
    FrameSocket socket,
    StreamIterator<Object?> frames,
    String request, {
    required bool mayAsk,
    String? address,
  }) async {
    final ask = askToPair;
    final from = address ?? '';

    /// Tells the browser why the phone cannot ask now, if it cannot.
    bool isRefused() {
      final pause = guard.pauseOf(from);
      if (ask != null && mayAsk && pause == null && !_pairing) return false;
      _noteHeldUp();
      socket.add(
        ask == null || !mayAsk
            ? NumberPairing.refusal(PairingFailure.unavailable)
            : NumberPairing.refusal(PairingFailure.busy, wait: pause),
      );
      return true;
    }

    if (isRefused()) return;
    if (guard.start(from) case final pause?) {
      _noteHeldUp();
      socket.add(NumberPairing.refusal(PairingFailure.busy, wait: pause));
      return;
    }
    final responder = PairingResponder(self: key, name: deviceName);
    final gone = Completer<void>();
    var isAsking = false;
    try {
      socket.add(await responder.answer(request));
      final code = await responder.verify(await _nextText(frames));
      // One question at a time.
      if (!_open.containsKey(socket) || isRefused()) return;
      _pairing = isAsking = true;
      // There is only one of these, and it may take its time.
      _known(socket);
      // The browser sends nothing more; its socket ending means it left.
      unawaited(
        frames.moveNext().then<void>(
          (_) {
            if (!gone.isCompleted) gone.complete();
          },
          onError: (Object _) {
            if (!gone.isCompleted) gone.complete();
          },
        ),
      );
      final prompt = PairingPrompt(
        browserName: responder.browserName,
        address: address,
        choices: NumberPairing.choices(code),
        gone: gone.future,
      );
      ask!(prompt);
      final chosen = await Future.any([
        prompt.answer,
        gone.future.then((_) => null),
      ]).timeout(SennitWebServer.pairingTimeout);
      // Switched off: no fault of the browser.
      if (!_open.containsKey(socket)) return;
      if (chosen == code && !gone.isCompleted) {
        final token = registry.issueTokenFor(responder.browserKey);
        socket.add(await responder.accept(code, token));
        return;
      }
      guard.failed(
        from,
        wrongPick: chosen != code && prompt.choices.contains(chosen),
      );
      if (gone.isCompleted) return;
      socket.add(
        NumberPairing.refusal(
          chosen == null ? PairingFailure.declined : PairingFailure.mismatch,
        ),
      );
    } on PairingException catch (e) {
      socket.add(NumberPairing.refusal(e.failure));
    } on TimeoutException {
      if (isAsking) guard.failed(from);
      socket.add(NumberPairing.refusal(PairingFailure.timeout));
    } finally {
      if (isAsking) _pairing = false;
      if (!gone.isCompleted) gone.complete();
    }
  }
}

/// A file's answer, ready for either transport.
class WebFile {
  const WebFile(this.status, this.headers, [this.body]);
  final int status;
  final Map<String, String> headers;
  final Stream<List<int>>? body;
}
