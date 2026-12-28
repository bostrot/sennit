import 'dart:io';

import 'package:firebase_messaging/firebase_messaging.dart' show RemoteMessage;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:weft/services/notifications/background_push.dart';

import 'support/background_process.dart';

/// Pushes to one background process whose message index does not open at
/// first. In one test, because the process keeps what it has open.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'the next push opens the index the last one could not',
    () async {
      final device = BackgroundDevice()..damageIndex();
      addTearDown(device.dispose);
      // The first time.
      device.locked = () => device.asked == 1;
      final index = device.index;
      final waiting = File(p.join(device.folder.path, 'waiting_pushes.json'));
      Future<void> push(int n) => runFirebaseBackgroundPush(
        RemoteMessage(
          data: {'room_id': '!a:example.org', 'event_id': '\$event_$n'},
        ),
      );

      // Asked again within the wake-up for the lock; then it is not an index
      // to any key, which asking again does not change.
      await push(1);
      expect(device.asked, 2);
      expect(waiting.readAsStringSync(), contains(r'$event_1'));

      // The same process, asked again: once, and it left the file alone.
      await push(2);
      expect(device.asked, 3);
      expect(index.lengthSync(), 8192);
      expect(
        index.parent.listSync().map((file) => p.basename(file.path)).toSet(),
        {'weft.db', 'weft.db.lock'},
      );
      expect(waiting.readAsStringSync(), contains(r'$event_2'));
      // One notice for all of them.
      expect(device.shown, isNotEmpty);
      expect(device.shown.toSet(), hasLength(1));

      // Now it opens.
      index.deleteSync();
      await push(3);
      expect(device.asked, greaterThan(3));
      expect(index.lengthSync(), greaterThan(0));
    },
    timeout: const Timeout(Duration(minutes: 1)),
  );
}
