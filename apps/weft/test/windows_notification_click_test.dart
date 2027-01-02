import 'dart:io';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/services/notifications/notification_presentation.dart';
import 'package:weft/services/notifications/notification_service.dart';
import 'package:weft_domain/weft_domain.dart';

void main() {
  final payload = const NotificationPayload(
    link: 'weft://chat/a',
    chatId: 'a',
    roomId: '!a:example.org',
    eventId: r'$e',
    network: ChatNetwork.matrix,
  ).encode();

  NotificationActivation? activation(String? actionId) =>
      LocalNotificationSink.activationFor(
        NotificationResponse(
          notificationResponseType:
              NotificationResponseType.selectedNotificationAction,
          payload: payload,
          actionId: actionId,
        ),
      );

  test('a Windows click, reported as an action, is a tap', () {
    expect(activation(payload)!.isTap, isTrue);
    expect(activation('mark_read')!.isTap, isFalse);
  });

  Future<List<List<String>>> registered(String executable) async {
    final calls = <List<String>>[];
    await registerToastLaunch(
      executable,
      run: (command, arguments) async {
        calls.add([command, ...arguments]);
        return ProcessResult(0, 0, '', '');
      },
    );
    return calls;
  }

  test('the zip copy tells Windows how to start it', () async {
    final call = (await registered(r'C:\My Tools\weft.exe')).single;
    expect(call, contains(contains('{$zipToastGuid}\\LocalServer32')));
    expect(call, contains(r'"C:\My Tools\weft.exe" -ToastActivated'));
  });

  test('the Store package leaves it to its manifest', () async {
    expect(
      await registered(r'C:\Program Files\WindowsApps\Sennit\weft.exe'),
      isEmpty,
    );
  });
}
