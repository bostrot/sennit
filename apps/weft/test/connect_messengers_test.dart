import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/bridges/bridges_screen.dart';
import 'package:weft/features/bridges/connect_messengers.dart';
import 'package:weft_bridges/weft_bridges.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

class _Bridge extends Fake implements BridgeLoginBackend {
  @override
  Future<BridgeWhoami> whoami() async => const BridgeWhoami(
    logins: [BridgeLogin(id: '1', state: BridgeLoginState.connected)],
  );

  @override
  void dispose() {}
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
}
