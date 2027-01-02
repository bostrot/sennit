import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/billing_providers.dart';
import 'package:weft/app/bridge_state_providers.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/bridges/bridges_screen.dart';
import 'package:weft/features/bridges/connect_messengers.dart';
import 'package:weft/services/bridges/last_known_states.dart';
import 'package:weft_bridges/weft_bridges.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';

/// A bridge that answers when the test says so.
class _Bridge extends Fake implements BridgeLoginBackend {
  Completer<BridgeWhoami> answer = Completer();

  void connected() => answer.complete(
    const BridgeWhoami(
      logins: [
        BridgeLogin(id: '1', state: BridgeLoginState.connected, name: 'ada'),
      ],
    ),
  );

  void notConnected() => answer.complete(const BridgeWhoami());

  void fail() => answer.completeError(const BridgeException('down'));

  @override
  Future<BridgeWhoami> whoami() => answer.future;

  @override
  void dispose() {}
}

const _me = '@ada:example.org';

const _whatsapp = DetectedBridge(
  network: ChatNetwork.whatsapp,
  botUserId: '@whatsappbot:example.org',
  roomCount: 3,
);
const _signal = DetectedBridge(
  network: ChatNetwork.signal,
  botUserId: '@signalbot:example.org',
  roomCount: 2,
);

final _connect = find.text('Connect');
final _checking = find.text('Checking…');
final _tryAgain = find.text('Try again');
final _offline = find.text('Not responding right now');
final _asAda = find.text('Connected as ada');

late WeftStores _stores;

void _remember(String key, {required bool connected, String account = _me}) =>
    LastKnownStates(_stores.settings, account).save(
      key,
      BridgeWhoami(
        logins: [
          if (connected)
            const BridgeLogin(
              id: '1',
              state: BridgeLoginState.connected,
              name: 'ada',
            ),
        ],
      ),
    );

Future<void> _pump(
  WidgetTester tester, {
  required Map<ChatNetwork, _Bridge> bridges,
  Widget page = const BridgesScreen(),
  List<DetectedBridge> detected = const [_whatsapp, _signal],
  String account = _me,
  Future<Map<String, Uri>>? published,
  Future<Map<String, Uri>> Function()? wellKnown,
  Future<List<DetectedBridge>>? bots,
  Future<Set<ChatNetwork>>? invited,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      key: UniqueKey(),
      overrides: [
        storesProvider.overrideWithValue(_stores),
        bridgeAccountProvider.overrideWithValue(account),
        detectedBridgesProvider.overrideWithValue(detected),
        bridgeWellKnownProvider.overrideWithValue(
          (_) =>
              wellKnown?.call() ??
              published ??
              Future.value(const <String, Uri>{}),
        ),
        bridgeBotProbeProvider.overrideWithValue(
          (_) => bots ?? Future.value(const <DetectedBridge>[]),
        ),
        invitedNetworksProvider.overrideWith(
          (ref) => invited ?? Future.value(const <ChatNetwork>{}),
        ),
        bridgeBackendFactoryProvider.overrideWithValue(
          (network, {botUserId, provisioningUrl}) => bridges[network],
        ),
      ],
      child: MaterialApp(
        localizationsDelegates: weftLocalizationsDelegates,
        theme: WeftTheme.build(),
        home: page is BridgesScreen ? page : Scaffold(body: page),
      ),
    ),
  );
  // Never settles while a spinner turns.
  await tester.pump();
  await tester.pump();
}

