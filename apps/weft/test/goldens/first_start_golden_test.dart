import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/first_start.dart';
import 'package:weft/features/bridges/bridges_screen.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/notification_providers.dart';
import 'package:weft/app/sample_chats.dart';
import 'package:weft/app/session_providers.dart';
import 'package:weft/app/settings.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/auth/first_start_screen.dart';
import 'package:weft/features/auth/login_screen.dart';
import 'package:weft/features/bridges/connect_messengers.dart';
import 'package:weft/features/inbox/inbox_preview.dart';
import 'package:weft/features/settings/usage_stats_consent.dart';
import 'package:weft/services/account/account_deletion.dart';
import 'package:weft/services/notifications/push_registration.dart';
import 'package:weft_bridges/weft_bridges.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_store/weft_store.dart';

import '../support/golden_harness.dart';
import '../support/sample_chats.dart';

/// The first start, page by page: as images on a phone, and without an
/// overflow, a small target or faint words everywhere else it is seen.
enum _Page {
  welcome,
  create,
  signIn,
  design,
  messengers,
  notifications,
  statistics,
}

void main() {
  setUpAll(loadGoldenFonts);

  Future<void> pump(
    WidgetTester tester,
    _Page page, {
    Size size = const Size(390, 844),
    Brightness brightness = Brightness.light,
    String language = 'en',
    double textScale = 1,
    WeftDesign? design,
    WeftSurface surface = WeftSurface.touch,
  }) async {
    tester.view
      ..physicalSize = size * 2
      ..devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final stores = WeftStores.inMemory();
    addTearDown(stores.dispose);
    FirstStart(stores.settings)
      ..creating()
      ..page = switch (page) {
        _Page.messengers => 1,
        _Page.notifications => 2,
        _Page.statistics => 3,
        _ => 0,
      };
    if (design != null) {
      stores.settings.setString(WeftSettings.design, design.id);
    }
    await tester.pumpWidget(
      ProviderScope(
        key: UniqueKey(),
        overrides: [
          storesProvider.overrideWithValue(stores),
          storesBootstrapProvider.overrideWith((ref) => stores),
          matrixSessionProvider.overrideWithValue(_Session()),
          sampleChatsProvider.overrideWithValue(sampleChats),
          ownUserIdProvider.overrideWithValue('@anna:matrix.aachen.dev'),
          offerSennitPushProvider.overrideWithValue(true),
          pushTransportProvider.overrideWith((ref) async => _Push()),
          messengerOffersProvider.overrideWith(
            (ref) async => [
              for (final network in const [
                ChatNetwork.whatsapp,
                ChatNetwork.signal,
                ChatNetwork.telegram,
                ChatNetwork.instagram,
                ChatNetwork.gmessages,
                ChatNetwork.discord,
              ])
                (
                  bridge: DetectedBridge(network: network),
                  url: Uri.parse('https://example.org/${network.name}'),
                ),
            ],
          ),
          // Every bridge answers that nothing is connected yet.
          bridgeBackendFactoryProvider.overrideWithValue(
            (network, {botUserId, provisioningUrl}) => _Bridge(),
          ),
          firstStartPartsProvider.overrideWithValue(
            FirstStartParts(
              inboxPreview: (design) => InboxPreview(
                design: design,
                clock: () => DateTime(2026, 3, 4, 15, 30),
              ),
              messengers: (onConnected) =>
                  ConnectMessengers(onConnected: onConnected),
              callApps: (_) => const SizedBox.shrink(),
              notificationSettings: (_) => const SizedBox.shrink(),
              explainPush: (_) async => null,
            ),
          ),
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
              child: child!,
            ),
            home: switch (page) {
              _Page.welcome => const LoginScreen(),
              _Page.create => const LoginScreen(start: LoginPage.create),
              _Page.signIn => const LoginScreen(start: LoginPage.signIn),
              _ => FirstStartScreen(onDone: () {}),
            },
          ),
        ),
      ),
    );
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  /// Lets the timers of the preview run out.
  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  }

  for (final page in _Page.values) {
    for (final brightness in Brightness.values) {
      testWidgets('${page.name} ${brightness.name}', (tester) async {
        await pump(tester, page, brightness: brightness);
        await expectLater(
          find.byType(MaterialApp).first,
          matchesGoldenFile('first_start_${page.name}_${brightness.name}.png'),
        );
        await close(tester);
      });
    }

    testWidgets('${page.name} fits everywhere', (tester) async {
      for (final (what, size, scale, language, surface) in const [
        ('small', Size(320, 568), 1.0, 'de', WeftSurface.touch),
        ('small, large text', Size(360, 640), 2.0, 'de', WeftSurface.touch),
        ('right to left', Size(390, 844), 1.3, 'ar', WeftSurface.touch),
        ('landscape', Size(844, 390), 1.0, 'fr', WeftSurface.touch),
        ('tablet', Size(834, 1194), 1.0, 'es', WeftSurface.touch),
        ('computer', Size(1200, 800), 1.0, 'en', WeftSurface.mac),
        ('small window', Size(700, 480), 1.0, 'de', WeftSurface.mac),
      ]) {
        await pump(
          tester,
          page,
          size: size,
          textScale: scale,
          language: language,
          surface: surface,
        );
        expect(tester.takeException(), isNull, reason: what);
      }
      await close(tester);
    });

    testWidgets('${page.name} can be read and hit', (tester) async {
      final semantics = tester.ensureSemantics();
      for (final brightness in Brightness.values) {
        await pump(tester, page, brightness: brightness);
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        // The preview is a picture, hidden from a screen reader.
        if (page != _Page.design) {
          await expectLater(tester, meetsGuideline(textContrastGuideline));
        }
      }
      semantics.dispose();
      await close(tester);
    });
  }

  /// Both answers of one size, with no word broken.
  void answersWhole(WidgetTester tester, String reason) {
    final buttons = find.byType(FilledButton);
    expect(buttons, findsNWidgets(2), reason: reason);
    expect(
      tester.getSize(buttons.first),
      tester.getSize(buttons.last),
      reason: reason,
    );
    for (final button in [buttons.first, buttons.last]) {
      final words = tester.renderObject<RenderParagraph>(
        find.descendant(of: button, matching: find.byType(RichText)),
      );
      expect(
        words.size.width,
        greaterThanOrEqualTo(words.getMinIntrinsicWidth(0)),
        reason: reason,
      );
    }
  }

  const languages = ['en', 'de', 'zh', 'hi', 'es', 'ar', 'fr', 'pt'];
  for (final size in const [
    Size(320, 568),
    Size(390, 844),
    Size(844, 390),
    Size(834, 1194),
    Size(1200, 800),
  ]) {
    final window = '${size.width.round()} x ${size.height.round()}';

    testWidgets('the last question keeps its words whole at $window', (
      tester,
    ) async {
      for (final language in languages) {
        for (final scale in [1.0, 1.4, 2.0]) {
          await pump(
            tester,
            _Page.statistics,
            size: size,
            language: language,
            textScale: scale,
          );
          final reason = '$language $scale';
          expect(tester.takeException(), isNull, reason: reason);
          final skip = tester.getRect(find.byType(TextButton).first);
          final dots = tester.getRect(find.byType(FittedBox));
          final back = tester.getRect(find.byType(BackButton));
          expect(skip.overlaps(dots), isFalse, reason: reason);
          expect(back.overlaps(dots), isFalse, reason: reason);
          answersWhole(tester, reason);
        }
      }
      await close(tester);
    });

    testWidgets('and over the chat list at $window', (tester) async {
      tester.view
        ..physicalSize = size * 2
        ..devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      for (final language in languages) {
        final l10n = lookupAppL10n(Locale(language));
        for (final scale in [1.0, 1.4, 2.0]) {
          await tester.pumpWidget(
            MaterialApp(
              key: UniqueKey(),
              locale: Locale(language),
              localizationsDelegates: weftLocalizationsDelegates,
              supportedLocales: weftSupportedLocales,
              theme: WeftTheme.build(),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.linear(scale)),
                child: child!,
              ),
              home: const Scaffold(body: UsageStatsConsentDialog()),
            ),
          );
          await tester.pump();
          final reason = '$language $scale';
          expect(tester.takeException(), isNull, reason: reason);
          // Two lines of the question before any scrolling, and a good part
          // of it at once then.
          final seen = tester.getRect(find.byType(SingleChildScrollView));
          final text = tester.getRect(find.text(l10n.usageStatsConsentBody));
          final lines = 2 * 20 * scale;
          expect(
            seen.bottom - text.top,
            greaterThanOrEqualTo(lines),
            reason: reason,
          );
          expect(seen.height, greaterThanOrEqualTo(280), reason: reason);
          answersWhole(tester, reason);
          for (final button in [
            find.byType(FilledButton).first,
            find.byType(FilledButton).last,
          ]) {
            await tester.ensureVisible(button);
            await tester.pump();
            final at = tester.getRect(button);
            expect(seen.expandToInclude(at), seen, reason: reason);
          }
        }
      }
      await close(tester);
    });
  }

  testWidgets('every design carries its own page', (tester) async {
    for (final design in WeftDesign.offered) {
      await pump(tester, _Page.design, design: design);
      expect(tester.takeException(), isNull, reason: design.id);
    }
    await expectLater(
      find.byType(MaterialApp).first,
      matchesGoldenFile('first_start_design_now.png'),
    );
    await close(tester);
  });

  testWidgets('messengers in large text', (tester) async {
    await pump(
      tester,
      _Page.messengers,
      size: const Size(360, 740),
      textScale: 2,
      language: 'de',
    );
    await expectLater(
      find.byType(MaterialApp).first,
      matchesGoldenFile('first_start_messengers_large_text.png'),
    );
    await close(tester);
  });
}

class _Session implements WeftMatrixSession {
  @override
  Future<HomeserverDiscovery> checkHomeserver(String input) async =>
      HomeserverDiscovery(
        baseUrl: Uri.parse('https://$input'),
        serverName: input,
      );

  @override
  Future<LoginMethods> loginMethods() async =>
      const LoginMethods(password: true);

  @override
  Future<RegistrationOffer> registrationOffer() async => RegistrationOffer.open;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Push implements PushTransport {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Bridge extends Fake implements BridgeLoginBackend {
  @override
  Future<BridgeWhoami> whoami() async => const BridgeWhoami(logins: []);

  @override
  void dispose() {}
}
