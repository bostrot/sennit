import 'dart:async';

import 'package:flutter_local_notifications/flutter_local_notifications.dart'
    show NotificationResponse, NotificationResponseType;
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/services/notifications/background_push.dart';
import 'package:weft/services/notifications/client_lease.dart';
import 'package:weft_matrix/weft_matrix.dart';

import 'support/background_process.dart';

/// The process a notification's reply runs in, when another one without the
/// app wants the Matrix client.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a reply on its way goes out once before the client is handed '
      'over', () async {
    final device = BackgroundDevice();
    addTearDown(device.dispose);
    final client = BackgroundClient(
      await sdk.MatrixSdkDatabase.init(
        'reply',
        database: await openWeftSqfliteDatabase(inMemoryDatabasePath),
      ),
    )..sending = Completer<void>();
    client.rooms.add(sdk.Room(id: '!club:example.org', client: client));
    debugBackgroundSession = ({required databaseKeys, required mayStartOver}) =>
        BackgroundSession(client);
    addTearDown(() => debugBackgroundSession = null);

    final reply = replyTo('!club:example.org', 'Coming');
    final replied = runBackgroundNotificationAction(
      NotificationResponse(
        notificationResponseType:
            NotificationResponseType.selectedNotificationAction,
        actionId: reply.actionId,
        input: reply.input,
        payload: reply.payload.encode(),
      ),
    );
    while (client.sent.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }

    // The daemon's next try. It does not wait for ever, and does not open one
    // beside it either.
    expect(
      await claimHeadlessClient(
        () async {},
        within: const Duration(milliseconds: 300),
      ),
      isNull,
    );
    ClientLease? taken;
    final claim = claimHeadlessClient(() async {}).then((l) => taken = l);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(taken, isNull);
    expect(client.closed, isFalse);

    client.sending!.complete();
    await replied;
    await claim;
    addTearDown(() => taken?.close());
    expect(taken, isNotNull);
    expect(client.closed, isTrue);
    expect(client.sent, ['Coming']);
  }, timeout: const Timeout(Duration(minutes: 1)));
}
