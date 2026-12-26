import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// What makes local notifications work on iOS, read from the source: CI has
/// no iPhone simulator. `ios/RunnerTests` tests the behaviour itself.
void main() {
  test('Sennit is the notification delegate before any plugin can be', () {
    final app = File('ios/Runner/AppDelegate.swift').readAsStringSync();
    final install = app.indexOf('\n    WeftNotificationRouter.install()');
    expect(install, isNonNegative);
    expect(
      install,
      lessThan(app.indexOf('return super.application(application, didFinish')),
    );
    expect(app, contains('WeftNotificationRouter.shared.attach(delegate)'));

    // A second one would take the taps of all the others.
    final others = [
      for (final file in Directory('ios/Runner').listSync().whereType<File>())
        if (file.path.endsWith('.swift') &&
            !file.path.endsWith('/NotificationRouter.swift') &&
            file.readAsStringSync().contains(
              'UNUserNotificationCenterDelegate',
            ))
          file.path,
    ];
    expect(others, isEmpty);
  });
}
