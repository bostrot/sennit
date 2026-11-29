import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/lock/lock_screen.dart';
import 'package:weft/features/lock/screen_shield.dart';
import 'package:weft/features/settings/settings_screen.dart';
import 'package:weft/features/settings/settings_search.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_store/weft_store.dart' show WeftSettings;
import 'package:weft_sync/weft_sync.dart';

import 'support/golden_harness.dart';

class _FakeShield implements ScreenShieldPlatform {
  final applied = <bool>[];
  bool captured = false;
  ValueChanged<bool>? listener;

  @override
  Future<bool> apply({required bool on}) async {
    applied.add(on);
    return on && captured;
  }

  @override
  set onCaptureChanged(ValueChanged<bool>? listener) =>
      this.listener = listener;
}

/// The screen shield.
///
/// What has to hold: it is on until the user turns it off, the choice
/// reaches the OS whenever it changes, it travels with device sync, and on
/// iOS a running recording sees a cover rather than the chats.
void main() {
  final en = lookupAppL10n(const Locale('en'));

  late WeftStores stores;
  late _FakeShield shield;
  setUp(() {
    stores = WeftStores.inMemory();
    shield = _FakeShield();
  });
  tearDown(() => stores.dispose());

  Widget app() => ProviderScope(
    overrides: [
      storesBootstrapProvider.overrideWith((ref) async => stores),
      storesProvider.overrideWithValue(stores),
      screenShieldPlatformProvider.overrideWithValue(shield),
    ],
    child: MaterialApp(
      localizationsDelegates: weftLocalizationsDelegates,
      theme: WeftTheme.build(),
      builder: (context, child) => ScreenShieldGate(child: child!),
      home: const Text('inbox'),
    ),
  );

  test('is on by default and synced', () {
    expect(screenShieldEnabled(stores.settings), isTrue);
    expect(SyncPolicy.syncsSetting(WeftSettings.screenShield), isTrue);
  });

  testWidgets('tells the OS, and again when the setting changes', (
    tester,
  ) async {
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    expect(shield.applied, [true]);

    stores.settings.setBool(WeftSettings.screenShield, value: false);
    final container = ProviderScope.containerOf(
      tester.element(find.text('inbox')),
    );
    container.read(settingsRevisionProvider.notifier).bump();
    await tester.pumpAndSettle();
    expect(shield.applied, [true, false]);
  });

  testWidgets('covers the app while iOS records the screen', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    shield.captured = true;
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    expect(find.byType(PrivacyCover), findsOneWidget);
    expect(find.text(en.screenShieldCapturedMessage), findsOneWidget);

    shield.listener!(false);
    await tester.pumpAndSettle();
    expect(find.byType(PrivacyCover), findsNothing);
    expect(find.text('inbox'), findsOneWidget);

    shield.listener!(true);
    await tester.pumpAndSettle();
    expect(find.byType(PrivacyCover), findsOneWidget);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('covers nothing when the user turned it off', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    stores.settings.setBool(WeftSettings.screenShield, value: false);
    shield.captured = true;
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    shield.listener!(true);
    await tester.pumpAndSettle();
    expect(find.byType(PrivacyCover), findsNothing);
    expect(shield.applied, [false]);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('settings: found by search, on, and turns off', (tester) async {
    await pumpWeft(
      tester,
      const SettingsScreen(),
      size: const Size(500, 2400),
      stores: stores,
    );
    await tester.enterText(
      find.byType(SettingsSearchField),
      en.settingsScreenShieldTitle,
    );
    await tester.pumpAndSettle();

    final toggle = find.widgetWithText(
      SwitchListTile,
      en.settingsScreenShieldTitle,
    );
    expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
    await tester.tap(toggle);
    await tester.pumpAndSettle();

    expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
    expect(stores.settings.getBool(WeftSettings.screenShield), isFalse);
  });
}
