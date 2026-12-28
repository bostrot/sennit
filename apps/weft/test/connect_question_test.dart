import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/app/usage_stats_providers.dart';
import 'package:weft/features/bridges/bridge_login_flow.dart';
import 'package:weft/features/bridges/bridges_screen.dart';
import 'package:weft/features/bridges/connect_flow.dart';
import 'package:weft/features/bridges/connect_messengers.dart';
import 'package:weft/features/bridges/connect_question.dart';
import 'package:weft/features/bridges/sign_in_way_screen.dart';
import 'package:weft/services/analytics/usage_stats.dart';
import 'package:weft_bridges/weft_bridges.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_store/weft_store.dart' show WeftSettings;

import 'support/connect_fixtures.dart';

/// "What stopped you?", after leaving the sign-in of a messenger.
///
/// What has to hold: only somebody who shares statistics is asked, once per
/// messenger and once in 30 days, never after it worked nor while they are
/// in another app; and what goes out is the two fixed values and nothing
/// else.
void main() {
  final en = lookupAppL10n(const Locale('en'));

  late WeftStores stores;
  late DateTime now;
  late List<({String name, String page, Map<String, String> props})> sent;
  late Map<ChatNetwork, ScriptedBridge> bridges;

  setUp(() {
    stores = WeftStores.inMemory();
    stores.settings.setBool(WeftSettings.usageStats, value: true);
    now = DateTime(2026, 3, 4, 12);
    sent = [];
    bridges = {};
  });
  tearDown(() => stores.dispose());

  Object? kept() =>
      stores.settings.getJson(WeftSettings.attentionConnectQuestion);

  Future<void> pump(
    WidgetTester tester, {
    Widget? home,
    List<DetectedBridge>? offered,
    Size size = const Size(500, 1400),
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    fakeClipboard();
    await tester.pumpWidget(
      ProviderScope(
        key: UniqueKey(),
        overrides: [
          storesProvider.overrideWithValue(stores),
          clockProvider.overrideWithValue(() => now),
          usageSenderProvider.overrideWithValue(({
            required name,
            required page,
            required props,
          }) async {
            sent.add((name: name, page: page, props: props));
          }),
          chatsProvider.overrideWith((ref) => Stream.value(const <Chat>[])),
          availableNetworksProvider.overrideWithValue(const []),
          detectedBridgesProvider.overrideWithValue(offered ?? offeredBridges),
          bridgeEndpointsProvider.overrideWith((ref) async => const {}),
          bridgeBotProbeProvider.overrideWithValue((_) async => const []),
          bridgeBackendFactoryProvider.overrideWithValue(
            (network, {botUserId, provisioningUrl}) =>
                bridges[network] ??
                ScriptedBridge(
                  flows: const [BridgeLoginFlow(id: 'qr', name: 'QR')],
                  steps: [showQr],
                ),
          ),
        ],
        child: MaterialApp(
          localizationsDelegates: weftLocalizationsDelegates,
          supportedLocales: weftSupportedLocales,
          theme: WeftTheme.build(),
          home:
              home ??
              Scaffold(
                body: SingleChildScrollView(
                  child: ConnectMessengers(onConnected: () {}),
                ),
              ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// The code on screen refreshes by itself, so nothing ever settles there.
  Future<void> wait(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> open(WidgetTester tester, [String name = 'WhatsApp']) async {
    await tester.tap(
      find.byWidgetPredicate(
        (w) =>
            w is Semantics &&
            w.properties.label == en.firstMessengersConnectTo(name),
      ),
    );
    await wait(tester);
    expect(find.byType(BridgeLoginFlowScreen), findsOneWidget);
  }

  Future<void> leave(WidgetTester tester, [String name = 'WhatsApp']) async {
    await open(tester, name);
    await tester.binding.handlePopRoute();
    await wait(tester);
    expect(find.byType(BridgeLoginFlowScreen), findsNothing);
  }

  final question = find.text(en.connectStoppedTitle);

  group('statistics', () {
    testWidgets('off: no question, nothing kept, nothing sent', (tester) async {
      stores.settings.setBool(WeftSettings.usageStats, value: false);
      await pump(tester);
      await leave(tester);
      expect(question, findsNothing);
      expect(kept(), isNull);
      expect(sent, isEmpty);
    });

    testWidgets('on: asked in the page, over nothing', (tester) async {
      await pump(tester);
      await leave(tester);
      expect(question, findsOneWidget);
      expect(find.byType(Dialog), findsNothing);
      expect(find.byType(BottomSheet), findsNothing);
      // The list goes on working around it.
      await leave(tester, 'Signal');
      expect(question, findsNothing);
    });

    testWidgets('switched off while it is asked, it goes', (tester) async {
      await pump(tester);
      await leave(tester);
      stores.settings.setBool(WeftSettings.usageStats, value: false);
      ProviderScope.containerOf(
        tester.element(find.byType(ConnectMessengers)),
      ).read(settingsRevisionProvider.notifier).bump();
      await tester.pumpAndSettle();
      expect(question, findsNothing);
      expect(sent, isEmpty);
    });
  });

  group('answers', () {
    final labels = {
      ConnectObstacle.missing: en.connectStoppedMissing,
      ConnectObstacle.code: en.connectStoppedCode,
      ConnectObstacle.error: en.connectStoppedError,
      ConnectObstacle.trust: en.connectStoppedTrust,
    };
    final help = {
      ConnectObstacle.missing: en.connectShowWay,
      ConnectObstacle.code: en.connectShowWay,
      ConnectObstacle.error: en.settingsTryAgain,
      ConnectObstacle.trust: en.bridgePrivacyLearnMore,
    };
    for (final answer in ConnectObstacle.values) {
      testWidgets('${answer.name} sends two fixed values and nothing else', (
        tester,
      ) async {
        await pump(tester);
        await leave(tester);
        await tester.tap(find.text(labels[answer]!));
        await tester.pumpAndSettle();

        expect(sent, hasLength(1));
        expect(sent.single.name, 'Connect stopped');
        expect(sent.single.page, '/');
        expect(sent.single.props, {
          'network': 'whatsapp',
          'reason': answer.name,
        });
        expect(question, findsNothing);
        expect(find.text(en.connectStoppedThanks), findsOneWidget);
        expect(find.text(labels[answer]!), findsOneWidget);
        expect(find.text(help[answer]!), findsOneWidget);

        await tester.tap(find.byTooltip(en.commonClose));
        await tester.pumpAndSettle();
        expect(find.byType(ConnectQuestion), findsNothing);
        expect(sent, hasLength(1));
      });
    }

    testWidgets('the help opens', (tester) async {
      await pump(tester);
      await leave(tester);
      await tester.tap(find.text(en.connectStoppedMissing));
      await tester.pumpAndSettle();
      await tester.tap(find.text(en.connectShowWay));
      await tester.pumpAndSettle();
      expect(find.byType(SignInWayScreen), findsOneWidget);
    });

    testWidgets('"Try again" opens the sign-in and does not ask twice', (
      tester,
    ) async {
      await pump(tester);
      await leave(tester);
      await tester.tap(find.text(en.connectStoppedError));
      await tester.pumpAndSettle();
      await tester.tap(find.text(en.settingsTryAgain));
      await wait(tester);
      expect(find.byType(BridgeLoginFlowScreen), findsOneWidget);
      await tester.binding.handlePopRoute();
      await wait(tester);
      expect(find.byType(ConnectQuestion), findsNothing);
    });

    testWidgets('no help is made up where there is none', (tester) async {
      await pump(tester);
      await leave(tester, 'Instagram');
      await tester.tap(find.text(en.connectStoppedMissing));
      await tester.pumpAndSettle();
      expect(find.text(en.connectStoppedThanks), findsOneWidget);
      expect(find.text(en.connectShowWay), findsNothing);
    });

    testWidgets('"Skip" sends nothing and is an answer', (tester) async {
      await pump(tester);
      await leave(tester);
      await tester.tap(find.text(en.commonSkip));
      await tester.pumpAndSettle();
      expect(question, findsNothing);
      expect(sent, isEmpty);
      now = now.add(const Duration(days: 60));
      await leave(tester);
      expect(question, findsNothing);
    });
  });

  group('limits', () {
    testWidgets('once in 30 days, and once per messenger', (tester) async {
      await pump(tester);
      await leave(tester);
      expect(question, findsOneWidget);

      now = now.add(const Duration(days: 29));
      await pump(tester);
      await leave(tester, 'Signal');
      expect(question, findsNothing);

      now = now.add(const Duration(days: 1));
      await leave(tester, 'WhatsApp');
      expect(question, findsNothing);
      await leave(tester, 'Signal');
      expect(question, findsOneWidget);
    });

    testWidgets('a clock that was ahead does not shut it for good', (
      tester,
    ) async {
      now = DateTime(2030);
      await pump(tester);
      await leave(tester);
      now = DateTime(2026, 3, 4);
      await leave(tester, 'Signal');
      expect(question, findsNothing);
      now = now.add(const Duration(days: 30));
      await leave(tester, 'Signal');
      expect(question, findsOneWidget);
    });

    testWidgets('the tips wait after it', (tester) async {
      await pump(tester);
      await leave(tester);
      expect(
        stores.settings.getInt(WeftSettings.attentionLastMs),
        now.millisecondsSinceEpoch,
      );
    });
  });

  group('not asked', () {
    void nothing() {
      expect(find.byType(ConnectQuestion), findsNothing);
      expect(kept(), isNull);
      expect(sent.where((e) => e.name == 'Connect stopped'), isEmpty);
    }

    testWidgets('after it worked', (tester) async {
      bridges[ChatNetwork.whatsapp] = ScriptedBridge(
        flows: const [BridgeLoginFlow(id: 'qr', name: 'QR')],
        steps: [connectDone],
      );
      await pump(tester);
      await open(tester);
      await tester.binding.handlePopRoute();
      await wait(tester);
      expect(find.byType(BridgeLoginFlowScreen), findsNothing);
      nothing();
    });

    testWidgets('when it turns out to have worked', (tester) async {
      final bridge = _LateBridge();
      bridges[ChatNetwork.whatsapp] = bridge;
      await pump(tester);
      await open(tester);
      bridge.worked = true;
      await tester.binding.handlePopRoute();
      await wait(tester);
      expect(find.text(en.firstMessengersConnected), findsOneWidget);
      nothing();
    });

    testWidgets('while the person is in another app and back', (tester) async {
      await pump(tester);
      await open(tester);
      for (final state in const [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
        await wait(tester);
        nothing();
      }
      expect(find.byType(BridgeLoginFlowScreen), findsOneWidget);
    });

    testWidgets('when something else closes the pages', (tester) async {
      await pump(tester);
      await open(tester);
      // As a tapped notification does.
      Navigator.of(
        tester.element(find.byType(BridgeLoginFlowScreen)),
      ).popUntil((route) => route.isFirst);
      await wait(tester);
      nothing();
    });

    testWidgets('when connecting goes on in the chat with the bridge', (
      tester,
    ) async {
      ConnectOutcome? outcome;
      await pump(
        tester,
        home: Consumer(
          builder: (context, ref, _) => TextButton(
            onPressed: () async => outcome = await connectMessenger(
              context,
              ref,
              backend: ScriptedBridge(),
              network: ChatNetwork.signal,
              onUseAdminRoom: (flow) => flow.pop(false),
            ),
            child: const Text('connect'),
          ),
        ),
      );
      await tester.tap(find.text('connect'));
      await wait(tester);
      await tester.tap(find.text(en.bridgesAdvancedOpenChat('Signal')));
      await wait(tester);
      expect(outcome, ConnectOutcome.elsewhere);
    });

    testWidgets('about a bridge Sennit has no name for', (tester) async {
      await pump(
        tester,
        home: const BridgesScreen(),
        offered: const [
          DetectedBridge(
            network: ChatNetwork.unknown,
            botUserId: '@invented:example.org',
            bridge: BridgeIdentity(id: 'invented', name: 'Invented'),
          ),
        ],
      );
      await leave(tester, 'Invented');
      nothing();
    });
  });

  testWidgets('asked on the page with all messengers too', (tester) async {
    await pump(tester, home: const BridgesScreen());
    await leave(tester, 'Telegram');
    expect(question, findsOneWidget);
    await tester.tap(find.text(en.connectStoppedCode));
    await tester.pumpAndSettle();
    expect(sent.single.props, {'network': 'telegram', 'reason': 'code'});
  });

  testWidgets('under the last row it is scrolled into view', (tester) async {
    await pump(tester, size: const Size(360, 520));
    await tester.ensureVisible(find.text('Messenger'));
    await tester.pumpAndSettle();
    await leave(tester, 'Messenger');
    expect(question.hitTestable(), findsOneWidget);
    expect(find.text(en.commonSkip).hitTestable(), findsOneWidget);
  });

  testWidgets('a screen reader hears the question and can answer', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await pump(tester);
    await leave(tester);
    expect(
      tester.getSemantics(question),
      isSemantics(
        label: en.connectStoppedTitle,
        isHeader: true,
        isLiveRegion: true,
      ),
    );
    for (final label in [
      en.connectStoppedMissing,
      en.connectStoppedCode,
      en.connectStoppedError,
      en.connectStoppedTrust,
      en.commonSkip,
    ]) {
      expect(
        tester.getSemantics(find.text(label)),
        isSemantics(label: label, isButton: true, hasTapAction: true),
      );
    }
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    await expectLater(tester, meetsGuideline(textContrastGuideline));
    semantics.dispose();
  });
}

/// Connected by the time somebody asks, though its sign-in never said so.
class _LateBridge extends ScriptedBridge {
  _LateBridge()
    : super(
        flows: const [BridgeLoginFlow(id: 'qr', name: 'QR')],
        steps: [showQr],
      );

  bool worked = false;

  @override
  Future<BridgeWhoami> whoami() async => BridgeWhoami(
    logins: [
      if (worked) const BridgeLogin(id: '1', state: BridgeLoginState.connected),
    ],
  );
}
