/// Sennit AI's free requests: strictly opt-in, text only, nothing in the
/// background, and the trial offered — at most once a day — when they run
/// out.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_store/weft_store.dart';

import 'package:weft/app/ai_features.dart';
import 'package:weft/app/ai_sources.dart';
import 'package:weft/app/billing_providers.dart';
import 'package:weft/app/llm_settings.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/settings/ai_screen.dart';
import 'package:weft/features/settings/pro_screen.dart';
import 'package:weft/features/settings/sennit_ai_limit_notice.dart';
import 'package:weft/services/ai/sennit_ai.dart';
import 'package:weft/services/billing/entitlements.dart';

const _gateway = 'https://ai.example/v1';
const _proof = (accessToken: 'oid', serverName: 'example.org');

void _subscribe(SettingsStore settings) => settings.setJson(
  kSennitAiSubscriptionSetting,
  ProOwnership(
    productId: ProProduct.sennitAiMonthly.id,
    confirmedAt: DateTime.now(),
  ).toJson(),
);

const _freeBody =
    '{"key": "sk-free", "free": {"limit": 30, "used": 4, "remaining": 26, '
    '"resets_at": "2027-01-01T00:00:00+00:00"}}';

void main() {
  group('the gateway', () {
    test('the free key is asked for with the account alone', () async {
      final seen = <http.Request>[];
      final gateway = SennitAiGateway(
        baseUrl: Uri.parse(_gateway),
        httpClient: MockClient((request) async {
          seen.add(request);
          return http.Response(_freeBody, 200);
        }),
      );
      final answer = await gateway.freeKey(_proof);
      expect(answer?.key, 'sk-free');
      expect(answer?.free.remaining, 26);
      expect(answer?.free.limit, 30);
      expect(seen.single.url.toString(), '$_gateway/account/free');
      expect(jsonDecode(seen.single.body), {
        'openid': {'access_token': 'oid', 'matrix_server_name': 'example.org'},
      });
    });

    test('no free requests offered, or no answer, is null', () async {
      for (final status in [404, 503]) {
        final gateway = SennitAiGateway(
          baseUrl: Uri.parse(_gateway),
          httpClient: MockClient((_) async => http.Response('', status)),
        );
        expect(await gateway.freeKey(_proof), isNull);
      }
    });

    test('usage on the free key says what is left', () async {
      final gateway = SennitAiGateway(
        baseUrl: Uri.parse(_gateway),
        httpClient: MockClient(
          (_) async => http.Response(
            '{"used_percent": 100, "resets_at": "2027-01-01T00:00:00+00:00", '
            '"free": {"limit": 30, "used": 30, "remaining": 0, '
            '"resets_at": "2027-01-01T00:00:00+00:00"}}',
            200,
          ),
        ),
      );
      final usage = await gateway.usage('sk-free');
      expect(usage?.free?.remaining, 0);
      expect(usage?.free?.resetsAt?.toUtc(), DateTime.utc(2027));
    });

    test('a used-up month of free requests is its own limit', () {
      expect(
        sennitAiLimitOf(
          402,
          '{"error": {"type": "free_quota_exhausted", "message": "…"}}',
        ),
        SennitAiLimit.free,
      );
      expect(sennitAiLimitOf(402, ''), isNull);
      expect(sennitAiLimitOf(429, ''), SennitAiLimit.busy);
    });
  });

  group('the provider', () {
    late WeftStores stores;

    setUp(() {
      stores = WeftStores.inMemory();
      stores.settings
        ..setString(WeftSettings.llmBaseUrl, 'http://nas.local:11434/v1')
        ..setString(WeftSettings.llmModel, 'llama3');
      stores
        ..llmApiKey = 'own-key'
        ..sennitAiKey = 'sk-paid'
        ..sennitAiFreeKey = 'sk-free';
      setAiMainSource(stores.settings, AiSource.sennitAi);
    });

    tearDown(() => stores.dispose());

    ({String baseUrl, String model}) endpoint() => llmEndpointOf(
      stores.settings,
      sennitAiEnabled: true,
      sennitAiBaseUrl: _gateway,
    );

    test('picked without turning free requests on, nothing is asked', () {
      expect(endpoint(), (baseUrl: '', model: ''));
      expect(sennitAiOnFreeRequests(stores.settings, enabled: true), isFalse);
    });

    test('turned on, text goes to Sennit AI with the free key', () {
      stores.settings.setBool(WeftSettings.sennitAiFree, value: true);
      expect(endpoint(), (baseUrl: _gateway, model: SennitAi.chatModel));
      expect(llmApiKeyOf(stores, sennitAiEnabled: true), 'sk-free');
      // Text only: no pictures on free requests.
      expect(
        visionEndpointOf(
          stores.settings,
          sennitAiEnabled: true,
          sennitAiBaseUrl: _gateway,
        ),
        isNull,
      );
    });

    test('a subscription wins over the free key', () {
      stores.settings.setBool(WeftSettings.sennitAiFree, value: true);
      _subscribe(stores.settings);
      expect(llmApiKeyOf(stores, sennitAiEnabled: true), 'sk-paid');
      expect(sennitAiOnFreeRequests(stores.settings, enabled: true), isFalse);
    });

    test('the own server and the device never see the free requests', () {
      stores.settings.setBool(WeftSettings.sennitAiFree, value: true);
      setAiMainSource(stores.settings, AiSource.server);
      expect(endpoint().baseUrl, 'http://nas.local:11434/v1');
      expect(llmApiKeyOf(stores, sennitAiEnabled: true), 'own-key');
      expect(sennitAiOnFreeRequests(stores.settings, enabled: true), isFalse);
    });

    test('background features stay off on free requests, even if chosen', () {
      stores.settings.setBool(WeftSettings.sennitAiFree, value: true);
      AiFeatureSwitch.memoryLearning.write(stores.settings, on: true);
      AiFeatureSwitch.replySuggestions.write(stores.settings, on: true);
      bool on(AiFeatureSwitch f) => aiFeatureOn(
        stores.settings,
        f,
        AiAbilities.of(stores.settings, sennitAiEnabled: true),
      );
      expect(on(AiFeatureSwitch.memoryLearning), isFalse);
      expect(on(AiFeatureSwitch.replyCheck), isFalse);
      // What the user asks for runs.
      expect(on(AiFeatureSwitch.replySuggestions), isTrue);

      _subscribe(stores.settings);
      expect(on(AiFeatureSwitch.memoryLearning), isTrue);
    });
  });

  group('the trial offer', () {
    test('is offered at most once a day', () {
      final stores = WeftStores.inMemory();
      addTearDown(stores.dispose);
      final day = DateTime(2026, 12, 15, 9);
      expect(takeSennitAiTrialOffer(stores.settings, day), isTrue);
      expect(
        takeSennitAiTrialOffer(
          stores.settings,
          day.add(const Duration(hours: 8)),
        ),
        isFalse,
      );
      expect(
        takeSennitAiTrialOffer(
          stores.settings,
          day.add(const Duration(days: 1)),
        ),
        isTrue,
      );
    });

    testWidgets('a bar with a button, never a dialog, once a day', (
      tester,
    ) async {
      final en = lookupAppL10n(const Locale('en'));
      final stores = WeftStores.inMemory();
      addTearDown(stores.dispose);
      addTearDown(() => sennitAiLimitHit.value = null);
      final navigatorKey = GlobalKey<NavigatorState>();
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
            navigatorKey: navigatorKey,
            localizationsDelegates: weftLocalizationsDelegates,
            supportedLocales: weftSupportedLocales,
            theme: WeftTheme.build(),
            builder: (context, child) =>
                SennitAiLimitNotice(navigatorKey: navigatorKey, child: child!),
            home: const Scaffold(body: SizedBox()),
          ),
        ),
      );
      sennitAiLimitHit.value = (limit: SennitAiLimit.free, at: DateTime.now());
      await tester.pump();
      await tester.pump();
      expect(find.text(en.sennitAiFreeUsedUpTrial), findsOneWidget);
      expect(find.byType(Dialog), findsNothing);
      expect(find.byType(BottomSheet), findsNothing);

      await tester.pumpAndSettle();
      await tester.tap(find.text(en.sennitAiTryTrial));
      await tester.pumpAndSettle();
      final pro = tester.widget<ProScreen>(find.byType(ProScreen));
      expect(pro.preferYearly, isTrue);

      navigatorKey.currentState!.pop();
      await tester.pumpAndSettle();
      sennitAiLimitHit.value = (
        limit: SennitAiLimit.free,
        at: DateTime.now().add(const Duration(minutes: 1)),
      );
      await tester.pump();
      await tester.pump();
      expect(find.text(en.sennitAiFreeUsedUpTrial), findsNothing);
    });
  });

  group('the AI settings', () {
    final en = lookupAppL10n(const Locale('en'));
    const keychain = MethodChannel(
      'plugins.it_nomads.com/flutter_secure_storage',
    );

    setUp(() {
      // The keychain answers nothing under flutter_test; this one says yes.
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(keychain, (_) async => null);
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(keychain, null);
    });

    Future<(WeftStores, List<http.Request>)> pump(WidgetTester tester) async {
      tester.view.physicalSize = const Size(600, 4000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final stores = WeftStores.inMemory();
      addTearDown(stores.dispose);
      final seen = <http.Request>[];
      final gateway = SennitAiGateway(
        baseUrl: Uri.parse(_gateway),
        httpClient: MockClient((request) async {
          seen.add(request);
          return http.Response(
            request.url.path.endsWith('/usage')
                ? '{"used_percent": 13, "free": {"limit": 30, "used": 4, '
                      '"remaining": 26}}'
                : _freeBody,
            200,
          );
        }),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storesProvider.overrideWithValue(stores),
            sennitEditionProvider.overrideWithValue(SennitEdition.store),
            storeBillingPlatformProvider.overrideWithValue(true),
            billingStoreProvider.overrideWithValue(null),
            sennitAiEnabledProvider.overrideWithValue(true),
            sennitAiGatewayProvider.overrideWithValue(gateway),
            sennitAiProverProvider.overrideWithValue(() async => _proof),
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
      return (stores, seen);
    }

    testWidgets('nothing is asked until the user turns it on', (tester) async {
      final (stores, seen) = await pump(tester);
      await tester.tap(find.text(en.endpointsLlmProviderSennitAi));
      await tester.pumpAndSettle();
      // Picking the card opens the step that says what is sent where.
      expect(find.text(en.sennitAiFreeSheetTitle), findsOneWidget);
      expect(seen, isEmpty);

      await tester.tap(find.text(en.commonNotNow));
      await tester.pumpAndSettle();
      expect(seen, isEmpty);
      expect(stores.sennitAiFreeKey, isNull);
      expect(sennitAiFreeOn(stores.settings), isFalse);
    });

    testWidgets('turned on, the free key is kept and what is left shown', (
      tester,
    ) async {
      final (stores, seen) = await pump(tester);
      await tester.tap(find.byKey(const ValueKey('ai-try-free')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('sennit-ai-free-turn-on')));
      await tester.pumpAndSettle();

      expect(seen.first.url.path, '/v1/account/free');
      expect(stores.sennitAiFreeKey, 'sk-free');
      expect(sennitAiFreeOn(stores.settings), isTrue);
      expect(
        stores.settings.getString(WeftSettings.aiSource),
        AiSource.sennitAi.id,
      );
      expect(find.text(en.sennitAiFreeLeft(26)), findsOneWidget);
      expect(find.byKey(const ValueKey('ai-try-trial')), findsOneWidget);
    });
  });
}
