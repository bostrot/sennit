import 'dart:async';
import 'dart:isolate';
import 'dart:ui' show IsolateNameServer;

/// Who holds the Matrix client in this process.
///
/// Every engine Sennit runs in one process — the app's, the sync daemon's, the
/// one FCM starts for a poke, the one `flutter_local_notifications` starts for
/// a reply from the car — can open a client on the same database, and two
/// open at once is the one thing that must not happen. Each keeps the room's
/// outbound Megolm session in memory, so the one that has been idle encrypts
/// at a message index the other has already used, and every receiving client
/// rejects that message as a replay: "Unable to decrypt", for good, on every
/// device. Seen on 7 December: a reply sent from a notification by a headless
/// client booted at 09:14 reused an index the app had spent at 09:27, and the
/// owner never could read it. The same goes for the Olm sessions under them.
///
/// Two names keep that from happening:
///
/// - [kAppClientPortName] is held by the app's own client from before it
///   opens until it closes. A headless boot asks [appClientAlive] first and
///   stays out of the way while the answer is yes.
/// - [kHeadlessClientPortName] is held by a headless boot from the moment it
///   starts opening. The app calls [releaseHeadlessClient] before it opens its
///   own, and the headless one closes first.
const String kAppClientPortName = 'weft.matrix_client.app';

/// See [kAppClientPortName].
const String kHeadlessClientPortName = 'weft.matrix_client.headless';

const String _ping = 'ping';
const String _release = 'release';
const String _accepted = 'accepted';
const String _done = 'done';

/// One side's hold on a name; [close] gives it up.
class ClientLease {
  ClientLease._(this._name, this._port);

  final String _name;
  final ReceivePort _port;

  /// Gives the name up, unless someone has taken it over since: a headless
  /// client closing after the app registered must not unregister the app.
  void close() {
    if (IsolateNameServer.lookupPortByName(_name) == _port.sendPort) {
      IsolateNameServer.removePortNameMapping(_name);
    }
    _port.close();
  }
}

ClientLease _serve(String name, Future<void> Function(String request) answer) {
  final port = ReceivePort();
  IsolateNameServer.removePortNameMapping(name);
  IsolateNameServer.registerPortWithName(port.sendPort, name);
  port.listen((message) {
    if (message is! List || message.length != 2) return;
    final request = message[0];
    final reply = message[1];
    if (request is! String || reply is! SendPort) return;
    // Accepted before the work starts, so the asker can tell "nobody is here"
    // from "closing, slowly", as with a forwarded notification action.
    reply.send(_accepted);
    unawaited(
      answer(request).then(
        (_) => reply.send(_done),
        // Done all the same: the asker is waiting to open its own client, and
        // one that failed to close cleanly is still not using it.
        onError: (Object _) => reply.send(_done),
      ),
    );
  });
  return ClientLease._(name, port);
}

/// Asks whoever serves [name] for [request]. False when nobody accepts within
/// [acceptWithin], which is also what a registration left by a dead isolate
/// gives, or when the work is not done within [doneWithin].
Future<bool> _ask(
  String name,
  String request, {
  required Duration acceptWithin,
  required Duration doneWithin,
}) async {
  final target = IsolateNameServer.lookupPortByName(name);
  if (target == null) return false;
  final replies = ReceivePort();
  final answers = StreamIterator<Object?>(replies);
  try {
    target.send([request, replies.sendPort]);
    final accepted = await answers.moveNext().timeout(
      acceptWithin,
      onTimeout: () => false,
    );
    if (!accepted || answers.current != _accepted) return false;
    final done = await answers.moveNext().timeout(
      doneWithin,
      onTimeout: () => false,
    );
    return done && answers.current == _done;
  } finally {
    replies.close();
    unawaited(answers.cancel());
  }
}

/// The app's claim, taken before its client opens.
ClientLease claimAppClient({String name = kAppClientPortName}) =>
    _serve(name, (_) async {});

/// Whether the app's client is open in this process.
Future<bool> appClientAlive({
  String name = kAppClientPortName,
  Duration within = const Duration(seconds: 2),
}) => _ask(name, _ping, acceptWithin: within, doneWithin: within);

/// A headless boot's claim: [release] closes its client when the app asks.
ClientLease serveHeadlessClient(
  Future<void> Function() release, {
  String name = kHeadlessClientPortName,
}) => _serve(name, (request) async {
  if (request == _release) await release();
});

/// Asks a headless client in this process to close, and waits until it has;
/// true when one did.
///
/// The app waits on this before it opens, so a registration left behind by a
/// dead isolate costs it [acceptWithin] and no more.
Future<bool> releaseHeadlessClient({
  String name = kHeadlessClientPortName,
  Duration acceptWithin = const Duration(seconds: 1),
  Duration doneWithin = const Duration(seconds: 10),
}) => _ask(name, _release, acceptWithin: acceptWithin, doneWithin: doneWithin);

/// The name a background start holds while it has the message index open.
const String kHeadlessStoresPortName = 'weft.stores.headless';

/// A background start's claim on the index: [release] closes it when the app
/// asks.
ClientLease serveHeadlessStores(
  Future<void> Function() release, {
  String name = kHeadlessStoresPortName,
}) => _serve(name, (request) async {
  if (request == _release) await release();
});

/// Asks a background start in this process to close the message index, which
/// the app needs to itself while it encrypts one from before encryption.
Future<void> releaseHeadlessStores({String name = kHeadlessStoresPortName}) =>
    _ask(
      name,
      _release,
      acceptWithin: const Duration(seconds: 1),
      doneWithin: const Duration(seconds: 5),
    );
