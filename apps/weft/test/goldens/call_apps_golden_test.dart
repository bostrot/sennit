import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/features/auth/walkthrough_screen.dart';
import 'package:weft/features/notifications/call_apps_screen.dart';
import 'package:weft_design/weft_design.dart';

import '../support/golden_harness.dart';

/// Goldens for the recommendation to keep the other messengers for calls: its
/// walkthrough page, right after the one about connecting networks, and the
/// page with the steps per app, on a phone in both themes.
void main() {
  setUpAll(loadGoldenFonts);

  // An Android phone with WhatsApp, Signal and Telegram installed — the demo
  // account's three biggest networks.
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.bostrot.weft/intents'),
          (call) async => switch (call.method) {
            'installedPackages' => [
              'com.whatsapp',
              'org.thoughtcrime.securesms',
              'org.telegram.messenger',
            ],
            _ => null,
          },
        );
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.bostrot.weft/intents'),
          null,
        );
  });

  const phone = Size(400, 860);

  Future<void> both(
    WidgetTester tester,
    String name,
    Widget Function(Key key) build,
  ) async {
    for (final (mode, suffix) in const [
      (WeftThemeMode.dark, 'dark'),
      (WeftThemeMode.light, 'light'),
    ]) {
      await pumpWeft(
        tester,
        build(ValueKey(suffix)),
        size: phone,
        mode: mode,
      );
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('call_apps_${name}_$suffix.png'),
      );
    }
  }

  testWidgets('the walkthrough page, both themes', (tester) async {
    await both(
      tester,
      'walkthrough',
      (key) => WalkthroughScreen(key: key, onDone: () {}, initialStep: 2),
    );
  });

  testWidgets('the steps per app, both themes', (tester) async {
    await both(tester, 'page', (key) => CallAppsScreen(key: key));
  });
}
