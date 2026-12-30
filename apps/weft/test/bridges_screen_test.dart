import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/billing_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/bridges/bridge_login_flow.dart';
import 'package:weft/features/bridges/bridges_screen.dart';
import 'package:weft_bridges/weft_bridges.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft/app/localisation.dart';

/// A bridge that answers `whoami` with a fixed account list.
class _StatusBridge implements BridgeLoginBackend {
  _StatusBridge({this.logins = const [], this.error});

  final List<BridgeLogin> logins;
  final BridgeException? error;
  final List<String> loggedOut = [];
  String? reloginId;

  @override
  Future<BridgeWhoami> whoami() async {
    if (error != null) throw error!;
    return BridgeWhoami(logins: logins);
  }

  @override
  Future<List<BridgeLoginFlow>> loginFlows() async => const [
    BridgeLoginFlow(id: 'qr', name: 'QR'),
  ];

  @override
  Future<LoginStep> startLogin(String flowId, {String? reloginId}) async {
    this.reloginId = reloginId;
    return const LoginStep(
      stepId: 'qr',
      type: LoginStepType.displayAndWait,
      loginId: 'lg',
      displayType: 'qr',
      displayData: 'pair-me',
    );
  }

  @override
  Future<LoginStep> waitForStep({
    required String loginId,
    required String stepId,
    String? txnId,
  }) => Completer<LoginStep>().future;

  @override
  Future<LoginStep> submitStep({
    required String loginId,
    required String stepId,
    required String stepType,
    String? txnId,
    Map<String, Object?>? body,
  }) => throw UnimplementedError();

  @override
  Future<void> cancelLogin(String loginId) async {}

  @override
  Future<void> logout(String loginId) async => loggedOut.add(loginId);

  @override
  bool get supportsCookies => false;

  @override
  bool get acceptsUnlistedFlows => true;

  @override
  bool get waitsOverRequest => false;

  @override
  void dispose() {}
}

