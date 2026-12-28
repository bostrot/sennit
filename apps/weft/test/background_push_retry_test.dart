import 'dart:io';

import 'package:firebase_messaging/firebase_messaging.dart' show RemoteMessage;
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:weft/services/notifications/background_push.dart';

/// Pushes to one background process whose message index does not open at
/// first. In one test, because the process keeps what it has open.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'the next push opens the index the last one could not',
    () async {
      final folder = Directory.systemTemp.createTempSync('background-push');
      addTearDown(() => folder.deleteSync(recursive: true));
      final index = File(p.join(folder.path, 'weft', 'weft.db'))
        ..createSync(recursive: true)
        ..writeAsBytesSync(List.filled(8192, 7));
      final waiting = File(p.join(folder.path, 'waiting_pushes.json'));

      var asked = 0;
      final secrets = <String, String>{};
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      AndroidFlutterLocalNotificationsPlugin.registerWith();
      final shown = <Object?>[];
      messenger
        ..setMockMethodCallHandler(
          const MethodChannel('dexterous.com/flutter/local_notifications'),
          (call) async {
            if (call.method == 'show') shown.add((call.arguments as Map)['id']);
            return null;
          },
        )
        ..setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => folder.path,
        )
        ..setMockMethodCallHandler(
          const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
          (call) async {
            final arguments = (call.arguments as Map?) ?? const {};
            final key = '${arguments['key']}';
            if (call.method == 'read' && key.contains('index')) asked++;
            // Locked, the first time.
            if (asked == 1) throw PlatformException(code: 'locked');
            switch (call.method) {
              case 'read':
                return secrets[key];
              case 'write':
                secrets[key] = '${arguments['value']}';
              case 'containsKey':
                return secrets.containsKey(key);
              case 'readAll':
                return secrets;
            }
            return null;
          },
        );
      Future<void> push(int n) => runFirebaseBackgroundPush(
        RemoteMessage(
          data: {'room_id': '!a:example.org', 'event_id': '\$event_$n'},
        ),
      );

      // Asked again within the wake-up for the lock; then it is not an index
      // to any key, which asking again does not change.
      await push(1);
      expect(asked, 2);
      expect(waiting.readAsStringSync(), contains(r'$event_1'));

      // The same process, asked again: once, and it left the file alone.
      await push(2);
      expect(asked, 3);
      expect(index.lengthSync(), 8192);
      expect(
        index.parent.listSync().map((file) => p.basename(file.path)).toSet(),
        {'weft.db', 'weft.db.lock'},
      );
      expect(waiting.readAsStringSync(), contains(r'$event_2'));
      // One notice for all of them.
      expect(shown, isNotEmpty);
      expect(shown.toSet(), hasLength(1));

      // Now it opens.
      index.deleteSync();
      await push(3);
      expect(asked, greaterThan(3));
      expect(index.lengthSync(), greaterThan(0));
    },
    timeout: const Timeout(Duration(minutes: 1)),
  );
}
