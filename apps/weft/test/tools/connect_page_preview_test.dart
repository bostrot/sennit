@Tags(['preview'])
library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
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

/// Renders the pages that connect a messenger, to look at. Accounts and codes
/// are invented. Not a golden: nothing is compared.
///
/// `PREVIEW_OUT` names the folder.
void main() {
  setUpAll(loadGoldenFonts);
  final out = Platform.environment['PREVIEW_OUT'] ?? 'build/preview/connect';

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  BridgeLoginFlowScreen flow(ScriptedBridge bridge, {String? number}) =>
      BridgeLoginFlowScreen(
        client: bridge,
        network: ChatNetwork.whatsapp,
        onPhone: true,
        reloginId: number == null ? null : '1',
        reloginPhone: number,
        openUrl: (_) async => true,
      );

  final scenes = <String, Widget Function()>{
    '1-list': () => const BridgesScreen(),
    '2-number': () =>
        flow(ScriptedBridge(flows: waFlows, steps: [askForNumber])),
    '3-code': () => flow(
      ScriptedBridge(flows: waFlows, steps: [askForNumber, showCode]),
      number: connectNumber,
    ),
    '4-the-way': () => const SignInWayScreen(
      network: ChatNetwork.whatsapp,
      displayType: 'code',
      iphone: false,
    ),
    '4-the-way-iphone': () => const SignInWayScreen(
      network: ChatNetwork.whatsapp,
      displayType: 'code',
      iphone: true,
    ),
    '5-connected': () => Builder(
      builder: (context) => ConnectedPage(
        network: ChatNetwork.whatsapp,
        body: context.l10n.connectComingSome(12),
        onClose: () {},
        closeLabel: context.l10n.connectGoToChats,
        onQuiet: () {},
        quietLeads: true,
      ),
    ),
    '6-quiet-android': () =>
        const QuietAppScreen(app: (app: whatsappApp, package: 'com.whatsapp')),
    '6-quiet-iphone': () =>
        const QuietAppScreen(app: (app: whatsappApp, package: null)),
    '9-first-steps': () => const FirstStepsScreen(),
    '9-first-steps-card': () =>
        const Scaffold(body: SafeArea(child: FirstStepsNote())),
    '7-late': () => flow(
      ScriptedBridge(
        flows: waFlows,
        steps: [askForNumber, showCode, codeRanOut],
      ),
      number: connectNumber,
    ),
    '8-second-screen': () => BridgeLoginFlowScreen(
      client: ScriptedBridge(
        flows: const [BridgeLoginFlow(id: 'qr', name: 'QR')],
        steps: [showQr],
      ),
      network: ChatNetwork.signal,
      onPhone: true,
    ),
  };

  for (final MapEntry(key: name, value: page) in scenes.entries) {
    testWidgets(name, (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      fakeClipboard();
      for (final (what, size) in const [
        ('small', Size(360, 640)),
        ('large', Size(412, 892)),
      ]) {
        for (final brightness in Brightness.values) {
          for (final language in ['en', 'de']) {
            tester.view
              ..physicalSize = size * 2
              ..devicePixelRatio = 2;
            final stores = WeftStores.inMemory();
            stores.settings.setString(WeftSettings.design, WeftDesign.clean.id);
            AfterConnecting(stores.settings).startSteps(DateTime.now());
            await tester.pumpWidget(
              ProviderScope(
                key: UniqueKey(),
                overrides: [
                  storesProvider.overrideWithValue(stores),
                  storesBootstrapProvider.overrideWith((ref) => stores),
                  afterConnectingPartsProvider.overrideWithValue(
                    AfterConnectingParts(
                      quietApp: (_) => const SizedBox(),
                      recoveryKey: (_) => const SizedBox(),
                      messengers: (_) => const SizedBox(),
                    ),
                  ),
                  connectedNetworksProvider.overrideWith(OnlyWhatsApp.new),
                  keptRecoveryKeyProvider.overrideWith((ref) async => 'key'),
                  callAppSettingsProvider.overrideWithValue(
                    const EveryAppHere(),
                  ),
                  detectedBridgesProvider.overrideWithValue(offeredBridges),
                  bridgeEndpointsProvider.overrideWith((ref) async => const {}),
                  bridgeBotProbeProvider.overrideWithValue(
                    (_) async => const [],
                  ),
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
                    theme: ref.watch(appearanceProvider).themeFor(brightness),
                    builder: (context, child) => RepaintBoundary(
                      key: const ValueKey('picture'),
                      child: child,
                    ),
                    home: page(),
                  ),
                ),
              ),
            );
            await settle(tester);
            final boundary = tester.renderObject<RenderRepaintBoundary>(
              find.byKey(const ValueKey('picture')),
            );
            await tester.runAsync(() async {
              final image = await boundary.toImage(pixelRatio: 2);
              final bytes = await image.toByteData(
                format: ui.ImageByteFormat.png,
              );
              File('$out/$name-$what-${brightness.name}-$language.png')
                ..createSync(recursive: true)
                ..writeAsBytesSync(bytes!.buffer.asUint8List());
            });
            await tester.pumpWidget(const SizedBox());
            await tester.pump(const Duration(minutes: 7));
            stores.dispose();
          }
        }
      }
      debugDefaultTargetPlatformOverride = null;
      tester.view.reset();
    });
  }
}
