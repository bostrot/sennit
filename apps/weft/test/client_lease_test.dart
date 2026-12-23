import 'dart:async';
import 'dart:isolate';
import 'dart:ui' show IsolateNameServer;

import 'package:flutter_test/flutter_test.dart';
import 'package:weft/services/notifications/client_lease.dart';

/// One Matrix client per process.
///
/// A headless client booted for a poke or a reply from the car, still open when
/// the app opened its own, sent a reply with the room's Megolm session at an
/// index the app had already spent; every receiver refused it as a replay, and
/// it stayed "Unable to decrypt" for good. These are the two handovers that
/// keep a second client from opening beside the first.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const app = 'weft.matrix_client.app.test';
  const headless = 'weft.matrix_client.headless.test';

  tearDown(() {
    IsolateNameServer.removePortNameMapping(app);
    IsolateNameServer.removePortNameMapping(headless);
  });

  group('the app holds the client', () {
    test('a headless boot sees it open', () async {
      final lease = claimAppClient(name: app);
      addTearDown(lease.close);

      expect(await appClientAlive(name: app), isTrue);
    });

    test('nobody holding it lets a headless boot go ahead', () async {
      expect(await appClientAlive(name: app), isFalse);
    });

    test('an app that has closed is not waited on', () async {
      claimAppClient(name: app).close();
      expect(await appClientAlive(name: app), isFalse);
    });

    test('an app that died without closing is not waited on', () async {
      final dead = ReceivePort()..close();
      IsolateNameServer.registerPortWithName(dead.sendPort, app);

      expect(
        await appClientAlive(
          name: app,
          within: const Duration(milliseconds: 100),
        ),
        isFalse,
      );
    });
  });

  group('the app takes over from a headless client', () {
    test('which closes before the app opens', () async {
      final events = <String>[];
      final closing = Completer<void>();
      final lease = serveHeadlessClient(() async {
        events.add('closing');
        await closing.future;
        events.add('closed');
      }, name: headless);
      addTearDown(lease.close);

      final released = releaseHeadlessClient(name: headless);
      await pumpEventQueue();
      expect(events, ['closing']);

      closing.complete();
      expect(await released, isTrue);
      events.add('app opens');
      expect(events, ['closing', 'closed', 'app opens']);
    });

    test('nobody to release means no wait', () async {
      final watch = Stopwatch()..start();
      expect(await releaseHeadlessClient(name: headless), isFalse);
      expect(watch.elapsed, lessThan(const Duration(milliseconds: 500)));
    });

    test('a headless isolate that died costs only the accept wait', () async {
      final dead = ReceivePort()..close();
      IsolateNameServer.registerPortWithName(dead.sendPort, headless);

      expect(
        await releaseHeadlessClient(
          name: headless,
          acceptWithin: const Duration(milliseconds: 100),
        ),
        isFalse,
      );
    });

    test('a client that fails to close still lets the app go on', () async {
      final lease = serveHeadlessClient(
        () async => throw StateError('database already closed'),
        name: headless,
      );
      addTearDown(lease.close);

      expect(await releaseHeadlessClient(name: headless), isTrue);
    });
  });

  test('a lease given up late does not unregister the newer holder', () async {
    final old = claimAppClient(name: app);
    final current = claimAppClient(name: app);
    addTearDown(current.close);

    old.close();
    expect(await appClientAlive(name: app), isTrue);
  });

  test('the app has a background start close the message index', () async {
    const stores = 'weft.stores.headless.test';
    addTearDown(() => IsolateNameServer.removePortNameMapping(stores));
    // Nobody there is no reason to wait.
    await releaseHeadlessStores(name: stores);

    var closed = false;
    final lease = serveHeadlessStores(() async {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      closed = true;
    }, name: stores);
    addTearDown(lease.close);
    await releaseHeadlessStores(name: stores);
    expect(closed, isTrue);
  });
}
