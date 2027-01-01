import 'dart:async';
import 'dart:io';

import 'package:firebase_messaging/firebase_messaging.dart' show RemoteMessage;
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:path/path.dart' as p;
import 'package:weft/services/notifications/background_push.dart';
import 'package:weft/services/notifications/client_lease.dart';
import 'package:weft/services/notifications/notification_presentation.dart'
    show stableNotificationId;
import 'package:weft/services/notifications/waiting_pushes.dart';
import 'package:weft_matrix/weft_matrix.dart';

import 'support/background_process.dart';

/// Pushes that find another process with the Matrix client open. In one test,
/// because the process keeps what it has open.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'a push beside another client is never lost and shown once',
    () async {
      final device = BackgroundDevice();
      addTearDown(device.dispose);
      // One for each time this process opens: they close what they are given.
      final clients = [
        for (final name in ['first', 'second'])
          _Client(
            await sdk.MatrixSdkDatabase.init(
              name,
              database: await openWeftSqfliteDatabase(inMemoryDatabasePath),
            ),
          ),
      ];
      for (final client in clients) {
        client.rooms.add(sdk.Room(id: '!club:example.org', client: client));
      }
      var sessions = 0;
      debugBackgroundSession =
          ({required databaseKeys, required mayStartOver}) =>
              BackgroundSession(clients[sessions++]);
      addTearDown(() => debugBackgroundSession = null);
      final file = File(p.join(device.folder.path, 'waiting_pushes.json'));
      String waiting() => file.existsSync() ? file.readAsStringSync() : '';
      Future<void> push(int n) => runFirebaseBackgroundPush(
        RemoteMessage(
          data: {'room_id': '!club:example.org', 'event_id': '\$event_$n'},
        ),
      );
      final neutral = stableNotificationId('index|waiting');

      // The other one stays and takes nothing.
      final staying = serveHeadlessClient(
        () async {},
        giveWay: () async => false,
      );
      await push(1);
      expect(waiting(), contains(r'$event_1'));
      expect(device.shown, [neutral]);
      staying.close();

      // The next one closes, but only after a while: written down before that,
      // without a notice.
      final free = Completer<void>();
      late final ClientLease busy;
      busy = serveHeadlessClient(
        () async {},
        giveWay: () async {
          await free.future;
          busy.close();
          return true;
        },
      );
      var over = false;
      final second = push(2).then((_) => over = true);
      for (var i = 0; i < 100 && !waiting().contains(r'$event_2'); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(waiting(), allOf(contains(r'$event_1'), contains(r'$event_2')));
      expect(over, isFalse);
      expect(device.shown, [neutral]);

      // It shows what waits when it has started, as every start does.
      final shownThere = <Object?>[];
      await WaitingPushes(
        words: () => '',
      ).settle((push) async => shownThere.add(push['event_id']));
      expect(shownThere, [r'$event_1', r'$event_2']);
      free.complete();
      await second;
      expect(sessions, 1);
      expect(clients.first.fetched, isEmpty, reason: 'not shown here as well');
      expect(waiting(), isEmpty);
      expect(device.shown, [neutral]);

      // And without one that does, this process shows it, once.
      expect(await releaseHeadlessClient(), isTrue);
      final again = Completer<void>();
      late final ClientLease last;
      last = serveHeadlessClient(
        () async {},
        giveWay: () async {
          await again.future;
          last.close();
          return true;
        },
      );
      final third = push(3);
      for (var i = 0; i < 100 && !waiting().contains(r'$event_3'); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      again.complete();
      await third;
      expect(clients.last.fetched, contains(r'$event_3'));
      expect(waiting(), isEmpty);
      expect(device.shown, hasLength(2));
      expect(device.shown.last, isNot(neutral));
      expect(await releaseHeadlessClient(), isTrue);

      // One the holder takes the second time does not wait on.
      final taken = <Object?>[];
      final port = <Object>[];
      final starting = serveHeadlessClient(
        () async {},
        giveWay: () async {
          port.add(servePushes((push) async => taken.add(push['event_id'])));
          return false;
        },
      );
      await push(4);
      starting.close();
      expect(port, hasLength(1));
      expect(taken, [r'$event_4']);
      expect(waiting(), isEmpty);
      expect(device.shown, hasLength(2));
    },
    timeout: const Timeout(Duration(minutes: 1)),
  );
}

/// Gets every event it asks the server for, each of them a message.
class _Client extends BackgroundClient {
  _Client(super.database);

  /// The events asked of the server, each of which is a message.
  final fetched = <String>[];

  @override
  Future<sdk.MatrixEvent> getOneRoomEvent(String roomId, String eventId) async {
    fetched.add(eventId);
    return sdk.MatrixEvent(
      type: sdk.EventTypes.Message,
      content: {'msgtype': 'm.text', 'body': 'hello'},
      eventId: eventId,
      roomId: roomId,
      senderId: '@anna:example.org',
      originServerTs: DateTime.now(),
    );
  }
}
