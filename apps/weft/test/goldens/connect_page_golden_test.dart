import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/account_keys_setup.dart';
import 'package:weft/app/first_steps.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/settings.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/bridges/bridge_login_flow.dart';
import 'package:weft/features/bridges/bridges_screen.dart';
import 'package:weft/features/bridges/connected_page.dart';
import 'package:weft/features/bridges/sign_in_way_screen.dart';
import 'package:weft/features/inbox/first_steps.dart';
import 'package:weft/features/notifications/quiet_app_screen.dart';
import 'package:weft/services/notifications/call_apps.dart';
import 'package:weft_bridges/weft_bridges.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart';

import '../support/connect_fixtures.dart';
import '../support/golden_harness.dart';

/// Connecting a messenger, page by page: as images on a phone, and without an
/// overflow, a small target or faint words everywhere else it is seen.
enum _Page {
  list,
  number,
  code,
  way,
  scan,
  late,
  connected,
  quiet,
  steps,
  stopped,
  answered,
}

void main() {
  setUpAll(loadGoldenFonts);

  Widget flow(List<Object> steps, {bool again = false}) =>
      BridgeLoginFlowScreen(
        client: ScriptedBridge(flows: waFlows, steps: steps),
        network: ChatNetwork.whatsapp,
        onPhone: true,
        reloginId: again ? '1' : null,
        reloginPhone: again ? connectNumber : null,
        openUrl: (_) async => true,
      );

  Widget home(_Page page) => switch (page) {
    _Page.list || _Page.stopped || _Page.answered => const BridgesScreen(),
    _Page.number => flow([askForNumber]),
    _Page.code => flow([askForNumber, showCode], again: true),
    _Page.late => flow([askForNumber, showCode, codeRanOut], again: true),
    _Page.way => const SignInWayScreen(
      network: ChatNetwork.whatsapp,
      displayType: 'code',
      iphone: false,
    ),
    _Page.scan => BridgeLoginFlowScreen(
      client: ScriptedBridge(
        flows: const [BridgeLoginFlow(id: 'qr', name: 'QR')],
        steps: [showQr],
      ),
      network: ChatNetwork.signal,
      onPhone: true,
    ),
    _Page.connected => Builder(
      builder: (context) => ConnectedPage(
        network: ChatNetwork.whatsapp,
        body: context.l10n.connectComingSome(12),
        onClose: () {},
        closeLabel: context.l10n.connectGoToChats,
        onQuiet: () {},
        quietLeads: true,
      ),
    ),
    _Page.quiet => const QuietAppScreen(
      app: (app: whatsappApp, package: 'com.whatsapp'),
    ),
    _Page.steps => const FirstStepsScreen(),
  };

  Future<void> pump(
    WidgetTester tester,
    _Page page, {
    Size size = const Size(390, 844),
    Brightness brightness = Brightness.light,
    String language = 'en',
    double textScale = 1,
    WeftDesign design = WeftDesign.clean,
    WeftSurface surface = WeftSurface.touch,
  }) async {
    tester.view
      ..physicalSize = size * 2
      ..devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    fakeClipboard();
    final stores = WeftStores.inMemory();
    addTearDown(stores.dispose);
    stores.settings.setString(WeftSettings.design, design.id);
    AfterConnecting(stores.settings).startSteps(DateTime(2026, 3, 4));
    stores.settings.setBool(WeftSettings.usageStats, value: true);
    await tester.pumpWidget(
      ProviderScope(
        key: UniqueKey(),
        overrides: [
          storesProvider.overrideWithValue(stores),
          storesBootstrapProvider.overrideWith((ref) => stores),
          clockProvider.overrideWithValue(() => DateTime(2026, 3, 4, 9)),
          afterConnectingPartsProvider.overrideWithValue(
            AfterConnectingParts(
              quietApp: (_) => const SizedBox(),
              recoveryKey: (_) => const SizedBox(),
              messengers: (_) => const SizedBox(),
            ),
          ),
          connectedNetworksProvider.overrideWith(OnlyWhatsApp.new),
          keptRecoveryKeyProvider.overrideWith((ref) async => 'key'),
          callAppSettingsProvider.overrideWithValue(const EveryAppHere()),
          detectedBridgesProvider.overrideWithValue(offeredBridges),
          bridgeEndpointsProvider.overrideWith((ref) async => const {}),
          bridgeBotProbeProvider.overrideWithValue((_) async => const []),
          bridgeBackendFactoryProvider.overrideWithValue(
            (network, {botUserId, provisioningUrl}) => ScriptedBridge(),
          ),
        ],
        child: Consumer(
          builder: (context, ref, _) => MaterialApp(
            debugShowCheckedModeBanner: false,
            locale: Locale(language),
            localizationsDelegates: weftLocalizationsDelegates,
            supportedLocales: weftSupportedLocales,
            theme: ref
                .watch(appearanceProvider)
                .themeFor(brightness, surface: surface),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(textScale)),
              child: child!,
            ),
            home: home(page),
          ),
        ),
      ),
    );
    Future<void> settle() async {
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
    }

    await settle();
    if (page != _Page.stopped && page != _Page.answered) return;
    // Into Signal's sign-in and out again, as a person does.
    final l10n = lookupAppL10n(Locale(language));
    final connect = find.byWidgetPredicate(
      (w) =>
          w is Semantics &&
          w.properties.label == l10n.firstMessengersConnectTo('Signal'),
    );
    await tester.ensureVisible(connect);
    await tester.pump();
    await tester.tap(connect);
    await settle();
    await tester.binding.handlePopRoute();
    await settle();
    expect(find.text(l10n.connectStoppedTitle), findsOneWidget);
    if (page == _Page.stopped) return;
    final answer = find.text(l10n.connectStoppedMissing);
    await tester.ensureVisible(answer);
    await tester.pump();
    await tester.tap(answer);
    await settle();
  }

  /// Lets the timers of the sign-in run out.
  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 7));
  }

  for (final page in _Page.values) {
    for (final brightness in Brightness.values) {
      testWidgets('${page.name} ${brightness.name}', (tester) async {
        await pump(tester, page, brightness: brightness);
        await expectLater(
          find.byType(MaterialApp).first,
          matchesGoldenFile('connect_${page.name}_${brightness.name}.png'),
        );
        await close(tester);
      });
    }

    testWidgets('${page.name} fits everywhere', (tester) async {
      for (final (what, size, scale, language, surface) in const [
        ('small', Size(320, 568), 1.0, 'de', WeftSurface.touch),
        ('small, large text', Size(360, 640), 2.0, 'de', WeftSurface.touch),
        ('right to left', Size(390, 844), 1.3, 'ar', WeftSurface.touch),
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
          language: language,
          surface: surface,
        );
        expect(tester.takeException(), isNull, reason: what);
      }
      for (final design in WeftDesign.values) {
        await pump(tester, page, design: design);
        expect(tester.takeException(), isNull, reason: design.id);
      }
      await close(tester);
    });

    testWidgets('${page.name} can be read and hit', (tester) async {
      final semantics = tester.ensureSemantics();
      for (final brightness in Brightness.values) {
        await pump(tester, page, brightness: brightness);
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(textContrastGuideline));
      }
      semantics.dispose();
      await close(tester);
    });
  }

  for (final (name, page, design, language, scale, size) in const [
    ('large_text', _Page.list, WeftDesign.clean, 'de', 2.0, Size(360, 740)),
    ('code_rtl', _Page.code, WeftDesign.clean, 'ar', 1.0, Size(390, 844)),
    ('way_rtl', _Page.way, WeftDesign.clean, 'ar', 1.0, Size(390, 844)),
    ('list_bold', _Page.list, WeftDesign.bold, 'en', 1.0, Size(390, 844)),
    ('list_now', _Page.list, WeftDesign.now, 'en', 1.0, Size(390, 844)),
    ('list_current', _Page.list, WeftDesign.current, 'en', 1.0, Size(390, 844)),
    ('stopped_rtl', _Page.stopped, WeftDesign.clean, 'ar', 1.0, Size(390, 844)),
    (
      'stopped_large',
      _Page.stopped,
      WeftDesign.clean,
      'de',
      2.0,
      Size(360, 740),
    ),
    ('stopped_bold', _Page.stopped, WeftDesign.bold, 'en', 1.0, Size(390, 844)),
    ('stopped_now', _Page.stopped, WeftDesign.now, 'en', 1.0, Size(390, 844)),
    ('code_tablet', _Page.code, WeftDesign.clean, 'en', 1.0, Size(834, 1194)),
  ]) {
    testWidgets(name, (tester) async {
      await pump(
        tester,
        page,
        design: design,
        language: language,
        textScale: scale,
        size: size,
      );
      await expectLater(
        find.byType(MaterialApp).first,
        matchesGoldenFile('connect_$name.png'),
      );
      await close(tester);
    });
  }

  for (final brightness in Brightness.values) {
    testWidgets('stopped on a computer ${brightness.name}', (tester) async {
      await pump(
        tester,
        _Page.stopped,
        brightness: brightness,
        size: const Size(1200, 800),
        surface: WeftSurface.mac,
      );
      await expectLater(
        find.byType(MaterialApp).first,
        matchesGoldenFile('connect_stopped_mac_${brightness.name}.png'),
      );
      await close(tester);
    });
  }
}
