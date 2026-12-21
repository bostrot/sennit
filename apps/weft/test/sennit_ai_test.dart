/// Sennit AI: which provider the AI features ask, which offer Play sells,
/// what the gateway is told, and how a picture is sent.
///
/// The provider is pinned hardest. Sennit AI picked without a live
/// subscription must leave every feature dormant rather than fall back to
/// the user's own server: what the user agreed to send to one place must
/// not quietly go to another.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:weft_ai/weft_ai.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_store/weft_store.dart';

import 'package:weft/app/ai_sources.dart';
import 'package:weft/app/auto_reply_providers.dart';
import 'package:weft/app/billing_providers.dart';
import 'package:weft/app/llm_settings.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/settings/ai_screen.dart';
import 'package:weft/features/settings/pro_screen.dart';
import 'package:weft/features/settings/sennit_ai_limit_notice.dart';
import 'package:weft/services/ai/describe_image.dart';
import 'package:weft/services/billing/billing_store.dart';
import 'package:weft/services/billing/entitlements.dart';

const _gateway = 'https://ai.example/v1';

void _subscribe(SettingsStore settings, {DateTime? at}) => settings.setJson(
  kSennitAiSubscriptionSetting,
  ProOwnership(
    productId: ProProduct.sennitAiMonthly.id,
    confirmedAt: at ?? DateTime.now(),
  ).toJson(),
);

