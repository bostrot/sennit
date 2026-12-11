import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/settings/muted_chats_screen.dart';
import 'package:weft/features/settings/notifications_screen.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_notify/weft_notify.dart';
import 'package:weft_store/weft_store.dart';

import '../support/golden_harness.dart';

/// Goldens for muted chats: the one row notification settings show for them,
/// and the page that lists them.
///
/// The settings frame is a claim about length: however many chats are muted,
/// the row is one line and push follows it. The page frame shows the search
/// field a long list gets, every chat with its Unmute, and in Arabic that the
/// whole page mirrors.
void main() {
  setUpAll(loadGoldenFonts);

  // Indefinite mutes only: a timed one says how long is left, which a golden
  // would read off the wall clock.
  const muted = [
    'merged:anna',
    '!konrad_wa_room:example.org',
    '!sofia_tg_room:example.org',
    '!isabella_tg_room:example.org',
    'merged:michael',
    '!david_wa_room:example.org',
    '!alex_sl_room:example.org',
    '!emma_sg_room:example.org',
    '!design_room:example.org',
  ];

  WeftStores stores() {
    final stores = WeftStores.inMemory();
    addTearDown(stores.dispose);
    var policy = NotificationPolicy();
    for (final id in muted) {
      policy = policy.muteChat(id);
    }
    stores.settings.setJson(WeftSettings.notifyPolicy, policy.toJson());
    return stores;
  }

  Future<void> both(
    WidgetTester tester,
    String name,
    Widget Function(Key key) build, {
    required Size size,
    WeftGoldenVariant variant = weftGoldenBaseline,
  }) async {
    for (final (mode, suffix) in const [
      (WeftThemeMode.dark, 'dark'),
      (WeftThemeMode.light, 'light'),
    ]) {
      await pumpWeft(
        tester,
        build(ValueKey('${variant.name}_$suffix')),
        size: size,
        mode: mode,
        variant: variant,
        stores: stores(),
      );
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('muted_chats_${name}_${variant.name}_$suffix.png'),
      );
    }
  }

  testWidgets('notification settings show one row, both themes', (
    tester,
  ) async {
    await both(
      tester,
      'settings',
      (key) => NotificationsScreen(key: key),
      size: const Size(620, 2600),
    );
  });

  testWidgets('the page lists every muted chat, both themes', (tester) async {
    await both(
      tester,
      'page',
      (key) => MutedChatsScreen(key: key),
      size: const Size(620, 1180),
    );
  });

  testWidgets('the page mirrors in Arabic', (tester) async {
    await both(
      tester,
      'page',
      (key) => MutedChatsScreen(key: key),
      size: const Size(620, 1180),
      variant: weftAccessibilityVariants.firstWhere((v) => v.name == 'rtl'),
    );
  });
}
