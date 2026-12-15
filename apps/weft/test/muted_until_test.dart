import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/chat_mute.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/chat/chat_view.dart';
import 'package:weft/features/chat/rich_text_view.dart';
import 'package:weft/features/contact/contact_profile.dart';
import 'package:weft/features/inbox/inbox_shell.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_notify/weft_notify.dart';
import 'package:weft_store/weft_store.dart';

import 'support/golden_harness.dart';

/// A chat muted for a while says until when.
///
/// "Mute for 1 hour / 8 hours / 1 week" is Sennit's own mute with an end, but
/// nothing showed the end: the profile said "Unmute" and the bar a bell-off
/// glyph, so finding out whether a mute was about to lapse meant opening
/// Settings ▸ Notifications ▸ Muted chats. The profile now has a line under
/// its actions, and the glyph's tooltip and screen-reader label name the time —
/// in the open chat's bar, and on the chat's row in the inbox and Mac sidebar.
void main() {
  const chatId = 'merged:anna';
  final en = lookupAppL10n(const Locale('en'));
  final de = lookupAppL10n(const Locale('de'));

  setUp(clearMessageDocumentCache);

  group('mutedUntilLabel', () {
    final now = DateTime(2026, 12, 14, 9, 5);

    test('names only the time for a mute that ends today', () {
      expect(
        mutedUntilLabel(en, DateTime(2026, 12, 14, 15, 30), now: now),
        'Muted until 15:30',
      );
      expect(
        mutedUntilLabel(de, DateTime(2026, 12, 14, 15, 30), now: now),
        'Stumm bis 15:30',
      );
    });

    test('names the day too for a mute that ends on another day', () {
      final label = mutedUntilLabel(en, DateTime(2026, 12, 21, 9, 5), now: now);
      expect(label, startsWith('Muted until '));
      expect(label, contains('21'));
      expect(label, contains('09:05'));
    });
  });

  /// Stores holding a timed mute of [length] on the chat, as the mute sheet
  /// writes it. Built inside the test, where `clock` is the test's fake one.
  WeftStores mutedFor(Duration length) =>
      WeftStores.inMemory()
        ..settings.setJson(
          WeftSettings.notifyPolicy,
          NotificationPolicy()
              .muteChat(chatId, until: clock.now().add(length))
              .toJson(),
        );

  group('the profile', () {
    final line = find.byKey(const ValueKey('profile-muted-until'));

    Future<void> pumpProfile(
      WidgetTester tester,
      WeftStores stores, {
      WeftGoldenVariant variant = weftGoldenBaseline,
    }) => pumpWeft(
      tester,
      const ContactProfileScreen(chatId: chatId),
      size: const Size(412, 1400),
      stores: stores,
      variant: variant,
    );

    testWidgets('says when an hour-long mute ends, and drops it after', (
      tester,
    ) async {
      final until = clock.now().add(const Duration(hours: 1));
      await pumpProfile(tester, mutedFor(const Duration(hours: 1)));

      expect(line, findsOneWidget);
      expect(find.text(mutedUntilLabel(en, until)), findsOneWidget);

      await tester.pump(const Duration(hours: 1));
      expect(line, findsNothing);
      expect(find.text('Mute'), findsOneWidget);
    });

    testWidgets('says nothing for a chat that is not muted', (tester) async {
      await pumpProfile(tester, WeftStores.inMemory());
      expect(line, findsNothing);
    });

    testWidgets('says nothing for a mute with no end', (tester) async {
      await pumpProfile(tester, WeftStores.inMemory());

      await tester.tap(find.text('Mute'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Until I turn it back on'));
      await tester.pumpAndSettle();

      expect(find.text('Unmute'), findsOneWidget);
      expect(line, findsNothing);
    });

    testWidgets('appears as soon as a timed mute is chosen', (tester) async {
      await pumpProfile(tester, WeftStores.inMemory());

      await tester.tap(find.text('Mute'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('For 8 hours'));
      await tester.pumpAndSettle();

      expect(line, findsOneWidget);
      await tester.tap(find.text('Unmute'));
      await tester.pumpAndSettle();
      expect(line, findsNothing);
    });

    testWidgets('fits at twice the text size, in German', (tester) async {
      await pumpProfile(
        tester,
        mutedFor(const Duration(days: 7)),
        variant: const WeftGoldenVariant(
          name: 'de_large',
          locale: Locale('de'),
          textScale: 2,
        ),
      );
      expect(line, findsOneWidget);
      expect(tester.widget<Text>(line).data, startsWith('Stumm bis '));
      expect(tester.takeException(), isNull);
    });
  });

  group("the bar's muted glyph", () {
    Future<void> pumpChat(WidgetTester tester, WeftStores stores) async {
      await pumpWeft(
        tester,
        const ChatView(chatId: chatId),
        size: const Size(412, 800),
        stores: stores,
      );
      await tester.pumpAndSettle(const Duration(milliseconds: 50));
    }

    testWidgets('tells a timed mute\'s end to the tooltip and screen reader', (
      tester,
    ) async {
      final until = clock.now().add(const Duration(hours: 8));
      await pumpChat(tester, mutedFor(const Duration(hours: 8)));

      final label = mutedUntilLabel(en, until);
      final glyph = find.byIcon(Icons.notifications_off_rounded);
      expect(glyph, findsOneWidget);
      expect(tester.widget<Icon>(glyph).semanticLabel, label);
      expect(
        tester
            .widget<Tooltip>(
              find.ancestor(of: glyph, matching: find.byType(Tooltip)).first,
            )
            .message,
        label,
      );
    });

    testWidgets('says just "muted" for a mute with no end', (tester) async {
      await pumpChat(tester, WeftStores.inMemory());

      await tester.tap(find.byIcon(Icons.more_vert));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Mute…'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Until I turn it back on'));
      await tester.pumpAndSettle();

      final glyph = find.byIcon(Icons.notifications_off_rounded);
      expect(tester.widget<Icon>(glyph).semanticLabel, en.chatTileMuted);
    });
  });
  group("the inbox row", () {
    final glyph = find.byIcon(Icons.notifications_off_rounded);

    Future<void> pumpRow(
      WidgetTester tester,
      WeftStores stores, {
      WeftSurface surface = WeftSurface.touch,
      WeftGoldenVariant variant = weftGoldenBaseline,
    }) => pumpWeft(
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
                  onPressed: () => muteChatFor(ref, chatId, duration: null),
                  child: const Text('mute on server'),
                ),
              ],
            ),
          );
        },
      ),
      size: const Size(412, 600),
      stores: stores,
      surface: surface,
      variant: variant,
    );

    String rowLabel(WidgetTester tester) =>
        tester.getSemantics(find.byType(ChatTile)).label;

    String tooltip(WidgetTester tester) => tester
        .widget<Tooltip>(
          find.ancestor(of: glyph, matching: find.byType(Tooltip)).first,
        )
        .message!;

    for (final surface in [WeftSurface.touch, WeftSurface.mac]) {
      testWidgets("names a timed mute's end to the screen reader and tooltip "
          '(${surface.name})', (tester) async {
        final until = clock.now().add(const Duration(hours: 8));
        await pumpRow(
          tester,
          mutedFor(const Duration(hours: 8)),
          surface: surface,
        );

        final label = mutedUntilLabel(en, until);
        expect(glyph, findsOneWidget);
        expect(rowLabel(tester), contains(label));
        expect(tooltip(tester), label);

        // Gone with the mute, rather than naming a time already past.
        await tester.pump(const Duration(hours: 8));
        expect(glyph, findsNothing);
        expect(rowLabel(tester), isNot(contains(label)));
        expect(rowLabel(tester), isNot(contains(en.chatTileMuted)));
      });
    }

    testWidgets('names the day for a week-long mute, in German', (
      tester,
    ) async {
      final until = clock.now().add(const Duration(days: 7));
      await pumpRow(
        tester,
        mutedFor(const Duration(days: 7)),
        variant: const WeftGoldenVariant(
          name: 'de_large',
          locale: Locale('de'),
          textScale: 2,
        ),
      );

      final label = mutedUntilLabel(de, until);
      expect(label, startsWith('Stumm bis '));
      expect(rowLabel(tester), contains(label));
      expect(tester.takeException(), isNull);
    });

    testWidgets('says just "muted" once the server mutes it too', (
      tester,
    ) async {
      await pumpRow(tester, mutedFor(const Duration(hours: 1)));
      expect(rowLabel(tester), contains('Muted until'));

      // The push rule has no end and outlasts the hour laid under it.
      await tester.tap(find.text('mute on server'));
      await tester.pumpAndSettle();

      expect(glyph, findsOneWidget);
      expect(rowLabel(tester), isNot(contains('Muted until')));
      expect(rowLabel(tester), contains(en.chatTileMuted));
      expect(tooltip(tester), en.chatTileMuted);
    });

    testWidgets('says nothing about muting for a chat muted nowhere', (
      tester,
    ) async {
      await pumpRow(tester, WeftStores.inMemory());
      expect(glyph, findsNothing);
      expect(rowLabel(tester), isNot(contains(en.chatTileMuted)));
    });
  });
}
