import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/encryption.dart' show KeyVerificationState;
import 'package:weft/app/account_keys_setup.dart';
import 'package:weft/app/device_unlock_providers.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/session_providers.dart';
import 'package:weft/features/auth/verification_screen.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_matrix/weft_matrix.dart' hide KeyVerificationState;

import 'support/fake_verification.dart';
import 'support/session_fakes.dart';

/// The question about older messages, page by page: only the ways that exist,
/// what is missing until later, and keys replaced only on a clear yes.
void main() {
  final en = lookupAppL10n(const Locale('en'));

  /// Past the way between two pages; a page that waits never settles.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  Future<({FakeKeyBackup backup, List<String> calls})> pump(
    WidgetTester tester,
    AccountKeys keys, {
    Locale locale = const Locale('en'),
    double textScale = 1,
    Size size = const Size(400, 900),
    bool skipWhenReady = false,
    FakeUnlockSession? session,
    String? deviceId,
    FakeUnlockWaiting? waiting,
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final backup = FakeKeyBackup();
    final calls = <String>[];
    await tester.pumpWidget(
      ProviderScope(
        key: UniqueKey(),
        overrides: [
          matrixSessionProvider.overrideWithValue(
            session ?? FakeUnlockSession(),
          ),
          keyBackupProvider.overrideWithValue(backup),
          unlockWaitingProvider.overrideWith(
            () => waiting ?? FakeUnlockWaiting(),
          ),
          accountKeysProvider.overrideWith((ref) async => keys),
          keptRecoveryKeyProvider.overrideWith((ref) async => null),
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
            deviceId: deviceId,
            onContinue: () => calls.add('continue'),
          ),
        ),
      ),
    );
    await settle(tester);
    return (backup: backup, calls: calls);
  }

  Future<void> tap(WidgetTester tester, String text) async {
    await tester.ensureVisible(find.text(text).last);
    await tester.pump();
    await tester.tap(find.text(text).last);
    await settle(tester);
  }

  const both = AccountKeys(
    AccountKeysState.locked,
    hasRecoveryKey: true,
    hasOtherDevices: true,
  );
  const keyOnly = AccountKeys(AccountKeysState.locked, hasRecoveryKey: true);

  group('the question', () {
    testWidgets('is short, and explains nothing nobody asked about', (
      tester,
    ) async {
      await pump(tester, both);
      for (final text in [
        en.unlockTitle,
        en.unlockBody,
        en.unlockWithDevice,
        en.unlockWithKey,
        en.unlockLater,
      ]) {
        expect(find.text(text), findsOneWidget);
      }
      for (final text in [
        en.unlockWithDeviceHint,
        en.unlockWithKeyHint,
        en.unlockLaterHint,
        en.unlockNeither,
      ]) {
        expect(find.text(text), findsNothing);
      }
    });

    testWidgets('offers only a way that exists', (tester) async {
      await pump(tester, keyOnly);
      expect(find.text(en.unlockWithDevice), findsNothing);
      expect(
        find.widgetWithText(FilledButton, en.unlockWithKey),
        findsOneWidget,
      );
    });

    testWidgets('offers both, and no new keys, while nothing is known', (
      tester,
    ) async {
      await pump(tester, AccountKeys.unknown);
      expect(find.text(en.unlockWithDevice), findsOneWidget);
      expect(find.text(en.unlockWithKey), findsOneWidget);
      await tap(tester, en.unlockLater);
      expect(find.text(en.unlockNeither), findsNothing);
    });

    testWidgets('is not asked once an old one has settled itself', (
      tester,
    ) async {
      const ready = AccountKeys(AccountKeysState.ready, hasRecoveryKey: true);
      expect((await pump(tester, ready)).calls, isEmpty);
      expect((await pump(tester, ready, skipWhenReady: true)).calls, [
        'continue',
      ]);
    });
  });

  testWidgets('Later says what stays closed before it goes on', (tester) async {
    final (backup: _, :calls) = await pump(tester, both);
    await tap(tester, en.unlockLater);
    expect(find.text(en.unlockLaterHint), findsOneWidget);
    expect(calls, isEmpty);
    await tap(tester, en.unlockLaterAction);
    expect(calls, ['continue']);
  });

  group('the other device', () {
    testWidgets('is waited for, compared, and goes on by itself', (
      tester,
    ) async {
      final other = FakeVerification(state: KeyVerificationState.waitingAccept);
      final (backup: _, :calls) = await pump(
        tester,
        both,
        session: FakeUnlockSession(other),
      );
      await tap(tester, en.unlockWithDevice);
      expect(find.text(en.verifyWaitingTitle), findsOneWidget);
      expect(find.text(en.unlockWithDeviceHint), findsOneWidget);
      expect(find.text(en.unlockWithKey), findsOneWidget);

      other.go(KeyVerificationState.askSas);
      await settle(tester);
      expect(find.byType(SasEmojiCell), findsNWidgets(7));
      await tap(tester, en.verifyEmojiMatch);
      expect(other.sas, ['match']);
      // Still up for whoever has yet to answer there; not to be tapped twice.
      expect(find.byType(SasEmojiCell), findsNWidgets(7));
      expect(find.text(en.verifyNowOther), findsOneWidget);
      expect(find.text(en.verifyEmojiMatch), findsNothing);

      other.go(KeyVerificationState.done);
      await settle(tester);
      expect(find.text(en.verifyDone), findsOneWidget);
      expect(calls, isEmpty);
      await tester.pump(VerificationScreen.successStays);
      expect(calls, ['continue']);
      await tester.pumpWidget(const SizedBox());
      expect(other.cancelled, isEmpty, reason: 'it would fail over there');
    });

    testWidgets('that has still to hand over the keys is waited for', (
      tester,
    ) async {
      final other = FakeVerification(state: KeyVerificationState.askSas);
      final waiting = FakeUnlockWaiting();
      final (backup: _, :calls) = await pump(
        tester,
        both,
        session: FakeUnlockSession(other),
        waiting: waiting,
      );
      await tap(tester, en.unlockWithDevice);
      // Known just after the success, as in the app.
      other.go(KeyVerificationState.done);
      waiting.set(waiting: true);
      await settle(tester);
      expect(find.text(en.unlockWaitingTitle), findsOneWidget);
      expect(find.text(en.unlockWaitingBody), findsOneWidget);
      expect(find.text(en.verifyDone), findsNothing);
      expect(find.text(en.commonContinue), findsOneWidget);
      await tester.pump(VerificationScreen.successStays * 2);
      expect(calls, isEmpty, reason: 'there is more to read');

      waiting.set(waiting: false);
      await settle(tester);
      expect(find.text(en.verifyDone), findsOneWidget);
      expect(find.text(en.unlockWaitingBody), findsNothing);
      expect(calls, isEmpty);
      await tester.pump(VerificationScreen.successStays);
      expect(calls, ['continue']);
    });

    testWidgets('that never hands them over does not hold anybody up', (
      tester,
    ) async {
      final other = FakeVerification(state: KeyVerificationState.askSas);
      final (backup: _, :calls) = await pump(
        tester,
        both,
        session: FakeUnlockSession(other),
        waiting: FakeUnlockWaiting(true),
      );
      await tap(tester, en.unlockWithDevice);
      other.go(KeyVerificationState.done);
      await settle(tester);
      expect(find.text(en.unlockWaitingBody), findsOneWidget);
      expect(calls, isEmpty);
      await tester.pump(VerificationScreen.waitingStays);
      expect(calls, ['continue']);
    });

    testWidgets('is followed by the session to the end and beyond', (
      tester,
    ) async {
      final other = FakeVerification(state: KeyVerificationState.askSas);
      final session = FakeUnlockSession(other);
      await pump(tester, both, session: session);
      await tap(tester, en.unlockWithDevice);
      other.go(KeyVerificationState.done);
      await settle(tester);
      await tester.pumpWidget(const SizedBox());
      expect(other.cancelled, isEmpty);
      other.go(KeyVerificationState.done);
      expect(
        session.followed,
        [KeyVerificationState.done, KeyVerificationState.done],
        reason: 'the session writes down the trust from these steps',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('that says nothing for a while gets a hint', (tester) async {
      final other = FakeVerification(state: KeyVerificationState.waitingAccept);
      await pump(tester, both, session: FakeUnlockSession(other));
      await tap(tester, en.unlockWithDevice);
      expect(find.text(en.verifyQuiet), findsNothing);
      await tester.pump(VerificationScreen.quietWait);
      expect(find.text(en.verifyQuiet), findsOneWidget);
    });

    testWidgets('is no longer asked after going back or taking the key', (
      tester,
    ) async {
      for (final leave in [
        () => tester.tap(find.byType(BackButton)),
        () => tester.tap(find.text(en.unlockWithKey)),
        () => tester.binding.handlePopRoute(),
      ]) {
        final other = FakeVerification(
          state: KeyVerificationState.waitingAccept,
        );
        await pump(tester, both, session: FakeUnlockSession(other));
        await tap(tester, en.unlockWithDevice);
        await leave();
        await settle(tester);
        expect(other.cancelled, hasLength(1));
        expect(find.text(en.verifyWaitingTitle), findsNothing);
      }
    });

    testWidgets('that did not answer can be asked again', (tester) async {
      final session = FakeUnlockSession(
        FakeVerification(state: KeyVerificationState.waitingAccept),
      )..next = FakeVerification(state: KeyVerificationState.askSas);
      await pump(tester, both, session: session);
      await tap(tester, en.unlockWithDevice);
      session.verification!.go(KeyVerificationState.error, code: 'm.timeout');
      await settle(tester);
      expect(find.text(en.verifyNoAnswerTitle), findsOneWidget);
      expect(find.text(en.unlockWithKey), findsOneWidget);
      await tap(tester, en.commonRetry);
      expect(session.started, 2);
      expect(find.byType(SasEmojiCell), findsNWidgets(7));
    });

    testWidgets('that shows other emoji is a mismatch, said as one', (
      tester,
    ) async {
      final other = FakeVerification(state: KeyVerificationState.askSas);
      await pump(tester, both, session: FakeUnlockSession(other));
      await tap(tester, en.unlockWithDevice);
      await tap(tester, en.verifyEmojiNoMatch);
      expect(find.text(en.verifyMismatchTitle), findsOneWidget);
      expect(find.text(en.verifyMismatch), findsOneWidget);
    });

    testWidgets('that is not there is said, in the reader\'s language', (
      tester,
    ) async {
      final de = lookupAppL10n(const Locale('de'));
      await pump(tester, both, locale: const Locale('de'));
      await tap(tester, de.unlockWithDevice);
      expect(find.text(de.unlockNoDevice), findsOneWidget);
      expect(find.text(de.unlockWithKey), findsOneWidget);
    });

    testWidgets('a success over there cannot be taken back afterwards', (
      tester,
    ) async {
      final other = FakeVerification(state: KeyVerificationState.askSas);
      await pump(tester, both, session: FakeUnlockSession(other));
      await tap(tester, en.unlockWithDevice);
      other
        ..go(KeyVerificationState.done)
        ..go(KeyVerificationState.error, code: 'm.unknown');
      await settle(tester);
      expect(find.text(en.verifyDone), findsOneWidget);
    });
  });

  group('the recovery key', () {
    testWidgets('is explained where it is typed, and goes on by itself', (
      tester,
    ) async {
      final (:backup, :calls) = await pump(tester, keyOnly);
      await tap(tester, en.unlockWithKey);
      expect(find.text(en.unlockWithKeyHint), findsOneWidget);
      expect(find.text(en.unlockWithDevice), findsNothing);
      await tester.enterText(find.byType(TextField), ' EsT invented ');
      await tap(tester, en.verifyUnlock);
      expect(backup.restores, ['EsT invented']);
      expect(find.text(en.verifyDone), findsOneWidget);
      expect(find.text(en.unlockLater), findsNothing);
      expect(calls, isEmpty);
      await tester.pump(VerificationScreen.successStays);
      expect(calls, ['continue']);
    });

    testWidgets('that is wrong is said at the field until it is corrected', (
      tester,
    ) async {
      final (:backup, :calls) = await pump(tester, both);
      backup.restoreFailure = const KeyBackupException.of(
        KeyBackupProblem.wrongKey,
      );
      await tap(tester, en.unlockWithKey);
      await tap(tester, en.verifyUnlock);
      expect(find.text(en.securityEnterKeyOrPassphrase), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'EsWrong');
      await tap(tester, en.verifyUnlock);
      expect(find.text(en.keyProblemWrongKey), findsOneWidget);
      expect(find.text('EsWrong'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'EsWrongs');
      await tester.pump();
      expect(find.text(en.keyProblemWrongKey), findsNothing);
      expect(backup.restores, isEmpty);
      expect(calls, isEmpty);
    });

    testWidgets('for the other device can be tried again, or left out', (
      tester,
    ) async {
      final other = FakeVerification(state: KeyVerificationState.askSSSS)
        ..wrongKey = Exception('InvalidPassphraseException');
      await pump(
        tester,
        both,
        session: FakeUnlockSession(other),
        deviceId: 'LAPTOP',
      );
      await tap(tester, en.verifyStart);
      await tester.enterText(find.byType(TextField), 'EsWrong');
      await tap(tester, en.verifyUnlock);
      expect(find.text(en.keyProblemWrongKey), findsOneWidget);
      await tap(tester, en.verifyContinueWithoutKey);
      expect(find.text(en.verifyDoneBoth), findsOneWidget);
    });
  });

  group('new keys', () {
    testWidgets('replace the old ones only on a yes', (tester) async {
      final (:backup, :calls) = await pump(tester, both);

      await tap(tester, en.unlockLater);
      await tap(tester, en.unlockNeither);
      expect(find.text(en.unlockNeitherBody), findsOneWidget);
      await tap(tester, en.commonCancel);
      expect(backup.creations, isEmpty);

      await tap(tester, en.unlockLater);
      await tap(tester, en.unlockNeither);
      await tap(tester, en.unlockNeitherAction);
      expect(backup.creations, [(passphrase: null, replaceExisting: true)]);
      expect(find.text(en.unlockKeysMade), findsOneWidget);
      // Where the key is has to be read, so this one waits.
      await tester.pump(const Duration(minutes: 1));
      expect(calls, isEmpty);
      await tap(tester, en.commonContinue);
      expect(calls, ['continue']);
    });

    testWidgets('are asked about again after a failure', (tester) async {
      final (:backup, calls: _) = await pump(tester, both);
      backup.createFailure = const KeyBackupException.of(
        KeyBackupProblem.refused,
      );
      await tap(tester, en.unlockLater);
      await tap(tester, en.unlockNeither);
      await tap(tester, en.unlockNeitherAction);
      expect(find.text(en.keyProblemRefused), findsOneWidget);
      backup.createFailure = null;
      await tap(tester, en.commonRetry);
      expect(backup.creations, isEmpty);
      expect(find.text(en.unlockNeitherBody), findsOneWidget);
    });

    testWidgets(
      'are made for an account without any, which is asked for none',
      (tester) async {
        final (:backup, calls: _) = await pump(
          tester,
          const AccountKeys(AccountKeysState.none),
        );
        expect(find.text(en.unlockWithKey), findsNothing);
        backup.createFailure = const KeyBackupException.of(
          KeyBackupProblem.notChecked,
        );
        await tester.tap(
          find.widgetWithText(FilledButton, en.unlockSetUpTitle),
        );
        await settle(tester);
        expect(find.text(en.keyProblemNotChecked), findsOneWidget);
        expect(find.text(en.unlockWithKey), findsNothing);
        backup.createFailure = null;
        await tap(tester, en.commonRetry);
        expect(backup.creations, [(passphrase: null, replaceExisting: false)]);
        expect(find.text(en.unlockKeysMade), findsOneWidget);
      },
    );
  });
}