void main() {
  group('the provider', () {
    late WeftStores stores;

    setUp(() {
      stores = WeftStores.inMemory();
      stores.settings
        ..setString(WeftSettings.llmBaseUrl, 'http://nas.local:11434/v1')
        ..setString(WeftSettings.llmModel, 'llama3');
      stores
        ..llmApiKey = 'own-key'
        ..sennitAiKey = 'sk-sennit';
    });

    tearDown(() => stores.dispose());

    ({String baseUrl, String model}) endpoint({bool enabled = true}) =>
        llmEndpointOf(
          stores.settings,
          sennitAiEnabled: enabled,
          sennitAiBaseUrl: _gateway,
        );

    test('the own server stays until Sennit AI is picked', () {
      _subscribe(stores.settings);
      expect(endpoint().baseUrl, 'http://nas.local:11434/v1');
      expect(llmApiKeyOf(stores, sennitAiEnabled: true), 'own-key');
    });

    test('picked and subscribed, every feature asks Sennit AI', () {
      stores.settings.setBool(WeftSettings.sennitAi, value: true);
      _subscribe(stores.settings);
      expect(endpoint(), (baseUrl: _gateway, model: SennitAi.chatModel));
      expect(llmApiKeyOf(stores, sennitAiEnabled: true), 'sk-sennit');
      expect(
        visionEndpointOf(
          stores.settings,
          sennitAiEnabled: true,
          sennitAiBaseUrl: _gateway,
        ),
        (baseUrl: _gateway, model: SennitAi.visionModel),
      );
    });

    test(
      'picked but not subscribed, nothing is asked — not the own server',
      () {
        stores.settings.setBool(WeftSettings.sennitAi, value: true);
        expect(endpoint(), (baseUrl: '', model: ''));

        // A subscription the store has not confirmed for over a week.
        _subscribe(
          stores.settings,
          at: DateTime.now().subtract(const Duration(days: 8)),
        );
        expect(endpoint(), (baseUrl: '', model: ''));
        expect(
          visionEndpointOf(
            stores.settings,
            sennitAiEnabled: true,
            sennitAiBaseUrl: _gateway,
          ),
          isNull,
        );
      },
    );

    test('a build without Sennit AI ignores a stale choice', () {
      stores.settings.setBool(WeftSettings.sennitAi, value: true);
      _subscribe(stores.settings);
      expect(endpoint(enabled: false).baseUrl, 'http://nas.local:11434/v1');
      expect(llmApiKeyOf(stores), 'own-key');
    });

    test('a self-hosted model is never assumed to see pictures', () {
      _subscribe(stores.settings);
      expect(
        visionEndpointOf(
          stores.settings,
          sennitAiEnabled: true,
          sennitAiBaseUrl: _gateway,
        ),
        isNull,
      );
    });

    test('the AI features go quiet when a subscription lapses', () {
      // Only Sennit AI pays for them here: no Pro.
      stores.settings.setBool(WeftSettings.sennitAi, value: true);
      _subscribe(stores.settings);
      final container = ProviderContainer(
        overrides: [
          storesProvider.overrideWithValue(stores),
          sennitEditionProvider.overrideWithValue(SennitEdition.store),
          storeBillingPlatformProvider.overrideWithValue(true),
          billingStoreProvider.overrideWithValue(null),
        ],
      );
      addTearDown(container.dispose);
      expect(container.read(proControllerProvider).subscribed(), isTrue);
      expect(
        container.read(proControllerProvider).unlocks(ProFeature.aiReplies),
        isTrue,
      );
      // Tests build without a gateway, so the endpoint itself is the own
      // server's — the gate is what is under test here.
      expect(container.read(autoReplyEndpointProvider), isNotNull);

      stores.settings.remove(kSennitAiSubscriptionSetting);
      container.invalidate(proControllerProvider);
      expect(container.read(autoReplyEndpointProvider), isNull);
    });
  });

  group('the store', () {
    test('Play sells the free trial when this user may have it', () {
      const base = PlaySubscriptionOffer(
        index: 0,
        phasePrices: [5990000],
        renewalPrice: '€5.99',
      );
      const trial = PlaySubscriptionOffer(
        index: 1,
        phasePrices: [0, 5990000],
        renewalPrice: '€5.99',
      );
      expect(pickPlayOffer([base, trial]), trial);
      expect(pickPlayOffer([base, trial]).freeTrial, isTrue);
      // A user who had the trial already is not offered it by Play.
      expect(pickPlayOffer([base]), base);
      expect(base.freeTrial, isFalse);
    });

    test('a subscription is managed on the store’s own page', () {
      final play = manageSubscriptionsUri('sennit_ai_monthly', android: true);
      expect(play.host, 'play.google.com');
      expect(play.queryParameters['sku'], 'sennit_ai_monthly');
      expect(play.queryParameters['package'], kAndroidPackage);
      expect(
        manageSubscriptionsUri('sennit_ai_monthly', android: false).toString(),
        'https://apps.apple.com/account/subscriptions',
      );
    });

    test('Sennit AI is two subscriptions beside the one Pro purchase', () {
      expect(ProProduct.lifetime.kind, ProProductKind.lifetime);
      for (final p in ProProduct.sennitAi) {
        expect(p.kind, ProProductKind.subscription);
        expect(ProProduct.byId(p.id), p);
      }
      expect(ProProduct.ids, {
        'braid_pro_lifetime',
        'sennit_ai_monthly',
        'sennit_ai_yearly',
      });
    });
  });

  group('pictures', () {
    test('a picture goes inline to the vision model, with the key', () async {
      late Map<String, Object?> sent;
      late Map<String, String> headers;
      final text = await describeImage(
        baseUrl: _gateway,
        model: SennitAi.visionModel,
        apiKey: 'sk-sennit',
        bytes: Uint8List.fromList([1, 2, 3]),
        mimeType: 'image/png',
        task: ImageTask.readText,
        language: 'de',
        client: HttpLlmClient(
          MockClient((request) async {
            sent = jsonDecode(request.body) as Map<String, Object?>;
            headers = request.headers;
            return http.Response(
              jsonEncode({
                'choices': [
                  {
                    'message': {'content': ' Kassenbon\n12,40 EUR '},
                    'finish_reason': 'stop',
                  },
                ],
              }),
              200,
            );
          }),
        ),
      );
      expect(text, 'Kassenbon\n12,40 EUR');
      expect(headers['Authorization'], 'Bearer sk-sennit');
      expect(sent['model'], SennitAi.visionModel);
      final content =
          ((sent['messages']! as List).single as Map)['content']! as List;
      expect(
        ((content[1] as Map)['image_url'] as Map)['url'],
        'data:image/png;base64,AQID',
      );
    });

    test('no answer is null, never an error message as text', () async {
      final text = await describeImage(
        baseUrl: _gateway,
        model: SennitAi.visionModel,
        bytes: Uint8List(1),
        mimeType: 'image/jpeg',
        task: ImageTask.describe,
        language: 'en',
        client: HttpLlmClient(
          MockClient((_) async => http.Response('down', 503)),
        ),
      );
      expect(text, isNull);
    });
  });

  group('the AI settings', () {
    final en = lookupAppL10n(const Locale('en'));

    Future<WeftStores> pump(
      WidgetTester tester, {
      bool subscribed = false,
    }) async {
      tester.view.physicalSize = const Size(600, 4000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final stores = WeftStores.inMemory();
      addTearDown(stores.dispose);
      if (subscribed) _subscribe(stores.settings);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storesProvider.overrideWithValue(stores),
            sennitEditionProvider.overrideWithValue(SennitEdition.store),
            storeBillingPlatformProvider.overrideWithValue(true),
            billingStoreProvider.overrideWithValue(null),
            sennitAiEnabledProvider.overrideWithValue(true),
          ],
          child: MaterialApp(
            localizationsDelegates: weftLocalizationsDelegates,
            supportedLocales: weftSupportedLocales,
            theme: WeftTheme.build(),
            home: const AiSettingsScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return stores;
    }

    testWidgets('Sennit AI is a third card, saved when picked', (tester) async {
      final stores = await pump(tester);
      expect(find.text(en.endpointsLlmProviderSennitAi), findsOneWidget);
      await tester.tap(find.text(en.endpointsLlmProviderSennitAi));
      await tester.pumpAndSettle();

      expect(find.text(en.aiSourceNotSubscribed), findsOneWidget);
      // Nothing to set up for a model Sennit runs: no detour.
      expect(find.byType(AiSettingsScreen), findsOneWidget);
      expect(
        stores.settings.getString(WeftSettings.aiSource),
        AiSource.sennitAi.id,
      );
      expect(sennitAiSelected(stores.settings, enabled: true), isTrue);
    });

    testWidgets('without a subscription it leads to the purchase screen', (
      tester,
    ) async {
      await pump(tester);
      await tester.tap(find.byKey(const ValueKey('ai-subscribe')));
      await tester.pumpAndSettle();
      expect(find.byType(ProScreen), findsOneWidget);
    });

    testWidgets('with one it says it is ready', (tester) async {
      await pump(tester, subscribed: true);
      expect(find.text(en.aiSourceActive), findsOneWidget);
      expect(find.text(en.sennitAiSubscribe), findsNothing);
    });
  });

  group('the limit notice', () {
    final en = lookupAppL10n(const Locale('en'));

    testWidgets('says a used-up month once, not once per feature', (
      tester,
    ) async {
      addTearDown(() => sennitAiLimitHit.value = null);
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            localizationsDelegates: weftLocalizationsDelegates,
            supportedLocales: weftSupportedLocales,
            builder: (context, child) => SennitAiLimitNotice(child: child!),
            home: const Scaffold(body: SizedBox()),
          ),
        ),
      );
      sennitAiLimitHit.value = (
        limit: SennitAiLimit.monthly,
        at: DateTime.now(),
      );
      await tester.pump();
      await tester.pump();
      expect(find.text(en.sennitAiLimitMonthly), findsOneWidget);

      ScaffoldMessenger.of(
        tester.element(find.byType(Scaffold)),
      ).removeCurrentSnackBar();
      await tester.pumpAndSettle();
      sennitAiLimitHit.value = (
        limit: SennitAiLimit.monthly,
        at: DateTime.now().add(const Duration(seconds: 1)),
      );
      await tester.pump();
      await tester.pump();
      expect(find.text(en.sennitAiLimitMonthly), findsNothing);

      sennitAiLimitHit.value = (limit: SennitAiLimit.busy, at: DateTime.now());
      await tester.pump();
      await tester.pump();
      expect(find.text(en.sennitAiLimitBusy), findsOneWidget);
    });
  });
}
