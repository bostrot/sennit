import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/lost_sign_in_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/inbox/inbox_layout.dart';
import 'package:weft/features/inbox/inbox_notes.dart';
import 'package:weft/features/inbox/inbox_shell.dart';
import 'package:weft/features/inbox/layouts/layouts.dart';
import 'package:weft/features/inbox/sign_in_note.dart';
import 'package:weft/services/bridges/lost_sign_ins.dart';
import 'package:weft_bridges/weft_bridges.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart';

import 'support/golden_harness.dart';

/// The notice above the chats that a messenger is signed out. When there is
/// one is in `lost_sign_ins_test.dart`.
void main() {
  late WeftStores stores;
  setUp(() {
    stores = WeftStores.inMemory();
    stores.settings.setJson(WeftSettings.lostSignIns, {
      'lost': [
        const LostSignIn(
          network: ChatNetwork.whatsapp,
          loginId: '1',
          accountName: '+49 30 000001',
        ).toJson(),
      ],
      'accounts': {
        'whatsapp': ['1'],
      },
    });
  });

  Future<ProviderContainer> pump(
    WidgetTester tester, {
    WeftGoldenVariant variant = weftGoldenBaseline,
    Size size = const Size(390, 844),
    WeftDesign design = WeftDesign.current,
    WeftThemeMode mode = WeftThemeMode.light,
    Widget child = const InboxShell(),
  }) async {
    await tester.pumpWidget(const SizedBox());
    await pumpWeft(
      tester,
      ProviderScope(
        overrides: [
          inboxLayoutProvider.overrideWithValue(inboxLayoutOf(design)),
        ],
        child: child,
      ),
      size: size,
      stores: stores,
      design: design,
      variant: variant,
      mode: mode,
    );
    return ProviderScope.containerOf(
      tester.element(find.byType(InboxNotes, skipOffstage: false)),
    );
  }

  testWidgets('every design shows it, light and dark', (tester) async {
    for (final design in WeftDesign.values) {
      for (final mode in [WeftThemeMode.light, WeftThemeMode.dark]) {
        await pump(tester, design: design, mode: mode);
        expect(find.text('WhatsApp is signed out'), findsOneWidget);
        expect(find.byKey(SignInNote.signInKey), findsOneWidget);
      }
    }
  });

  testWidgets('seen here, it is not notified as well', (tester) async {
    final container = await pump(tester);
    expect(container.read(lostSignInsProvider)!.all.single.told, isTrue);
  });

  group('before that, that WhatsApp wants opening', () {
    setUp(() {
      stores.settings.setJson(WeftSettings.lostSignIns, {
        'lost': [
          const LostSignIn(
            network: ChatNetwork.whatsapp,
            loginId: '1',
            accountName: '+49 30 000001',
            phoneAway: true,
          ).toJson(),
        ],
        'accounts': {
          'whatsapp': ['1'],
        },
      });
    });

    testWidgets('every design says it, light and dark', (tester) async {
      for (final design in WeftDesign.values) {
        for (final mode in [WeftThemeMode.light, WeftThemeMode.dark]) {
          await pump(tester, design: design, mode: mode);
          expect(find.text('Open WhatsApp once'), findsOneWidget);
          expect(find.textContaining('more than 12 days'), findsOneWidget);
          expect(find.text('Open WhatsApp'), findsOneWidget);
          expect(find.text('Sign in again'), findsNothing);
        }
      }
    });

    testWidgets('the button opens the app, and no sign-in', (tester) async {
      final opened = <ChatNetwork>[];
      await pump(
        tester,
        child: Material(
          child: InboxNotes(
            onSignIn: (_) => fail('nothing to sign in to'),
            openerOf: (network) =>
                () => opened.add(network),
          ),
        ),
      );
      await tester.tap(find.byKey(SignInNote.signInKey));
      expect(opened, [ChatNetwork.whatsapp]);
    });

    testWidgets('where the app cannot be opened there is no button', (
      tester,
    ) async {
      await pump(
        tester,
        child: Material(child: InboxNotes(onSignIn: (_) {})),
      );
      expect(find.text('Open WhatsApp once'), findsOneWidget);
      expect(find.byKey(SignInNote.signInKey), findsNothing);
    });

    testWidgets('goes by itself, or put away', (tester) async {
      var container = await pump(tester);
      await tester.tap(find.byKey(SignInNote.closeKey));
      await tester.pumpAndSettle();
      expect(find.text('Open WhatsApp once'), findsNothing);
      stores.settings.remove(WeftSettings.dismissedSignIns);
      container = await pump(tester);
      expect(find.text('Open WhatsApp once'), findsOneWidget);
      await container.read(lostSignInsProvider)!.answered(
        ChatNetwork.whatsapp,
        [const BridgeLogin(id: '1', state: BridgeLoginState.connected)],
      );
      await tester.pumpAndSettle();
      expect(find.text('Open WhatsApp once'), findsNothing);
    });

    testWidgets('fits large text, a narrow phone and right to left', (
      tester,
    ) async {
      for (final locale in ['en', 'de', 'zh', 'hi', 'es', 'ar', 'fr', 'pt']) {
        await pump(
          tester,
          variant: WeftGoldenVariant(
            name: locale,
            locale: Locale(locale),
            textScale: 2,
          ),
          size: const Size(320, 900),
          child: Material(
            child: SingleChildScrollView(
              child: InboxNotes(onSignIn: (_) {}, openerOf: (_) => () {}),
            ),
          ),
        );
        expect(tester.takeException(), isNull, reason: locale);
        expect(
          tester.getSize(find.byKey(SignInNote.signInKey)).height,
          greaterThanOrEqualTo(48),
        );
      }
    });
  });

  testWidgets('goes when the account is connected again', (tester) async {
    final container = await pump(tester);
    await container.read(lostSignInsProvider)!.answered(ChatNetwork.whatsapp, [
      const BridgeLogin(id: '1', state: BridgeLoginState.connected),
    ]);
    await tester.pumpAndSettle();
    expect(find.byKey(SignInNote.signInKey), findsNothing);
  });

  testWidgets('closing it is remembered for this loss', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(SignInNote.closeKey));
    await tester.pumpAndSettle();
    expect(find.byKey(SignInNote.signInKey), findsNothing);
    await pump(tester);
    expect(find.byKey(SignInNote.signInKey), findsNothing);
  });

  testWidgets('the button is for the account it names', (tester) async {
    stores.settings.setJson(WeftSettings.lostSignIns, {
      ...stores.settings.getJson(WeftSettings.lostSignIns)!,
      'accounts': {
        'whatsapp': ['1', '2'],
      },
    });
    final asked = <LostSignIn>[];
    await pump(
      tester,
      child: Material(child: InboxNotes(onSignIn: asked.add)),
    );
    expect(
      find.textContaining('+49 30 000001 · Sign in again'),
      findsOneWidget,
    );
    await tester.tap(find.byKey(SignInNote.signInKey));
    expect(asked.single.key, 'whatsapp|1');
  });

  testWidgets('fits large text, a narrow phone and right to left', (
    tester,
  ) async {
    stores.settings.setJson(WeftSettings.lostSignIns, {
      ...stores.settings.getJson(WeftSettings.lostSignIns)!,
      'accounts': {
        'whatsapp': ['1', '2'],
      },
    });
    for (final locale in ['en', 'de', 'zh', 'hi', 'es', 'ar', 'fr', 'pt']) {
      await pump(
        tester,
        variant: WeftGoldenVariant(
          name: locale,
          locale: Locale(locale),
          textScale: 2,
        ),
        size: const Size(320, 700),
        child: Material(
          child: SingleChildScrollView(child: InboxNotes(onSignIn: (_) {})),
        ),
      );
      expect(tester.takeException(), isNull, reason: locale);
      expect(
        tester.getSize(find.byKey(SignInNote.signInKey)).height,
        greaterThanOrEqualTo(48),
      );
    }
  });
}
