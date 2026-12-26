import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/notification_providers.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/snooze.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/inbox/inbox_shell.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_notify/weft_notify.dart';
import 'package:weft_store/weft_store.dart';
import 'package:weft_sync/weft_sync.dart';

import 'support/attachment_fixtures.dart';
import 'support/golden_harness.dart';

/// Snooze: a chat out of the inbox and quiet until a chosen time, then back on
/// top of it, marked, with its notifications on again.
void main() {
  group('presets', () {
    test('on a Friday morning: an hour, this evening, tomorrow, Monday', () {
      final now = DateTime(2026, 12, 18, 10, 15);
      expect(snoozePresets(now), [
        (SnoozePreset.oneHour, DateTime(2026, 12, 18, 11, 15)),
        (SnoozePreset.thisEvening, DateTime(2026, 12, 18, 18)),
        (SnoozePreset.tomorrowMorning, DateTime(2026, 12, 19, 8)),
        (SnoozePreset.nextWeek, DateTime(2026, 12, 21, 8)),
      ]);
    });

    test('no "this evening" once the evening is within the hour', () {
      final presets = snoozePresets(DateTime(2026, 12, 18, 17, 30));
      expect(
        presets.map((p) => p.$1),
        isNot(contains(SnoozePreset.thisEvening)),
      );
    });

    test('next week from a Monday is the Monday after', () {
      final presets = snoozePresets(DateTime(2026, 12, 21, 9));
      expect(presets.last, (SnoozePreset.nextWeek, DateTime(2026, 12, 28, 8)));
    });

    test('a snooze is a synced setting', () {
      expect(
        SyncPolicy.syncsSetting('${WeftSettings.snoozePrefix}!a:example.org'),
        isTrue,
      );
    });
  });

  group('the inbox', () {
    WeftMessage message(String room, DateTime at) => WeftMessage(
      eventId: '\$$room',
      roomId: room,
      network: ChatNetwork.whatsapp,
      senderId: '@them:example.org',
      senderName: 'Them',
      timestamp: at,
      kind: MessageKind.text,
      isOwn: false,
      body: 'hi',
    );

    Chat chat(String id, DateTime at, {int unread = 0}) => Chat(
      id: id,
      title: id,
      sources: [ChatSource(roomId: id, network: ChatNetwork.whatsapp)],
      lastMessage: message(id, at),
      unreadCount: unread,
    );

    late WeftStores stores;
    late StubChatRepository repository;

    /// A container over [chats], kept alive the way the inbox keeps it.
    Future<ProviderContainer> start(
      WidgetTester tester,
      List<Chat> chats,
    ) async {
      stores = WeftStores.inMemory();
      repository = StubChatRepository();
      final container = ProviderContainer(
        overrides: [
          storesProvider.overrideWithValue(stores),
          chatRepositoryProvider.overrideWithValue(repository),
          chatsProvider.overrideWith((ref) => Stream.value(chats)),
        ],
      );
      addTearDown(() {
        container.dispose();
        repository.dispose();
        stores.dispose();
      });
      container
        ..listen(visibleChatsProvider, (_, _) {})
        ..listen(unreadByNetworkProvider, (_, _) {});
      await tester.pump();
      return container;
    }

    List<String> visible(ProviderContainer c) => [
      for (final chat in c.read(visibleChatsProvider)) chat.id,
    ];

    testWidgets('a snoozed chat leaves the inbox, and comes back on top', (
      tester,
    ) async {
      final now = clock.now();
      final container = await start(tester, [
        chat('!busy', now.subtract(const Duration(minutes: 1)), unread: 4),
        chat('!quiet', now.subtract(const Duration(hours: 1))),
      ]);
      expect(visible(container), ['!busy', '!quiet']);

      snoozeChatsIn(container, ['!busy'], now.add(const Duration(hours: 1)));
      expect(visible(container), ['!quiet']);
      // Out of the badge too.
      expect(
        container.read(unreadByNetworkProvider).values.fold(0, (a, b) => a + b),
        0,
      );

      // Into the snoozed view, the only chat there.
      container.read(showSnoozedProvider.notifier).toggle();
      expect(visible(container), ['!busy']);
      container.read(showSnoozedProvider.notifier).toggle();

      await tester.pump(const Duration(minutes: 59));
      expect(visible(container), ['!quiet']);

      await tester.pump(const Duration(minutes: 1));
      expect(visible(container), ['!busy', '!quiet']);
      expect(container.read(snoozeViewProvider).returned, contains('!busy'));
    });

    testWidgets('a chat back from snooze sorts above newer activity', (
      tester,
    ) async {
      final now = clock.now();
      final container = await start(tester, [
        chat('!old', now.subtract(const Duration(days: 2))),
        // A message arrives during the snooze: still not back early, and
        // after it the snoozed chat still comes back above it.
        chat('!new', now.add(const Duration(minutes: 30))),
      ]);
      snoozeChatsIn(container, ['!old'], now.add(const Duration(hours: 1)));
      expect(visible(container), ['!new']);
      await tester.pump(const Duration(hours: 1));
      expect(visible(container), ['!old', '!new']);
    });

    testWidgets('opening a chat back from snooze drops the mark', (
      tester,
    ) async {
      final now = clock.now();
      final container = await start(tester, [chat('!a', now)]);
      snoozeChatsIn(container, ['!a'], now.add(const Duration(minutes: 5)));
      await tester.pump(const Duration(minutes: 5));
      expect(container.read(snoozeViewProvider).returned, contains('!a'));

      container.read(selectedChatProvider.notifier).select('!a');
      expect(container.read(snoozeViewProvider).returned, isEmpty);
      expect(readSnoozes(stores.settings), isEmpty);
      container.dispose();
    });

    testWidgets('notifications stay off for the snooze, and only for it', (
      tester,
    ) async {
      // To the millisecond, as a mute is stored.
      final now = DateTime.fromMillisecondsSinceEpoch(
        clock.now().millisecondsSinceEpoch,
      );
      final until = now.add(const Duration(hours: 2));
      final container = await start(tester, [chat('!a', now), chat('!b', now)]);
      // !b was already muted for a week; a shorter snooze leaves that alone.
      container
          .read(notificationPolicyProvider.notifier)
          .muteChat('!b', until: now.add(const Duration(days: 7)));

      snoozeChatsIn(container, ['!a', '!b'], until);
      ChatNotificationOverride of(String id) =>
          container.read(notificationPolicyProvider).overrideFor(id);
      expect(of('!a').isMutedAt(now), isTrue);
      expect(of('!a').isMutedAt(until), isFalse, reason: 'back on at the end');
      expect(of('!b').mutedUntil, now.add(const Duration(days: 7)).toUtc());

      unsnoozeChatsIn(container, ['!a', '!b']);
      expect(visible(container), unorderedEquals(['!a', '!b']));
      expect(of('!a').isMutedAt(now), isFalse);
      expect(of('!b').isMutedAt(now), isTrue, reason: 'the week is theirs');
      container.dispose();
    });
  });

  group('the menu', () {
    const chatId = 'merged:anna';

    Future<void> pumpInbox(WidgetTester tester, WeftStores stores) => pumpWeft(
      tester,
      Consumer(
        builder: (context, ref, _) {
          final chats = ref.watch(visibleChatsProvider);
          final anna = ref
              .watch(chatsProvider)
              .value
              ?.where((c) => c.id == chatId)
              .firstOrNull;
          return Scaffold(
            body: Column(
              children: [
                Text(
                  'rows: ${chats.any((c) => c.id == chatId) ? 'anna' : '-'}',
                ),
                if (anna != null)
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
      size: const Size(412, 800),
      stores: stores,
    );

    testWidgets(
      'Snooze… in 1 hour takes the chat out, Unsnooze brings it back',
      (tester) async {
        final stores = WeftStores.inMemory();
        addTearDown(stores.dispose);
        await pumpInbox(tester, stores);
        expect(find.text('rows: anna'), findsOneWidget);

        await tester.tap(find.text('menu'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Snooze…'));
        await tester.pumpAndSettle();
        expect(find.text('Snooze until'), findsOneWidget);
        await tester.tap(find.text('In 1 hour'));
        await tester.pumpAndSettle();

        expect(find.text('rows: -'), findsOneWidget);
        expect(find.textContaining('Snoozed until'), findsOneWidget);
        expect(readSnoozes(stores.settings).keys, [chatId]);

        await tester.tap(find.text('menu'));
        await tester.pumpAndSettle();
        expect(find.text('Snooze…'), findsNothing);
        await tester.tap(find.text('Unsnooze'));
        await tester.pumpAndSettle();
        expect(find.text('rows: anna'), findsOneWidget);
        expect(readSnoozes(stores.settings), isEmpty);
      },
    );

    testWidgets('a row back from snooze is marked, for a while', (
      tester,
    ) async {
      final stores = WeftStores.inMemory()
        ..settings.setString(
          '${WeftSettings.snoozePrefix}$chatId',
          '{"until": ${clock.now().subtract(const Duration(minutes: 1)).millisecondsSinceEpoch}}',
        );
      addTearDown(stores.dispose);
      await pumpWeft(
        tester,
        Consumer(
          builder: (context, ref, _) {
            final anna = ref
                .watch(chatsProvider)
                .value
                ?.where((c) => c.id == chatId)
                .firstOrNull;
            return Material(
              child: anna == null
                  ? const SizedBox()
                  : LiveChatTile(chat: anna, onTap: () {}),
            );
          },
        ),
        size: const Size(412, 200),
        stores: stores,
      );
      expect(find.byTooltip('Back from snooze'), findsOneWidget);
    });
  });
}
