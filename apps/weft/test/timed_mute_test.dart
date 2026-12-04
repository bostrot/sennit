import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/notification_providers.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/contact/contact_profile.dart';
import 'package:weft/features/inbox/inbox_shell.dart';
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

    testWidgets('a chat muted nowhere still offers Mute', (tester) async {
      await pumpRow(tester, WeftStores.inMemory());
      expect(mutedGlyph, findsNothing);

      await tester.tap(find.text('menu'));
      await tester.pumpAndSettle();
      expect(find.text('Unmute'), findsNothing);
      expect(find.text('Mute'), findsOneWidget);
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

    testWidgets('offers Mute again once the hour is up', (tester) async {
      await pumpProfile(tester, mutedForAnHour());
      expect(find.text('Unmute'), findsOneWidget);

      await tester.pump(const Duration(hours: 1));
      expect(find.text('Unmute'), findsNothing);
      expect(find.text('Mute'), findsOneWidget);
    });
  });
}
