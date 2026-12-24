import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/bridges/bridges_screen.dart';
import 'package:weft/features/bridges/network_connection.dart';
import 'package:weft/features/chat/network_disconnected_banner.dart';
import 'package:weft_bridges/weft_bridges.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';

/// A bridge that answers `whoami` with a fixed account list.
class _StatusBridge implements BridgeLoginBackend {
  _StatusBridge(this.logins);

  List<BridgeLogin> logins;
  int asked = 0;

  @override
  Future<BridgeWhoami> whoami() async {
    asked++;
    return BridgeWhoami(logins: logins);
  }

  @override
  Future<List<BridgeLoginFlow>> loginFlows() async => const [];

  @override
  Future<LoginStep> startLogin(String flowId, {String? reloginId}) =>
      throw UnimplementedError();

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
  Future<void> logout(String loginId) async {}

  @override
  bool get supportsCookies => false;

  @override
  bool get acceptsUnlistedFlows => true;

  @override
  bool get waitsOverRequest => false;

  @override
  void dispose() {}
}

const _signedOut = BridgeLogin(
  id: 'lost',
  state: BridgeLoginState.badCredentials,
);
const _connected = BridgeLogin(id: 'ok', state: BridgeLoginState.connected);

void main() {
  group('SignedOutNetworks.record', () {
    late ProviderContainer container;
    setUp(() => container = ProviderContainer());
    tearDown(() => container.dispose());

    SignedOutNetworks notifier() =>
        container.read(signedOutNetworksProvider.notifier);
    Map<ChatNetwork, BridgeLogin> state() =>
        container.read(signedOutNetworksProvider);

    test('a signed-out account marks its network', () {
      notifier().record(
        ChatNetwork.whatsapp,
        const BridgeWhoami(logins: [_signedOut]),
      );
      expect(state()[ChatNetwork.whatsapp]?.id, 'lost');
    });

    test('another account still connected keeps the network unmarked', () {
      notifier().record(
        ChatNetwork.whatsapp,
        const BridgeWhoami(logins: [_signedOut, _connected]),
      );
      expect(state(), isEmpty);
    });

    test('a state the bridge did not name is no reason to say signed out', () {
      notifier().record(
        ChatNetwork.signal,
        const BridgeWhoami(
          logins: [BridgeLogin(id: 'x', state: BridgeLoginState.unknown)],
        ),
      );
      expect(state(), isEmpty);
    });

    test('signing back in clears it, and history is not touched', () {
      notifier()
        ..record(ChatNetwork.telegram, const BridgeWhoami(logins: [_signedOut]))
        ..record(
          ChatNetwork.telegram,
          const BridgeWhoami(logins: [_connected]),
        );
      expect(state(), isEmpty);
    });
  });

  group('SignedOutNetworks.check', () {
    test('asks through the API, and the bot only when told to', () async {
      final viaApi = _StatusBridge([_signedOut]);
      final viaBot = _StatusBridge([_signedOut]);
      final container = ProviderContainer(
        overrides: [
          detectedBridgesProvider.overrideWithValue(const [
            DetectedBridge(
              network: ChatNetwork.signal,
              botUserId: '@signalbot:hs.example',
            ),
          ]),
          bridgeEndpointsProvider.overrideWith(
            (ref) async => {
              'whatsapp': Uri.parse('https://hs.example/whatsapp'),
            },
          ),
          bridgeBackendFactoryProvider.overrideWithValue(
            (network, {botUserId, provisioningUrl}) => switch (network) {
              ChatNetwork.whatsapp when provisioningUrl != null => viaApi,
              ChatNetwork.signal when botUserId != null => viaBot,
              _ => null,
            },
          ),
        ],
      );
      addTearDown(container.dispose);
      final connections = container.read(signedOutNetworksProvider.notifier);

      await connections.check(ChatNetwork.whatsapp);
      await connections.check(ChatNetwork.signal);
      expect(viaApi.asked, 1);
      expect(viaBot.asked, 0, reason: 'opening a chat types no commands');
      expect(container.read(signedOutNetworksProvider).keys, [
        ChatNetwork.whatsapp,
      ]);

      // A fresh answer is not asked for again on the next open.
      await connections.check(ChatNetwork.whatsapp);
      expect(viaApi.asked, 1);

      await connections.check(ChatNetwork.signal, askBot: true, force: true);
      expect(viaBot.asked, 1);
      expect(
        container.read(signedOutNetworksProvider).keys,
        containsAll([ChatNetwork.whatsapp, ChatNetwork.signal]),
      );

      viaApi.logins = [_connected];
      await connections.check(ChatNetwork.whatsapp, force: true);
      expect(container.read(signedOutNetworksProvider).keys, [
        ChatNetwork.signal,
      ]);
    });
  });

  group('NetworkDisconnectedBanner', () {
    Future<void> pump(
      WidgetTester tester, {
      String? network,
      VoidCallback? onReconnect,
    }) => tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: weftLocalizationsDelegates,
        theme: WeftTheme.build(),
        home: Scaffold(
          body: NetworkDisconnectedBanner(
            network: network,
            onReconnect: onReconnect ?? () {},
          ),
        ),
      ),
    );

    testWidgets('says which network is out and offers Reconnect', (
      tester,
    ) async {
      var tapped = 0;
      await pump(tester, network: 'WhatsApp', onReconnect: () => tapped++);
      expect(find.text('WhatsApp is disconnected'), findsOneWidget);
      await tester.tap(find.text('Reconnect'));
      expect(tapped, 1);
      expect(find.bySemanticsLabel('Reconnect WhatsApp'), findsOneWidget);
    });

    testWidgets('draws nothing while connected', (tester) async {
      await pump(tester);
      expect(find.text('Reconnect'), findsNothing);
    });
  });

  testWidgets('the Bridges screen shares what it finds with the chats', (
    tester,
  ) async {
    final stores = WeftStores.inMemory();
    addTearDown(stores.dispose);
    final container = ProviderContainer(
      overrides: [
        storesProvider.overrideWithValue(stores),
        detectedBridgesProvider.overrideWithValue(const [
          DetectedBridge(
            network: ChatNetwork.whatsapp,
            botUserId: '@whatsappbot:hs.example',
          ),
        ]),
        bridgeEndpointsProvider.overrideWith((ref) async => const {}),
        bridgeBotProbeProvider.overrideWithValue((_) async => const []),
        bridgeBackendFactoryProvider.overrideWithValue(
          (network, {botUserId, provisioningUrl}) =>
              _StatusBridge([_signedOut]),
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
    expect(container.read(signedOutNetworksProvider).keys, [
      ChatNetwork.whatsapp,
    ]);
  });
}
