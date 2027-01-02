import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/services/background/background_work.dart';
import 'package:weft/services/notifications/headless_keep_alive.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a reply is protected by itself while a long task is shown', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    const channel = MethodChannel('dexterous.com/flutter/local_notifications');
    final calls = <String>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return call.method == 'getActiveNotifications'
          ? [
              {'id': kBackgroundWorkNotificationId},
            ]
          : null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await keepAliveWhile(() async => calls.add('reply'), title: 'Replying');

    expect(calls.where((call) => call != 'createNotificationChannel'), [
      'startForegroundService',
      'reply',
      'stopForegroundService',
      'cancel',
    ]);
  });
}
