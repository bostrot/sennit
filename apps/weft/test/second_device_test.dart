import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/encryption.dart' as enc;
import 'package:weft/app/settings_paths.dart';
import 'package:weft/app/device_unlock_providers.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/lost_sign_in_providers.dart';
import 'package:weft/app/providers.dart'
    show archiveNoteCountProvider, nameMergesNoteProvider;
import 'package:weft/app/session_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/app/sync_providers.dart';
import 'package:weft/features/auth/verification_screen.dart';
import 'package:weft/features/components/qr_scanner.dart';
import 'package:weft/features/inbox/inbox_notes.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_store/weft_store.dart';

/// What the app does around a second device: what starts with it, what it says
/// while it waits, and the one question about shared settings.
void main() {
  final en = lookupAppL10n(const Locale('en'));

  test('a new device is a session from the start, and begins once', () {
    const unverified = WeftSessionState.unverified;
    const ready = WeftSessionState.ready;
    const connecting = WeftSessionState.connecting;
    expect(sessionBegins(connecting, unverified), isTrue);
    expect(sessionBegins(connecting, ready), isTrue);
    expect(sessionBegins(null, ready), isTrue);
    expect(sessionBegins(unverified, ready), isFalse);
    expect(sessionBegins(ready, unverified), isFalse);
    expect(sessionBegins(null, connecting), isFalse);
    expect(sessionBegins(ready, WeftSessionState.loggedOut), isFalse);
  });

  group('above the chats', () {
    late WeftStores stores;
    setUp(() => stores = WeftStores.inMemory());
    tearDown(() => stores.dispose());

    Future<void> pump(
      WidgetTester tester, {
      bool shared = false,
      bool waiting = false,
      Locale locale = const Locale('en'),
    }) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storesProvider.overrideWithValue(stores),
            storesBootstrapProvider.overrideWith((ref) async => stores),
            settingsSharedProvider.overrideWith((ref) => Stream.value(shared)),
            unlockWaitingProvider.overrideWith(() => _Waiting(waiting)),
            signInNoteProvider.overrideWithValue(null),
            nameMergesNoteProvider.overrideWithValue(false),
            archiveNoteCountProvider.overrideWithValue(0),
            contactsNoteProvider.overrideWithValue(false),
            designNoteProvider.overrideWithValue(false),
          ],
          child: MaterialApp(
            localizationsDelegates: weftLocalizationsDelegates,
            supportedLocales: weftSupportedLocales,
            locale: locale,
            theme: WeftTheme.build(),
            home: Scaffold(
              body: SingleChildScrollView(child: InboxNotes(onSignIn: (_) {})),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('asks for shared settings, and turns sync on with a yes', (
      tester,
    ) async {
      await pump(tester, shared: true);
      expect(find.text(en.deviceSyncOfferTitle), findsOneWidget);
      expect(find.text(en.deviceSyncOfferBody), findsOneWidget);
      expect(stores.settings.getBool(WeftSettings.syncEnabled), isFalse);

      await tester.tap(find.text(en.deviceSyncOfferAction));
      await tester.pumpAndSettle();
      expect(stores.settings.getBool(WeftSettings.syncEnabled), isTrue);
      expect(stores.settings.getBool(WeftSettings.syncSecrets), isFalse);
      expect(find.text(en.deviceSyncOfferTitle), findsNothing);
      expect(
        find.text(en.deviceSyncOfferDone(SettingsPaths.deviceSync(en))),
        findsOneWidget,
      );
    });

    testWidgets('a no is kept, and leaves sync off', (tester) async {
      await pump(tester, shared: true);
      await tester.tap(find.byTooltip(en.commonClose));
      await tester.pumpAndSettle();
      expect(find.text(en.deviceSyncOfferTitle), findsNothing);
      expect(stores.settings.getString(WeftSettings.syncEnabled), isNull);
      await tester.pumpWidget(const SizedBox());
      await pump(tester, shared: true);
      expect(find.text(en.deviceSyncOfferTitle), findsNothing);
    });

    testWidgets('does not ask where nothing is shared', (tester) async {
      await pump(tester);
      expect(find.text(en.deviceSyncOfferTitle), findsNothing);
    });

    testWidgets('does not ask who switched sync off here', (tester) async {
      stores.settings.setBool(WeftSettings.syncEnabled, value: false);
      await pump(tester, shared: true);
      expect(find.text(en.deviceSyncOfferTitle), findsNothing);
    });

    testWidgets('fits a narrow phone with large text in every language', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      for (final locale in AppL10n.supportedLocales) {
        final l10n = lookupAppL10n(locale);
        await pump(tester, shared: true, waiting: true, locale: locale);
        expect(find.text(l10n.deviceSyncOfferAction), findsOneWidget);
        await tester.pump(UnlockNote.patience);
        await tester.pumpAndSettle();
        expect(find.text(l10n.unlockWaitingBody), findsOneWidget);
        expect(tester.takeException(), isNull, reason: '$locale');
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('says what it waits for, but not at once', (tester) async {
      await pump(tester, waiting: true);
      expect(find.text(en.unlockWaitingTitle), findsNothing);
      await tester.pump(UnlockNote.patience);
      await tester.pumpAndSettle();
      expect(find.text(en.unlockWaitingTitle), findsOneWidget);
      expect(find.text(en.unlockWaitingBody), findsOneWidget);
      await tester.tap(find.byTooltip(en.commonClose));
      await tester.pumpAndSettle();
      expect(find.text(en.unlockWaitingTitle), findsNothing);
    });
  });

  for (final (state, cancels) in [
    (enc.KeyVerificationState.confirmQRScan, true),
    (enc.KeyVerificationState.showQRSuccess, false),
    (enc.KeyVerificationState.done, false),
  ]) {
    testWidgets('closing the page at ${state.name} '
        '${cancels ? 'gives up' : 'keeps the confirmation'}', (tester) async {
      final verification = _Verification(state);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            qrScannerProvider.overrideWithValue(const UnavailableQrScanner()),
          ],
          child: MaterialApp(
            localizationsDelegates: weftLocalizationsDelegates,
            supportedLocales: weftSupportedLocales,
            theme: WeftTheme.build(),
            home: VerificationScreen(onContinue: () {}, incoming: verification),
          ),
        ),
      );
      // A page that waits never settles.
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpWidget(const SizedBox());
      expect(verification.cancelled, cancels);
    });
  }
}

class _Waiting extends UnlockWaiting {
  _Waiting(this._waiting);

  final bool _waiting;

  @override
  bool build() => _waiting;
}

class _Verification extends Fake implements enc.KeyVerification {
  _Verification(this.state);

  bool cancelled = false;

  @override
  enc.KeyVerificationState state;

  @override
  void Function()? onUpdate;

  @override
  Future<void> cancel([String code = 'm.unknown', bool quiet = false]) async =>
      cancelled = true;
}