Future<void> _pump(
  WidgetTester tester, {
  List<DetectedBridge> detected = const [],
  Map<ChatNetwork, _StatusBridge> bridges = const {},
}) async {
  final stores = WeftStores.inMemory();
  addTearDown(stores.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        storesProvider.overrideWithValue(stores),
        detectedBridgesProvider.overrideWithValue(detected),
        bridgeEndpointsProvider.overrideWith((ref) async => const {}),
        bridgeBackendFactoryProvider.overrideWithValue(
          (network, {botUserId, provisioningUrl}) => bridges[network],
        ),
      ],
      child: MaterialApp(
        localizationsDelegates: weftLocalizationsDelegates,
        theme: WeftTheme.build(),
        home: const BridgesScreen(),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('an empty answer is not kept: Refresh asks again', (
    tester,
  ) async {
    final stores = WeftStores.inMemory();
    addTearDown(stores.dispose);
    // The first requests fail, as they did right after creating an account.
    var published = const <String, Uri>{};
    final asked = <Duration>[];
    final container = ProviderContainer(
      overrides: [
        storesProvider.overrideWithValue(stores),
        detectedBridgesProvider.overrideWithValue(const []),
        invitedNetworksProvider.overrideWith((ref) async => const {}),
        bridgeBotProbeProvider.overrideWithValue((_) async => const []),
        bridgeWellKnownProvider.overrideWithValue((maxAge) async {
          asked.add(maxAge);
          return published;
        }),
        bridgeBackendFactoryProvider.overrideWithValue(
          (network, {botUserId, provisioningUrl}) => _StatusBridge(),
        ),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: weftLocalizationsDelegates,
          theme: WeftTheme.build(),
          home: const BridgesScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('doesn’t offer any other'), findsOneWidget);

    published = {'whatsapp': Uri.parse('https://hs.example/wa')};
    await tester.tap(find.byTooltip('Refresh'));
    await tester.pumpAndSettle();
    expect(find.text('WhatsApp'), findsOneWidget);
    expect(asked.last, Duration.zero, reason: 'past the kept copy');

    // And the rest of the app hears of it without a restart.
    expect(await container.read(bridgeEndpointsProvider.future), published);

    // A Refresh that fails takes nothing away again.
    published = const {};
    await tester.tap(find.byTooltip('Refresh'));
    await tester.pumpAndSettle();
    expect(find.text('WhatsApp'), findsOneWidget);
  });

  test('only an answer with messengers in it is kept', () async {
    var published = const <String, Uri>{};
    var asked = 0;
    final container = ProviderContainer(
      overrides: [
        bridgeWellKnownProvider.overrideWithValue((_) async {
          asked++;
          return published;
        }),
      ],
    );
    addTearDown(container.dispose);
    expect(await container.read(bridgeEndpointsProvider.future), isEmpty);
    await Future<void>.delayed(Duration.zero);
    published = {'whatsapp': Uri.parse('https://hs.example/wa')};
    expect(await container.read(bridgeEndpointsProvider.future), published);
    await Future<void>.delayed(Duration.zero);
    await container.read(bridgeEndpointsProvider.future);
    expect(asked, 2);
  });

  testWidgets('a phone away for long is no outage', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    await _pump(
      tester,
      detected: const [
        DetectedBridge(
          network: ChatNetwork.whatsapp,
          botUserId: '@whatsappbot:hs.example',
        ),
      ],
      bridges: {
        ChatNetwork.whatsapp: _StatusBridge(
          logins: const [
            BridgeLogin(
              id: '1',
              state: BridgeLoginState.transientDisconnect,
              name: '+49 30 000001',
              phoneAway: true,
            ),
          ],
        ),
      },
    );
    expect(
      find.text(
        '+49 30 000001: connected, but open WhatsApp on your phone soon',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('retrying on its own'), findsNothing);
    expect(
      tester.getTopLeft(find.text('Open WhatsApp')).dy,
      greaterThan(
        tester.getBottomLeft(find.textContaining('on your phone')).dy,
      ),
      reason: 'beside it, the button leaves the sentence no room',
    );
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('a bridge the cached well-known misses is looked up afresh', (
    tester,
  ) async {
    final stores = WeftStores.inMemory();
    addTearDown(stores.dispose);
    final asked = <ChatNetwork, Uri?>{};
    final linkedin = Uri.parse('https://hs.example/_sennit/bridges/linkedin');
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storesProvider.overrideWithValue(stores),
          detectedBridgesProvider.overrideWithValue(const []),
          // Cached before the server added LinkedIn.
          bridgeEndpointsProvider.overrideWith(
            (ref) async => {
              'whatsapp': Uri.parse('https://hs.example/_sennit/bridges/wa'),
            },
          ),
          freshBridgeEndpointsProvider.overrideWith(
            (ref) async => {
              'whatsapp': Uri.parse('https://hs.example/_sennit/bridges/wa'),
              'linkedin': linkedin,
            },
          ),
          bridgeBotProbeProvider.overrideWithValue(
            (_) async => const [
              DetectedBridge(
                network: ChatNetwork.linkedin,
                botUserId: '@linkedinbot:hs.example',
              ),
            ],
          ),
          bridgeBackendFactoryProvider.overrideWithValue((
            network, {
            botUserId,
            provisioningUrl,
          }) {
            asked[network] = provisioningUrl;
            return _StatusBridge();
          }),
        ],
        child: MaterialApp(
          localizationsDelegates: weftLocalizationsDelegates,
          theme: WeftTheme.build(),
          home: const BridgesScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Its published API, not its bot's chat, which has no browser sign-in.
    expect(asked[ChatNetwork.linkedin], linkedin);
  });

  group('an invite-only bridge', () {
    Future<Set<ChatNetwork>> offered(
      WidgetTester tester, {
      Set<ChatNetwork> invited = const {},
      List<DetectedBridge> detected = const [],
    }) async {
      final stores = WeftStores.inMemory();
      addTearDown(stores.dispose);
      final asked = <ChatNetwork>{};
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storesProvider.overrideWithValue(stores),
            detectedBridgesProvider.overrideWithValue(detected),
            invitedNetworksProvider.overrideWith((ref) async => invited),
            bridgeEndpointsProvider.overrideWith(
              (ref) async => {
                'whatsapp': Uri.parse('https://hs.example/_sennit/bridges/wa'),
                'kleinanzeigen': Uri.parse(
                  'https://hs.example/_sennit/bridges/kleinanzeigen',
                ),
              },
            ),
            bridgeBotProbeProvider.overrideWithValue(
              (_) async => const [
                DetectedBridge(
                  network: ChatNetwork.kleinanzeigen,
                  botUserId: '@kleinanzeigenbot:hs.example',
                ),
              ],
            ),
            bridgeBackendFactoryProvider.overrideWithValue((
              network, {
              botUserId,
              provisioningUrl,
            }) {
              asked.add(network);
              return _StatusBridge();
            }),
          ],
          child: MaterialApp(
            localizationsDelegates: weftLocalizationsDelegates,
            theme: WeftTheme.build(),
            home: const BridgesScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return asked;
    }

    testWidgets('is not offered to an account without an invitation', (
      tester,
    ) async {
      expect(await offered(tester), {ChatNetwork.whatsapp});
      expect(find.text('Kleinanzeigen'), findsNothing);
    });

    testWidgets('is offered to an invited account', (tester) async {
      expect(await offered(tester, invited: {ChatNetwork.kleinanzeigen}), {
        ChatNetwork.whatsapp,
        ChatNetwork.kleinanzeigen,
      });
    });

    testWidgets('stays for an account that already uses it', (tester) async {
      final asked = await offered(
        tester,
        detected: const [
          DetectedBridge(network: ChatNetwork.kleinanzeigen, roomCount: 3),
        ],
      );
      expect(asked, contains(ChatNetwork.kleinanzeigen));
    });
  });

  // Regression hunt for the on-device crash: popping the bridges screen threw
  // `'dependents.isEmpty': is not true` from InheritedElement.debugDeactivated.
  testWidgets('opening and closing the screen does not throw', (tester) async {
    final stores = WeftStores.inMemory();
    addTearDown(stores.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [storesProvider.overrideWithValue(stores)],
        child: MaterialApp(
          localizationsDelegates: weftLocalizationsDelegates,
          theme: WeftTheme.build(),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const BridgesScreen(),
                    ),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Messengers'), findsOneWidget);

    // Pop exactly the way the user did.
    await tester.pageBack();
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('open'), findsOneWidget);
  });

  testWidgets('a messenger nobody connected yet offers Connect', (
    tester,
  ) async {
    await _pump(
      tester,
      detected: const [
        DetectedBridge(
          network: ChatNetwork.discord,
          botUserId: '@discordbot:example.org',
        ),
      ],
      bridges: {ChatNetwork.discord: _StatusBridge()},
    );

    expect(find.text('Discord'), findsOneWidget);
    expect(find.text('Needs a second screen'), findsOneWidget);
    expect(find.textContaining('0 '), findsNothing);
    expect(
      find.textContaining('@discordbot'),
      findsNothing,
      reason: 'the bot is plumbing, not something to read',
    );
    expect(find.widgetWithText(FilledButton, 'Connect'), findsOneWidget);

    await tester.tap(find.text('Connect'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(BridgeLoginFlowScreen), findsOneWidget);
    expect(find.text('Scan this code with Discord'), findsOneWidget);
  });

  testWidgets('a connected messenger names the account, without a button', (
    tester,
  ) async {
    await _pump(
      tester,
      detected: const [
        DetectedBridge(
          network: ChatNetwork.whatsapp,
          botUserId: '@whatsappbot:example.org',
          roomCount: 12,
        ),
      ],
      bridges: {
        ChatNetwork.whatsapp: _StatusBridge(
          logins: const [
            BridgeLogin(
              id: '4915112345678',
              name: '+49 151 12345678',
              state: BridgeLoginState.connected,
            ),
          ],
        ),
      },
    );

    expect(find.text('Connected as +49 151 12345678'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Connect'), findsNothing);
    expect(find.widgetWithText(FilledButton, 'Reconnect'), findsNothing);
  });

  testWidgets('SimpleX is marked experimental and shows its address', (
    tester,
  ) async {
    const address = 'https://smp.example.org/a#abc?p=5223&c=xyz';
    await _pump(
      tester,
      detected: const [
        DetectedBridge(
          network: ChatNetwork.simplex,
          botUserId: '@simplexbot:example.org',
        ),
      ],
      bridges: {
        ChatNetwork.simplex: _StatusBridge(
          logins: const [
            BridgeLogin(
              id: 'sx0a1b2c3d4e',
              state: BridgeLoginState.connected,
              remoteProfileName: 'Ada',
              remoteUsername: address,
            ),
          ],
        ),
      },
    );

    expect(find.text('Experimental'), findsOneWidget);
    expect(find.text('Connected as Ada'), findsOneWidget);
    await tester.tap(find.text('Your address'));
    await tester.pumpAndSettle();

    expect(find.text('Your SimpleX address'), findsOneWidget);
    expect(find.text(address), findsOneWidget);
    expect(find.widgetWithText(OutlinedButton, 'Copy'), findsOneWidget);
  });

  testWidgets('no experimental tag or address for other messengers', (
    tester,
  ) async {
    await _pump(
      tester,
      detected: const [
        DetectedBridge(
          network: ChatNetwork.telegram,
          botUserId: '@telegrambot:example.org',
        ),
      ],
      bridges: {
        ChatNetwork.telegram: _StatusBridge(
          logins: const [
            BridgeLogin(
              id: '1',
              state: BridgeLoginState.connected,
              remoteProfileName: 'Ada',
              remoteUsername: 'ada',
            ),
          ],
        ),
      },
    );

    expect(find.text('Experimental'), findsNothing);
    expect(find.text('Your address'), findsNothing);
  });

  testWidgets('disconnecting asks first, then signs the account out', (
    tester,
  ) async {
    final whatsapp = _StatusBridge(
      logins: const [
        BridgeLogin(
          id: '4915112345678',
          name: '+49 151 12345678',
          state: BridgeLoginState.connected,
        ),
      ],
    );
    await _pump(
      tester,
      detected: const [
        DetectedBridge(
          network: ChatNetwork.whatsapp,
          botUserId: '@whatsappbot:example.org',
        ),
      ],
      bridges: {ChatNetwork.whatsapp: whatsapp},
    );

    await tester.tap(find.byTooltip('More for WhatsApp'));
    await tester.pumpAndSettle();
    expect(find.text('Add another account'), findsOneWidget);
    expect(find.text('Open the WhatsApp bridge chat'), findsOneWidget);
    await tester.tap(find.text('Disconnect'));
    await tester.pumpAndSettle();

    expect(
      find.text('Disconnect WhatsApp (+49 151 12345678)?'),
      findsOneWidget,
    );
    expect(whatsapp.loggedOut, isEmpty, reason: 'nothing happens unasked');
    await tester.tap(find.widgetWithText(FilledButton, 'Disconnect'));
    await tester.pumpAndSettle();
    expect(whatsapp.loggedOut, ['4915112345678']);
  });

  testWidgets('a signed-out account offers to reconnect that account', (
    tester,
  ) async {
    final signal = _StatusBridge(
      logins: const [
        BridgeLogin(
          id: 'signal-uuid',
          name: '+49 170 1234567',
          state: BridgeLoginState.badCredentials,
        ),
      ],
    );
    await _pump(
      tester,
      detected: const [
        DetectedBridge(
          network: ChatNetwork.signal,
          botUserId: '@signalbot:example.org',
        ),
      ],
      bridges: {ChatNetwork.signal: signal},
    );

    expect(
      find.text(
        '+49 170 1234567 was signed out — reconnect to keep getting messages',
      ),
      findsOneWidget,
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Reconnect'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Your chats and settings stay.'), findsOneWidget);
    expect(signal.reloginId, 'signal-uuid');
  });

  testWidgets('a bridge that does not answer says so and can be asked again', (
    tester,
  ) async {
    await _pump(
      tester,
      detected: const [
        DetectedBridge(
          network: ChatNetwork.telegram,
          botUserId: '@telegrambot:example.org',
        ),
      ],
      bridges: {
        ChatNetwork.telegram: _StatusBridge(
          error: const BridgeException(
            'The bridge bot did not answer.',
            failure: BridgeFailure.timeout,
          ),
        ),
      },
    );

    expect(find.text('Not responding right now'), findsOneWidget);
    expect(find.widgetWithText(OutlinedButton, 'Try again'), findsOneWidget);
  });

  testWidgets('a server with no messengers to offer says so', (tester) async {
    await _pump(tester);
    expect(
      find.text(
        'Your server doesn’t offer any other messengers to connect yet.',
      ),
      findsOneWidget,
    );
  });
}
