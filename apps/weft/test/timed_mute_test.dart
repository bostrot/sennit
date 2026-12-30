import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/chat_mute.dart';
import 'package:weft/app/notification_providers.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/features/contact/contact_profile.dart';
import 'package:weft/features/inbox/inbox_shell.dart';
import 'package:weft/features/inbox/mute_sheet.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_notify/weft_notify.dart';
import 'package:weft_store/weft_store.dart';

import 'support/golden_harness.dart';

/// A chat muted for an hour from a notification is muted everywhere the app
/// shows it — the row, the menu, the profile — and stops being muted there the
/// moment its hour is up.
///
/// That mute lives in Sennit's notification policy, not in the homeserver's
/// push rule, and the inbox used to read only the push rule: the row looked
/// unmuted and the menu offered "Mute" on a chat that already was.
void main() {
  const chatId = 'merged:anna';

  /// Stores holding the policy that "Mute for 1 hour" writes. Built inside the
  /// test, where `clock` is the test's fake one.
  WeftStores mutedForAnHour() => WeftStores.inMemory()
    ..settings.setJson(
      WeftSettings.notifyPolicy,
      NotificationPolicy()
          .muteChat(chatId, until: clock.now().add(const Duration(hours: 1)))
          .toJson(),
    );

  ProviderContainer container(WidgetTester tester, Type screen) =>
      ProviderScope.containerOf(tester.element(find.byType(screen)));

  bool policyMuted(WidgetTester tester, Type screen) => container(
    tester,
    screen,
  ).read(notificationPolicyProvider).overrideFor(chatId).isMutedAt(clock.now());

  Chat chat(WidgetTester tester, Type screen) => container(
    tester,
    screen,
  ).read(chatsProvider).value!.firstWhere((c) => c.id == chatId);

  final mutedGlyph = find.byIcon(Icons.notifications_off_rounded);

  testWidgets('an open-ended mute of a chat with only texts stays here', (
    tester,
  ) async {
    final repository = _MuteRecorder();
    await pumpWeft(
      tester,
      Consumer(
        builder: (context, ref, _) => Column(
          children: [
            for (final id in ['sms:thread:7', chatId])
              TextButton(
                onPressed: () => muteChatFor(ref, id, duration: null),
                child: Text(id),
              ),
          ],
        ),
      ),
      repository: repository,
      stores: WeftStores.inMemory(),
    );

    await tester.tap(find.text('sms:thread:7'));
    await tester.tap(find.text(chatId));
    await tester.pumpAndSettle();

    final policy = container(tester, Consumer).read(notificationPolicyProvider);
    expect(policy.overrideFor('sms:thread:7').muted, isTrue);
    // A chat with a room is muted on the server, as before.
    expect(policy.overrideFor(chatId).muted, isFalse);
    expect(repository.mutedOnServer, [chatId]);
  });

  group('the inbox row', () {
    Future<void> pumpRow(WidgetTester tester, WeftStores stores) => pumpWeft(
      tester,
      Consumer(
        builder: (context, ref, _) {
          final chats = ref.watch(chatsProvider).value ?? const <Chat>[];
          final anna = chats.where((c) => c.id == chatId).firstOrNull;
          if (anna == null) return const SizedBox();
          return Material(
            child: Column(
              children: [
                LiveChatTile(chat: anna, onTap: () {}),
                TextButton(
                  onPressed: () => showChatContextMenu(
                    context,
                    ref,
                    anna,
                    const Offset(100, 100),
                  ),
                  child: const Text('menu'),
                ),
              ],
            ),
          );
        },
      ),
      size: const Size(412, 600),
      stores: stores,
    );

    testWidgets('is marked muted, and unmarked when the hour is up', (
      tester,
    ) async {
      await pumpRow(tester, mutedForAnHour());
      expect(
        chat(tester, LiveChatTile).muted,
        isFalse,
        reason: 'not on the server',
      );
      expect(mutedGlyph, findsOneWidget);

      await tester.pump(const Duration(minutes: 59));
      expect(mutedGlyph, findsOneWidget);

      await tester.pump(const Duration(minutes: 1));
      expect(mutedGlyph, findsNothing);
    });

    testWidgets('offers Unmute in its menu, which lifts the timed mute', (
      tester,
    ) async {
      await pumpRow(tester, mutedForAnHour());

      await tester.tap(find.text('menu'));
      await tester.pumpAndSettle();
      expect(find.text('Mute'), findsNothing);
      await tester.tap(find.text('Unmute'));
      await tester.pumpAndSettle();

      expect(policyMuted(tester, LiveChatTile), isFalse);
      expect(mutedGlyph, findsNothing);
      // Nothing was muted on the server, so nothing was written there.
      expect(chat(tester, LiveChatTile).muted, isFalse);
    });

    testWidgets('a chat muted nowhere offers Mute…', (tester) async {
      await pumpRow(tester, WeftStores.inMemory());
      expect(mutedGlyph, findsNothing);

      await tester.tap(find.text('menu'));
      await tester.pumpAndSettle();
      expect(find.text('Unmute'), findsNothing);
      expect(find.text('Mute…'), findsOneWidget);
    });

    testWidgets('Mute… for 8 hours mutes on this device until then', (
      tester,
    ) async {
      await pumpRow(tester, WeftStores.inMemory());

      await tester.tap(find.text('menu'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Mute…'));
      await tester.pumpAndSettle();
      expect(find.text('Mute notifications'), findsOneWidget);
      await tester.tap(find.text('For 8 hours'));
      await tester.pumpAndSettle();

      expect(policyMuted(tester, LiveChatTile), isTrue);
      expect(
        chat(tester, LiveChatTile).muted,
        isFalse,
        reason: 'a push rule cannot expire, so nothing is written there',
      );
      expect(mutedGlyph, findsOneWidget);

      await tester.pump(const Duration(hours: 7, minutes: 59));
      expect(mutedGlyph, findsOneWidget);
      await tester.pump(const Duration(minutes: 1));
      expect(mutedGlyph, findsNothing);
    });

    testWidgets(
      'Mute… for 1 day mutes on this device until this time tomorrow',
      (tester) async {
        await pumpRow(tester, WeftStores.inMemory());

        await tester.tap(find.text('menu'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Mute…'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('For 1 day'));
        await tester.pumpAndSettle();

        expect(policyMuted(tester, LiveChatTile), isTrue);
        expect(chat(tester, LiveChatTile).muted, isFalse);
        expect(mutedGlyph, findsOneWidget);

        await tester.pump(const Duration(hours: 23, minutes: 59));
        expect(mutedGlyph, findsOneWidget);
        await tester.pump(const Duration(minutes: 1));
        expect(mutedGlyph, findsNothing);
      },
    );

    testWidgets('Until I turn it back on mutes on the server, with no end', (
      tester,
    ) async {
      await pumpRow(tester, WeftStores.inMemory());

      await tester.tap(find.text('menu'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Mute…'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Until I turn it back on'));
      await tester.pumpAndSettle();

      expect(chat(tester, LiveChatTile).muted, isTrue);
      expect(policyMuted(tester, LiveChatTile), isFalse);
      await tester.pump(const Duration(days: 30));
      expect(mutedGlyph, findsOneWidget);
    });

    testWidgets('dismissing the sheet mutes nothing', (tester) async {
      await pumpRow(tester, WeftStores.inMemory());

      await tester.tap(find.text('menu'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Mute…'));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      expect(find.text('Mute notifications'), findsNothing);
      expect(policyMuted(tester, LiveChatTile), isFalse);
      expect(chat(tester, LiveChatTile).muted, isFalse);
      expect(mutedGlyph, findsNothing);
    });
  });

  group('the mute sheet', () {
    Future<void> pumpSheet(
      WidgetTester tester, {
      Size size = const Size(412, 800),
      WeftSurface surface = WeftSurface.touch,
      WeftGoldenVariant variant = weftGoldenBaseline,
      WeftThemeMode mode = WeftThemeMode.dark,
    }) async {
      await pumpWeft(
        tester,
        Builder(
          builder: (context) => Material(
            child: TextButton(
              onPressed: () => showMuteSheet(context),
              child: const Text('open'),
            ),
          ),
        ),
        size: size,
        surface: surface,
        variant: variant,
        mode: mode,
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    testWidgets('fits on a phone at twice the text size', (tester) async {
      await pumpSheet(
        tester,
        size: const Size(360, 740),
        variant: const WeftGoldenVariant(name: 'large', textScale: 2.0),
        mode: WeftThemeMode.light,
      );
      expect(tester.takeException(), isNull);
      expect(find.text('Until I turn it back on'), findsOneWidget);
      // The last choice is reachable, not cut off below the screen.
      await tester.ensureVisible(find.text('Until I turn it back on'));
      expect(find.text('For 1 week'), findsOneWidget);
    });

    testWidgets('lists the lengths from shortest to longest', (tester) async {
      await pumpSheet(tester);
      final rows = [
        'For 1 hour',
        'For 8 hours',
        'For 1 day',
        'For 1 week',
        'Until I turn it back on',
      ];
      final tops = [for (final r in rows) tester.getTopLeft(find.text(r)).dy];
      for (var i = 1; i < tops.length; i++) {
        expect(tops[i], greaterThan(tops[i - 1]), reason: rows[i]);
      }
    });

    testWidgets('opens as a panel on the Mac', (tester) async {
      await pumpSheet(
        tester,
        size: const Size(1400, 900),
        surface: WeftSurface.mac,
      );
      expect(tester.takeException(), isNull);
      expect(find.text('For 1 hour'), findsOneWidget);
      expect(find.bySemanticsLabel('Mute notifications'), findsOneWidget);
    });

    testWidgets('speaks Arabic, right to left', (tester) async {
      await pumpSheet(
        tester,
        variant: const WeftGoldenVariant(name: 'rtl', locale: Locale('ar')),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('كتم الإشعارات'), findsOneWidget);
      expect(
        Directionality.of(tester.element(find.text('لمدة ساعة'))),
        TextDirection.rtl,
      );
    });
  });

  group('the selection bar', () {
    Future<void> pumpBar(WidgetTester tester) => pumpWeft(
      tester,
      Consumer(
        builder: (context, ref, _) {
          final chats = ref.watch(chatsProvider).value ?? const <Chat>[];
          final anna = chats.where((c) => c.id == chatId).firstOrNull;
          if (anna == null) return const SizedBox();
          return Material(
            child: Column(
              children: [
                InboxSelectionBar(selected: const {chatId}, visible: [anna]),
                LiveChatTile(chat: anna, onTap: () {}),
              ],
            ),
          );
        },
      ),
      size: const Size(412, 800),
      stores: WeftStores.inMemory(),
    );

    testWidgets('asks how long before muting the selection', (tester) async {
      await pumpBar(tester);

      await tester.tap(find.byTooltip('Mute'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('For 1 hour'));
      await tester.pumpAndSettle();

      expect(policyMuted(tester, LiveChatTile), isTrue);
      expect(chat(tester, LiveChatTile).muted, isFalse);
      await tester.pump(const Duration(hours: 1));
      expect(policyMuted(tester, LiveChatTile), isFalse);
    });
  });

  group('the profile', () {
    Future<void> pumpProfile(WidgetTester tester, WeftStores stores) =>
        pumpWeft(
          tester,
          const ContactProfileScreen(chatId: chatId),
          size: const Size(412, 1400),
          stores: stores,
        );

    testWidgets('offers Unmute, which lifts the timed mute', (tester) async {
      await pumpProfile(tester, mutedForAnHour());
      expect(find.text('Mute'), findsNothing);

      await tester.tap(find.text('Unmute'));
      await tester.pumpAndSettle();

      expect(policyMuted(tester, ContactProfileScreen), isFalse);
      expect(chat(tester, ContactProfileScreen).muted, isFalse);
      expect(find.text('Mute'), findsOneWidget);
    });

    testWidgets('Mute asks how long, and For 1 hour lasts an hour', (
      tester,
    ) async {
      await pumpProfile(tester, WeftStores.inMemory());

      await tester.tap(find.text('Mute'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('For 1 hour'));
      await tester.pumpAndSettle();

      expect(policyMuted(tester, ContactProfileScreen), isTrue);
      expect(chat(tester, ContactProfileScreen).muted, isFalse);
      expect(find.text('Unmute'), findsOneWidget);

      await tester.pump(const Duration(hours: 1));
      expect(find.text('Mute'), findsOneWidget);
    });

    testWidgets('offers Mute again once the hour is up', (tester) async {
      await pumpProfile(tester, mutedForAnHour());
      expect(find.text('Unmute'), findsOneWidget);

      await tester.pump(const Duration(hours: 1));
      expect(find.text('Unmute'), findsNothing);
      expect(find.text('Mute'), findsOneWidget);
    });
  });
}

class _MuteRecorder extends DemoChatRepository {
  final List<String> mutedOnServer = [];

  @override
  Future<void> setMuted(String chatId, {required bool muted}) async {
    mutedOnServer.add(chatId);
  }
}
