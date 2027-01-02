import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart'
    show NotificationResponse, NotificationResponseType;
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/app/localisation.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/services/notifications/background_push.dart';
import 'package:weft/services/notifications/client_lease.dart';
import 'package:weft/services/notifications/kept_replies.dart';
import 'package:weft/services/notifications/notification_service.dart';
import 'package:weft_matrix/weft_matrix.dart';

import 'support/background_process.dart';

class _Client extends BackgroundClient with HeldSends {
  _Client(super.database);

  /// The room is not encrypted.
  @override
  Future<Map<String, Object?>> getRoomStateWithKey(
    String roomId,
    String eventType,
    String stateKey, {
    sdk.Format? format,
  }) async => throw sdk.MatrixException.fromJson({
    'errcode': 'M_NOT_FOUND',
    'error': 'none',
  });
}

/// A process without the app, after one that Android ended with a reply in it.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a start in the background settles the reply left behind, and knows '
      'where the words of its own are', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final device = BackgroundDevice();
    addTearDown(device.dispose);
    final client = _Client(
      await sdk.MatrixSdkDatabase.init(
        'left',
        database: await openWeftSqfliteDatabase(inMemoryDatabasePath),
      ),
    )..sending = Completer<void>();
    client.rooms.add(sdk.Room(id: '!club:example.org', client: client));
    debugBackgroundSession = ({required databaseKeys, required mayStartOver}) =>
        BackgroundSession(client);
    addTearDown(() => debugBackgroundSession = null);
    addTearDown(releaseHeadlessStores);

    final stores = await WeftStores.open();
    addTearDown(stores.dispose);
    final kept = KeptReplies(stores.settings);
    final left = replyTo('!club:example.org', 'Left behind');
    final id = KeptReplies.newId();
    kept.keep(
      NotificationActivation(payload: left.payload, sendId: id),
      left.input!,
    );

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
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 500 && !done(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(done(), isTrue);
    }

    await until(() => client.sent.isNotEmpty);
    await until(() => kept.of(id)?.state == KeptReplyState.unsent);
    expect(device.titles, contains(weftPlatformL10n().replyNotSentNoticeTitle));
    // Its own is in the queue already, though not out yet.
    await until(
      () => kept.all.any((reply) => reply.state == KeptReplyState.queued),
    );
    client.sending!.complete();
    await replied;
    expect(client.sent, ['Coming']);
    expect(kept.all.map((reply) => reply.text), ['Left behind']);
  }, timeout: const Timeout(Duration(minutes: 1)));
}
