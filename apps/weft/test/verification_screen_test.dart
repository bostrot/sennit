import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/account_keys_setup.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/session_providers.dart';
import 'package:weft/features/auth/verification_screen.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_matrix/weft_matrix.dart';

import 'support/session_fakes.dart';

/// The question about older messages: only the ways that exist, what is
/// missing until later, and keys replaced only on a clear yes.
void main() {
  final en = lookupAppL10n(const Locale('en'));

  Future<({FakeKeyBackup backup, List<String> calls})> pump(
    WidgetTester tester,
    AccountKeys keys, {
    Locale locale = const Locale('en'),
    double textScale = 1,
    Size size = const Size(400, 900),
    bool skipWhenReady = false,
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final backup = FakeKeyBackup();
    final calls = <String>[];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          keyBackupProvider.overrideWithValue(backup),
          accountKeysProvider.overrideWith((ref) async => keys),
        ],
        child: MaterialApp(
          locale: locale,
          localizationsDelegates: weftLocalizationsDelegates,
          supportedLocales: weftSupportedLocales,
          theme: WeftTheme.build(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: VerificationScreen(
            skipWhenReady: skipWhenReady,
            onContinue: () => calls.add('continue'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return (backup: backup, calls: calls);
  }

  const both = AccountKeys(
    AccountKeysState.locked,
    hasRecoveryKey: true,
    hasOtherDevices: true,
  );

  testWidgets('says what it is for, where the key is, and what is missing', (
    tester,
  ) async {
    await pump(tester, both);
    for (final text in [
      en.unlockTitle,
      en.unlockBody,
      en.unlockWithDevice,
      en.unlockWithKey,
      en.unlockWithKeyHint,
      en.unlockLater,
      en.unlockLaterHint,
      en.unlockNeither,
    ]) {
      expect(find.text(text), findsOneWidget);
    }
  });

  testWidgets('offers only a way that exists', (tester) async {
    await pump(
      tester,
      const AccountKeys(AccountKeysState.locked, hasRecoveryKey: true),
    );
    expect(find.text(en.unlockWithDevice), findsNothing);
    expect(find.widgetWithText(FilledButton, en.unlockWithKey), findsOneWidget);
  });

  testWidgets('a key that fits leaves nothing to do but go on', (tester) async {
    final (backup: _, :calls) = await pump(
      tester,
      const AccountKeys(AccountKeysState.locked, hasRecoveryKey: true),
    );
    await tester.tap(find.text(en.unlockWithKey));
    await tester.pumpAndSettle();
    expect(find.text(en.unlockWithDevice), findsNothing);
    expect(find.text(en.commonBack), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'EsT invented');
    await tester.tap(find.text(en.commonVerify));
    await tester.pumpAndSettle();
    expect(find.text(en.unlockLater), findsNothing);
    await tester.tap(find.text(en.commonContinue));
    expect(calls, ['continue']);
  });

  testWidgets('offers both, and no new keys, while nothing is known', (
    tester,
  ) async {
    await pump(tester, AccountKeys.unknown);
    expect(find.text(en.unlockWithDevice), findsOneWidget);
    expect(find.text(en.unlockWithKey), findsOneWidget);
    expect(find.text(en.unlockNeither), findsNothing);
  });

  testWidgets('new keys replace the old ones only on a yes', (tester) async {
    final (:backup, :calls) = await pump(tester, both);

    await tester.ensureVisible(find.text(en.unlockNeither));
    await tester.tap(find.text(en.unlockNeither));
    await tester.pumpAndSettle();
    expect(find.text(en.unlockNeitherBody), findsOneWidget);
    await tester.tap(find.text(en.commonCancel));
    await tester.pumpAndSettle();
    expect(backup.creations, isEmpty);

    await tester.tap(find.text(en.unlockNeither));
    await tester.pumpAndSettle();
    await tester.tap(find.text(en.unlockNeitherAction));
    await tester.pumpAndSettle();
    expect(backup.creations, [(passphrase: null, replaceExisting: true)]);
    expect(find.text(en.unlockKeysMade), findsOneWidget);
    expect(calls, isEmpty);
    await tester.tap(find.text(en.commonContinue));
    expect(calls, ['continue']);
  });

  testWidgets('an account without keys gets them, and is asked for none', (
    tester,
  ) async {
    final (:backup, calls: _) = await pump(
      tester,
      const AccountKeys(AccountKeysState.none),
    );
    expect(find.text(en.unlockWithKey), findsNothing);
    await tester.tap(find.widgetWithText(FilledButton, en.unlockSetUpTitle));
    await tester.pumpAndSettle();
    expect(backup.creations, [(passphrase: null, replaceExisting: false)]);
    expect(find.text(en.unlockKeysMade), findsOneWidget);
  });

  testWidgets('a failure is told in the reader\'s language', (tester) async {
    final de = lookupAppL10n(const Locale('de'));
    final (:backup, calls: _) = await pump(
      tester,
      const AccountKeys(AccountKeysState.none),
      locale: const Locale('de'),
    );
    backup.createFailure = const KeyBackupException.of(
      KeyBackupProblem.notChecked,
    );
    await tester.tap(find.widgetWithText(FilledButton, de.unlockSetUpTitle));
    await tester.pumpAndSettle();
    expect(find.text(de.keyProblemNotChecked), findsOneWidget);
    await tester.pumpWidget(const SizedBox());

    await pump(tester, both, locale: const Locale('de'));
    await tester.tap(find.text(de.unlockWithDevice));
    await tester.pumpAndSettle();
    expect(find.text(de.unlockNoDevice), findsOneWidget);
  });

  testWidgets('an old question that has settled itself is not asked', (
    tester,
  ) async {
    const ready = AccountKeys(AccountKeysState.ready, hasRecoveryKey: true);
    expect((await pump(tester, ready)).calls, isEmpty);
    await tester.pumpWidget(const SizedBox());
    expect((await pump(tester, ready, skipWhenReady: true)).calls, [
      'continue',
    ]);
  });

  for (final locale in ['en', 'de', 'ar']) {
    testWidgets('fits a small phone at 200 %, $locale', (tester) async {
      await pump(
        tester,
        both,
        locale: Locale(locale),
        textScale: 2,
        size: const Size(320, 568),
      );
      expect(tester.takeException(), isNull);
      final neither = find.text(lookupAppL10n(Locale(locale)).unlockNeither);
      await tester.ensureVisible(neither);
      await tester.pumpAndSettle();
      expect(neither.hitTestable(), findsOneWidget);
    });
  }
}
