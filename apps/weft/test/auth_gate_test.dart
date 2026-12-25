import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/account_keys_setup.dart';
import 'package:weft/app/first_start.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/session_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/auth/auth_gate.dart';
import 'package:weft/features/auth/first_start_screen.dart';
import 'package:weft/features/auth/verification_screen.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_store/weft_store.dart';

import 'support/first_start_parts.dart';

/// The steps after sign-in, in their one order.
///
/// What has to hold: verifying the device comes first and stays until the
/// user verifies or skips it — even when the session turns `ready` under it,
/// which an OAuth token refresh used to do — and nothing that asks for
/// notifications gets in before that. The reporter saw the verification
/// screen give way to the notification prompt before they could use it.
void main() {
  late WeftStores stores;
  late StreamController<WeftSessionState> states;
  late ProviderContainer container;
  late WidgetRef widgetRef;
  late _Setup setup;

  setUp(() {
    stores = WeftStores.inMemory();
    states = StreamController<WeftSessionState>();
    setup = _Setup();
  });
  tearDown(() async {
    await states.close();
    stores.dispose();
  });

  Future<void> pump(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storesBootstrapProvider.overrideWith((ref) => stores),
          sessionStateProvider.overrideWith((ref) => states.stream),
          accountKeysSetupProvider.overrideWithValue(setup),
          firstStartPartsProvider.overrideWithValue(fakeFirstStartParts()),
        ],
        child: Consumer(
          builder: (context, ref, _) {
            container = ProviderScope.containerOf(context);
            widgetRef = ref;
            return MaterialApp(
              localizationsDelegates: weftLocalizationsDelegates,
              supportedLocales: weftSupportedLocales,
              theme: WeftTheme.build(surface: WeftSurface.touch),
              home: const AuthGate(),
            );
          },
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> emit(WidgetTester tester, WeftSessionState state) async {
    states.add(state);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  bool stepsDone() => container.read(signInStepsDoneProvider);

  testWidgets('password sign-in: verification, then setup', (tester) async {
    await pump(tester);
    await emit(tester, WeftSessionState.connecting);
    await emit(tester, WeftSessionState.unverified);

    expect(find.byType(VerificationScreen), findsOneWidget);
    expect(find.byType(FirstStartScreen), findsNothing);

    await tester.ensureVisible(find.text('Later'));
    await tester.tap(find.text('Later'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(find.byType(VerificationScreen), findsNothing);
    expect(find.byType(FirstStartScreen), findsOneWidget);
    expect(find.text('Choose your look'), findsOneWidget);
    expect(stepsDone(), isFalse, reason: 'setup is still a step');
  });

  testWidgets('a new account is not asked anything about keys', (tester) async {
    await pump(tester);
    await emit(tester, WeftSessionState.loggedOut);
    expect(stores.settings.getBool(WeftSettings.accountKeysOwed), isTrue);
    await emit(tester, WeftSessionState.connecting);
    await emit(tester, WeftSessionState.ready);

    expect(find.byType(VerificationScreen), findsNothing);
    expect(find.byType(FirstStartScreen), findsOneWidget);
    expect(setup.started, isTrue, reason: 'its keys are made quietly');
  });

  testWidgets('a question left open comes back on the next start', (
    tester,
  ) async {
    stores.settings.setBool(WeftSettings.unlockOwed, value: true);
    await pump(tester);
    await emit(tester, WeftSessionState.ready);
    expect(find.byType(VerificationScreen), findsOneWidget);

    await tester.ensureVisible(find.text('Later'));
    await tester.tap(find.text('Later'));
    await tester.pump();
    expect(stores.settings.getBool(WeftSettings.unlockOwed), isFalse);
  });

  testWidgets('one that turns up in between does not interrupt', (
    tester,
  ) async {
    await pump(tester);
    await emit(tester, WeftSessionState.ready);
    stores.settings.setBool(WeftSettings.unlockOwed, value: true);
    await emit(tester, WeftSessionState.connecting);
    await emit(tester, WeftSessionState.ready);
    expect(find.byType(VerificationScreen), findsNothing);
  });

  testWidgets('OAuth sign-in: turning ready does not skip verification', (
    tester,
  ) async {
    await pump(tester);
    await emit(tester, WeftSessionState.connecting);
    await emit(tester, WeftSessionState.unverified);
    // What a token refresh a few minutes after an OAuth sign-in reported:
    // by then the SDK trusts its own device's keys.
    await emit(tester, WeftSessionState.ready);

    expect(find.byType(VerificationScreen), findsOneWidget);
    expect(find.byType(FirstStartScreen), findsNothing);
    expect(stepsDone(), isFalse);

    await tester.ensureVisible(find.text('Later'));
    await tester.tap(find.text('Later'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(FirstStartScreen), findsOneWidget);
  });

  testWidgets('the skip lasts until the next sign-in', (tester) async {
    await pump(tester);
    await emit(tester, WeftSessionState.unverified);
    await tester.ensureVisible(find.text('Later'));
    await tester.tap(find.text('Later'));
    await tester.pump();

    await emit(tester, WeftSessionState.unverified);
    expect(find.byType(VerificationScreen), findsNothing);

    // Signing out and in again asks again.
    stores.settings.setBool(WeftSettings.onboardingDone, value: true);
    await emit(tester, WeftSessionState.loggedOut);
    await emit(tester, WeftSessionState.connecting);
    await emit(tester, WeftSessionState.unverified);
    expect(find.byType(VerificationScreen), findsOneWidget);
  });

  testWidgets('the notification prompt waits for the steps', (tester) async {
    await pump(tester);
    await emit(tester, WeftSessionState.unverified);

    var prompted = false;
    unawaited(untilSignInStepsDone(widgetRef).then((_) => prompted = true));
    await tester.pump();
    expect(prompted, isFalse, reason: 'verification is still on screen');

    container.read(signInStepsDoneProvider.notifier).report(done: true);
    await tester.pump();
    expect(prompted, isTrue);
  });
}

class _Setup extends AccountKeysSetup {
  _Setup()
    : super(settings: () => null, settle: () async => AccountKeysState.unknown);

  bool started = false;

  @override
  Future<void> start() async => started = true;
}
