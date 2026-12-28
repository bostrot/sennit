import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/services/notifications/background_push.dart';
import 'package:weft/services/notifications/client_lease.dart';
import 'package:weft_matrix/weft_matrix.dart';

import 'support/background_process.dart';

/// The built-in connection's process, which no push ever wakes. In one test,
/// because the process keeps what it has open.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the daemon opens the index by itself once it can, and gives way to '
      'the app', () async {
    final device = BackgroundDevice()..damageIndex();
    addTearDown(device.dispose);
    final database = await sdk.MatrixSdkDatabase.init(
      'daemon',
      database: await openWeftSqfliteDatabase(inMemoryDatabasePath),
    );
    var sessions = 0;
    debugBackgroundSession = ({required databaseKeys, required mayStartOver}) {
      sessions++;
      return BackgroundSession(BackgroundClient(database));
    };
    addTearDown(() => debugBackgroundSession = null);

    Future<void> until(bool Function() met) async {
      for (var i = 0; i < 200 && !met(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(met(), isTrue);
    }

    unawaited(runSyncDaemon(firstPause: const Duration(milliseconds: 50)));
    await until(() => device.asked == 2);
    expect(sessions, 0);
    expect(device.index.lengthSync(), 8192, reason: 'left alone');

    // The fault has passed, and nobody tells the daemon.
    device.index.deleteSync();
    await until(() => sessions == 1);
    final asked = device.asked;

    // As the activity does before the app opens anything.
    final stopped = Completer<void>();
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
          'com.bostrot.weft/daemon',
          const StandardMethodCodec().encodeMethodCall(
            const MethodCall('stop'),
          ),
          (_) => stopped.complete(),
        );
    await stopped.future;
    expect(await releaseHeadlessClient(), isFalse, reason: 'nothing is open');
    await Future<void>.delayed(const Duration(seconds: 3));
    expect((device.asked, sessions), (asked, 1));
  }, timeout: const Timeout(Duration(minutes: 1)));
}
