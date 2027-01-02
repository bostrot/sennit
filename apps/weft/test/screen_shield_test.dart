import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/secret_on_screen.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/components/qr_card.dart';
import 'package:weft/features/lock/app_lock.dart';
import 'package:weft/features/lock/lock_screen.dart';
import 'package:weft/features/lock/screen_shield.dart';
import 'package:weft/features/settings/settings_section.dart';
import 'package:weft/features/settings/settings_screen.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_store/weft_store.dart' show WeftSettings;
import 'package:weft_sync/weft_sync.dart';

import 'support/golden_harness.dart';
import 'support/settings_pages.dart';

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
/// What has to hold: it is off until the user turns it on, a password, a
/// recovery key and a sign-in code are shielded either way, the choice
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

  Widget app([Widget home = const Text('inbox')]) => ProviderScope(
    overrides: [
      storesBootstrapProvider.overrideWith((ref) async => stores),
      storesProvider.overrideWithValue(stores),
      screenShieldPlatformProvider.overrideWithValue(shield),
    ],
    child: MaterialApp(
      localizationsDelegates: weftLocalizationsDelegates,
      theme: WeftTheme.build(),
      builder: (context, child) => ScreenShieldGate(child: child!),
      home: home,
    ),
  );

  test('is off by default, synced, and what was chosen before stays', () {
    expect(screenShieldEnabled(stores.settings), isFalse);
    stores.settings.setBool(WeftSettings.screenShield, value: true);
    expect(screenShieldEnabled(stores.settings), isTrue);
    stores.settings.setBool(WeftSettings.screenShield, value: false);
    expect(screenShieldEnabled(stores.settings), isFalse);
    expect(SyncPolicy.syncsSetting(WeftSettings.screenShield), isTrue);
  });

  testWidgets('tells the OS, and again when the setting changes', (
    tester,
  ) async {
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    expect(shield.applied, [false]);

    stores.settings.setBool(WeftSettings.screenShield, value: true);
    final container = ProviderScope.containerOf(
      tester.element(find.text('inbox')),
    );
    container.read(settingsRevisionProvider.notifier).bump();
    await tester.pumpAndSettle();
    expect(shield.applied, [false, true]);
  });

  testWidgets('covers the app while iOS records the screen', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    stores.settings.setBool(WeftSettings.screenShield, value: true);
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

  group('a secret on the screen', () {
    testWidgets('is shielded before it is drawn, and only it', (tester) async {
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        app(
          Navigator(
            key: navigator,
            onGenerateRoute: (_) =>
                MaterialPageRoute<void>(builder: (_) => const Text('inbox')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(shield.applied, [false]);

      unawaited(
        navigator.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => const SecretOnScreen(child: Text('EsTb 1234')),
          ),
        ),
      );
      // The first frame of the page.
      await tester.pump();
      expect(shield.applied, [false, true]);
      await tester.pumpAndSettle();

      navigator.currentState!.pop();
      await tester.pumpAndSettle();
      expect(shield.applied, [false, true, false]);
    });

    testWidgets('leaves the switch as it is', (tester) async {
      stores.settings.setBool(WeftSettings.screenShield, value: true);
      await tester.pumpWidget(
        app(const SecretOnScreen(child: Text('EsTb 1234'))),
      );
      await tester.pumpAndSettle();
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();
      expect(shield.applied, isNot(contains(false)));
    });

    testWidgets('is covered while iOS records the screen', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      shield.captured = true;
      await tester.pumpWidget(
        app(const SecretOnScreen(child: Text('EsTb 1234'))),
      );
      await tester.pumpAndSettle();
      expect(find.byType(PrivacyCover), findsOneWidget);
      debugDefaultTargetPlatformOverride = null;
    });

    for (final (what, secret, widget) in [
      (
        'a password asked for',
        true,
        const TextPromptDialog(
          title: 't',
          message: 'm',
          fieldLabel: 'f',
          confirmLabel: 'c',
          obscure: true,
        ),
      ),
      (
        'a name asked for',
        false,
        const TextPromptDialog(
          title: 't',
          message: 'm',
          fieldLabel: 'f',
          confirmLabel: 'c',
        ),
      ),
      ('a code to scan', true, const QrCard.data('code')),
      ('a public address', false, const QrCard.data('code', secret: false)),
      (
        'the PIN of the app lock',
        true,
        Material(
          child: AppLockPinField(
            controller: TextEditingController(),
            label: 'PIN',
            onSubmitted: () {},
          ),
        ),
      ),
    ]) {
      testWidgets(what, (tester) async {
        await tester.pumpWidget(app(widget));
        await tester.pump();
        expect(shield.applied.last, secret);
      });
    }
  });

  testWidgets('with the app lock on, the preview stays hidden', (tester) async {
    const channel = MethodChannel('com.bostrot.weft/privacy');
    final hidden = <Object?>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'setHideInRecents') {
        hidden.add((call.arguments as Map)['hide']);
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    stores.settings.setBool(AppLockSettings.enabled, value: true);
    await tester.pumpWidget(
      app(const AppLockGate(child: Text('under the lock'))),
    );
    await tester.pump();
    expect(hidden, [true]);
    // Screenshots are another matter: only the lock's PIN is a secret.
    expect(screenShieldEnabled(stores.settings), isFalse);
  });

  testWidgets('settings: found by search, off, and turns on', (tester) async {
    await pumpWeft(
      tester,
      const SettingsScreen(),
      size: const Size(500, 2400),
      stores: stores,
    );
    await openFoundSetting(tester, en.settingsScreenShieldTitle);

    final toggle = find.widgetWithText(MoreTile, en.settingsScreenShieldTitle);
    expect(tester.widget<MoreTile>(toggle).value, isFalse);
    await tester.tap(
      find.descendant(of: toggle, matching: find.byType(Switch)),
    );
    await tester.pumpAndSettle();

    expect(tester.widget<MoreTile>(toggle).value, isTrue);
    expect(stores.settings.getBool(WeftSettings.screenShield), isTrue);
  });

  for (final (platform, text) in [
    (TargetPlatform.android, en.settingsScreenShieldSubtitle),
    (TargetPlatform.windows, en.settingsScreenShieldSubtitle),
    // macOS may ignore the request, so nothing is promised there.
    (TargetPlatform.macOS, en.settingsScreenShieldSubtitleMac),
    (TargetPlatform.iOS, en.settingsScreenShieldSubtitleIos),
  ]) {
    testWidgets('settings: what ${platform.name} can do', (tester) async {
      debugDefaultTargetPlatformOverride = platform;
      try {
        await pumpWeft(
          tester,
          const SettingsScreen(),
          size: const Size(500, 9000),
          stores: stores,
        );
        await openSettingsPage(tester, SettingsPage.privacy);
        // The line ends in "More".
        expect(find.textContaining(text), findsOneWidget);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }

  testWidgets('settings: right under the app lock', (tester) async {
    await pumpWeft(
      tester,
      const SettingsScreen(),
      size: const Size(500, 9000),
      stores: stores,
    );
    await openSettingsPage(tester, SettingsPage.privacy);
    final lock = tester.getRect(
      find.widgetWithText(ListTile, en.settingsAppLockTitle),
    );
    final shieldRow = tester.getRect(
      find.widgetWithText(MoreTile, en.settingsScreenShieldTitle),
    );
    expect(shieldRow.top - lock.bottom, inInclusiveRange(0, 8));
  });
}
