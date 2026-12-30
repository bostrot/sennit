import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/features/chat/unverified_devices_banner.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/features/auth/verification_screen.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/contact/contact_profile.dart';
import 'package:weft_store/weft_store.dart';

import 'support/golden_harness.dart';
import 'support/seeded_repository.dart';

/// The warning that sits above a conversation when something in it is unchecked.
///
/// Its whole value is that it appears in exactly the right cases: a strip over
/// every chat is one nobody reads, and a strip that never appears is the same
/// as not having built it.
void main() {
  Future<int> pump(WidgetTester tester, RoomTrust trust) async {
    var verifyTaps = 0;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: weftLocalizationsDelegates,
        theme: WeftTheme.build(),
        home: Scaffold(
          body: UnverifiedDevicesBanner(
            trust: trust,
            onVerify: () => verifyTaps++,
            onDismiss: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return verifyTaps;
  }

  testWidgets('an untroubled chat gets no strip at all', (tester) async {
    await pump(tester, RoomTrust.none);

    // Not a collapsed strip or a zero-height box with padding: nothing, so the
    // caller can place it unconditionally and never reason about encryption.
    expect(find.byType(Text), findsNothing);
    expect(tester.getSize(find.byType(UnverifiedDevicesBanner)), Size.zero);
  });

  testWidgets('an unencrypted room never warns, whatever it contains', (
    tester,
  ) async {
    // SMS is the case in the building: plaintext end to end, and there is no
    // such thing as an unverified device on it. The composer says so; this
    // strip must not double up with a warning it cannot act on.
    await pump(
      tester,
      const RoomTrust(
        encrypted: false,
        unverifiedDevices: 4,
        unverifiedUsers: 2,
        includesOwnDevice: true,
      ),
    );

    expect(find.byType(Text), findsNothing);
  });

  testWidgets('our own unverified device is named as ours, with a way out', (
    tester,
  ) async {
    await pump(
      tester,
      const RoomTrust(
        encrypted: true,
        unverifiedDevices: 1,
        unverifiedUsers: 1,
        includesOwnDevice: true,
      ),
    );

    expect(find.textContaining('One of your own devices'), findsOneWidget);
    expect(find.text('Verify'), findsOneWidget);
  });

  testWidgets('tapping Verify hands off to the one verification flow', (
    tester,
  ) async {
    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: weftLocalizationsDelegates,
        theme: WeftTheme.build(),
        home: Scaffold(
          body: UnverifiedDevicesBanner(
            trust: const RoomTrust(
              encrypted: true,
              unverifiedDevices: 1,
              unverifiedUsers: 1,
              includesOwnDevice: true,
            ),
            onVerify: () => taps++,
            onDismiss: () {},
          ),
        ),
      ),
    );

    await tester.tap(find.text('Verify'));
    expect(taps, 1);
  });

  testWidgets('somebody else\'s device is stated, not alarmed about', (
    tester,
  ) async {
    // There is nothing this side can do about another person's new phone, and
    // a button that could not fix it would be a button that lies. The same
    // reasoning applies to the colour: an unclearable red bar over every chat
    // with anyone who has not been verified is how a warning stops being read,
    // including the one that can be acted on.
    await pump(
      tester,
      const RoomTrust(
        encrypted: true,
        unverifiedDevices: 1,
        unverifiedUsers: 1,
        includesOwnDevice: false,
      ),
    );

    expect(find.textContaining('has not been verified'), findsOneWidget);
    expect(find.text('Verify'), findsNothing);

    // `.first`: the strip's own Material, not the button's inside it.
    final material = tester.widget<Material>(
      find
          .descendant(
            of: find.byType(UnverifiedDevicesBanner),
            matching: find.byType(Material),
          )
          .first,
    );
    final colors = WeftTheme.build().colorScheme;
    expect(
      material.color,
      isNot(colors.errorContainer),
      reason: 'a fact about someone else is not an error of yours',
    );
  });

  testWidgets('own devices keep the red, and the button', (tester) async {
    await pump(
      tester,
      const RoomTrust(
        encrypted: true,
        unverifiedDevices: 1,
        unverifiedUsers: 1,
        includesOwnDevice: true,
      ),
    );

    // `.first`: the strip's own Material, not the button's inside it.
    final material = tester.widget<Material>(
      find
          .descendant(
            of: find.byType(UnverifiedDevicesBanner),
            matching: find.byType(Material),
          )
          .first,
    );
    expect(material.color, WeftTheme.build().colorScheme.errorContainer);
    expect(find.text('Verify'), findsOneWidget);
  });

  testWidgets('several devices are counted, and so are the people', (
    tester,
  ) async {
    await pump(
      tester,
      const RoomTrust(
        encrypted: true,
        unverifiedDevices: 3,
        unverifiedUsers: 2,
        includesOwnDevice: false,
      ),
    );

    expect(find.textContaining('3 devices'), findsOneWidget);
    expect(find.textContaining('2 people'), findsOneWidget);
  });

  testWidgets('one person is a person, not "1 people"', (tester) async {
    await pump(
      tester,
      const RoomTrust(
        encrypted: true,
        unverifiedDevices: 8,
        unverifiedUsers: 1,
        includesOwnDevice: false,
      ),
    );

    expect(find.textContaining('someone here'), findsOneWidget);
    expect(find.textContaining('1 people'), findsNothing);
  });

  group('in a chat', () {
    setUpAll(loadGoldenFonts);

    RoomTrust unverified(Set<String> ids, {bool own = false}) => RoomTrust(
      encrypted: true,
      unverifiedDevices: ids.length,
      unverifiedUsers: 1,
      includesOwnDevice: own,
      unverifiedIds: ids,
    );

    final card = find.byType(UnverifiedDevicesBanner);
    final sign = find.byType(UnverifiedDevicesSign);
    final close = find.descendant(
      of: card,
      matching: find.byIcon(Icons.close_rounded),
    );

    late RoomTrust trust;
    late WeftStores stores;
    setUp(() {
      trust = RoomTrust.none;
      stores = WeftStores.inMemory();
    });
    tearDown(() => stores.dispose());

    /// The chat pushed over a home screen, as the inbox opens it.
    Future<void> open(
      WidgetTester tester, {
      WeftDesign design = WeftDesign.now,
      Size size = const Size(390, 760),
      WeftGoldenVariant variant = weftGoldenBaseline,
      WeftSurface surface = WeftSurface.touch,
      int messages = 3,
    }) async {
      final demo = DemoChatRepository(uploadTick: Duration.zero);
      addTearDown(demo.dispose);
      await pumpWeft(
        tester,
        const SizedBox.shrink(),
        design: design,
        size: size,
        variant: variant,
        surface: surface,
        stores: stores,
        repository: SeededChatRepository(
          demo,
          title: 'Elisabeth Zumbrunnen',
          messages: [
            for (var i = 0; i < messages; i++)
              seededMessage(
                eventId: '\$m$i',
                body: 'Message number $i',
                minutesAgo: i * 10,
              ),
          ],
        ),
      );
      unawaited(
        tester
            .state<NavigatorState>(find.byType(Navigator))
            .push(
              MaterialPageRoute<void>(
                builder: (_) => ProviderScope(
                  overrides: [
                    chatTrustProvider.overrideWith((ref, id) async => trust),
                  ],
                  child: const ChatView(chatId: 'seeded:chat'),
                ),
              ),
            ),
      );
      await tester.pumpAndSettle();
    }

    /// The key store answers differently from now on.
    Future<void> becomes(WidgetTester tester, RoomTrust next) async {
      trust = next;
      ProviderScope.containerOf(
        tester.element(find.byType(ChatView)),
      ).invalidate(chatTrustProvider);
      await tester.pumpAndSettle();
    }

    testWidgets('nothing at all while everything is verified', (tester) async {
      await open(tester);
      expect(card, findsNothing);
      expect(sign, findsNothing);
    });

    testWidgets('comes for a new device, goes when put away, and comes back '
        'for another', (tester) async {
      await open(tester);
      await becomes(tester, unverified({'a'}));
      expect(card, findsOneWidget);
      expect(sign, findsOneWidget);

      await tester.tap(close);
      await tester.pumpAndSettle();
      expect(card, findsNothing);
      expect(sign, findsOneWidget);

      // Asked again, with the same answer.
      await becomes(tester, unverified({'a'}));
      expect(card, findsNothing);

      // As many as before, and not the one that was read about.
      await becomes(tester, unverified({'b'}));
      expect(card, findsOneWidget);
      await tester.tap(close);
      await tester.pumpAndSettle();
      await becomes(tester, unverified({'b', 'c'}));
      expect(card, findsOneWidget);

      await becomes(tester, RoomTrust.none);
      expect(card, findsNothing);
      expect(sign, findsNothing);
    });

    testWidgets('stays put away when the chat is opened again', (tester) async {
      stores.settings.setJson(
        '${WeftSettings.unverifiedSeenPrefix}seeded:chat',
        {
          'ids': ['a', 'b'],
        },
      );
      trust = unverified({'a'});
      await open(tester);
      expect(card, findsNothing);
      expect(sign, findsOneWidget);
    });

    testWidgets('what was put away is written down', (tester) async {
      trust = unverified({'a', 'b'});
      await open(tester);
      await tester.tap(close);
      await tester.pumpAndSettle();
      expect(
        stores.settings.getJson(
          '${WeftSettings.unverifiedSeenPrefix}seeded:chat',
        ),
        {
          'ids': ['a', 'b'],
        },
      );
    });

    testWidgets('the sign brings the notice back and puts it away', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      trust = unverified({'a'});
      await open(tester);
      await tester.tap(close);
      await tester.pumpAndSettle();
      expect(find.byTooltip('Unverified devices in this chat'), findsOneWidget);

      await tester.tap(sign);
      await tester.pumpAndSettle();
      expect(card, findsOneWidget);
      expect(find.byType(ContactProfileScreen), findsNothing);

      await tester.tap(sign);
      await tester.pumpAndSettle();
      expect(card, findsNothing);
      handle.dispose();
    });

    testWidgets('a device of one\'s own cannot be put away', (tester) async {
      trust = unverified({'mine'}, own: true);
      await open(tester);
      expect(card, findsOneWidget);
      expect(close, findsNothing);

      await tester.tap(sign);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(VerificationScreen), findsOneWidget);
    });

    for (final design in WeftDesign.values) {
      testWidgets('${design.id}: the first message starts clear of it', (
        tester,
      ) async {
        trust = unverified({'a'});
        await open(tester, design: design, messages: 30);
        final position = tester
            .state<ScrollableState>(
              find
                  .descendant(
                    of: find.byType(ListView).last,
                    matching: find.byType(Scrollable),
                  )
                  .first,
            )
            .position;
        position.jumpTo(position.maxScrollExtent);
        await tester.pumpAndSettle();
        expect(
          tester.getTopLeft(find.text('Message number 29')).dy,
          greaterThan(tester.getBottomLeft(card).dy),
        );
      });

      for (final (name, size, variant, surface) in [
        (
          'a narrow phone in large text',
          const Size(320, 700),
          const WeftGoldenVariant(name: 'large', textScale: 2),
          WeftSurface.touch,
        ),
        (
          'right to left',
          const Size(360, 700),
          const WeftGoldenVariant(name: 'rtl', locale: Locale('ar')),
          WeftSurface.touch,
        ),
        (
          'a computer',
          const Size(1200, 760),
          weftGoldenBaseline,
          WeftSurface.mac,
        ),
      ]) {
        testWidgets('${design.id}: $name', (tester) async {
          trust = unverified({'a'});
          await open(
            tester,
            design: design,
            size: size,
            variant: variant,
            surface: surface,
          );
          expect(tester.takeException(), isNull);
          expect(card, findsOneWidget);
          await tester.tap(sign);
          await tester.pumpAndSettle();
          expect(card, findsNothing);
          // The sign leaves the name room to be read.
          final name = surface == WeftSurface.mac
              ? find.text('Elisabeth Zumbrunnen').first
              : find.byKey(const ValueKey('chat-bar-title'));
          expect(tester.getSize(name).width, greaterThan(70));
        });
      }
    }
  });
}
