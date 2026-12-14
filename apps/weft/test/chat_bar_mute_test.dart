import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/notification_providers.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/chat/rich_text_view.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_notify/weft_notify.dart';
import 'package:weft_store/weft_store.dart';

import 'support/golden_harness.dart';

/// A chat can be muted, and unmuted, from inside it.
///
/// The inbox's menu and the profile could mute a chat; the open chat — where
/// a busy group is actually noticed — had no way to, so muting it meant going
/// back out to the list. Its bar's menu now offers "Mute…" (asking how long,
/// like everywhere else) or "Unmute", wherever the mute was set.
void main() {
  const person = 'merged:anna';
  const groupChat = '!design_room:example.org';

  setUp(clearMessageDocumentCache);

  /// Stores holding the policy that a notification's "Mute for 1 hour" writes.
  WeftStores mutedForAnHour(String chatId) => WeftStores.inMemory()
    ..settings.setJson(
      WeftSettings.notifyPolicy,
      NotificationPolicy()
          .muteChat(chatId, until: clock.now().add(const Duration(hours: 1)))
          .toJson(),
    );

  Future<void> pumpChat(
    WidgetTester tester,
    String chatId, {
    WeftStores? stores,
    Size size = const Size(412, 800),
    WeftSurface surface = WeftSurface.touch,
    WeftGoldenVariant variant = weftGoldenBaseline,
  }) async {
    await pumpWeft(
      tester,
      ChatView(chatId: chatId),
      size: size,
      surface: surface,
      variant: variant,
      stores: stores ?? WeftStores.inMemory(),
    );
    await tester.pumpAndSettle(const Duration(milliseconds: 50));
  }

  ProviderContainer container(WidgetTester tester) =>
      ProviderScope.containerOf(tester.element(find.byType(ChatView)));

  bool policyMuted(WidgetTester tester, String chatId) => container(
    tester,
  ).read(notificationPolicyProvider).overrideFor(chatId).isMutedAt(clock.now());

  bool serverMuted(WidgetTester tester, String chatId) => container(
    tester,
  ).read(chatsProvider).value!.firstWhere((c) => c.id == chatId).muted;

  Future<void> openMenu(WidgetTester tester, {bool mac = false}) async {
    await tester.tap(
      mac
          // The bar's own button, not a message's hover actions.
          ? find.descendant(
              of: find.byType(MacToolbar),
              matching: find.byIcon(Icons.more_horiz_rounded),
            )
          : find.byIcon(Icons.more_vert),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('Mute… for 1 hour from the bar mutes the chat on this device', (
    tester,
  ) async {
    await pumpChat(tester, person);

    await openMenu(tester);
    expect(find.byKey(const ValueKey('chat-menu-unmute')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('chat-menu-mute')));
    await tester.pumpAndSettle();
    expect(find.text('Mute notifications'), findsOneWidget);
    await tester.tap(find.text('For 1 hour'));
    await tester.pumpAndSettle();

    expect(policyMuted(tester, person), isTrue);
    expect(serverMuted(tester, person), isFalse);

    // The menu now offers the way back.
    await openMenu(tester);
    expect(find.byKey(const ValueKey('chat-menu-mute')), findsNothing);
    expect(find.byKey(const ValueKey('chat-menu-unmute')), findsOneWidget);
  });

  testWidgets('Until I turn it back on mutes on the server', (tester) async {
    await pumpChat(tester, person);

    await openMenu(tester);
    await tester.tap(find.text('Mute…'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Until I turn it back on'));
    await tester.pumpAndSettle();

    expect(serverMuted(tester, person), isTrue);
    expect(policyMuted(tester, person), isFalse);
  });

  testWidgets(
    'a chat muted from a notification offers Unmute, which lifts it',
    (tester) async {
      await pumpChat(tester, person, stores: mutedForAnHour(person));

      await openMenu(tester);
      expect(find.text('Mute…'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('chat-menu-unmute')));
      await tester.pumpAndSettle();

      expect(policyMuted(tester, person), isFalse);
      expect(serverMuted(tester, person), isFalse);
    },
  );

  testWidgets('dismissing the sheet mutes nothing', (tester) async {
    await pumpChat(tester, person);

    await openMenu(tester);
    await tester.tap(find.text('Mute…'));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    expect(find.text('Mute notifications'), findsNothing);
    expect(policyMuted(tester, person), isFalse);
    expect(serverMuted(tester, person), isFalse);
  });

  testWidgets(
    'a group on a wide bar, with nothing to block or fold, has the menu too',
    (tester) async {
      await pumpChat(tester, groupChat, size: const Size(700, 800));
      // Every verb fits as a button…
      expect(find.byIcon(Icons.search_rounded), findsOneWidget);
      // …and the menu is still there, because Mute lives in it.
      await openMenu(tester);
      expect(find.byKey(const ValueKey('chat-menu-block')), findsNothing);
      expect(find.byKey(const ValueKey('chat-menu-mute')), findsOneWidget);
    },
  );

  testWidgets('on the Mac toolbar, too', (tester) async {
    await pumpChat(
      tester,
      groupChat,
      size: const Size(1100, 800),
      surface: WeftSurface.mac,
      stores: mutedForAnHour(groupChat),
    );

    await openMenu(tester, mac: true);
    await tester.tap(find.byKey(const ValueKey('chat-menu-unmute')));
    await tester.pumpAndSettle();
    expect(policyMuted(tester, groupChat), isFalse);
  });

  testWidgets('in German at 2x text on a small phone, the item fits', (
    tester,
  ) async {
    await pumpChat(
      tester,
      person,
      size: const Size(360, 760),
      variant: const WeftGoldenVariant(
        name: 'large-de',
        locale: Locale('de'),
        textScale: 2,
      ),
    );

    await openMenu(tester);
    expect(find.byKey(const ValueKey('chat-menu-mute')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  group('the bar shows that the chat is muted', () {
    final glyph = find.byKey(const ValueKey('chat-bar-muted'));

    testWidgets('appears when muted from the bar and goes on Unmute', (
      tester,
    ) async {
      await pumpChat(tester, person);
      expect(glyph, findsNothing);

      await openMenu(tester);
      await tester.tap(find.byKey(const ValueKey('chat-menu-mute')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('For 1 hour'));
      await tester.pumpAndSettle();
      expect(glyph, findsOneWidget);

      await openMenu(tester);
      await tester.tap(find.byKey(const ValueKey('chat-menu-unmute')));
      await tester.pumpAndSettle();
      expect(glyph, findsNothing);
    });

    testWidgets('for a mute on the server too', (tester) async {
      await pumpChat(tester, person);

      await openMenu(tester);
      await tester.tap(find.text('Mute…'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Until I turn it back on'));
      await tester.pumpAndSettle();

      expect(glyph, findsOneWidget);
    });

    testWidgets('and leaves when a timed mute runs out', (tester) async {
      await pumpChat(tester, person, stores: mutedForAnHour(person));
      expect(glyph, findsOneWidget);

      await tester.pump(const Duration(hours: 1, seconds: 1));
      await tester.pumpAndSettle();

      expect(glyph, findsNothing);
    });

    testWidgets('a screen reader hears it with the name', (tester) async {
      final semantics = tester.ensureSemantics();
      await pumpChat(tester, person, stores: mutedForAnHour(person));

      final node = tester.getSemantics(
        find.byKey(const ValueKey('chat-bar-title')),
      );
      expect(node.flagsCollection.isHeader, isTrue);
      expect(node.label, allOf(contains('Anna'), contains('Muted until')));
      semantics.dispose();
    });

    testWidgets('on the Mac toolbar', (tester) async {
      await pumpChat(
        tester,
        groupChat,
        size: const Size(1100, 800),
        surface: WeftSurface.mac,
        stores: mutedForAnHour(groupChat),
      );

      expect(
        find.descendant(of: find.byType(MacToolbar), matching: glyph),
        findsOneWidget,
      );
    });

    testWidgets('in German at 2x text on a small phone, the name gives way', (
      tester,
    ) async {
      await pumpChat(
        tester,
        groupChat,
        size: const Size(360, 760),
        stores: mutedForAnHour(groupChat),
        variant: const WeftGoldenVariant(
          name: 'large-de',
          locale: Locale('de'),
          textScale: 2,
        ),
      );

      expect(glyph, findsOneWidget);
      expect(tester.takeException(), isNull);
      final name = tester.getRect(find.byKey(const ValueKey('chat-bar-title')));
      final icon = tester.getRect(
        find.descendant(
          of: glyph,
          matching: find.byIcon(Icons.notifications_off_rounded),
        ),
      );
      // The glyph sits after the name, on the same line, inside the bar.
      expect(icon.left, greaterThanOrEqualTo(name.right));
      expect(icon.center.dy, closeTo(name.center.dy, 4));
      expect(icon.right, lessThanOrEqualTo(360));
    });
  });
}
