import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/design_strings.dart';
import 'package:weft/app/settings.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/inbox/inbox_shell.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_store/weft_store.dart';

import '../support/golden_harness.dart';
import '../support/sample_chats.dart';

/// The sample chats as images, and without an overflow, a small target or
/// faint words wherever else they are seen.
enum _Page { inbox, account, chat, group, todos }

void main() {
  setUpAll(loadGoldenFonts);

  Future<void> pump(
    WidgetTester tester,
    _Page page, {
    Size size = const Size(390, 844),
    Brightness brightness = Brightness.light,
    String language = 'en',
    double textScale = 1,
    WeftDesign design = WeftDesign.clean,
    WeftSurface surface = WeftSurface.touch,
  }) async {
    tester.view
      ..physicalSize = size * 2
      ..devicePixelRatio = 2;
    tester.platformDispatcher.platformBrightnessTestValue = brightness;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    await applyGoldenLocale(Locale(language));
    final stores = WeftStores.inMemory()
      ..settings.setString(WeftSettings.design, design.id);
    addTearDown(stores.dispose);
    await tester.pumpWidget(
      ProviderScope(
        key: UniqueKey(),
        overrides: [
          storesProvider.overrideWithValue(stores),
          storesBootstrapProvider.overrideWith((ref) => stores),
        ],
        child: Consumer(
          builder: (context, ref, _) => MaterialApp(
            debugShowCheckedModeBanner: false,
            locale: Locale(language),
            localizationsDelegates: weftLocalizationsDelegates,
            supportedLocales: weftSupportedLocales,
            theme: ref
                .watch(appearanceProvider)
                .themeFor(brightness, surface: surface),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(textScale)),
              child: WeftDesignStringsScope(
                strings: weftDesignStringsFrom(context.l10n),
                child: child!,
              ),
            ),
            home: sampleChats((
              onLeave: () {},
              onCreate: () {},
              onSignIn: () {},
            ), clock: () => DateTime(2026, 3, 4, 15, 30)),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    Future<void> tap(Finder what) async {
      // The list only builds what is near the window.
      if (what.evaluate().isEmpty) {
        await tester.scrollUntilVisible(
          what,
          100,
          scrollable: find
              .descendant(
                of: find.byType(CustomScrollView).first,
                matching: find.byType(Scrollable),
              )
              .first,
        );
      }
      await tester.ensureVisible(what.first);
      await tester.pumpAndSettle();
      await tester.tap(what.first);
      await tester.pumpAndSettle();
    }

    Finder row(int i) => find.byWidgetPredicate(
      (w) => w is LiveChatTile && w.chat.isGroup == (i == 1),
    );
    switch (page) {
      case _Page.inbox:
        break;
      case _Page.account:
        await tap(find.byIcon(Icons.add_link_rounded));
      case _Page.chat:
        await tap(row(0));
      case _Page.group:
        await tap(row(1));
      case _Page.todos:
        await tap(find.byIcon(Icons.checklist_rounded));
    }
  }

  Future<void> matches(String name) => expectLater(
    find.byType(MaterialApp).first,
    matchesGoldenFile('sample_chats_$name.png'),
  );

  for (final page in _Page.values) {
    for (final brightness in Brightness.values) {
      testWidgets('${page.name} ${brightness.name}', (tester) async {
        await pump(tester, page, brightness: brightness);
        await matches('${page.name}_${brightness.name}');
      });
    }

    testWidgets('${page.name} fits everywhere', (tester) async {
      for (final design in WeftDesign.offered) {
        for (final (what, size, scale, language, surface) in const [
          ('small', Size(320, 568), 1.0, 'de', WeftSurface.touch),
          ('small, large text', Size(360, 640), 2.0, 'de', WeftSurface.touch),
          ('right to left', Size(390, 844), 1.3, 'ar', WeftSurface.touch),
          ('landscape', Size(844, 390), 1.0, 'fr', WeftSurface.touch),
          ('tablet', Size(1194, 834), 1.0, 'es', WeftSurface.touch),
          ('computer', Size(1200, 800), 1.0, 'en', WeftSurface.mac),
          ('small window', Size(700, 480), 1.0, 'pt', WeftSurface.mac),
        ]) {
          await pump(
            tester,
            page,
            size: size,
            textScale: scale,
            language: language,
            surface: surface,
            design: design,
          );
          expect(tester.takeException(), isNull, reason: '${design.id}: $what');
        }
      }
    });

    testWidgets('${page.name} can be read and hit', (tester) async {
      final semantics = tester.ensureSemantics();
      for (final brightness in Brightness.values) {
        await pump(tester, page, brightness: brightness);
        // The composer's own send button names itself in a node around it.
        if (page != _Page.chat && page != _Page.group) {
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        }
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        // The colour of a sender's name in a group is the bubble's own.
        if (page != _Page.group) {
          await expectLater(tester, meetsGuideline(textContrastGuideline));
        }
      }
      semantics.dispose();
    });
  }

  // Now has the list of Clean, which the other pictures show.
  for (final design in [WeftDesign.current, WeftDesign.bold]) {
    for (final brightness in Brightness.values) {
      testWidgets('inbox ${design.id} ${brightness.name}', (tester) async {
        await pump(tester, _Page.inbox, design: design, brightness: brightness);
        await matches('inbox_${design.id}_${brightness.name}');
      });
    }
  }

  testWidgets('German', (tester) async {
    await pump(tester, _Page.inbox, language: 'de');
    await matches('inbox_de');
  });

  testWidgets('right to left', (tester) async {
    await pump(tester, _Page.chat, language: 'ar');
    await matches('chat_rtl');
  });

  testWidgets('large text on a small phone', (tester) async {
    await pump(
      tester,
      _Page.inbox,
      size: const Size(360, 640),
      textScale: 2,
      language: 'de',
    );
    await matches('inbox_large_text');
  });

  testWidgets('the largest text of an iPhone', (tester) async {
    await pump(tester, _Page.chat, size: const Size(375, 667), textScale: 3.1);
    await matches('chat_largest_text');
  });

  testWidgets('computer', (tester) async {
    await pump(
      tester,
      _Page.inbox,
      size: const Size(1200, 800),
      surface: WeftSurface.mac,
    );
    await matches('computer');
  });
}
