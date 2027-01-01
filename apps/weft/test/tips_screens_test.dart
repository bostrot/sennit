import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/settings_paths.dart';
import 'package:weft/app/attention_providers.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/praise.dart';
import 'package:weft/app/pro_badge.dart';
import 'package:weft/app/tip_providers.dart';
import 'package:weft/features/inbox/inbox_notes.dart';
import 'package:weft/features/settings/settings_screen.dart';
import 'package:weft/features/tips/discover_page.dart';
import 'package:weft/features/tips/tip_card.dart';
import 'package:weft/services/billing/entitlements.dart';
import 'package:weft/services/review/review_prompt.dart';
import 'package:weft/services/tips/attention.dart';
import 'package:weft/services/tips/tip.dart';
import 'package:weft/services/tips/tip_log.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_notify/weft_notify.dart';
import 'package:weft_store/weft_store.dart';

import 'support/attention_scene.dart';
import 'support/golden_harness.dart';
import 'support/phone_density.dart';

/// What the queue looks like: the moment it waits for in the chat list, the
/// card and its answers, and the Discover page in every design.
void main() {
  setUpAll(loadGoldenFonts);

  late AttentionScene scene;
  setUp(() {
    reviewSessionHadError = false;
    scene = AttentionScene()
      ..settled()
      ..open()
      ..starred();
  });

  TipLog log() => TipLog(scene.settings, () => scene.now);
  final card = find.byType(TipCard);
  const rest = Duration(seconds: 3);

  /// Takes the timers down with the tree.
  Future<void> leave(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 10));
  }

  Widget list({Widget? below}) => Scaffold(
    body: Column(
      children: [
        InboxNotes(onSignIn: (_) {}),
        ?below,
      ],
    ),
  );

  group('in the chat list', () {
    testWidgets('a card comes after three seconds at rest', (tester) async {
      await scene.pump(tester, list());
      await tester.pump(const Duration(milliseconds: 2600));
      expect(card, findsNothing);
      await tester.pump(const Duration(milliseconds: 200));
      expect(card, findsOneWidget);
      await leave(tester);
    });

    testWidgets('not while something is in front, and the wait begins again', (
      tester,
    ) async {
      await scene.pump(tester, list());
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      unawaited(
        navigator.push(
          MaterialPageRoute<void>(builder: (_) => const Scaffold()),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 20));
      expect(scene.settings.getInt(WeftSettings.attentionLastMs), isNull);
      navigator.pop();
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      expect(card, findsNothing);
      await tester.pump(const Duration(seconds: 2));
      expect(card, findsOneWidget);
      await leave(tester);
    });

    testWidgets('not over half a sentence, later when it is gone', (
      tester,
    ) async {
      final text = TextEditingController();
      addTearDown(text.dispose);
      await scene.pump(
        tester,
        list(below: TextField(controller: text, autofocus: true)),
      );
      text.text = 'half a sen';
      await tester.pump(rest);
      expect(card, findsNothing);
      text.clear();
      await tester.pump(const Duration(seconds: 29));
      expect(card, findsNothing);
      await tester.pump(const Duration(seconds: 2));
      expect(card, findsOneWidget);
      await leave(tester);
    });

    testWidgets('the store is asked on coming back, not at the start', (
      tester,
    ) async {
      scene.store = ReviewStore.play;
      scene.settings.setBool(WeftSettings.tipsEnabled, value: false);
      await scene.pump(tester, list());
      await tester.pump(rest);
      expect(scene.ratings, 0);
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      unawaited(
        navigator.push(
          MaterialPageRoute<void>(builder: (_) => const Scaffold()),
        ),
      );
      await tester.pumpAndSettle();
      navigator.pop();
      await tester.pumpAndSettle();
      await tester.pump(rest);
      expect(scene.ratings, 1);
      await leave(tester);
    });

    testWidgets('the statistics question is asked when it is its turn', (
      tester,
    ) async {
      scene.settings.setBool(WeftSettings.usageStatsAsked, value: false);
      await scene.pump(tester, list());
      await tester.pump(rest);
      expect(scene.statistics, 1);
      expect(card, findsNothing);
      await leave(tester);
    });

    testWidgets('the older notes keep their looks and take their turn', (
      tester,
    ) async {
      scene.design = true;
      await scene.pump(tester, list());
      expect(find.byType(DesignNote), findsNothing);
      await tester.pump(rest);
      expect(find.byType(DesignNote), findsOneWidget);
      await tester.tap(
        find.descendant(
          of: find.byType(DesignNote),
          matching: find.byType(IconButton),
        ),
      );
      await tester.pump();
      expect(find.byType(DesignNote), findsNothing);
      // Closing it is not the moment for the next one.
      await tester.pump(const Duration(minutes: 5));
      expect(card, findsNothing);
      await leave(tester);
    });
  });

  group('the card', () {
    Future<ProviderContainer> show(WidgetTester tester, Tip tip) async {
      // Every other one was there already, a while ago.
      final before = TipLog(
        scene.settings,
        () => scene.now.subtract(const Duration(days: 40)),
      );
      for (final other in Tip.values) {
        if (other == tip) continue;
        before
          ..shown(other, pro: false)
          ..done(other);
      }
      final container = await scene.pump(tester, list());
      await tester.pump(rest);
      expect(
        container.read(attentionProvider),
        AttentionCard(AttentionKind.tip, tip: tip.name),
      );
      return container;
    }

    void wokenAtNight() => scene.settings.setJson(WeftSettings.tipSignNights, {
      'at': [
        for (var i = 1; i < 6; i++)
          scene.now.subtract(Duration(days: i)).millisecondsSinceEpoch,
      ],
    });

    testWidgets('"Not now" puts it off', (tester) async {
      await show(tester, Tip.appLock);
      await tester.tap(find.byKey(TipCard.laterKey));
      await tester.pump();
      expect(card, findsNothing);
      expect(log().of(Tip.appLock)?.answer, TipAnswer.later);
      expect(log().enabled, isTrue);
      await leave(tester);
    });

    testWidgets('"No more tips" stops them and says where they are', (
      tester,
    ) async {
      await show(tester, Tip.appLock);
      await tester.tap(find.byKey(TipCard.stopKey));
      await tester.pump(const Duration(milliseconds: 300));
      expect(card, findsNothing);
      expect(log().enabled, isFalse);
      final l10n = lookupAppL10n(const Locale('en'));
      expect(
        find.text(l10n.tipNoMoreDone(SettingsPaths.discover(l10n))),
        findsOneWidget,
      );
      await leave(tester);
    });

    testWidgets('one tap turns quiet hours on', (tester) async {
      wokenAtNight();
      final container = await show(tester, Tip.quietHours);
      expect(find.textContaining('22:00'), findsOneWidget);
      await tester.tap(find.byKey(TipCard.actionKey));
      await tester.pump(const Duration(milliseconds: 300));
      expect(card, findsNothing);
      expect(
        container.read(tipCasesProvider)[Tip.quietHours]!.use,
        TipUse.used,
      );
      expect(log().of(Tip.quietHours)?.answer, TipAnswer.done);
      await leave(tester);
    });

    testWidgets('a page is opened for what needs one', (tester) async {
      await show(tester, Tip.appLock);
      expect(find.byType(ProBadge), findsNothing);
      await tester.tap(find.byKey(TipCard.actionKey));
      await tester.pumpAndSettle();
      expect(find.text('page: lock'), findsOneWidget);
      expect(log().of(Tip.appLock)?.answer, TipAnswer.done);
      await leave(tester);
    });

    testWidgets('two chats of one person lead to the merged chats', (
      tester,
    ) async {
      scene.mergeable = true;
      await show(tester, Tip.mergedChats);
      await tester.tap(find.byKey(TipCard.actionKey));
      await tester.pumpAndSettle();
      expect(find.text('page: merge'), findsOneWidget);
      await leave(tester);
    });

    for (final (edition, page) in [
      (SennitEdition.store, 'pro'),
      (SennitEdition.community, 'models'),
    ]) {
      testWidgets('smarter search leads to $page in the ${edition.name} '
          'edition', (tester) async {
        scene.edition = edition;
        scene.settings.setInt(WeftSettings.tipSignSearches, 3);
        await show(tester, Tip.searchByMeaning);
        expect(
          find.byType(ProBadge),
          page == 'pro' ? findsOneWidget : findsNothing,
        );
        await tester.tap(find.byKey(TipCard.actionKey));
        await tester.pumpAndSettle();
        expect(find.text('page: $page'), findsOneWidget);
        await leave(tester);
      });
    }

    testWidgets('of the star has one quiet answer', (tester) async {
      scene.settings.remove(WeftSettings.starNote);
      await scene.pump(tester, list());
      await tester.pump(rest);
      expect(find.byType(StarCard), findsOneWidget);
      expect(find.byKey(TipCard.stopKey), findsNothing);
      await tester.tap(find.byKey(TipCard.laterKey));
      await tester.pump();
      expect(find.byType(StarCard), findsNothing);
      final star = StarLog(scene.settings, () => scene.now);
      expect(star.opened, isFalse);
      await leave(tester);
    });

    test('a store copy never leads to GitHub', () {
      expect(praisePageFor(ReviewStore.none).host, 'github.com');
      expect(praisePageFor(ReviewStore.play).host, 'play.google.com');
      expect(praisePageFor(ReviewStore.appStore).host, 'apps.apple.com');
    });
  });

  group('Discover', () {
    testWidgets('a switch stays in its place when it is used', (tester) async {
      final container = await scene.pump(
        tester,
        const DiscoverPage(),
        size: const Size(390, 3000),
      );
      Finder toggle() => find.descendant(
        of: find.byKey(const ValueKey(Tip.keepArchived)),
        matching: find.byType(Switch),
      );
      bool on() =>
          container.read(tipCasesProvider)[Tip.keepArchived]!.use ==
          TipUse.used;
      expect(on(), isFalse);
      await tester.tap(toggle());
      await tester.pumpAndSettle();
      expect(on(), isTrue);
      expect(tester.widget<Switch>(toggle()).value, isTrue);
      await tester.tap(toggle());
      await tester.pumpAndSettle();
      expect(on(), isFalse);

      await tester.tap(toggle());
      await tester.pumpAndSettle();
      await scene.pump(tester, const DiscoverPage());
      expect(toggle(), findsNothing, reason: 'in use the next time');
      await leave(tester);
    });

    testWidgets('its switch is "No more tips", both ways', (tester) async {
      log().enabled = false;
      await scene.pump(
        tester,
        const DiscoverPage(),
        size: const Size(390, 3000),
      );
      await tester.tap(find.byKey(const ValueKey('discover-tips-switch')));
      await tester.pumpAndSettle();
      expect(log().enabled, isTrue);
      await tester.tap(find.byKey(const ValueKey('discover-tips-switch')));
      await tester.pumpAndSettle();
      expect(log().enabled, isFalse);
      await leave(tester);
    });

    testWidgets('says so when everything is in use', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      scene.embeddings = null;
      for (final key in [
        WeftSettings.keepArchived,
        WeftSettings.syncEnabled,
        kAppLockEnabledKey,
      ]) {
        scene.settings.setBool(key, value: true);
      }
      final container = ProviderContainer(overrides: scene.overrides);
      addTearDown(container.dispose);
      await scene.pump(
        tester,
        ProviderScope(
          overrides: [
            tipCasesProvider.overrideWithValue({
              for (final tip in Tip.values)
                tip: const TipCase(use: TipUse.used, fits: true),
            }),
            discoverableTipsProvider.overrideWithValue(const []),
          ],
          child: const DiscoverPage(),
        ),
      );
      final l10n = lookupAppL10n(const Locale('en'));
      expect(find.text(l10n.discoverNothingLeft), findsOneWidget);
      debugDefaultTargetPlatformOverride = null;
      await leave(tester);
    });

    for (final (name, size, surface) in [
      ('a desktop', const Size(1200, 2600), WeftSurface.mac),
      ('a tablet', const Size(820, 2600), WeftSurface.touch),
    ]) {
      testWidgets('on $name the entries have room', (tester) async {
        await scene.pump(
          tester,
          const DiscoverPage(),
          size: size,
          surface: surface,
        );
        final entries = [
          for (final tip in Tip.values)
            if (find.byKey(ValueKey(tip)).evaluate().isNotEmpty)
              tester.getRect(find.byKey(ValueKey(tip))),
        ];
        expect(entries.length, greaterThan(3));
        for (final (index, entry) in entries.indexed) {
          expect(entry.height, greaterThanOrEqualTo(88));
          expect(entry.width, lessThanOrEqualTo(760));
          if (index > 0) {
            expect(
              entry.top - entries[index - 1].bottom,
              greaterThanOrEqualTo(WeftSpace.md),
            );
          }
        }
        await leave(tester);
      });
    }
  });

  group('in Settings', () {
    for (final store in ReviewStore.values) {
      testWidgets('where to say something nice: ${store.name}', (tester) async {
        await pumpWeft(
          tester,
          ProviderScope(
            overrides: [praiseStoreProvider.overrideWithValue(store)],
            child: SettingsPage.help.screen,
          ),
          size: const Size(500, 5000),
          stores: scene.stores,
        );
        final l10n = lookupAppL10n(const Locale('en'));
        final direct = store == ReviewStore.none;
        expect(
          find.text(l10n.settingsStarTitle),
          direct ? findsOneWidget : findsNothing,
        );
        expect(
          find.text(l10n.settingsRateTitle),
          direct ? findsNothing : findsOneWidget,
        );
      });
    }

    testWidgets('Discover is on the start page', (tester) async {
      await pumpWeft(
        tester,
        const SettingsScreen(),
        size: const Size(500, 5000),
        stores: scene.stores,
      );
      await tester.tap(
        find.byKey(const ValueKey('settings-entry-tips/discover')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(DiscoverPage), findsOneWidget);
    });

    testWidgets('the search finds the switch', (tester) async {
      await pumpWeft(
        tester,
        const SettingsScreen(),
        size: const Size(500, 5000),
        stores: scene.stores,
      );
      final l10n = lookupAppL10n(const Locale('en'));
      await tester.enterText(
        find.byType(TextField).first,
        l10n.discoverTipsSwitch,
      );
      await tester.pumpAndSettle();
      expect(find.text(l10n.discoverTipsSwitch), findsWidgets);
      await tester.tap(find.text(l10n.discoverTipsSwitch).last);
      await tester.pumpAndSettle();
      expect(find.byType(DiscoverPage), findsOneWidget);
    });
  });

  group('every design', () {
    /// All ten at once, which no account has.
    Widget cards() => Scaffold(
      body: SingleChildScrollView(
        child: Column(
          children: [
            for (final tip in Tip.values) TipCard(tip),
            const StarCard(),
          ],
        ),
      ),
    );

    void everything() {
      scene
        ..edition = SennitEdition.store
        ..mergeable = true
        ..otherDevice = true;
      scene.settings
        ..setInt(WeftSettings.tipSignSearches, 3)
        ..setJson(WeftSettings.notifyPolicy, NotificationPolicy().toJson());
    }

    for (final design in WeftDesign.values) {
      testWidgets('${design.id}: cards and page fit', (tester) async {
        everything();
        for (final (what, size, surface) in [
          ('a phone', const Size(390, 844), WeftSurface.touch),
          ('a small phone', const Size(320, 568), WeftSurface.touch),
          ('a tablet', const Size(820, 1180), WeftSurface.touch),
          ('a Mac', const Size(1200, 800), WeftSurface.mac),
        ]) {
          for (final mode in [WeftThemeMode.light, WeftThemeMode.dark]) {
            for (final variant in [
              weftGoldenBaseline,
              if (mode == WeftThemeMode.light) ...weftAccessibilityVariants,
            ]) {
              for (final (name, page) in [
                ('cards', cards()),
                ('page', const DiscoverPage()),
              ]) {
                await scene.pump(
                  tester,
                  page,
                  size: size,
                  design: design,
                  mode: mode,
                  surface: surface,
                  variant: variant,
                );
                expect(
                  tester.takeException(),
                  isNull,
                  reason: '$name on $what, ${mode.name}, ${variant.name}',
                );
              }
            }
          }
        }
        await leave(tester);
      });

      testWidgets('${design.id}: can be read, tapped and heard', (
        tester,
      ) async {
        everything();
        final semantics = tester.ensureSemantics();
        for (final mode in [WeftThemeMode.light, WeftThemeMode.dark]) {
          for (final page in [cards(), const DiscoverPage()]) {
            await scene.pump(
              tester,
              page,
              size: const Size(390, 3400),
              design: design,
              mode: mode,
            );
            await expectLater(
              tester,
              meetsGuideline(androidTapTargetGuideline),
            );
            await expectLater(
              tester,
              meetsGuideline(labeledTapTargetGuideline),
            );
            await atPhoneDensity(tester);
            await expectLater(tester, meetsGuideline(textContrastGuideline));
          }
        }
        semantics.dispose();
        await leave(tester);
      });
    }
  });
}
