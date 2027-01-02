import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft_design/weft_design.dart';

import 'package:weft/app/localisation.dart';
import 'package:weft/app/sennit_web_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/components/qr_card.dart';
import 'package:weft/features/settings/sennit_web_screen.dart';
import 'package:weft/services/web/pairing_registry.dart';
import 'package:weft/services/web/relay_connection.dart';
import 'package:weft/services/web/relay_lines.dart';
import 'package:weft/services/web/web_bundle_store.dart';

/// The phone half of Sennit Web as the user sees it: the switch, where to
/// open it, the pairing code and the browsers that can come back.
void main() {
  late WeftStores stores;
  late _FakeServing serving;

  setUp(() {
    stores = WeftStores.inMemory();
    PairingRegistry(stores.settings).pair('browser-key', 'Firefox · macOS');
  });

  Future<void> pump(WidgetTester tester, {bool running = true}) async {
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storesProvider.overrideWithValue(stores),
          webBundleProvider.overrideWith(_ReadyBundle.new),
          sennitWebServerProvider.overrideWith(
            () => serving = _FakeServing(running: running),
          ),
        ],
        child: MaterialApp(
          localizationsDelegates: weftLocalizationsDelegates,
          supportedLocales: weftSupportedLocales,
          theme: WeftTheme.build(),
          home: const SennitWebScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('while off, lists paired browsers but no address', (
    tester,
  ) async {
    await pump(tester, running: false);

    expect(find.text('Serve on this network'), findsOneWidget);
    expect(find.text('http://192.168.1.20:8787'), findsNothing);
    expect(find.text('Pair a browser'), findsNothing);
    expect(find.text('Firefox · macOS'), findsOneWidget);
  });

  testWidgets('while on, shows the address and who is connected', (
    tester,
  ) async {
    await pump(tester);

    expect(find.text('http://192.168.1.20:8787'), findsOneWidget);
    expect(find.text('1 browser connected'), findsOneWidget);
  });

  testWidgets('says when many requests make browsers wait', (tester) async {
    await pump(tester);
    final line = find.textContaining('The QR code still works');
    expect(line, findsNothing);

    serving.holdUp();
    await tester.pumpAndSettle();
    expect(line, findsOneWidget);
  });

  testWidgets('pairing shows the one-time link as a QR code', (tester) async {
    await pump(tester);

    await tester.tap(find.text('Pair a browser'));
    await tester.pumpAndSettle();

    expect(find.byType(QrCard), findsOneWidget);
    expect(find.text('Copy link'), findsOneWidget);
  });

  testWidgets('the relay wants an https address', (tester) async {
    await pump(tester);

    await tester.enterText(find.byType(TextField), 'relay.example');
    await tester.tap(find.text('Serve through the relay'));
    await tester.pumpAndSettle();

    expect(find.text('Enter the relay’s https:// address.'), findsOneWidget);
    expect(find.text('https://relay.example/abc/'), findsNothing);
  });

  testWidgets('once the relay is connected, it shows where to open it', (
    tester,
  ) async {
    await pump(tester);

    await tester.enterText(
      find.byType(TextField),
      'https://relay.example/ignored?x=1',
    );
    await tester.tap(find.text('Serve through the relay'));
    await tester.pumpAndSettle();

    expect(find.text('https://relay.example/abc/'), findsOneWidget);
    expect(find.textContaining('Connected.'), findsOneWidget);
    expect(serving.startedWith, Uri.parse('https://relay.example'));
    // Two pairing buttons now: one per address a browser can use.
    expect(find.text('Pair a browser'), findsNWidgets(2));
  });

  group('a new relay address', () {
    Future<void> connect(WidgetTester tester) async {
      await pump(tester);
      expect(find.text('New address'), findsNothing);
      await tester.enterText(find.byType(TextField), 'https://relay.example');
      await tester.tap(find.text('Serve through the relay'));
      await tester.pumpAndSettle();
    }

    Future<void> ask(WidgetTester tester) async {
      await tester.tap(find.text('New address'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Open browsers move to the new address'),
        findsOneWidget,
      );
      expect(find.textContaining('Bookmarks of the old address'), findsOne);
    }

    final confirm = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(FilledButton),
    );

    testWidgets('with 7 days unless picked otherwise', (tester) async {
      await connect(tester);
      await ask(tester);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(serving.asked, isEmpty);

      await ask(tester);
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(serving.asked, [false]);

      await ask(tester);
      expect(
        find.text(
          'Every browser over the relay then needs a new QR code, '
          'open ones too.',
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Ends at once'));
      await tester.pumpAndSettle();
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(serving.asked, [false, true]);
    });

    testWidgets('says until when the old one works, and ends it', (
      tester,
    ) async {
      await connect(tester);
      serving.move(RelayMove(oldUntil: DateTime(2027, 1, 8, 14, 30)));
      await tester.pumpAndSettle();
      expect(find.textContaining('until Fri, Jan 8, 2:30'), findsOneWidget);

      // Another one now ends this one's predecessor, and says so.
      await ask(tester);
      expect(
        find.text('The address before this one ends now.'),
        findsOneWidget,
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('End old address now'));
      await tester.pumpAndSettle();
      expect(serving.ended, 0);
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(serving.ended, 1);
    });

    testWidgets('while it is set up, and when that failed', (tester) async {
      await connect(tester);
      serving.move(const RelayMove(isBusy: true));
      await tester.pump();
      expect(
        tester
            .widget<OutlinedButton>(
              find.ancestor(
                of: find.text('New address'),
                matching: find.byWidgetPredicate((w) => w is OutlinedButton),
              ),
            )
            .onPressed,
        isNull,
      );
      serving.move(const RelayMove(hasFailed: true));
      await tester.pumpAndSettle();
      expect(find.textContaining('The current one stays'), findsOneWidget);
    });

    testWidgets('names a browser that cannot follow', (tester) async {
      await connect(tester);
      final hint = find.textContaining('pair it with a new QR code');
      expect(hint, findsNothing);
      serving.move(const RelayMove(needCode: {'browser-key'}));
      await tester.pumpAndSettle();
      expect(hint, findsOneWidget);
    });
  });

  testWidgets('a browser open in two places, kept or unpaired', (tester) async {
    final registry = PairingRegistry(stores.settings);
    await pump(tester);
    final note = find.textContaining('two places at once');
    expect(note, findsNothing);

    registry.noteTwoPlaces('browser-key');
    // Coming back does not take it away.
    registry.touch('browser-key');
    await pump(tester);
    serving.state = serving.state.copyWith(twoPlaces: true);
    await tester.pumpAndSettle();
    expect(note, findsOneWidget);

    await tester.tap(find.text('That’s fine'));
    await tester.pumpAndSettle();
    expect(note, findsNothing);
    expect(serving.state.twoPlaces, isFalse);
    expect(registry.isPaired('browser-key'), isTrue);

    registry.noteTwoPlaces('browser-key');
    stores.settings.setString('any', 'thing');
    ProviderScope.containerOf(
      tester.element(find.byType(SennitWebScreen)),
    ).read(settingsRevisionProvider.notifier).bump();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Unpair browser'));
    await tester.pumpAndSettle();
    expect(find.text('Firefox · macOS'), findsNothing);
    expect(registry.isPaired('browser-key'), isFalse);
  });

  testWidgets('revoking a browser takes it off the list', (tester) async {
    await pump(tester);

    await tester.tap(find.byTooltip('Unpair'));
    await tester.pumpAndSettle();

    expect(find.text('Firefox · macOS'), findsNothing);
    expect(PairingRegistry(stores.settings).isPaired('browser-key'), isFalse);
  });
}

class _ReadyBundle extends WebBundleController {
  @override
  WebBundleState build() => WebBundleReady(
    directory: Directory.systemTemp,
    sizeBytes: 9 * 1024 * 1024,
  );
}

class _FakeServing extends SennitWebController {
  _FakeServing({required this.running});

  final bool running;

  void holdUp() => state = state.copyWith(heldUp: true);

  @override
  SennitWebServing build() => running
      ? const SennitWebServing(
          running: true,
          port: kSennitWebPort,
          addresses: ['192.168.1.20'],
          connected: 1,
          phoneKey: 'phone-key',
        )
      : const SennitWebServing();

  @override
  Uri? pairingUrl({bool relayed = false}) => relayed
      ? Uri.parse('https://relay.example/abc/#p=phone-key&t=one-time-token')
      : Uri.parse('http://192.168.1.20:8787/#p=phone-key&t=one-time-token');

  void move(RelayMove move) => state = state.copyWith(move: move);

  final List<bool> asked = [];
  int ended = 0;

  @override
  Future<void> newRelayAddress({required bool atOnce}) async =>
      asked.add(atOnce);

  @override
  Future<void> endOldRelayAddress() async => ended++;

  Uri? startedWith;

  @override
  Future<void> startRelay(Uri url) async {
    startedWith = url;
    state = state.copyWith(
      relay: RelayStatus.connected,
      relayAddress: Uri.parse('https://relay.example/abc/'),
    );
  }
}
