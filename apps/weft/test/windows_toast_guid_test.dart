import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:weft/services/notifications/notification_service.dart';

void main() {
  test('the zip and the Store package answer their own notifications', () {
    expect(windowsToastGuid(r'C:\Tools\Sennit\weft.exe'), zipToastGuid);
    expect(
      windowsToastGuid(r'C:\Program Files\WindowsApps\Sennit_1\weft.exe'),
      storeToastGuid,
    );
    expect(storeToastGuid, isNot(zipToastGuid));
  });

  test('the package manifest declares the GUID the app registers', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    expect(pubspec, contains('clsid: $storeToastGuid'));
  });
}
