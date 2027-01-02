/// Search by meaning on Sennit AI: it works as soon as a subscriber says yes,
/// sends nothing before that, and only what the answer covers.
///
/// Until now the app had no search source for Sennit AI at all, so everyone
/// on it was told to set up an embedding endpoint. These run the app's own
/// providers against a gateway on this machine.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/ai_sources.dart';
import 'package:weft/app/billing_providers.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/mcp_service.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/search_providers.dart';
import 'package:weft/app/sennit_ai_search.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/app/todo_providers.dart' show setTodoChatExcluded;
import 'package:weft/data/chat_repository.dart';
import 'package:weft/features/search/search_screen.dart';
import 'package:weft/features/settings/ai_features_screen.dart';
import 'package:weft/features/settings/ai_screen.dart';
import 'package:weft/features/tips/tip_actions.dart';
import 'package:weft/services/billing/entitlements.dart';
import 'package:weft/services/tips/tip.dart';
import 'package:weft_ai/weft_ai.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_search/weft_search.dart';
import 'package:weft_store/weft_store.dart';

const _open = '!open:example.org';
const _secret = '!secret:example.org';
const _bot = '!bot:example.org';

/// What each topic's words are, in two languages: texts of one topic get the
/// same vector, others are at right angles.
const _topics = [
  ['cabin', 'mountains', 'urlaub', 'holiday', 'hütte'],
  ['plumber', 'tap', 'handwerker', 'klempner'],
  ['wedding', 'married', 'hochzeit'],
];

List<double> _vector(String text) {
  final out = List.filled(SennitAi.embedDimensions, 0.0);
  final lower = text.toLowerCase();
  for (final (i, words) in _topics.indexed) {
    if (words.any(lower.contains)) out[i] = 1;
  }
  if (out.every((v) => v == 0)) out[10 + lower.hashCode.abs() % 900] = 1;
  return out;
}

/// The gateway's embeddings route, on this machine.
class _Gateway {
  late final HttpServer _server;
  final texts = <String>[];
  final models = <Object?>{};
  final keys = <String?>{};
  final batches = <int>[];

  /// Answers with this instead, when set.
  (int, String)? refuse;

  /// Called when a request comes in, before it is answered.
  void Function()? onRequest;

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen((request) async {
      final body = jsonDecode(await utf8.decodeStream(request)) as Map;
      final input = (body['input'] as List).cast<String>();
      models.add(body['model']);
      keys.add(request.headers.value('authorization'));
      batches.add(input.length);
      onRequest?.call();
      request.response.headers.contentType = ContentType.json;
      if (refuse case (final status, final text)?) {
        request.response
          ..statusCode = status
          ..write(text);
      } else if (request.uri.path != '/v1/embeddings') {
        request.response.statusCode = 404;
      } else {
        texts.addAll(input);
        request.response.write(
          jsonEncode({
            'model': body['model'],
            'data': [
              for (final (i, text) in input.indexed)
                {'index': i, 'embedding': _vector(text)},
            ],
          }),
        );
      }
      await request.response.close();
    });
  }

  String get url => 'http://127.0.0.1:${_server.port}/v1';
  Future<void> stop() => _server.close(force: true);
}

class _Repository extends Fake implements ChatRepository {
  @override
  Set<String> get serviceChatIds => const {_bot};
  @override
  List<ChatNetwork> get availableNetworks => const [ChatNetwork.whatsapp];
  @override
  Chat? chatForRoom(String roomId) => null;
}

