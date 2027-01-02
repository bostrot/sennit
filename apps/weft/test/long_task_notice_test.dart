/// The one question about notifications for long tasks, in every locale and at
/// both ends of the text scale, on a small phone.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/long_task_notice.dart';
import 'package:weft/app/stores.dart';

import 'support/golden_harness.dart';

void main() {
  setUpAll(loadGoldenFonts);

  testWidgets('is asked once, and only while they are off', (tester) async {
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    var allowed = true;
    const channel = MethodChannel('dexterous.com/flutter/local_notifications');
    final messenger = tester.binding.defaultBinaryMessenger
      ..setMockMethodCallHandler(channel, (call) async {
        return call.method == 'areNotificationsEnabled' ? allowed : null;
      });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final stores = WeftStores.inMemory();
    addTearDown(stores.dispose);

    var starts = 0;
    await pumpWeft(
      tester,
      Scaffold(
        body: Consumer(
          builder: (context, ref, _) => TextButton(
            onPressed: () async {
              await askForTaskNotifications(context, ref);
              starts++;
            },
            child: const Text('Start'),
          ),
        ),
      ),
      size: const Size(360, 640),
      variant: const WeftGoldenVariant(name: 'en', locale: Locale('en')),
      stores: stores,
    );

    await tester.tap(find.text('Start'));
    await tester.pumpAndSettle();
    expect(find.byType(TaskNotificationsSheet), findsNothing);
    expect(starts, 1);

    allowed = false;
    await tester.tap(find.text('Start'));
    await tester.pumpAndSettle();
    expect(find.byType(TaskNotificationsSheet), findsOneWidget);
    await tester.tap(find.text('Not now'));
    await tester.pumpAndSettle();
    expect(starts, 2);

    await tester.tap(find.text('Start'));
    await tester.pumpAndSettle();
    expect(find.byType(TaskNotificationsSheet), findsNothing);
    expect(starts, 3);
  });

  for (final locale in weftSupportedLocales) {
    final tag = locale.toLanguageTag();
    for (final scale in const [1.0, 2.0]) {
      testWidgets('$tag at ${scale}x fits, with both answers', (tester) async {
        await pumpWeft(
          tester,
          const Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: TaskNotificationsSheet(),
            ),
          ),
          size: const Size(360, 640),
          variant: WeftGoldenVariant(
            name: tag,
            locale: locale,
            textScale: scale,
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        await tester.ensureVisible(find.byType(TextButton));
        expect(find.byType(FilledButton), findsOneWidget);
      });
    }
  }
}
