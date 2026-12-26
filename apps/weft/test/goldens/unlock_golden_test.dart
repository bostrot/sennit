import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/encryption.dart' show KeyVerificationState;
import 'package:weft/app/account_keys_setup.dart';
import 'package:weft/app/device_unlock_providers.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/session_providers.dart';
import 'package:weft/features/auth/login_look.dart';
import 'package:weft/features/auth/verification_screen.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_matrix/weft_matrix.dart' hide KeyVerificationState;

import '../support/fake_verification.dart';
import '../support/golden_harness.dart';
import '../support/session_fakes.dart';

/// Unlocking the older messages, page by page: as images on a phone, and
/// without an overflow, a small target or faint words everywhere else.
enum _Page {
  ask,
  later,
  waiting,
  emoji,
  code,
  key,
  wrongKey,
  noAnswer,
  done,

  /// Confirmed, and the other device has still to hand over the keys.
  doneWaiting,
}

const _se = Size(375, 667);
const _firstSe = Size(320, 568);

void main() {
  setUpAll(loadGoldenFonts);

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  Future<void> pump(
    WidgetTester tester,
    _Page page, {
    Size size = const Size(390, 844),
    Brightness brightness = Brightness.light,
    Locale locale = const Locale('en'),
    double textScale = 1,
    WeftDesign? design,
    WeftSurface surface = WeftSurface.touch,
  }) async {
    tester.view
      ..physicalSize = size * 2
      ..devicePixelRatio = 2
      ..padding = const FakeViewPadding(top: 40)
      ..viewPadding = const FakeViewPadding(top: 40);
    addTearDown(tester.view.reset);
    final l10n = lookupAppL10n(locale);
    final other = FakeVerification(
      methods: ['m.sas.v1', 'm.reciprocate.v1', 'm.qr_code.show.v1'],
      qr: fakeQrCode(),
      state: switch (page) {
        _Page.emoji => KeyVerificationState.askSas,
        _Page.code => KeyVerificationState.askChoice,
        _ => KeyVerificationState.waitingAccept,
      },
    );
    await tester.pumpWidget(
      ProviderScope(
        key: UniqueKey(),
        overrides: [
          matrixSessionProvider.overrideWithValue(FakeUnlockSession(other)),
          keyBackupProvider.overrideWithValue(
            FakeKeyBackup(
              restoreFailure: page == _Page.wrongKey
                  ? const KeyBackupException.of(KeyBackupProblem.wrongKey)
                  : null,
            ),
          ),
          unlockWaitingProvider.overrideWith(
            () => FakeUnlockWaiting(page == _Page.doneWaiting),
          ),
          accountKeysProvider.overrideWith(
            (ref) async => const AccountKeys(
              AccountKeysState.locked,
              hasRecoveryKey: true,
              hasOtherDevices: true,
            ),
          ),
        ],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          locale: locale,
          localizationsDelegates: weftLocalizationsDelegates,
          supportedLocales: weftSupportedLocales,
          theme: WeftTheme.build(
            brightness: brightness,
            design: design ?? WeftDesign.offered.first,
            surface: surface,
          ),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: VerificationScreen(onContinue: () {}),
        ),
      ),
    );
    await settle(tester);

    Future<void> tap(String text) async {
      await tester.ensureVisible(find.text(text).last);
      await tester.pump();
      await tester.tap(find.text(text).last);
      await settle(tester);
    }

    switch (page) {
      case _Page.ask:
        break;
      case _Page.later:
        await tap(l10n.unlockLater);
      case _Page.waiting || _Page.emoji || _Page.code:
        await tap(l10n.unlockWithDevice);
      case _Page.noAnswer:
        await tap(l10n.unlockWithDevice);
        other.go(KeyVerificationState.error, code: 'm.timeout');
        await settle(tester);
      case _Page.done || _Page.doneWaiting:
        await tap(l10n.unlockWithDevice);
        other.go(KeyVerificationState.done);
        await settle(tester);
      case _Page.key:
        await tap(l10n.unlockWithKey);
      case _Page.wrongKey:
        await tap(l10n.unlockWithKey);
        await tester.enterText(find.byType(TextField), 'EsTb 4Kd9 7Fma');
        await tap(l10n.verifyUnlock);
        // The caret would blink from one image to the next.
        FocusManager.instance.primaryFocus?.unfocus();
        await settle(tester);
    }
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  }

  for (final page in _Page.values) {
    for (final brightness in Brightness.values) {
      testWidgets('${page.name} ${brightness.name}', (tester) async {
        await pump(tester, page, brightness: brightness);
        await expectLater(
          find.byType(MaterialApp).first,
          matchesGoldenFile('unlock_${page.name}_${brightness.name}.png'),
        );
        await close(tester);
      });
    }

    testWidgets('${page.name} fits everywhere', (tester) async {
      for (final (what, size, scale, language, surface) in const [
        ('small', _firstSe, 1.0, 'de', WeftSurface.touch),
        ('small, large text', _firstSe, 2.0, 'de', WeftSurface.touch),
        ('right to left', Size(390, 844), 2.0, 'ar', WeftSurface.touch),
        ('landscape', Size(844, 390), 1.0, 'fr', WeftSurface.touch),
        ('tablet', Size(834, 1194), 1.0, 'es', WeftSurface.touch),
        ('computer', Size(1200, 800), 1.0, 'en', WeftSurface.mac),
        ('small window', Size(700, 480), 1.0, 'de', WeftSurface.mac),
      ]) {
        await pump(
          tester,
          page,
          size: size,
          textScale: scale,
          locale: Locale(language),
          surface: surface,
        );
        expect(tester.takeException(), isNull, reason: what);
      }
      await close(tester);
    });

    testWidgets('${page.name} can be read and hit in every design', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      for (final design in WeftDesign.offered) {
        for (final brightness in Brightness.values) {
          await pump(tester, page, brightness: brightness, design: design);
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await expectLater(tester, meetsGuideline(textContrastGuideline));
        }
      }
      semantics.dispose();
      await close(tester);
    });
  }

  testWidgets('the question on a small phone, in German', (tester) async {
    await pump(tester, _Page.ask, size: _se, locale: const Locale('de'));
    await expectLater(
      find.byType(MaterialApp).first,
      matchesGoldenFile('unlock_ask_small.png'),
    );
    await close(tester);
  });

  testWidgets('nothing has to be scrolled to on a small phone', (tester) async {
    for (final locale in AppL10n.supportedLocales) {
      for (final (page, size) in const [
        (_Page.ask, _se),
        (_Page.ask, _firstSe),
        (_Page.waiting, _se),
        (_Page.emoji, _se),
        (_Page.noAnswer, _se),
        (_Page.done, _firstSe),
        (_Page.doneWaiting, _se),
      ]) {
        await pump(tester, page, size: size, locale: locale);
        final hidden = tester
            .stateList<ScrollableState>(find.byType(Scrollable))
            .map((s) => s.position.maxScrollExtent);
        final where = '${page.name} $locale ${size.width}';
        expect(hidden, everyElement(0), reason: where);
        if (page == _Page.ask) {
          expect(
            tester.getSize(find.byType(LoginChats)).height,
            greaterThan(60),
            reason: where,
          );
        }
      }
    }
    await close(tester);
  });
}
