import 'dart:async';
import 'dart:isolate';
import 'dart:ui' show IsolateNameServer;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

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
///   opens until it closes. There is one window with one client at a time, see
///   [waitUntilOnlyWindow]. A headless boot asks [appClientAlive] first and
///   stays out of the way while the answer is yes.
/// - [kHeadlessClientPortName] is held by a headless boot from the moment it
///   starts opening. The app calls [releaseHeadlessClient] before it opens its
///   own, and the headless one closes first. Another headless boot takes the
///   name with [claimHeadlessClient], which cuts nobody off: a reply that is
///   being sent goes out first.
const String kAppClientPortName = 'weft.matrix_client.app';

/// See [kAppClientPortName].
const String kHeadlessClientPortName = 'weft.matrix_client.headless';

const String _ping = 'ping';
const String _release = 'release';
const String _giveWay = 'give way';
const String _accepted = 'accepted';
const String _done = 'done';
const String _staying = 'staying';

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

/// [answer] gives false for a request it does not follow.
ClientLease _serve(String name, Future<bool> Function(String request) answer) {
  IsolateNameServer.removePortNameMapping(name);
  return _serveIfFree(name, answer)!;
}

/// [_serve], or null while the name is taken.
ClientLease? _serveIfFree(
  String name,
  Future<bool> Function(String request) answer,
) {
  final port = ReceivePort();
  if (!IsolateNameServer.registerPortWithName(port.sendPort, name)) {
    port.close();
    return null;
  }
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
        (followed) => reply.send(followed ? _done : _staying),
        // Done all the same: the asker is waiting to open its own client, and
        // one that failed to close cleanly is still not using it.
        onError: (Object _) => reply.send(_done),
      ),
    );
  });
  return ClientLease._(name, port);
}

enum _Answer {
  /// Nobody accepted in time, which is also what a registration left by a dead
  /// isolate gives.
  nobody,
  done,

  /// Refused, or not done in time.
  staying,
}

/// Asks whoever serves [name] for [request]; true when it was done.
Future<bool> _ask(
  String name,
  String request, {
  required Duration acceptWithin,
  required Duration doneWithin,
}) async {
  final target = IsolateNameServer.lookupPortByName(name);
  if (target == null) return false;
  final answer = await _askPort(
    target,
    request,
    acceptWithin: acceptWithin,
    doneWithin: doneWithin,
  );
  return answer == _Answer.done;
}

Future<_Answer> _askPort(
  SendPort target,
  String request, {
  required Duration acceptWithin,
  required Duration doneWithin,
}) async {
  final replies = ReceivePort();
  final answers = StreamIterator<Object?>(replies);
  try {
    target.send([request, replies.sendPort]);
    final accepted = await answers.moveNext().timeout(
      acceptWithin,
      onTimeout: () => false,
    );
    if (!accepted || answers.current != _accepted) return _Answer.nobody;
    final done = await answers.moveNext().timeout(
      doneWithin,
      onTimeout: () => false,
    );
    return done && answers.current == _done ? _Answer.done : _Answer.staying;
  } finally {
    replies.close();
    unawaited(answers.cancel());
  }
}

/// Completes once this is Sennit's only window, at once almost always.
///
/// On Android each window has an engine and a client of its own. A second one
/// closes before its engine runs (`OneWindow.kt`), but the last one can still be
/// closing when the app is opened again. Its engine ends without a word to
/// anyone here, so Android is asked, which knows. There is no limit on the
/// wait: opening anyway is the one thing that must not happen, and a window
/// that is closing always ends, with its process if not before.
Future<void> waitUntilOnlyWindow() async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
  try {
    await const MethodChannel(
      'com.bostrot.weft/window',
    ).invokeMethod<void>('whenAlone');
  } on MissingPluginException {
    // No window behind this engine: a test.
  }
}

/// The app's claim, taken before its client opens.
ClientLease claimAppClient({String name = kAppClientPortName}) =>
    _serve(name, (_) async => true);

/// Whether the app's client is open in this process.
Future<bool> appClientAlive({
  String name = kAppClientPortName,
  Duration within = const Duration(seconds: 2),
}) => _ask(name, _ping, acceptWithin: within, doneWithin: within);

/// A headless boot's claim: [release] closes its client when the app asks.
///
/// [giveWay] is for another headless boot that asks. It closes the client once
/// nothing is going on, or gives false to keep it; [release] by default.
ClientLease serveHeadlessClient(
  Future<void> Function() release, {
  Future<bool> Function()? giveWay,
  String name = kHeadlessClientPortName,
}) => _serve(name, _headless(release, giveWay));

Future<bool> Function(String) _headless(
  Future<void> Function() release,
  Future<bool> Function()? giveWay,
) => (request) async {
  if (request == _giveWay && giveWay != null) return giveWay();
  if (request == _release || request == _giveWay) await release();
  return true;
};

/// Whether a headless client other than [own] has the name, so that a boot
/// would have to wait for it.
bool headlessClientElsewhere(
  ClientLease? own, {
  String name = kHeadlessClientPortName,
}) {
  final holder = IsolateNameServer.lookupPortByName(name);
  return holder != null && holder != own?._port.sendPort;
}

/// [serveHeadlessClient] once no other headless client is open. Null when one
/// stays, or has not closed [within] the limit: then none may be opened here.
///
/// [acceptWithin] is longer than a live holder can be deaf: opening an index
/// another process has locked blocks its isolate for about five seconds. One
/// that has not answered by then counts as dead.
Future<ClientLease?> claimHeadlessClient(
  Future<void> Function() release, {
  Future<bool> Function()? giveWay,
  String name = kHeadlessClientPortName,
  Duration acceptWithin = const Duration(seconds: 10),
  Duration within = const Duration(seconds: 60),
}) async {
  final waited = Stopwatch()..start();
  while (true) {
    // Taken in one step, so of two that waited for the same one only one gets
    // it.
    final lease = _serveIfFree(name, _headless(release, giveWay));
    if (lease != null) return lease;
    final other = IsolateNameServer.lookupPortByName(name);
    if (other == null) continue;
    final left = within - waited.elapsed;
    if (left <= Duration.zero) return null;
    final answer = await _askPort(
      other,
      _giveWay,
      acceptWithin: acceptWithin,
      doneWithin: left,
    );
    if (answer == _Answer.staying) return null;
    if (IsolateNameServer.lookupPortByName(name) == other) {
      IsolateNameServer.removePortNameMapping(name);
    }
  }
}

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
}) => _serve(name, _headless(release, null));

/// Asks a background start in this process to close the message index, which
/// the app needs to itself while it encrypts one from before encryption.
Future<void> releaseHeadlessStores({String name = kHeadlessStoresPortName}) =>
    _ask(
      name,
      _release,
      acceptWithin: const Duration(seconds: 1),
      doneWithin: const Duration(seconds: 5),
    );