void main() {
  setUp(() => _stores = WeftStores.inMemory());
  tearDown(() => _stores.dispose());

  final pages = <String, Widget>{
    'Messengers page': const BridgesScreen(),
    'first start': ConnectMessengers(onConnected: () {}),
  };

  for (final MapEntry(key: name, value: page) in pages.entries) {
    group(name, () {
      // The first start asks what the server offers, not the rooms alone.
      final detected = [_whatsapp];

      testWidgets('not known yet reads as checking, without Connect', (
        tester,
      ) async {
        final bridge = _Bridge();
        await _pump(
          tester,
          page: page,
          detected: detected,
          bridges: {ChatNetwork.whatsapp: bridge},
        );
        expect(_checking, findsOneWidget);
        expect(_connect, findsNothing);

        bridge.notConnected();
        await tester.pumpAndSettle();
        expect(_checking, findsNothing);
        expect(_connect, findsOneWidget, reason: 'really disconnected');
      });

      testWidgets('the last known state is shown meanwhile', (tester) async {
        _remember('whatsapp', connected: true);
        final bridge = _Bridge();
        await _pump(
          tester,
          page: page,
          detected: detected,
          bridges: {ChatNetwork.whatsapp: bridge},
        );
        expect(
          page is BridgesScreen ? _asAda : find.text('Connected'),
          findsOneWidget,
        );
        expect(_checking, findsNothing);
        expect(_connect, findsNothing);
        bridge.connected();
        await tester.pumpAndSettle();
      });

      testWidgets('a last known "not connected" still offers no Connect', (
        tester,
      ) async {
        _remember('whatsapp', connected: false);
        await _pump(
          tester,
          page: page,
          detected: detected,
          bridges: {ChatNetwork.whatsapp: _Bridge()},
        );
        expect(find.text('Not connected'), findsOneWidget);
        expect(_connect, findsNothing);
        await tester.pump(kBridgeStatusPatience);
      });

      testWidgets('a late answer: Try again first, then the answer', (
        tester,
      ) async {
        final bridge = _Bridge();
        await _pump(
          tester,
          page: page,
          detected: detected,
          bridges: {ChatNetwork.whatsapp: bridge},
        );
        await tester.pump(kBridgeStatusPatience);
        expect(_offline, findsOneWidget);
        expect(_tryAgain, findsOneWidget);
        expect(_connect, findsNothing);

        bridge.connected();
        await tester.pumpAndSettle();
        expect(_tryAgain, findsNothing);
        expect(
          page is BridgesScreen ? _asAda : find.text('Connected'),
          findsOneWidget,
        );
      });

      testWidgets('a failed check offers Try again, which asks again', (
        tester,
      ) async {
        _remember('whatsapp', connected: false);
        final bridge = _Bridge();
        await _pump(
          tester,
          page: page,
          detected: detected,
          bridges: {ChatNetwork.whatsapp: bridge},
        );
        bridge.fail();
        await tester.pumpAndSettle();
        expect(_offline, findsOneWidget);
        expect(_connect, findsNothing);

        bridge.answer = Completer()..complete(const BridgeWhoami());
        await tester.tap(_tryAgain);
        await tester.pumpAndSettle();
        expect(_connect, findsOneWidget);
      });

      testWidgets('another account is told nothing of this one', (
        tester,
      ) async {
        _remember('whatsapp', connected: true);
        await _pump(
          tester,
          page: page,
          detected: detected,
          account: '@grace:example.org',
          bridges: {ChatNetwork.whatsapp: _Bridge()},
        );
        expect(_checking, findsOneWidget);
        expect(find.textContaining('ada'), findsNothing);
        expect(find.text('Connected'), findsNothing);
        await tester.pump(kBridgeStatusPatience);
      });

      testWidgets('one dead bridge holds up no other', (tester) async {
        final alive = _Bridge()..connected();
        await _pump(
          tester,
          page: page,
          bridges: {ChatNetwork.whatsapp: _Bridge(), ChatNetwork.signal: alive},
        );
        await tester.pump();
        expect(_checking, findsOneWidget, reason: 'the dead one');
        expect(
          page is BridgesScreen ? _asAda : find.text('Connected'),
          findsOneWidget,
        );
        await tester.pump(kBridgeStatusPatience);
        expect(_tryAgain, findsOneWidget);
        expect(_connect, findsNothing);
      });
    });
  }

  testWidgets('a published bridge is asked without waiting for the bots or the '
      'licence server', (tester) async {
    await _pump(
      tester,
      published: Future.value({
        'whatsapp': Uri.parse('https://hs.example/wa'),
        'linkedin': Uri.parse('https://hs.example/li'),
      }),
      bots: Completer<List<DetectedBridge>>().future,
      invited: Completer<Set<ChatNetwork>>().future,
      detected: const [_whatsapp],
      bridges: {
        ChatNetwork.whatsapp: _Bridge()..connected(),
        ChatNetwork.linkedin: _Bridge()..notConnected(),
      },
    );
    await tester.pump();
    expect(_asAda, findsOneWidget);
    expect(_connect, findsOneWidget);
    await tester.pump(kBridgeStatusPatience);
  });

  testWidgets('a server that never says what it runs: Try again', (
    tester,
  ) async {
    await _pump(
      tester,
      published: Completer<Map<String, Uri>>().future,
      bridges: {},
    );
    expect(_checking, findsNWidgets(2));
    expect(_connect, findsNothing);
    await tester.pump(kBridgeStatusPatience);
    expect(_tryAgain, findsNWidgets(2));
    expect(_connect, findsNothing);
  });

  testWidgets('Try again reaches a server that never answered', (tester) async {
    var asked = 0;
    await _pump(
      tester,
      wellKnown: () => asked++ == 0
          ? Completer<Map<String, Uri>>().future
          : Future.value({'whatsapp': Uri.parse('https://hs.example/wa')}),
      detected: const [_whatsapp],
      bridges: {ChatNetwork.whatsapp: _Bridge()..notConnected()},
    );
    await tester.pump(kBridgeStatusPatience);
    await tester.tap(_tryAgain);
    await tester.pumpAndSettle();
    expect(_connect, findsOneWidget);
    expect(_tryAgain, findsNothing);
  });

  testWidgets('a bridge added by hand: no Sign in until it has answered', (
    tester,
  ) async {
    _stores.settings.setJson('bridges.configured', {
      'bridges': [
        {'id': 'mine', 'url': 'https://hs.example/x', 'network': 'whatsapp'},
      ],
    });
    final bridge = _Bridge();
    await _pump(
      tester,
      detected: const [],
      bridges: {ChatNetwork.whatsapp: bridge},
    );
    final signIn = find.text('Sign in');
    expect(_checking, findsOneWidget);
    expect(signIn, findsNothing);
    await tester.pump(kBridgeStatusPatience);
    expect(_tryAgain, findsOneWidget);
    expect(signIn, findsNothing);

    bridge.answer = Completer()..complete(const BridgeWhoami());
    await tester.tap(_tryAgain);
    await tester.pumpAndSettle();
    expect(signIn, findsOneWidget);
  });

  testWidgets('what was answered is kept for the next visit', (tester) async {
    await _pump(
      tester,
      detected: const [_whatsapp],
      bridges: {ChatNetwork.whatsapp: _Bridge()..connected()},
    );
    await tester.pumpAndSettle();
    final kept = LastKnownStates(_stores.settings, _me);
    expect(kept.of('whatsapp')!.logins.single.label, 'ada');
    expect(kept.connected, {ChatNetwork.whatsapp});
  });

  test('the account that leaves takes its state along', () {
    _remember('whatsapp', connected: true);
    var account = _me;
    final container = ProviderContainer(
      overrides: [
        storesProvider.overrideWithValue(_stores),
        bridgeAccountProvider.overrideWith((ref) => account),
      ],
    );
    addTearDown(container.dispose);
    expect(container.read(connectedNetworksProvider), {ChatNetwork.whatsapp});

    account = '@grace:example.org';
    container.invalidate(bridgeAccountProvider);
    expect(container.read(connectedNetworksProvider), isEmpty);

    LastKnownStates.forget(_stores.settings);
    expect(LastKnownStates(_stores.settings, _me).of('whatsapp'), isNull);
  });
}