void main() {
  late WeftStores stores;

  void index(
    String id,
    String body, {
    String room = _open,
    ChatNetwork network = ChatNetwork.whatsapp,
  }) => stores.search.indexMessage(
    WeftMessage(
      eventId: '\$$id',
      roomId: room,
      network: network,
      senderId: '@grace:example.org',
      senderName: 'Grace',
      timestamp: DateTime.utc(2026, 11, 17),
      kind: MessageKind.text,
      isOwn: false,
      body: body,
    ),
    chatId: room,
  );

  void subscribe({bool viaAccount = false, DateTime? at}) =>
      stores.settings.setJson(
        kSennitAiSubscriptionSetting,
        ProOwnership(
          productId: ProProduct.sennitAiMonthly.id,
          confirmedAt: at ?? DateTime.now(),
          viaAccount: viaAccount,
        ).toJson(),
      );

  void answer(AiSearchConsent consent) =>
      stores.settings.setString(WeftSettings.aiSearchConsent, consent.id);

  setUp(() => stores = WeftStores.inMemory()..sennitAiKey = 'sk-subscriber');
  tearDown(() => stores.dispose());

  group('against a gateway', () {
    late _Gateway gateway;
    late int? used;
    late bool metered;

    setUp(() async {
      // The widget tests in this file answer every request with a 400.
      final overrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = overrides);
      gateway = _Gateway();
      used = null;
      metered = false;
      await gateway.start();
    });
    tearDown(() => gateway.stop());

    ProviderContainer app() {
      final container = ProviderContainer(
        overrides: [
          storesProvider.overrideWithValue(stores),
          sennitEditionProvider.overrideWithValue(SennitEdition.store),
          storeBillingPlatformProvider.overrideWithValue(true),
          billingStoreProvider.overrideWithValue(null),
          sennitAiEnabledProvider.overrideWithValue(true),
          sennitAiBaseUrlProvider.overrideWithValue(gateway.url),
          chatRepositoryProvider.overrideWithValue(_Repository()),
          appInForegroundProvider.overrideWithValue(ValueNotifier(true)),
          sennitAiSearchPolicyProvider.overrideWithValue(
            SennitAiSearchPolicy(
              settings: stores.settings,
              serviceChats: () => const {_bot},
              encrypted: (room) => room == _secret,
              chatForRoom: (_) => null,
              usedPercent: () async => used,
              metered: () async => metered,
              batteryLow: () async => false,
              pause: Duration.zero,
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      return container;
    }

    Future<EmbeddingBackfill> settled(ProviderContainer container) async {
      final backfill = container.read(embeddingBackfillProvider)!;
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      do {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        if (DateTime.now().isAfter(deadline)) fail('timed out');
      } while (backfill.running ||
          backfill.pending > 0 &&
              backfill.hold == null &&
              backfill.pausedReason == null);
      return backfill;
    }

    for (final consent in [AiSearchConsent.all, AiSearchConsent.unencrypted]) {
      test('$consent never sends a text message, old or new', () async {
        const thread = 'sms:7';
        index('1', 'Old cabin text', room: thread, network: ChatNetwork.sms);
        index('2', 'We booked a cabin for the weekend');
        setAiMainSource(stores.settings, AiSource.sennitAi);
        subscribe();
        answer(consent);

        // Arrives while a request is out: the next one is asked about anew.
        var arrived = false;
        gateway.onRequest = () {
          if (arrived) return;
          arrived = true;
          index(
            '3',
            'New plumber text',
            room: thread,
            network: ChatNetwork.sms,
          );
          index('4', 'The plumber comes on Friday');
        };

        final container = app();
        final backfill = await settled(container);

        expect(gateway.texts, [
          'We booked a cabin for the weekend',
          'The plumber comes on Friday',
        ]);
        expect(backfill.pending, 0);
        expect(backfill.indexed, 1);
        // The search by words still has them.
        final found = await SearchEngine(
          backend: stores.search,
        ).search(const SearchQuery(text: 'plumber text'));
        expect(found.map((hit) => hit.roomId), contains(thread));
      });
    }

    final ways = <String, void Function()>{
      'picked in the settings and subscribed': () {
        setAiMainSource(stores.settings, AiSource.sennitAi);
        subscribe();
      },
      'switched on before there was a choice': () {
        stores.settings.setBool(WeftSettings.sennitAi, value: true);
        subscribe();
      },
      'given to the account, or found on a second device': () {
        setAiMainSource(stores.settings, AiSource.sennitAi);
        subscribe(viaAccount: true);
      },
      'upgraded from the free requests': () {
        stores.settings.setBool(WeftSettings.sennitAiFree, value: true);
        setAiMainSource(stores.settings, AiSource.sennitAi);
        subscribe();
      },
    };
    for (final MapEntry(key: way, value: turnOn) in ways.entries) {
      test('$way: asks, sends nothing, then works by itself', () async {
        index('1', 'We booked a cabin for the weekend');
        turnOn();

        final before = app();
        expect(before.read(searchByMeaningAsksProvider), isTrue);
        expect(before.read(embeddingBackfillProvider), isNull);
        await before
            .read(searchEngineProvider)
            .search(const SearchQuery(text: 'Urlaub'));
        expect(gateway.batches, isEmpty, reason: 'nothing before a yes');

        answer(AiSearchConsent.all);
        final after = app();
        expect(after.read(searchByMeaningAsksProvider), isFalse);
        final backfill = await settled(after);
        expect(backfill.indexed, 1);
        expect(gateway.models, {'sennit-embed'});
        expect(gateway.keys, {'Bearer sk-subscriber'});

        final hits = await after
            .read(searchEngineProvider)
            .search(const SearchQuery(text: 'Urlaub'));
        expect(hits.single.body, contains('cabin'));
        expect(hits.single.matchedSemantic, isTrue);
      });
    }

    test('free requests: neither asked nor sent', () async {
      index('1', 'We booked a cabin');
      stores.settings.setBool(WeftSettings.sennitAiFree, value: true);
      stores.sennitAiFreeKey = 'sk-free';
      setAiMainSource(stores.settings, AiSource.sennitAi);
      answer(AiSearchConsent.all);
      final container = app();
      expect(container.read(searchByMeaningAsksProvider), isFalse);
      expect(container.read(embeddingBackfillProvider), isNull);
    });

    test('Not now is respected, and can be changed', () {
      setAiMainSource(stores.settings, AiSource.sennitAi);
      subscribe();
      answer(AiSearchConsent.declined);
      final container = app();
      expect(container.read(searchByMeaningAsksProvider), isFalse);
      expect(container.read(searchByMeaningOffProvider), isTrue);
      expect(container.read(embeddingProviderProvider), isNull);
    });

    test('an own server or a downloaded model is kept', () {
      setAiMainSource(stores.settings, AiSource.sennitAi);
      subscribe();
      stores.settings
        ..setBool(WeftSettings.embeddingEnabled, value: true)
        ..setString(WeftSettings.embeddingBaseUrl, 'http://nas.local/v1')
        ..setString(WeftSettings.embeddingModel, 'bge-small');
      final own = app();
      expect(own.read(embeddingProviderProvider)!.modelId, 'bge-small');
      expect(own.read(searchByMeaningAsksProvider), isFalse);

      stores.settings
        ..setBool(WeftSettings.embeddingEnabled, value: false)
        ..setString(WeftSettings.embeddingLocalModel, 'minilm-l6-v2');
      final local = app();
      expect(local.read(embeddingProviderProvider)!.modelId, 'minilm-l6-v2');
      expect(local.read(searchByMeaningAsksProvider), isFalse);
    });

    test('another main choice never falls back to Sennit AI', () {
      subscribe();
      answer(AiSearchConsent.all);
      for (final source in [AiSource.server, AiSource.onDevice]) {
        setAiMainSource(stores.settings, source);
        expect(app().read(embeddingProviderProvider), isNull);
        expect(app().read(searchByMeaningAsksProvider), isFalse);
      }
    });

    test('another model rebuilds the vectors instead of mixing', () async {
      index('1', 'The plumber is coming');
      // Same length as Sennit AI's: only the name tells them apart.
      stores.search.saveEmbedding(
        rowId: 1,
        vector: quantize(_vector('wedding')),
        model: 'someone-elses-model',
      );
      setAiMainSource(stores.settings, AiSource.sennitAi);
      subscribe();
      answer(AiSearchConsent.all);
      final container = app();
      await settled(container);
      expect(gateway.texts, ['The plumber is coming']);
      final hits = await container
          .read(searchEngineProvider)
          .search(const SearchQuery(text: 'Hochzeit'));
      expect(hits, isEmpty);
    });

    test('a lapsed subscription stops, and renewed costs nothing', () async {
      index('1', 'We booked a cabin');
      setAiMainSource(stores.settings, AiSource.sennitAi);
      subscribe();
      answer(AiSearchConsent.all);
      await settled(app());
      expect(gateway.texts, hasLength(1));

      subscribe(at: DateTime.now().subtract(const Duration(days: 40)));
      expect(app().read(embeddingProviderProvider), isNull);

      // Own server without a search model and back, then renewed.
      changeAiSources(stores, (s) => setAiMainSource(s, AiSource.server));
      changeAiSources(stores, (s) => setAiMainSource(s, AiSource.sennitAi));
      subscribe();
      final again = await settled(app());
      expect(again.indexed, 1);
      expect(gateway.texts, hasLength(1), reason: 'the vectors were kept');
    });

    test('only chats the answer covers are sent', () async {
      index('1', 'open chat');
      index('2', 'encrypted chat', room: _secret);
      index('3', 'your code is 1234', room: _bot);
      index('4', 'left out', room: '!left:example.org');
      setTodoChatExcluded(stores.settings, '!left:example.org', excluded: true);
      setAiMainSource(stores.settings, AiSource.sennitAi);
      subscribe();

      answer(AiSearchConsent.unencrypted);
      final some = await settled(app());
      expect(gateway.texts, ['open chat']);
      expect(some.indexed, 1, reason: 'the others are not waiting');

      answer(AiSearchConsent.all);
      await settled(app());
      expect(gateway.texts, ['open chat', 'encrypted chat']);
    });

    for (final (what, act) in <(String, void Function(SettingsStore))>[
      (
        'left out',
        (settings) => setTodoChatExcluded(settings, _open, excluded: true),
      ),
      (
        'no longer agreed to',
        (settings) => settings.setString(
          WeftSettings.aiSearchConsent,
          AiSearchConsent.declined.id,
        ),
      ),
    ]) {
      test('a chat $what halfway through is sent no further', () async {
        for (var i = 0; i < 200; i++) {
          index('$i', 'message $i');
        }
        setAiMainSource(stores.settings, AiSource.sennitAi);
        subscribe();
        answer(AiSearchConsent.all);
        gateway.onRequest = () => act(stores.settings);
        await settled(app());
        expect(gateway.batches, [128]);
      });
    }

    test(
      'a chat left out between single requests is sent no further',
      () async {
        for (var i = 0; i < 20; i++) {
          index('$i', 'message $i');
        }
        setAiMainSource(stores.settings, AiSource.sennitAi);
        subscribe();
        answer(AiSearchConsent.all);
        // A batch the server refuses is asked for one message at a time.
        gateway.onRequest = () {
          gateway.refuse = gateway.batches.last > 1 ? (400, 'no') : null;
          if (gateway.batches.last == 1) {
            setTodoChatExcluded(stores.settings, _open, excluded: true);
          }
        };
        await settled(app());
        expect(gateway.batches, [20, 1]);
      },
    );

    test('a search is asked whole, never word by word', () async {
      index('1', 'We booked a cabin for the weekend');
      setAiMainSource(stores.settings, AiSource.sennitAi);
      subscribe();
      answer(AiSearchConsent.all);
      final container = app();
      await settled(container);
      gateway.texts.clear();
      await container
          .read(searchEngineProvider)
          .search(const SearchQuery(text: 'travel trouble in winter'));
      expect(gateway.texts, ['travel trouble in winter']);
    });

    test('a phone number never leaves the device, whoever searches', () async {
      index('1', 'Mia: 0151 2345678');
      setAiMainSource(stores.settings, AiSource.sennitAi);
      subscribe();
      answer(AiSearchConsent.all);
      final container = app();
      await settled(container);
      final requests = gateway.batches.length;
      final engine = container.read(searchEngineProvider);
      final companion = container.read(
        Provider((ref) => AppMcpDataSource(ref)),
      );
      for (final text in [
        '0151',
        '0151 2345678',
        '+49 151 2345678',
        '٠١٥١ ٢٣٤٥٦٧٨',
        'call 0151 2345678',
      ]) {
        for (final mode in SearchMode.values) {
          await engine.search(SearchQuery(text: text, mode: mode));
        }
        await companion.searchMessages(text);
      }
      expect(gateway.batches, hasLength(requests));

      final hits = await engine.search(const SearchQuery(text: '0151 2345678'));
      expect(hits, hasLength(1), reason: 'by words it is still found');
      await companion.searchMessages('cabin');
      expect(gateway.texts.last, 'cabin');
    });

    test('a history waits for Wi-Fi, a few new messages do not', () async {
      for (var i = 0; i < 200; i++) {
        index('$i', 'message $i');
      }
      setAiMainSource(stores.settings, AiSource.sennitAi);
      subscribe();
      answer(AiSearchConsent.all);
      metered = true;
      final waiting = await settled(app());
      expect(waiting.hold, EmbeddingHold.conditions);
      expect(gateway.batches, isEmpty);

      metered = false;
      await waiting.retryNow();
      expect(waiting.pending, 0);
      expect(gateway.batches, [128, 72]);

      metered = true;
      index('new', 'one more');
      await settled(app());
      expect(gateway.texts.last, 'one more');
    });

    test('most of the month used: the rest is for the replies', () async {
      index('1', 'hello');
      setAiMainSource(stores.settings, AiSource.sennitAi);
      subscribe();
      answer(AiSearchConsent.all);
      used = kSennitAiSearchStopAt;
      final backfill = await settled(app());
      expect(backfill.hold, EmbeddingHold.budget);
      expect(gateway.batches, isEmpty);
    });

    test('a device sends no more than its share a month', () async {
      index('1', 'hello');
      setAiMainSource(stores.settings, AiSource.sennitAi);
      subscribe();
      answer(AiSearchConsent.all);
      final month = DateTime.now().toUtc().toIso8601String().substring(0, 7);
      stores.settings.setJson(WeftSettings.aiSearchSent, {
        'month': month,
        'chars': kSennitAiSearchMonthlyText,
      });
      expect((await settled(app())).hold, EmbeddingHold.budget);

      stores.settings.setJson(WeftSettings.aiSearchSent, {
        'month': '2020-01',
        'chars': kSennitAiSearchMonthlyText,
      });
      expect((await settled(app())).hold, isNull);
      expect(stores.settings.getJson(WeftSettings.aiSearchSent), {
        'month': month,
        'chars': 5,
      });
    });

    test('a spent budget pauses, and blames no message for it', () async {
      for (var i = 0; i < 20; i++) {
        index('$i', 'message $i');
      }
      setAiMainSource(stores.settings, AiSource.sennitAi);
      subscribe();
      answer(AiSearchConsent.all);
      gateway.refuse = (422, '{"error": {"type": "budget_exceeded"}}');
      final backfill = await settled(app());
      final en = lookupAppL10n(const Locale('en'));
      expect(backfill.pausedReason, en.sennitAiLimitMonthly);
      expect(gateway.batches, [20], reason: 'not once more per message');

      gateway.refuse = null;
      await backfill.retryNow();
      expect(backfill.pending, 0);
      expect(backfill.pausedReason, isNull);
    });

    test('very long messages are cut, never refused', () async {
      index('1', 'a${'😀' * 3000}');
      setAiMainSource(stores.settings, AiSource.sennitAi);
      subscribe();
      answer(AiSearchConsent.all);
      await settled(app());
      expect(gateway.texts.single.length, lessThanOrEqualTo(2000));
      expect(gateway.texts.single, endsWith('😀'));
    });

    test('a dead gateway leaves the results by words, and says so', () async {
      index('1', 'We booked a cabin');
      setAiMainSource(stores.settings, AiSource.sennitAi);
      subscribe();
      answer(AiSearchConsent.all);
      final container = app();
      await settled(container);
      gateway.refuse = (502, '<html>bad gateway</html>');
      final hits = await container
          .read(searchEngineProvider)
          .search(const SearchQuery(text: 'cabin'));
      expect(hits, hasLength(1));
      expect(container.read(semanticSearchErrorProvider).value, isNotNull);

      gateway.refuse = null;
      await container
          .read(searchEngineProvider)
          .search(const SearchQuery(text: 'cabin'));
      expect(container.read(semanticSearchErrorProvider).value, isNull);
    });
  });

  group('on the screen', () {
    final en = lookupAppL10n(const Locale('en'));

    Future<void> pump(
      WidgetTester tester,
      Widget home, {
      EmbeddingProvider? provider,
    }) async {
      tester.view.physicalSize = const Size(600, 3000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storesProvider.overrideWithValue(stores),
            sennitEditionProvider.overrideWithValue(SennitEdition.store),
            storeBillingPlatformProvider.overrideWithValue(true),
            billingStoreProvider.overrideWithValue(null),
            sennitAiEnabledProvider.overrideWithValue(true),
            sennitAiGatewayProvider.overrideWithValue(null),
            chatRepositoryProvider.overrideWithValue(_Repository()),
            if (provider != null)
              embeddingProviderProvider.overrideWithValue(provider),
          ],
          child: MaterialApp(
            localizationsDelegates: weftLocalizationsDelegates,
            supportedLocales: weftSupportedLocales,
            theme: WeftTheme.build(),
            home: home,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
    }

    testWidgets('the search page asks a subscriber, with nothing to set up', (
      tester,
    ) async {
      setAiMainSource(stores.settings, AiSource.sennitAi);
      subscribe();
      await pump(tester, const SearchScreen());
      expect(find.text(en.searchKeywordOnlyNotice), findsNothing);

      await tester.tap(find.byKey(const ValueKey('search-meaning-ask')));
      await tester.pumpAndSettle();
      expect(find.text(en.searchMeaningAskBody), findsOneWidget);
      expect(find.text(en.searchMeaningAll), findsOneWidget);
      expect(find.text(en.searchMeaningUnencrypted), findsOneWidget);
      // What is sent, to whom and that encrypted chats are in it needs no
      // tap; the rest does.
      expect(en.searchMeaningAskBody, contains('Sennit AI'));
      expect(
        find.text(en.searchMeaningAskEncrypted(en.searchMeaningAll)),
        findsOneWidget,
      );
      expect(find.text(en.searchMeaningAskMore), findsNothing);
      await tester.tap(find.text(en.searchMeaningAskShowMore));
      await tester.pumpAndSettle();
      expect(find.text(en.searchMeaningAskMore), findsOneWidget);
      expect(aiSearchConsentOf(stores.settings), isNull);
      await tester.ensureVisible(find.text(en.commonNotNow));
      await tester.tap(find.text(en.commonNotNow));
      await tester.pumpAndSettle();
      expect(aiSearchConsentOf(stores.settings), AiSearchConsent.declined);
      expect(find.byKey(const ValueKey('search-meaning-ask')), findsNothing);
      expect(find.text(en.searchKeywordOnlyNotice), findsNothing);
    });

    testWidgets('on free requests the search page says nothing', (
      tester,
    ) async {
      stores.settings.setBool(WeftSettings.sennitAiFree, value: true);
      setAiMainSource(stores.settings, AiSource.sennitAi);
      await pump(tester, const SearchScreen());
      expect(find.text(en.searchKeywordOnlyNotice), findsNothing);
      expect(find.byKey(const ValueKey('search-meaning-ask')), findsNothing);
    });

    testWidgets('without Sennit AI the page still says what to set up', (
      tester,
    ) async {
      setAiMainSource(stores.settings, AiSource.server);
      await pump(tester, const SearchScreen());
      expect(find.text(en.searchKeywordOnlyNotice), findsOneWidget);
    });

    testWidgets('picking Sennit AI in the settings asks there and then', (
      tester,
    ) async {
      subscribe();
      await pump(tester, const AiSettingsScreen());
      expect(find.byKey(const ValueKey('search-meaning-sheet')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('ai-source-sennit_ai')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('search-meaning-sheet')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('search-meaning-declined')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('ai-search-meaning')), findsOneWidget);
      expect(find.text(en.aiSourceOff), findsOneWidget);
    });

    testWidgets('the features list does not send a subscriber to download', (
      tester,
    ) async {
      setAiMainSource(stores.settings, AiSource.sennitAi);
      subscribe();
      await pump(tester, const AiFeaturesScreen());
      await tester.scrollUntilVisible(
        find.text(en.searchMeaningAskTitle),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text(en.aiFeatureHintSearch), findsNothing);
    });

    testWidgets('after signing out, the next account is asked for itself', (
      tester,
    ) async {
      setAiMainSource(stores.settings, AiSource.sennitAi);
      subscribe();
      answer(AiSearchConsent.all);
      stores.db.wipe();
      stores.sennitAiKey = null;
      expect(aiSearchConsentOf(stores.settings), isNull);

      stores.sennitAiKey = 'sk-next';
      setAiMainSource(stores.settings, AiSource.sennitAi);
      subscribe(viaAccount: true);
      await pump(tester, const SearchScreen());
      expect(find.byKey(const ValueKey('search-meaning-ask')), findsOneWidget);
    });

    testWidgets('a typed phone number asks no server', (tester) async {
      index('1', 'Mia: 0151 2345678');
      setAiMainSource(stores.settings, AiSource.sennitAi);
      subscribe();
      answer(AiSearchConsent.all);
      final server = _Slow();
      await pump(tester, const SearchScreen(), provider: server);
      // The history itself is asked for; only what is typed counts here.
      server.queries.clear();
      for (final text in ['0151', '0151 2345678', 'call 0151 2345678']) {
        await tester.enterText(find.byType(TextField), text);
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(seconds: 1));
        expect(find.byType(CircularProgressIndicator), findsNothing);
      }
      expect(server.queries, isEmpty);
      await tester.enterText(find.byType(TextField), 'cabin');
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 400));
      expect(server.queries, ['cabin']);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('the tip asks the question, and keeps the answer', (
      tester,
    ) async {
      setAiMainSource(stores.settings, AiSource.sennitAi);
      subscribe();
      final shown = ValueNotifier(true);
      await pump(
        tester,
        ValueListenableBuilder(
          valueListenable: shown,
          builder: (_, there, _) => !there
              ? const SizedBox()
              : Consumer(
                  builder: (context, ref, _) => TextButton(
                    onPressed: () {
                      openTipPage(
                        context,
                        ref,
                        Tip.searchByMeaning,
                        costsPro: false,
                      );
                      // As the card does, which is gone once it is followed.
                      shown.value = false;
                    },
                    child: const Text('tip'),
                  ),
                ),
        ),
      );
      await tester.tap(find.text('tip'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(en.commonNotNow));
      await tester.pumpAndSettle();
      expect(aiSearchConsentOf(stores.settings), AiSearchConsent.declined);
    });

    testWidgets('results by words do not wait for the server', (tester) async {
      index('1', 'We booked a cabin');
      setAiMainSource(stores.settings, AiSource.sennitAi);
      subscribe();
      answer(AiSearchConsent.all);
      final slow = _Slow();
      await pump(tester, const SearchScreen(), provider: slow);
      await tester.enterText(find.byType(TextField), 'cabin');
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      expect(find.text('We booked a cabin'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 400));
      expect(slow.asked, greaterThan(0));
      expect(find.text('We booked a cabin'), findsOneWidget);

      slow.answer.completeError(const EmbeddingException('gone'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('We booked a cabin'), findsOneWidget);
      expect(find.textContaining(en.searchMeaningWordsOnly), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    });
  });
}

/// A server that takes its time.
class _Slow implements EmbeddingProvider {
  final answer = Completer<List<Int8List>>();
  final queries = <String>[];
  int asked = 0;

  @override
  String get modelId => SennitAi.embedModel;
  @override
  int get dimensions => SennitAi.embedDimensions;
  @override
  Future<List<Int8List>> embed(List<String> texts) {
    asked++;
    queries.addAll(texts);
    return answer.future;
  }

  @override
  void dispose() {}
}
