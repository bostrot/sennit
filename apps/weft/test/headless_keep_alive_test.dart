import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/services/notifications/headless_keep_alive.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const service = MethodChannel('com.bostrot.weft/keep_alive');
  const plugin = MethodChannel('dexterous.com/flutter/local_notifications');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <String>[];
  Object? Function() answer = () => true;

  setUp(() {
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    calls.clear();
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    for (final channel in [service, plugin]) {
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return call.method == 'start' ? answer() : null;
      });
    }
  });
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    for (final channel in [service, plugin]) {
      messenger.setMockMethodCallHandler(channel, null);
    }
  });

  Future<void> run() => keepAliveWhile(
    () async => calls.add('reply'),
    title: 'Replying',
    unprotected: (work) async {
      calls.add('kept');
      await work();
    },
  );

  test('a reply has a service of its own, never the notification plugin\'s, '
      'which crashes the app when Android refuses it', () async {
    answer = () => true;
    await run();
    expect(calls, isNot(contains('startForegroundService')));
    expect(calls.where((call) => call != 'createNotificationChannel'), [
      'start',
      'reply',
      'stop',
    ]);
  });

  test('refused, the reply is kept first and goes out all the same', () async {
    for (final refusal in <Object? Function()>[
      () => false,
      () => null,
      () => throw PlatformException(code: 'refused'),
    ]) {
      calls.clear();
      answer = refusal;
      await run();
      expect(calls.where((call) => call != 'createNotificationChannel'), [
        'start',
        'kept',
        'reply',
        'stop',
      ]);
    }
  });
}
