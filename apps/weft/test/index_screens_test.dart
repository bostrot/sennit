import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/session_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/auth/auth_gate.dart';
import 'package:weft/features/auth/index_screens.dart';
import 'package:weft/features/auth/login_screen.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_store/weft_store.dart';

/// What the app shows when its index does not simply open.
void main() {
  late int opened;
  late Future<WeftStores> Function(Ref ref) open;
  late int setAside;

  setUp(() {
    opened = 0;
    setAside = 0;
  });

  Future<ProviderContainer> pump(WidgetTester tester) async {
    late ProviderContainer container;
    await tester.pumpWidget(
      ProviderScope(
        retry: (_, _) => null,
        overrides: [
          storesBootstrapProvider.overrideWith((ref) {
            opened++;
            return open(ref);
          }),
          setIndexAsideProvider.overrideWithValue(() async => setAside++),
          sessionStateProvider.overrideWith(
            (ref) => Stream.value(WeftSessionState.loggedOut),
          ),
        ],
        child: Consumer(
          builder: (context, ref, _) {
            container = ProviderScope.containerOf(context);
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
    return container;
  }

  Future<WeftStores> working() async {
    final stores = WeftStores.inMemory();
    addTearDown(stores.dispose);
    return stores;
  }

  testWidgets('shows how far encrypting is, once there is something to show', (
    tester,
  ) async {
    final done = Completer<WeftStores>();
    open = (_) => done.future;
    final container = await pump(tester);
    expect(find.byType(IndexEncryptingScreen), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    container.read(indexEncryptionProgressProvider.notifier).report(0.4);
    await tester.pump();
    final bar = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(bar.value, 0.4);

    done.complete(await working());
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(LoginScreen), findsOneWidget);
  });

  testWidgets('a locked key store is asked again until it answers, and '
      'nothing is offered that would lose data', (tester) async {
    open = (_) async => throw const IndexKeyUnavailableException();
    await pump(tester);
    await tester.pump();
    expect(find.byType(IndexLockedScreen), findsOneWidget);
    expect(find.text('Start fresh'), findsNothing);

    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    expect(opened, 2);
    expect(find.byType(IndexLockedScreen), findsOneWidget);

    final stores = await working();
    open = (_) async => stores;
    await tester.tap(find.text('Try again'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(LoginScreen), findsOneWidget);
    expect(setAside, 0);
  });

  testWidgets('a missing key is explained, and a new index starts only when '
      'the user says so twice', (tester) async {
    open = (_) async => throw const IndexUnreadableException(keyMissing: true);
    await pump(tester);
    await tester.pump();
    expect(find.byType(IndexUnreadableScreen), findsOneWidget);
    expect(find.textContaining('come back from the server'), findsOneWidget);
    expect(find.textContaining('“Sync between devices”'), findsOneWidget);
    await tester.pump(const Duration(minutes: 1));
    expect(opened, 1);

    await tester.ensureVisible(find.text('Start fresh'));
    await tester.tap(find.text('Start fresh'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(setAside, 0);

    final stores = await working();
    open = (_) async => stores;
    await tester.ensureVisible(find.text('Start fresh'));
    await tester.tap(find.text('Start fresh'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Start fresh').last);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(setAside, 1);
    expect(find.byType(LoginScreen), findsOneWidget);
  });

  testWidgets('every text fits a small phone in every language', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    for (final locale in weftSupportedLocales) {
      for (final screen in [
        const IndexEncryptingScreen(progress: 0.5),
        IndexLockedScreen(onRetry: () {}),
        IndexUnreadableScreen(onStartNew: () async {}),
      ]) {
        await tester.pumpWidget(
          MaterialApp(
            locale: locale,
            localizationsDelegates: weftLocalizationsDelegates,
            supportedLocales: weftSupportedLocales,
            theme: WeftTheme.build(surface: WeftSurface.touch),
            home: MediaQuery.withClampedTextScaling(
              minScaleFactor: 1.6,
              child: screen,
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull, reason: '$locale $screen');
      }
    }
  });
}
