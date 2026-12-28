import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/services/notifications/background_push.dart';
import 'package:weft/services/notifications/client_lease.dart';
import 'package:weft_matrix/weft_matrix.dart';

import 'support/background_process.dart';

/// The daemon beside the process of a notification's reply, which opened a
/// client while the daemon's own start had failed.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a daemon trying again does not open beside another headless '
      'client', () async {
    final device = BackgroundDevice()..damageIndex();
    addTearDown(device.dispose);
    final database = await sdk.MatrixSdkDatabase.init(
      'two',
      database: await openWeftSqfliteDatabase(inMemoryDatabasePath),
    );
    var otherOpen = false;
    var beside = false;
    var sessions = 0;
    debugBackgroundSession = ({required databaseKeys, required mayStartOver}) {
      sessions++;
      if (otherOpen) beside = true;
      return BackgroundSession(BackgroundClient(database));
    };
    addTearDown(() => debugBackgroundSession = null);
    unawaited(runSyncDaemon(firstPause: const Duration(milliseconds: 50)));
    while (device.asked < 1) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    await Future<void>.delayed(const Duration(milliseconds: 500));

    // The engine of a notification's reply boots a client meanwhile, and is
    // still sending when the daemon could open.
    otherOpen = true;
    final sent = Completer<void>();
    late final ClientLease other;
    Future<void> close() async {
      otherOpen = false;
      other.close();
    }

    other = serveHeadlessClient(
      close,
      giveWay: () async {
        await sent.future;
        await close();
        return true;
      },
    );
    device.index.deleteSync();
    await Future<void>.delayed(const Duration(seconds: 4));
    expect(sessions, 0);
    expect(otherOpen, isTrue);

    sent.complete();
    for (var i = 0; i < 200 && sessions == 0; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(sessions, 1);
    expect(beside, isFalse);

    // Then the app comes and asks, and reaches the one that is open.
    expect(await releaseHeadlessClient(), isTrue);
    expect(await releaseHeadlessClient(), isFalse);
  }, timeout: const Timeout(Duration(minutes: 1)));
}
