import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/account_keys_setup.dart';
import 'package:weft/app/first_start.dart';
import 'package:weft/app/first_steps.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/bridges/bridge_guides.dart';
import 'package:weft/features/bridges/bridges_screen.dart';
import 'package:weft/features/inbox/first_steps.dart';
import 'package:weft/features/notifications/quiet_app_screen.dart';
import 'package:weft/services/notifications/call_apps.dart';
import 'package:weft_bridges/weft_bridges.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart';

import 'support/connect_fixtures.dart';

/// Connecting a messenger out of the list, the page after it, and the first
/// steps above the chats.
void main() {
  late WeftStores stores;
  final now = DateTime(2026, 3, 1, 9);
  AfterConnecting kept() => AfterConnecting(stores.settings);

  setUp(() {
    stores = WeftStores.inMemory();
    FirstStart(stores.settings).finish(now);
  });
  tearDown(() => stores.dispose());

  Future<ProviderContainer> pump(
    WidgetTester tester,
    Widget home, {
    DateTime? at,
    String? recoveryKey,
    CallAppSettings apps = const EveryAppHere(),
    Map<ChatNetwork, List<BridgeLogin>> logins = const {},
  }) async {
    tester.view
      ..physicalSize = const Size(500, 1600)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final bridges = <ChatNetwork, ScriptedBridge>{};
    final container = ProviderContainer(
      overrides: [
        storesProvider.overrideWithValue(stores),
        clockProvider.overrideWithValue(() => at ?? now),
        keptRecoveryKeyProvider.overrideWith((ref) async => recoveryKey),
        callAppSettingsProvider.overrideWithValue(apps),
        chatsProvider.overrideWith((ref) => Stream.value(const <Chat>[])),
        afterConnectingPartsProvider.overrideWithValue(
          AfterConnectingParts(
            quietApp: (app) => QuietAppScreen(app: app),
            recoveryKey: (_) => const Scaffold(body: Text('the key')),
            messengers: (_) => const Scaffold(body: Text('messengers')),
          ),
        ),
        detectedBridgesProvider.overrideWithValue(offeredBridges),
        bridgeEndpointsProvider.overrideWith((ref) async => const {}),
        bridgeBotProbeProvider.overrideWithValue((_) async => const []),
        bridgeBackendFactoryProvider.overrideWithValue(
          (network, {botUserId, provisioningUrl}) => bridges.putIfAbsent(
            network,
            () => ScriptedBridge(
              flows: waFlows,
              steps: [askForNumber, showCode, connectDone],
              logins: logins[network] ?? const [],
            ),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: weftLocalizationsDelegates,
          supportedLocales: weftSupportedLocales,
          theme: WeftTheme.build(),
          home: home,
        ),
      ),
    );
    await tester.pumpAndSettle();
    return container;
  }

  /// The chats, with the list of messengers opened from them.
  Widget chats() => Builder(
    builder: (context) => Scaffold(
      body: Column(
        children: [
          const Text('the chats'),
          const FirstStepsNote(),
          TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const BridgesScreen()),
            ),
            child: const Text('open'),
          ),
        ],
      ),
    ),
  );

  Future<void> tap(WidgetTester tester, Finder what) async {
    await tester.tap(what);
    await tester.pumpAndSettle();
  }

  Future<void> connectWhatsApp(WidgetTester tester) async {
    await tap(tester, find.text('open'));
    await tap(tester, find.widgetWithText(FilledButton, 'Connect').first);
    await tester.enterText(find.byType(TextField), connectNumber);
    await tap(tester, find.text('Get the code'));
    expect(find.text('WhatsApp is connected'), findsOneWidget);
  }

  group('the list', () {
    testWidgets('the best known first, the rest behind Show all', (
      tester,
    ) async {
      await pump(tester, const BridgesScreen());
      expect(find.text('Pick one. It takes about a minute.'), findsOneWidget);
      expect(find.text('Needs a code from Sennit'), findsOneWidget);
      expect(find.text('Needs a second screen'), findsOneWidget);
      expect(find.text('LinkedIn'), findsNothing);
      await tap(tester, find.text('Show all'));
      expect(find.text('LinkedIn'), findsOneWidget);
      expect(find.text('Show all'), findsNothing);
    });

    testWidgets('what is connected comes first', (tester) async {
      await pump(
        tester,
        const BridgesScreen(),
        logins: const {
          ChatNetwork.telegram: [
            BridgeLogin(
              id: '1',
              name: 'Anna',
              state: BridgeLoginState.connected,
            ),
          ],
        },
      );
      final telegram = tester.getTopLeft(find.text('Telegram')).dy;
      final next = tester.getTopLeft(find.text('Connect another one')).dy;
      expect(telegram, lessThan(next));
      expect(next, lessThan(tester.getTopLeft(find.text('WhatsApp')).dy));
    });

    test('what each needs, on a phone and on a computer', () {
      final l10n = lookupAppL10n(const Locale('en'));
      String? needs(ChatNetwork network, {bool onPhone = true}) =>
          connectNeeds(l10n, network, onPhone: onPhone, browser: true);
      expect(needs(ChatNetwork.whatsapp), 'Needs a code from Sennit');
      expect(needs(ChatNetwork.telegram), 'Needs a code from Telegram');
      expect(needs(ChatNetwork.signal), 'Needs a second screen');
      expect(needs(ChatNetwork.simplex), 'Creates a new profile');
      expect(needs(ChatNetwork.instagram), 'Needs your username and password');
      for (final network in [ChatNetwork.whatsapp, ChatNetwork.signal]) {
        expect(needs(network, onPhone: false), 'Scan a code with your phone');
      }
      expect(needs(ChatNetwork.unknown), isNull);
    });
  });

  group('after connecting', () {
    testWidgets('the first messenger: quiet its app, then the chats with the '
        'first steps', (tester) async {
      final container = await pump(tester, chats());
      expect(find.text('First steps'), findsNothing);
      await connectWhatsApp(tester);
      expect(find.text('One more thing: no double alerts'), findsOneWidget);

      await tap(tester, find.text('Set it up'));
      expect(find.text('Messages here, calls there'), findsOneWidget);
      expect(find.text('Open WhatsApp’s notifications'), findsOneWidget);
      await tap(tester, find.text('Done'));
      expect(kept().quietDone, isTrue);
      expect(find.text('Set it up'), findsNothing, reason: 'had its turn');

      await tap(tester, find.text('Go to my chats'));
      expect(find.text('the chats'), findsOneWidget);
      expect(find.byType(BridgesScreen), findsNothing);
      expect(container.read(connectedNetworksProvider), {ChatNetwork.whatsapp});
      expect(find.text('First steps'), findsOneWidget);
      expect(find.text('2 of 3 done'), findsOneWidget);
    });

    testWidgets('offered big only once', (tester) async {
      kept().noteQuietOffered();
      await pump(tester, chats());
      await connectWhatsApp(tester);
      expect(find.text('Set it up'), findsNothing);
      expect(
        find.widgetWithText(FilledButton, 'Go to my chats'),
        findsOneWidget,
      );
      await tap(tester, find.text('One more thing: no double alerts'));
      expect(find.byType(QuietAppScreen), findsOneWidget);
    });

    testWidgets('without its app here there is nothing to silence', (
      tester,
    ) async {
      await pump(tester, chats(), apps: const _NoApps());
      await connectWhatsApp(tester);
      expect(find.textContaining('double alerts'), findsNothing);
      expect(kept().quietOffered, isFalse, reason: 'the next one may have it');
    });

    testWidgets('leaving with the arrow counts as connected too', (
      tester,
    ) async {
      await pump(tester, chats());
      await connectWhatsApp(tester);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(kept().stepsOpen(now), isTrue);
    });

    testWidgets('in the first start its own pages go on', (tester) async {
      stores.settings.setBool(WeftSettings.onboardingDone, value: false);
      FirstStart(stores.settings).creating();
      expect(FirstStart(stores.settings).open, isTrue);
      await pump(tester, chats());
      await connectWhatsApp(tester);
      expect(find.text('Go to my chats'), findsNothing);
      await tap(tester, find.text('Later'));
      expect(find.byType(BridgesScreen), findsOneWidget);
    });

    testWidgets('on an iPhone the steps lead through the app', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      await pump(
        tester,
        const QuietAppScreen(app: (app: whatsappApp, package: null)),
        apps: const EveryAppHere(canOpen: false),
      );
      expect(find.text('Open WhatsApp’s notifications'), findsNothing);
      expect(
        find.widgetWithText(FilledButton, 'Open WhatsApp'),
        findsOneWidget,
      );
      expect(find.text('Leave the call settings as they are'), findsOneWidget);
      debugDefaultTargetPlatformOverride = null;
    });
  });

  group('the first steps', () {
    Future<ProviderContainer> steps(
      WidgetTester tester, {
      DateTime? at,
      String? key = 'key',
      Set<ChatNetwork> connected = const {ChatNetwork.whatsapp},
    }) async {
      final container = await pump(tester, chats(), at: at, recoveryKey: key);
      for (final network in connected) {
        container
            .read(connectedNetworksProvider.notifier)
            .mark(network, connected: true);
      }
      await tester.pumpAndSettle();
      return container;
    }

    testWidgets('only what is left leads somewhere', (tester) async {
      kept()
        ..startSteps(now)
        ..noteQuietDone();
      await steps(tester);
      expect(find.text('2 of 4 done'), findsOneWidget);
      await tap(tester, find.text('Show the steps'));
      await tap(tester, find.text('No double alerts'));
      expect(find.byType(FirstStepsScreen), findsOneWidget, reason: 'done');
      await tap(tester, find.text('Save your recovery key'));
      expect(find.text('the key'), findsOneWidget);
    });

    testWidgets('Skip puts them away for good', (tester) async {
      kept().startSteps(now);
      await steps(tester);
      await tap(tester, find.text('Show the steps'));
      await tap(tester, find.text('Skip'));
      expect(find.text('the chats'), findsOneWidget);
      expect(find.text('First steps'), findsNothing);
      expect(kept().stepsOpen(now), isFalse);
    });

    testWidgets('they go when all is done, and after two weeks', (
      tester,
    ) async {
      kept()
        ..startSteps(now)
        ..noteQuietDone();
      const both = {ChatNetwork.whatsapp, ChatNetwork.telegram};
      await steps(tester, key: null, connected: both);
      expect(find.text('First steps'), findsNothing);
      await steps(tester, key: null);
      expect(find.text('First steps'), findsOneWidget);
      await steps(tester, at: now.add(const Duration(days: 15)));
      expect(find.text('First steps'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('nobody who used Sennit before sees them', (tester) async {
      await steps(tester);
      expect(find.text('First steps'), findsNothing);
    });
  });
}

class _NoApps extends CallAppSettings {
  const _NoApps();

  @override
  Future<List<InstalledCallApp>> installed(Set<ChatNetwork> networks) async =>
      const [];
}
