import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/app/localisation.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/session_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/bridges/bridges_screen.dart';
import 'package:weft/features/bridges/connect_messengers.dart';
import 'package:weft_bridges/weft_bridges.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';

class _Bridge extends Fake implements BridgeLoginBackend {
  @override
  Future<BridgeWhoami> whoami() async => const BridgeWhoami(
    logins: [BridgeLogin(id: '1', state: BridgeLoginState.connected)],
  );

  @override
  void dispose() {}
}

class _Session extends Fake implements WeftMatrixSession {
  _Session(this.client);

  @override
  final sdk.Client client;

  @override
  bool get isInitialized => true;
}

class _Client extends Fake implements sdk.Client {
  _Client(this.wellKnown);

  final sdk.DiscoveryInformation Function() wellKnown;

  @override
  Uri? get homeserver => Uri.parse('https://hs.example');

  @override
  Future<sdk.DiscoveryInformation> getWellknown({
    Duration cacheLifetime = Duration.zero,
    bool throwOnUpdateFailure = false,
  }) async => wellKnown();
}

/// The short list of messengers after creating an account.
void main() {
  testWidgets('empty at first, it can be asked again, and tells the chat list '
      'what is connected', (tester) async {
    final stores = WeftStores.inMemory();
    addTearDown(stores.dispose);
    var published = const <String, Uri>{};
    final container = ProviderContainer(
      overrides: [
        storesProvider.overrideWithValue(stores),
        detectedBridgesProvider.overrideWithValue(const []),
        bridgeBotProbeProvider.overrideWithValue((_) async => const []),
        bridgeWellKnownProvider.overrideWithValue((_) async => published),
        bridgeBackendFactoryProvider.overrideWithValue(
          (network, {botUserId, provisioningUrl}) => _Bridge(),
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
          home: Scaffold(body: ConnectMessengers(onConnected: () {})),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('doesn’t offer any other'), findsOneWidget);

    published = {'whatsapp': Uri.parse('https://hs.example/wa')};
    await tester.tap(find.text('Refresh'));
    await tester.pumpAndSettle();
    expect(find.text('WhatsApp'), findsOneWidget);
    expect(container.read(connectedNetworksProvider), {ChatNetwork.whatsapp});
  });

  for (final (name, page) in [
    ('short list', Scaffold(body: ConnectMessengers(onConnected: () {}))),
    ('Messengers page', const BridgesScreen()),
  ]) {
    testWidgets('the $name says it is looking, and "none" only after a search '
        'that worked', (tester) async {
      final stores = WeftStores.inMemory();
      addTearDown(stores.dispose);
      var bots = Completer<List<DetectedBridge>>();
      var published = Future.value(const <String, Uri>{});
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storesProvider.overrideWithValue(stores),
            detectedBridgesProvider.overrideWithValue(const []),
            bridgeBotProbeProvider.overrideWithValue((_) => bots.future),
            bridgeWellKnownProvider.overrideWithValue((_) => published),
            bridgeBackendFactoryProvider.overrideWithValue(
              (network, {botUserId, provisioningUrl}) => _Bridge(),
            ),
          ],
          child: MaterialApp(
            localizationsDelegates: weftLocalizationsDelegates,
            theme: WeftTheme.build(),
            home: page,
          ),
        ),
      );
      final looking = find.text('Looking for messengers…');
      final none = find.textContaining('doesn’t offer any other');
      final failed = find.textContaining('Couldn’t look for messengers');

      await tester.pump(const Duration(seconds: 8));
      expect(looking, findsOneWidget);
      expect(none, findsNothing);

      // The bots could not be asked.
      bots.completeError(const BridgeSearchFailed());
      await tester.pumpAndSettle();
      expect(failed, findsOneWidget);
      expect(none, findsNothing);
      expect(looking, findsNothing);

      Future<void> again() async {
        await tester.tap(
          find.text('Refresh').evaluate().isEmpty
              ? find.byTooltip('Refresh')
              : find.text('Refresh'),
        );
        await tester.pump();
      }

      // They answer now, but the server's own list does not.
      bots = Completer()..complete(const []);
      published = Future.error(const BridgeSearchFailed())..ignore();
      await again();
      await tester.pumpAndSettle();
      expect(failed, findsOneWidget);
      expect(none, findsNothing);

      // Both answer, with nothing.
      bots = Completer();
      published = Future.value(const {});
      await again();
      expect(looking, findsOneWidget);
      expect(failed, findsNothing);
      bots.complete(const []);
      await tester.pumpAndSettle();
      expect(none, findsOneWidget);
      expect(looking, findsNothing);
    });
  }

  test('a server without a well-known offers none; one out of reach is an '
      'error', () async {
    Future<Map<String, Uri>> ask(sdk.DiscoveryInformation Function() answer) {
      final container = ProviderContainer(
        overrides: [
          matrixSessionProvider.overrideWithValue(_Session(_Client(answer))),
        ],
      );
      addTearDown(container.dispose);
      return container.read(freshBridgeEndpointsProvider.future);
    }

    expect(await ask(() => throw const FormatException('<html>')), isEmpty);
    expect(await ask(() => sdk.DiscoveryInformation.fromJson({})), isEmpty);
    await expectLater(
      ask(() => throw http.ClientException('offline')),
      throwsA(isA<BridgeSearchFailed>()),
    );
  });
}
