import 'dart:async';

import 'package:firebase_messaging/firebase_messaging.dart' show RemoteMessage;
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/services/notifications/background_push.dart';
import 'package:weft/services/notifications/client_lease.dart';
import 'package:weft_matrix/weft_matrix.dart';

import 'support/background_process.dart';

/// A background start the app asks to close: its chats close with it, and
/// save nothing to the index after that.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a background start closes its chats before the index', () async {
    final device = BackgroundDevice();
    addTearDown(device.dispose);
    final database = _SlowDatabase(
      database: await openWeftSqfliteDatabase(inMemoryDatabasePath),
    );
    await database.open();
    final client = BackgroundClient(database);
    client.rooms.add(sdk.Room(id: '!club:example.org', client: client));
    debugBackgroundSession = ({required databaseKeys, required mayStartOver}) =>
        BackgroundSession(client);
    addTearDown(() => debugBackgroundSession = null);

    final late = <Object>[];
    await runZonedGuarded(() async {
      unawaited(
        runFirebaseBackgroundPush(
          const RemoteMessage(
            data: {'room_id': '!club:example.org', 'event_id': r'$new'},
          ),
        ),
      );
      await database.reading.future;
      expect(await releaseHeadlessClient(), isTrue);
      await releaseHeadlessStores();

      // It was still reading the chat, and finds a message.
      database.go.complete();
      // Longer than anything waits before it saves: three seconds.
      await Future<void>.delayed(const Duration(milliseconds: 3500));
    }, (error, _) => late.add(error));
    expect(late, isEmpty);
  });
}

/// Holds every look into a chat's messages until [go], and finds one.
class _SlowDatabase extends sdk.MatrixSdkDatabase {
  _SlowDatabase({super.database}) : super.buildWithoutOpen('close');

  final reading = Completer<void>();
  final go = Completer<void>();

  @override
  Future<List<sdk.Event>> getEventList(
    sdk.Room room, {
    int start = 0,
    bool onlySending = false,
    int? limit,
  }) async {
    if (!reading.isCompleted) reading.complete();
    await go.future;
    return [
      sdk.Event(
        type: sdk.EventTypes.Message,
        content: {'msgtype': 'm.text', 'body': 'hello'},
        eventId: r'$late',
        senderId: '@anna:example.org',
        originServerTs: DateTime(2026, 12, 10, 9),
        room: room,
      ),
    ];
  }
}
