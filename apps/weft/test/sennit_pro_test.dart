/// Sennit Pro: what a store build locks, what unlocks it, and what never locks.
///
/// Three layers, each pinned on its own. The model decides from an edition,
/// a platform and a purchase record; the controller turns store updates into
/// that record and acknowledges every purchase, since Play refunds one that is
/// left unacknowledged; and the gates make a locked feature go quiet even
/// when its settings are filled in, because a user who configured an endpoint
/// before Pro existed must not keep using it through the back door.
library;

import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:weft_ai/weft_ai.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_store/weft_store.dart';

import 'package:weft/app/auto_reply_providers.dart';
import 'package:weft/app/billing_providers.dart';
import 'package:weft/app/home_assistant_providers.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/mcp_service.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/search_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/data/demo_repository.dart';
import 'package:weft/features/settings/pro_screen.dart';
import 'package:weft/features/settings/settings_screen.dart';
import 'package:weft/services/billing/billing_store.dart';
import 'package:weft/services/billing/entitlements.dart';
import 'package:weft/services/billing/license_client.dart';

import 'support/shown_secret.dart';

/// A licence service that knows one key, counts its devices as the real one
/// does (see tooling/licensing/decide.js), and can be switched off.
class _FakeLicenses {
  static const good = 'BRAID-ABCDE-FGHJK-LMNPQ-RSTUV';
  final asked = <String>[];
  final bodies = <Map<String, Object?>>[];
  bool online = true;
  bool revoked = false;
  int limit = 5;

  /// device hash → its row; `removed` rows keep their place in the map.
  final rows =
      <String, ({int id, String name, String platform, bool removed})>{};
  var _nextId = 1;

  void addDevice(String device, {String name = '', bool removed = false}) =>
      rows[device] = (
        id: _nextId++,
        name: name,
        platform: 'linux',
        removed: removed,
      );

  int get active => rows.values.where((r) => !r.removed).length;

  LicenseClient get client => LicenseClient(
    api: Uri.parse('https://licences.example/braid/'),
    httpClient: MockClient((request) async {
      expect(request.method, 'POST');
      final body = jsonDecode(request.body) as Map<String, Object?>;
      final key = body['license']! as String;
      asked.add(key);
      bodies.add(body);
      if (!online) return http.Response('bad gateway', 502);
      if (key != good || revoked) {
        return http.Response('{"valid": false, "status": "invalid"}', 200);
      }
      final device = body['device']! as String;
      expect(device, matches(RegExp(r'^[0-9a-f]{64}$')));
      if (request.url.path == '/braid/activate') {
        final known = rows[device];
        String status;
        if (known != null && known.removed && body['action'] == 'revalidate') {
          status = 'removed';
        } else if (known != null && !known.removed) {
          status = 'active';
        } else if (active >= limit) {
          status = 'limit';
        } else {
          if (known != null) {
            rows[device] = (
              id: known.id,
              name: known.name,
              platform: known.platform,
              removed: false,
            );
          } else {
            addDevice(device);
          }
          status = 'active';
        }
        return http.Response(
          jsonEncode({
            'valid': status == 'active',
            'status': status,
            'devices': active,
            'limit': limit,
          }),
          200,
        );
      }
      expect(request.url.path, '/braid/devices');
      final id = body['id'];
      for (final MapEntry(key: hash, value: row) in rows.entries.toList()) {
        if (row.id != id || row.removed) continue;
        if (body['action'] == 'remove') {
          rows[hash] = (
            id: row.id,
            name: row.name,
            platform: row.platform,
            removed: true,
          );
        } else if (body['action'] == 'rename') {
          rows[hash] = (
            id: row.id,
            name: body['name']! as String,
            platform: row.platform,
            removed: false,
          );
        }
      }
      return http.Response(
        jsonEncode({
          'valid': true,
          'status': 'active',
          'limit': limit,
          'devices': [
            for (final MapEntry(key: hash, value: row) in rows.entries)
              if (!row.removed)
                {
                  'id': row.id,
                  'name': row.name,
                  'platform': row.platform,
                  'last_seen': '2026-12-01T10:00:00.000Z',
                  'current': hash == device,
                },
          ],
        }),
        200,
      );
    }),
  );
}

/// This install's id in the tests, and another device's.
final _thisDevice = LicenseDevice.hash('11111111-1111-4111-8111-111111111111');
final _otherDevice = LicenseDevice.hash('22222222-2222-4222-8222-222222222222');

class _FakeStore implements BillingStore {
  final controller = StreamController<List<StorePurchase>>.broadcast();
  bool available = true;

  /// Never answers, like Play's billing service when it fails to connect.
  bool silent = false;
  int restores = 0;
  final bought = <String>[];
  final completed = <StorePurchase>[];
  List<StoreOffer> catalogue = const [
    StoreOffer(
      productId: 'sennit_ai_yearly',
      title: 'Sennit AI yearly',
      price: '€59.99',
    ),
    StoreOffer(
      productId: 'sennit_ai_monthly',
      title: 'Sennit AI monthly',
      price: '€5.99',
      freeTrial: true,
    ),
    StoreOffer(
      productId: 'braid_pro_lifetime',
      title: 'Lifetime',
      price: '€24.99',
    ),
  ];

  @override
  Stream<List<StorePurchase>> get purchases => controller.stream;

  @override
  Future<bool> isAvailable() =>
      silent ? Completer<bool>().future : Future.value(available);

  @override
  Future<List<StoreOffer>> offers(Set<String> productIds) async => [
    for (final o in catalogue)
      if (productIds.contains(o.productId)) o,
  ];

  @override
  Future<bool> buy(String productId) async {
    bought.add(productId);
    return true;
  }

  @override
  Future<void> restore() async => restores++;

  @override
  Future<void> complete(StorePurchase purchase) async =>
      completed.add(purchase);

  Future<void> close() => controller.close();
}

StorePurchase _purchase(
  String id, {
  StorePurchaseStatus status = StorePurchaseStatus.purchased,
  bool needsCompletion = true,
  String? error,
}) => StorePurchase(
  productId: id,
  status: status,
  needsCompletion: needsCompletion,
  error: error,
);

void main() {
  final t0 = DateTime.utc(2026, 10, 22, 12);

  group('the model', () {
    test('only an explicit store define is the store edition', () {
      expect(SennitEdition.parse('store'), SennitEdition.store);
      expect(SennitEdition.parse(' Store '), SennitEdition.store);
      expect(SennitEdition.parse(''), SennitEdition.community);
      expect(SennitEdition.parse('pro'), SennitEdition.community);
      expect(SennitEdition.parse('direct'), SennitEdition.direct);
      // Tests and source builds carry no define.
      expect(SennitEdition.current, SennitEdition.community);
    });

    test(
      'a community build or a store build without a store charges no one',
      () {
        for (final status in const [
          ProStatus(
            edition: SennitEdition.community,
            storeBillingPlatform: true,
          ),
          ProStatus(edition: SennitEdition.store, storeBillingPlatform: false),
        ]) {
          expect(status.charges, isFalse);
          // Every feature of the app; Sennit AI costs a server, and a build
          // that cannot take a subscription has no way to pay for it.
          for (final f in ProFeature.values) {
            expect(status.unlocks(f), f.inPro, reason: f.name);
          }
        }
      },
    );

    test('a direct build charges on every platform, by licence key', () {
      for (final phone in [true, false]) {
        final status = ProStatus(
          edition: SennitEdition.direct,
          storeBillingPlatform: phone,
        );
        expect(status.charges, isTrue);
        expect(status.sellsByLicense, isTrue);
        expect(status.sellsInStore, isFalse);
        expect(status.unlocks(ProFeature.aiReplies), isFalse);
      }
    });

    test('a typed key is tidied, and anything else costs no request', () {
      expect(
        normalizeLicenseKey('  braid-abcde-fghjk-lmnpq-rstuv '),
        _FakeLicenses.good,
      );
      expect(normalizeLicenseKey('BRAID-ABCDE'), isNull);
      expect(normalizeLicenseKey('WSLM-ABCDE-FGHJK-LMNPQ-RSTUV'), isNull);
      expect(normalizeLicenseKey(''), isNull);
    });

    test('a store build on a phone locks every Pro feature until bought', () {
      const locked = ProStatus(
        edition: SennitEdition.store,
        storeBillingPlatform: true,
      );
      expect(locked.charges, isTrue);
      for (final f in ProFeature.values) {
        expect(locked.unlocks(f), isFalse, reason: f.name);
      }
      final owned = locked.withOwnership(
        ProOwnership(productId: ProProduct.lifetime.id, confirmedAt: t0),
      );
      expect(owned.unlocks(ProFeature.mcpServer), isTrue);
      // Pro is the app, not a model: Sennit AI stays locked.
      expect(owned.unlocks(ProFeature.hostedAi), isFalse);
    });

    test('a Sennit AI subscription includes every Pro feature', () {
      final subscribed =
          const ProStatus(
            edition: SennitEdition.store,
            storeBillingPlatform: true,
          ).withAiSubscription(
            ProOwnership(
              productId: ProProduct.sennitAiYearly.id,
              confirmedAt: t0,
            ),
          );
      for (final f in ProFeature.values) {
        expect(subscribed.unlocks(f, now: t0), isTrue, reason: f.name);
      }
      expect(subscribed.owned(now: t0), isFalse);
      expect(subscribed.subscribed(now: t0), isTrue);

      // A week past the store's last word, it lapses like any subscription.
      final later = t0.add(const Duration(days: 8));
      expect(subscribed.unlocks(ProFeature.hostedAi, now: later), isFalse);
      expect(subscribed.unlocks(ProFeature.aiReplies, now: later), isFalse);
    });

    test(
      'a lifetime purchase never lapses; a subscription does after grace',
      () {
        final lifetime = ProOwnership(
          productId: ProProduct.lifetime.id,
          confirmedAt: t0,
        );
        final monthly = ProOwnership(
          productId: ProProduct.sennitAiMonthly.id,
          confirmedAt: t0,
        );
        final years = t0.add(const Duration(days: 3650));
        expect(lifetime.isActive(years), isTrue);

        final edge = t0.add(ProOwnership.subscriptionGrace);
        expect(monthly.isActive(edge), isTrue);
        expect(monthly.isActive(edge.add(const Duration(minutes: 1))), isFalse);
      },
    );

    test('lifetime beats a subscription, whichever was confirmed later', () {
      final lifetime = ProOwnership(
        productId: ProProduct.lifetime.id,
        confirmedAt: t0,
      );
      final later = ProOwnership(
        productId: ProProduct.sennitAiMonthly.id,
        confirmedAt: t0.add(const Duration(days: 1)),
      );
      expect(later.strongest(lifetime), lifetime);
      expect(lifetime.strongest(later), lifetime);
    });

    test('Pro given to the account counts only while it is confirmed', () {
      final given = ProOwnership(
        productId: ProProduct.lifetime.id,
        confirmedAt: t0,
        viaAccount: true,
      );
      final edge = t0.add(ProOwnership.accountGrantGrace);
      expect(given.isActive(edge), isTrue);
      expect(given.isActive(edge.add(const Duration(minutes: 1))), isFalse);
      // Bought, it never lapses.
      final bought = ProOwnership(
        productId: ProProduct.lifetime.id,
        confirmedAt: t0,
      );
      expect(bought.isActive(edge.add(const Duration(days: 999))), isTrue);
    });

    test('Pro bought beats Pro given, whichever was confirmed later', () {
      final bought = ProOwnership(
        productId: ProProduct.lifetime.id,
        confirmedAt: t0,
      );
      final given = ProOwnership(
        productId: ProProduct.lifetime.id,
        confirmedAt: t0.add(const Duration(days: 1)),
        viaAccount: true,
      );
      expect(given.strongest(bought), bought);
      expect(bought.strongest(given), bought);
    });

    test('the saved record round-trips, and junk reads as nothing', () {
      final record = ProOwnership(
        productId: ProProduct.sennitAiMonthly.id,
        confirmedAt: t0,
      );
      expect(ProOwnership.fromJson(record.toJson()), record);
      expect(ProOwnership.fromJson(null), isNull);
      expect(
        ProOwnership.fromJson({'product': 'x', 'confirmed': '$t0'}),
        isNull,
      );
      expect(
        ProOwnership.fromJson({
          'product': ProProduct.lifetime.id,
          'confirmed': 'yesterday',
        }),
        isNull,
      );
    });
  });

  group('the controller and the gates', () {
    late WeftStores stores;
    late _FakeStore store;
    late ProviderContainer container;
    var verified = true;
    var gatewayStatus = 200;
    final activations = <Map<Object?, Object?>>[];
    // What the gateway says to `/account/grants`: Pro given or not, or no
    // answer (null).
    bool? proGranted = false;
    final grantAsks = <Map<Object?, Object?>>[];

    setUp(() {
      verified = true;
      gatewayStatus = 200;
      activations.clear();
      proGranted = false;
      grantAsks.clear();
      stores = WeftStores.inMemory();
      store = _FakeStore();
      container = ProviderContainer(
        overrides: [
          storesProvider.overrideWithValue(stores),
          sennitEditionProvider.overrideWithValue(SennitEdition.store),
          storeBillingPlatformProvider.overrideWithValue(true),
          billingStoreProvider.overrideWithValue(store),
          purchaseVerifierProvider.overrideWithValue((_) async => verified),
          sennitAiEnabledProvider.overrideWithValue(true),
          sennitAiProverProvider.overrideWithValue(
            () async =>
                (accessToken: 'openid-token', serverName: 'example.org'),
          ),
          sennitAiGatewayProvider.overrideWithValue(
            SennitAiGateway(
              baseUrl: Uri.parse('https://ai.example/v1'),
              httpClient: MockClient((request) async {
                if (request.url.path.endsWith('/account/grants')) {
                  grantAsks.add(jsonDecode(request.body) as Map);
                  final granted = proGranted;
                  return granted == null
                      ? http.Response('', 503)
                      : http.Response(
                          jsonEncode({
                            'pro': {'pro': granted, 'expires_at': null},
                          }),
                          200,
                        );
                }
                activations.add(jsonDecode(request.body) as Map);
                return gatewayStatus == 200
                    ? http.Response('{"key": "sk-sennit"}', 200)
                    : http.Response('', gatewayStatus);
              }),
            ),
          ),
        ],
      );
    });

    tearDown(() async {
      container.dispose();
      await store.close();
      stores.dispose();
    });

    ProController controller() =>
        container.read(proControllerProvider.notifier);
    ProStatus status() => container.read(proControllerProvider);

    test(
      'start listens and restores, once however often it is called',
      () async {
        await controller().start();
        await controller().start();
        expect(store.restores, 1);
        expect(store.controller.hasListener, isTrue);
      },
    );

    test('a purchase unlocks, is saved and is acknowledged', () async {
      expect(status().unlocks(ProFeature.aiReplies), isFalse);
      await controller().handle([_purchase(ProProduct.lifetime.id)]);

      expect(status().unlocks(ProFeature.aiReplies), isTrue);
      expect(store.completed, hasLength(1));
      final saved = ProOwnership.fromJson(
        stores.settings.getJson(kProOwnershipSetting),
      );
      expect(saved?.productId, ProProduct.lifetime.id);

      // And a fresh launch reads it back without asking the store.
      final relaunch = ProviderContainer(
        overrides: [
          storesProvider.overrideWithValue(stores),
          sennitEditionProvider.overrideWithValue(SennitEdition.store),
          storeBillingPlatformProvider.overrideWithValue(true),
          billingStoreProvider.overrideWithValue(null),
        ],
      );
      addTearDown(relaunch.dispose);
      expect(
        relaunch.read(proControllerProvider).unlocks(ProFeature.mcpServer),
        isTrue,
      );
    });

    test('purchases arriving on the stream are handled after start', () async {
      await controller().start();
      store.controller.add([
        _purchase(
          ProProduct.sennitAiMonthly.id,
          status: StorePurchaseStatus.restored,
        ),
      ]);
      await pumpEventQueue();
      expect(status().subscribed(), isTrue);
      expect(status().owned(), isFalse);
    });

    test(
      'an unknown product unlocks nothing but is still acknowledged',
      () async {
        await controller().handle([_purchase('someone_elses_product')]);
        expect(status().owned(), isFalse);
        expect(store.completed, hasLength(1));
      },
    );

    test('a purchase the verifier rejects unlocks nothing', () async {
      verified = false;
      await controller().handle([_purchase(ProProduct.lifetime.id)]);
      expect(status().owned(), isFalse);
      expect(stores.settings.getJson(kProOwnershipSetting), isNull);
    });

    test(
      'Pro and Sennit AI are kept apart, so neither replaces the other',
      () async {
        await controller().handle([_purchase(ProProduct.lifetime.id)]);
        await controller().handle([_purchase(ProProduct.sennitAiMonthly.id)]);
        expect(status().ownership?.productId, ProProduct.lifetime.id);
        expect(
          status().aiSubscription?.productId,
          ProProduct.sennitAiMonthly.id,
        );
        expect(
          ProOwnership.fromJson(
            stores.settings.getJson(kSennitAiSubscriptionSetting),
          )?.productId,
          ProProduct.sennitAiMonthly.id,
        );
      },
    );

    test('pending and failed purchases are reported to the screen', () async {
      await controller().handle([
        _purchase(
          ProProduct.sennitAiMonthly.id,
          status: StorePurchaseStatus.pending,
          needsCompletion: false,
        ),
      ]);
      expect(container.read(proCheckoutProvider).phase, CheckoutPhase.pending);
      expect(store.completed, isEmpty);

      await controller().handle([
        _purchase(
          ProProduct.sennitAiMonthly.id,
          status: StorePurchaseStatus.error,
          error: 'declined',
        ),
      ]);
      final checkout = container.read(proCheckoutProvider);
      expect(checkout.phase, CheckoutPhase.failed);
      expect(checkout.error, 'declined');
      expect(status().owned(), isFalse);
    });

    test('a lapsed subscription locks and asks the store again', () async {
      stores.settings.setJson(
        kSennitAiSubscriptionSetting,
        ProOwnership(
          productId: ProProduct.sennitAiMonthly.id,
          confirmedAt: DateTime.now().subtract(const Duration(days: 8)),
        ).toJson(),
      );
      expect(status().unlocks(ProFeature.aiReplies), isFalse);
      await pumpEventQueue();
      expect(store.restores, 1);

      // The store confirms it is still live: unlocked again.
      await controller().handle([
        _purchase(
          ProProduct.sennitAiMonthly.id,
          status: StorePurchaseStatus.restored,
        ),
      ]);
      expect(status().unlocks(ProFeature.aiReplies), isTrue);
    });

    test('a Sennit AI purchase is swapped for the account’s key', () async {
      StorePurchase bought() => StorePurchase(
        productId: ProProduct.sennitAiMonthly.id,
        status: StorePurchaseStatus.purchased,
        token: 'play-token',
      );
      await controller().handle([bought()]);
      expect(stores.sennitAiKey, 'sk-sennit');
      expect(activations.single['product'], ProProduct.sennitAiMonthly.id);
      expect(activations.single['token'], 'play-token');
      // The account is proven by the homeserver, not claimed by the app.
      expect(activations.single['openid'], {
        'access_token': 'openid-token',
        'matrix_server_name': 'example.org',
      });

      // Every launch's restore asks again — that is the check it is still
      // live — and the same key comes back.
      await controller().handle([bought()]);
      expect(activations, hasLength(2));
      expect(stores.sennitAiKey, 'sk-sennit');

      // Pro alone never asks the gateway.
      await controller().handle([
        StorePurchase(
          productId: ProProduct.lifetime.id,
          status: StorePurchaseStatus.purchased,
          token: 'other',
        ),
      ]);
      expect(activations, hasLength(2));
    });

    test(
      'a restored subscription the gateway rejects unlocks nothing',
      () async {
        // What a StoreKit restore can replay: a subscription that has lapsed.
        gatewayStatus = 402;
        await controller().handle([
          StorePurchase(
            productId: ProProduct.sennitAiMonthly.id,
            status: StorePurchaseStatus.restored,
            needsCompletion: true,
            token: 'jws',
          ),
        ]);
        expect(status().subscribed(), isFalse);
        expect(status().unlocks(ProFeature.aiReplies), isFalse);
        expect(stores.settings.getJson(kSennitAiSubscriptionSetting), isNull);
        expect(store.completed, hasLength(1));
      },
    );

    test('an unreachable gateway does not take a live purchase away', () async {
      gatewayStatus = 503;
      await controller().handle([
        StorePurchase(
          productId: ProProduct.sennitAiMonthly.id,
          status: StorePurchaseStatus.purchased,
          token: 'play-token',
        ),
      ]);
      expect(status().subscribed(), isTrue);
      expect(stores.sennitAiKey, isNull);
    });

    test(
      'a store build picks up Sennit AI given to the account, unbought',
      () async {
        await controller().start();
        // The account check runs unawaited and writes through the stores, so
        // one turn of the event queue is not always enough on a busy runner.
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (!status().subscribed() && DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        // The same token-less question the release page's builds ask.
        expect(activations.single.containsKey('token'), isFalse);
        expect(activations.single.containsKey('product'), isFalse);
        expect(activations.single['openid'], {
          'access_token': 'openid-token',
          'matrix_server_name': 'example.org',
        });
        expect(status().subscribed(), isTrue);
        expect(status().aiSubscription!.viaAccount, isTrue);
        expect(status().unlocks(ProFeature.hostedAi), isTrue);
        expect(stores.sennitAiKey, 'sk-sennit');
        expect(
          ProOwnership.fromJson(
            stores.settings.getJson(kSennitAiSubscriptionSetting),
          )!.viaAccount,
          isTrue,
        );
      },
    );

    test(
      'launches and resumes ask the account at most every few hours',
      () async {
        gatewayStatus = 402;
        await controller().checkAccountIfDue();
        await controller().checkAccountIfDue();
        expect(activations, hasLength(1));
        expect(status().subscribed(), isFalse);

        stores.settings.setString(
          kSennitAiAccountCheckSetting,
          DateTime.now()
              .subtract(
                ProController.accountRecheck + const Duration(minutes: 1),
              )
              .toUtc()
              .toIso8601String(),
        );
        gatewayStatus = 200;
        await controller().checkAccountIfDue();
        expect(activations, hasLength(2));
        expect(status().subscribed(), isTrue);

        // No answer is not an answer: the next resume asks again.
        stores.settings.remove(kSennitAiAccountCheckSetting);
        gatewayStatus = 503;
        await controller().checkAccountIfDue();
        await controller().checkAccountIfDue();
        expect(activations, hasLength(4));
        expect(status().subscribed(), isTrue);
      },
    );

    test('the account’s no ends only what the account vouched for', () async {
      await controller().checkAccount();
      expect(status().aiSubscription!.viaAccount, isTrue);
      gatewayStatus = 402;
      expect(await controller().checkAccount(), SennitAiActivation.rejected);
      expect(status().subscribed(), isFalse);
      expect(stores.settings.getJson(kSennitAiSubscriptionSetting), isNull);

      // A subscription this phone's store confirmed is the store's to end.
      gatewayStatus = 200;
      await controller().handle([
        StorePurchase(
          productId: ProProduct.sennitAiYearly.id,
          status: StorePurchaseStatus.purchased,
          token: 'play-token',
        ),
      ]);
      gatewayStatus = 402;
      await controller().checkAccount();
      expect(status().subscribed(), isTrue);
      expect(status().aiSubscription!.viaAccount, isFalse);
    });

    test('the account’s yes leaves a store subscription the store’s', () async {
      await controller().handle([
        StorePurchase(
          productId: ProProduct.sennitAiYearly.id,
          status: StorePurchaseStatus.purchased,
          token: 'play-token',
        ),
      ]);
      await controller().checkAccount();
      expect(status().aiSubscription!.productId, ProProduct.sennitAiYearly.id);
      expect(status().aiSubscription!.viaAccount, isFalse);
    });

    test('restoring access asks the store and the account', () async {
      gatewayStatus = 402;
      expect(await controller().restoreAccess(), SennitAiActivation.rejected);
      expect(store.restores, 1);
      expect(activations.single.containsKey('token'), isFalse);
    });

    test('Pro given to the account unlocks a store build', () async {
      gatewayStatus = 402;
      expect(status().unlocks(ProFeature.aiReplies), isFalse);
      proGranted = true;
      await controller().checkAccount();
      expect(grantAsks.single['openid'], {
        'access_token': 'openid-token',
        'matrix_server_name': 'example.org',
      });
      expect(status().owned(), isTrue);
      expect(status().ownership!.viaAccount, isTrue);
      expect(status().unlocks(ProFeature.aiReplies), isTrue);
      // Pro brings no Sennit AI.
      expect(status().unlocks(ProFeature.hostedAi), isFalse);
      expect(
        ProOwnership.fromJson(
          stores.settings.getJson(kProOwnershipSetting),
        )!.viaAccount,
        isTrue,
      );

      // No answer changes nothing; a no takes it back.
      proGranted = null;
      await controller().checkAccount();
      expect(status().owned(), isTrue);
      proGranted = false;
      await controller().checkAccount();
      expect(status().owned(), isFalse);
      expect(stores.settings.getJson(kProOwnershipSetting), isNull);
    });

    test('the account’s no leaves Pro bought in the store alone', () async {
      await controller().handle([
        StorePurchase(
          productId: ProProduct.lifetime.id,
          status: StorePurchaseStatus.purchased,
        ),
      ]);
      proGranted = true;
      await controller().checkAccount();
      expect(status().ownership!.viaAccount, isFalse, reason: 'bought wins');
      proGranted = false;
      await controller().checkAccount();
      expect(status().owned(), isTrue);
    });

    test(
      'restoring purchases also asks the account, however recently',
      () async {
        // Asked a moment ago, before Pro was given.
        await controller().checkAccount();
        expect(grantAsks, hasLength(1));
        expect(status().owned(), isFalse);
        proGranted = true;
        await controller().restore();
        expect(store.restores, 1);
        expect(grantAsks, hasLength(2));
        expect(status().owned(), isTrue);
      },
    );

    test('offers come back in the order Pro lists them', () async {
      final offers = await controller().offers();
      expect(offers.map((o) => o.productId), [
        ProProduct.lifetime.id,
        ProProduct.sennitAiMonthly.id,
        ProProduct.sennitAiYearly.id,
      ]);
      store.available = false;
      await expectLater(
        controller().offers(),
        throwsA(isA<StoreUnreachable>()),
      );
    });

    test('a configured endpoint stays unused until Pro is bought', () async {
      stores.settings
        ..setString(WeftSettings.llmBaseUrl, 'http://nas.local:11434/v1')
        ..setString(WeftSettings.llmModel, 'llama3')
        ..setString(WeftSettings.homeAssistantUrl, 'http://ha.local:8123')
        ..setBool(WeftSettings.embeddingEnabled, value: true)
        ..setString(WeftSettings.embeddingBaseUrl, 'http://nas.local:11434/v1');
      stores.homeAssistantToken = 'token';

      expect(container.read(autoReplyEndpointProvider), isNull);
      expect(container.read(homeAssistantProvider), isNull);
      expect(container.read(embeddingProviderProvider), isNull);
      expect(
        await container.read(transcriptionProviderProvider.future),
        isNull,
      );
      await expectLater(
        container.read(mcpServiceProvider).start(),
        throwsA(isA<ProFeatureLocked>()),
      );

      await controller().handle([_purchase(ProProduct.lifetime.id)]);

      expect(container.read(autoReplyEndpointProvider), isNotNull);
      expect(container.read(homeAssistantProvider), isNotNull);
      expect(container.read(embeddingProviderProvider), isNotNull);
    });
  });

  group('a licence key in a direct build', () {
    late WeftStores stores;
    late _FakeLicenses licences;
    late ProviderContainer container;

    setUp(() {
      stores = WeftStores.inMemory();
      licences = _FakeLicenses();
      container = ProviderContainer(
        overrides: [
          storesProvider.overrideWithValue(stores),
          sennitEditionProvider.overrideWithValue(SennitEdition.direct),
          storeBillingPlatformProvider.overrideWithValue(false),
          licenseClientProvider.overrideWithValue(licences.client),
          licenseDeviceIdProvider.overrideWithValue(() async => _thisDevice),
        ],
      );
    });

    tearDown(() {
      container.dispose();
      stores.dispose();
    });

    ProController controller() =>
        container.read(proControllerProvider.notifier);
    ProStatus status() => container.read(proControllerProvider);

    /// The stored licence as if last confirmed [ago], in this version's
    /// format or, with [legacy], the one from before devices were counted.
    void lastChecked(Duration ago, {bool legacy = false}) =>
        stores.settings.setJson(kProLicenseSetting, {
          'key': _FakeLicenses.good,
          'checked': DateTime.now().subtract(ago).toUtc().toIso8601String(),
          if (!legacy) 'v': 2,
        });

    /// A fresh launch: the controller reads the record again, then starts.
    Future<void> relaunch() async {
      container.invalidate(proControllerProvider);
      await controller().start();
      await pumpEventQueue();
    }

    test(
      'a good key takes a place for this device and is remembered',
      () async {
        expect(status().unlocks(ProFeature.mcpServer), isFalse);
        final answer = await controller().activateLicense(
          ' braid-abcde-fghjk-lmnpq-rstuv',
        );
        expect(answer.verdict, LicenseVerdict.valid);
        expect(status().unlocks(ProFeature.mcpServer), isTrue);
        expect(controller().licenseKey, _FakeLicenses.good);
        expect(
          ProOwnership.fromJson(
            stores.settings.getJson(kProOwnershipSetting),
          )?.product,
          ProProduct.lifetime,
        );
        // The key, the anonymous id and the platform: nothing else.
        expect(licences.bodies.single.keys, {
          'license',
          'device',
          'platform',
          'action',
        });
        expect(licences.bodies.single['device'], _thisDevice);
        expect(licences.bodies.single['action'], 'activate');
        expect(licences.rows.keys, [_thisDevice]);
      },
    );

    test('an unknown key and a mistyped one unlock nothing', () async {
      expect(
        (await controller().activateLicense(
          'BRAID-22222-22222-22222-22222',
        )).verdict,
        LicenseVerdict.invalid,
      );
      expect(
        (await controller().activateLicense('nonsense')).verdict,
        LicenseVerdict.invalid,
      );
      expect(licences.asked, ['BRAID-22222-22222-22222-22222']);
      expect(status().owned(), isFalse);
    });

    test('an unreachable service is not a verdict on the key', () async {
      licences.online = false;
      expect(
        (await controller().activateLicense(_FakeLicenses.good)).verdict,
        LicenseVerdict.unreachable,
      );
      expect(status().owned(), isFalse);
    });

    test('a key in use on five other devices is turned away here', () async {
      for (var i = 0; i < 5; i++) {
        licences.addDevice(LicenseDevice.hash('other-$i'));
      }
      final answer = await controller().activateLicense(_FakeLicenses.good);
      expect(answer.verdict, LicenseVerdict.limit);
      expect(answer.limit, 5);
      expect(status().owned(), isFalse);
      expect(controller().licenseKey, isNull);

      // Freeing a place from here, with the typed key, lets it in.
      final listed = await controller().licenseDevices(key: _FakeLicenses.good);
      expect(listed!.devices, hasLength(5));
      await controller().licenseDevices(
        key: _FakeLicenses.good,
        remove: listed.devices.first,
      );
      expect(
        (await controller().activateLicense(_FakeLicenses.good)).verdict,
        LicenseVerdict.valid,
      );
      expect(status().owned(), isTrue);
    });

    test(
      'removing another device frees its place, and renaming sticks',
      () async {
        licences.addDevice(_otherDevice, name: 'Old laptop');
        await controller().activateLicense(_FakeLicenses.good);
        var listed = await controller().licenseDevices();
        expect(listed!.devices.where((d) => d.current), hasLength(1));
        final other = listed.devices.firstWhere((d) => !d.current);
        listed = await controller().licenseDevices(
          rename: (id: other.id, name: 'Kitchen PC'),
        );
        expect(listed!.devices.map((d) => d.name), contains('Kitchen PC'));
        listed = await controller().licenseDevices(remove: other);
        expect(listed!.devices, hasLength(1));
        expect(status().owned(), isTrue);
      },
    );

    test('removing this device locks Pro here and forgets the key', () async {
      await controller().activateLicense(_FakeLicenses.good);
      final listed = await controller().licenseDevices();
      await controller().licenseDevices(
        remove: listed!.devices.singleWhere((d) => d.current),
      );
      expect(status().owned(), isFalse);
      expect(controller().licenseKey, isNull);
      expect(stores.settings.getJson(kProOwnershipSetting), isNull);
    });

    test(
      'removed from another device, Pro pauses here until taken back',
      () async {
        await controller().activateLicense(_FakeLicenses.good);
        licences.addDevice(
          _thisDevice,
          removed: true,
        ); // what the other device did
        lastChecked(const Duration(days: 1));
        await relaunch();
        expect(status().licensePause, LicensePause.removed);
        expect(status().owned(), isFalse);
        expect(status().unlocks(ProFeature.mcpServer), isFalse);
        // The key and the purchase record stay: nothing is lost.
        expect(controller().licenseKey, _FakeLicenses.good);
        expect(stores.settings.getJson(kProOwnershipSetting), isNotNull);

        // A restart offline remembers the pause.
        licences.online = false;
        await relaunch();
        expect(status().licensePause, LicensePause.removed);

        licences.online = true;
        expect(
          (await controller().resumeLicense()).verdict,
          LicenseVerdict.valid,
        );
        expect(status().licensePause, isNull);
        expect(status().owned(), isTrue);
      },
    );

    test('a fresh licence is not asked about again on launch', () async {
      await controller().activateLicense(_FakeLicenses.good);
      licences.asked.clear();
      await controller().start();
      await pumpEventQueue();
      expect(licences.asked, isEmpty);
    });

    test(
      'a launch re-checks, and offline within the grace Pro stays',
      () async {
        await controller().activateLicense(_FakeLicenses.good);
        lastChecked(const Duration(days: 8));
        licences.online = false;
        await relaunch();
        expect(licences.asked.last, _FakeLicenses.good);
        expect(licences.bodies.last['action'], 'revalidate');
        expect(status().owned(), isTrue);
      },
    );

    test(
      'two weeks without a check pause Pro, and the next answer resumes it',
      () async {
        await controller().activateLicense(_FakeLicenses.good);
        lastChecked(
          ProController.licenseOfflineGrace + const Duration(days: 1),
        );
        licences.online = false;
        await relaunch();
        expect(status().licensePause, LicensePause.offline);
        expect(status().owned(), isFalse);
        expect(controller().licenseKey, _FakeLicenses.good);

        licences.online = true;
        await relaunch();
        expect(status().licensePause, isNull);
        expect(status().owned(), isTrue);
      },
    );

    test(
      'a licence from before devices were counted keeps working and registers',
      () async {
        // What version 1.0.28 left behind: a key, a month-old check, no
        // device anywhere.
        stores.settings.setJson(
          kProOwnershipSetting,
          ProOwnership(
            productId: ProProduct.lifetime.id,
            confirmedAt: DateTime(2026, 11, 20),
          ).toJson(),
        );
        lastChecked(const Duration(days: 29), legacy: true);
        licences.online = false;
        await relaunch();
        // Offline at the first launch of this version: the grace starts now.
        expect(status().licensePause, isNull);
        expect(status().owned(), isTrue);

        licences.online = true;
        lastChecked(const Duration(days: 8));
        await relaunch();
        expect(licences.rows.keys, [_thisDevice]);
        expect(status().owned(), isTrue);
      },
    );

    test('a licence the service has deactivated locks again', () async {
      await controller().activateLicense(_FakeLicenses.good);
      lastChecked(const Duration(days: 8));
      licences.revoked = true;
      await relaunch();
      expect(status().owned(), isFalse);
      expect(controller().licenseKey, isNull);
      expect(stores.settings.getJson(kProOwnershipSetting), isNull);
    });
  });

  group('the anonymous licence device id', () {
    test('is a salted SHA-256 of a random UUID', () {
      final id = LicenseDevice.newInstallId();
      expect(
        id,
        matches(
          RegExp(
            r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
          ),
        ),
      );
      expect(LicenseDevice.newInstallId(), isNot(id));
      final hash = LicenseDevice.hash(id);
      expect(hash, matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(LicenseDevice.hash(id), hash);
      expect(
        hash,
        isNot(sha256.convert(utf8.encode(id)).toString()),
        reason: 'the salt keeps the id from matching any other app',
      );
    });
  });

  group('Sennit AI on the web, in a direct build', () {
    late WeftStores stores;
    late ProviderContainer container;
    var activateStatus = 200;
    String pageUrl = 'https://checkout.stripe.com/c/pay/cs_test_1';
    final requests = <http.Request>[];

    setUp(() {
      activateStatus = 200;
      pageUrl = 'https://checkout.stripe.com/c/pay/cs_test_1';
      requests.clear();
      stores = WeftStores.inMemory();
      container = ProviderContainer(
        overrides: [
          storesProvider.overrideWithValue(stores),
          sennitEditionProvider.overrideWithValue(SennitEdition.direct),
          storeBillingPlatformProvider.overrideWithValue(false),
          licenseClientProvider.overrideWithValue(_FakeLicenses().client),
          licenseDeviceIdProvider.overrideWithValue(() async => _thisDevice),
          sennitAiEnabledProvider.overrideWithValue(true),
          sennitAiProverProvider.overrideWithValue(
            () async =>
                (accessToken: 'openid-token', serverName: 'example.org'),
          ),
          sennitAiGatewayProvider.overrideWithValue(
            SennitAiGateway(
              baseUrl: Uri.parse('https://ai.example/v1'),
              httpClient: MockClient((request) async {
                requests.add(request);
                if (request.url.path.endsWith('/activate')) {
                  return activateStatus == 200
                      ? http.Response('{"key": "sk-web"}', 200)
                      : http.Response('', activateStatus);
                }
                return http.Response(jsonEncode({'url': pageUrl}), 200);
              }),
            ),
          ),
        ],
      );
    });

    tearDown(() {
      container.dispose();
      stores.dispose();
    });

    ProController controller() =>
        container.read(proControllerProvider.notifier);
    ProStatus status() => container.read(proControllerProvider);
    Map<Object?, Object?> body(int i) =>
        jsonDecode(requests[i].body) as Map<Object?, Object?>;

    test('checkout and portal are made out to the proven account', () async {
      expect(
        await controller().webCheckout('yearly'),
        Uri.parse('https://checkout.stripe.com/c/pay/cs_test_1'),
      );
      expect(requests.single.url.path, '/v1/account/checkout');
      expect(body(0), {
        'plan': 'yearly',
        'openid': {
          'access_token': 'openid-token',
          'matrix_server_name': 'example.org',
        },
      });
      await controller().webPortal();
      expect(requests.last.url.path, '/v1/account/portal');

      // Only an https page is opened.
      pageUrl = 'javascript:alert(1)';
      expect(await controller().webCheckout('monthly'), isNull);
    });

    test('a paid checkout unlocks once the gateway knows it', () async {
      expect(await controller().checkAccount(), SennitAiActivation.activated);
      expect(body(0)['platform'], 'desktop');
      expect(body(0).containsKey('token'), isFalse);
      expect(status().subscribed(), isTrue);
      expect(status().unlocks(ProFeature.mcpServer), isTrue);
      expect(stores.sennitAiKey, 'sk-web');
    });

    test('a lapsed web subscription locks; no answer keeps it', () async {
      await controller().checkAccount();
      activateStatus = 503;
      await controller().checkAccount();
      expect(status().subscribed(), isTrue);

      activateStatus = 402;
      expect(await controller().checkAccount(), SennitAiActivation.rejected);
      expect(status().subscribed(), isFalse);
      expect(stores.settings.getJson(kSennitAiSubscriptionSetting), isNull);
    });

    test('launch asks the gateway, then not again for a while', () async {
      activateStatus = 402;
      await controller().start();
      await pumpEventQueue();
      expect(requests.single.url.path, '/v1/account/activate');

      await controller().start();
      await pumpEventQueue();
      expect(requests, hasLength(1));
    });
  });

  group('the screens', () {
    final en = lookupAppL10n(const Locale('en'));

    Future<_FakeStore> pump(
      WidgetTester tester,
      Widget home, {
      SennitEdition edition = SennitEdition.store,
      bool sennitAi = false,
      ProOwnership? subscription,
      String? sennitAiKey,
      SennitAiGateway? gateway,
      SennitAiProver? prover,
      void Function(_FakeStore store)? setUpStore,
    }) async {
      // Tall enough for the settings list to build every badged row.
      tester.view.physicalSize = const Size(600, 4000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final stores = WeftStores.inMemory();
      addTearDown(stores.dispose);
      stores.sennitAiKey = sennitAiKey;
      if (subscription != null) {
        stores.settings.setJson(
          kSennitAiSubscriptionSetting,
          subscription.toJson(),
        );
      }
      final store = _FakeStore();
      setUpStore?.call(store);
      addTearDown(store.close);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storesProvider.overrideWithValue(stores),
            // The settings screen asks which networks exist.
            chatRepositoryProvider.overrideWithValue(DemoChatRepository()),
            sennitEditionProvider.overrideWithValue(edition),
            storeBillingPlatformProvider.overrideWithValue(true),
            billingStoreProvider.overrideWithValue(store),
            sennitAiEnabledProvider.overrideWithValue(sennitAi),
            if (gateway != null)
              sennitAiGatewayProvider.overrideWithValue(gateway),
            if (prover != null)
              sennitAiProverProvider.overrideWithValue(prover),
          ],
          child: MaterialApp(
            localizationsDelegates: weftLocalizationsDelegates,
            supportedLocales: weftSupportedLocales,
            theme: WeftTheme.build(),
            home: home,
          ),
        ),
      );
      await tester.pumpAndSettle();
      return store;
    }

    testWidgets('a locked row leads to the Pro screen, not its own', (
      tester,
    ) async {
      await pump(tester, const SettingsScreen());

      // AI, integrations and MCP each carry the badge.
      expect(find.byType(ProBadge), findsNWidgets(3));
      // The Pro row sits near the end of a list that builds lazily. The list
      // is the first scrollable; a text field on the screen is another.
      final list = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(
        find.text(en.proTitle),
        200,
        scrollable: list,
      );
      expect(find.text(en.proTitle), findsOneWidget);

      await tester.scrollUntilVisible(
        find.text(en.settingsMcpTitle),
        -200,
        scrollable: list,
      );
      await tester.tap(find.text(en.settingsMcpTitle));
      await tester.pumpAndSettle();
      expect(find.byType(ProScreen), findsOneWidget);
    });

    testWidgets('a community build shows no badge and no Pro row', (
      tester,
    ) async {
      await pump(
        tester,
        const SettingsScreen(),
        edition: SennitEdition.community,
      );
      expect(find.byType(ProBadge), findsNothing);
      expect(find.text(en.proTitle), findsNothing);
    });

    testWidgets('the Pro screen shows store prices and buys the one tapped', (
      tester,
    ) async {
      final store = await pump(tester, const ProScreen());

      expect(find.text(en.proBuyLifetime('€24.99')), findsOneWidget);
      // Sennit AI is off in this build: no second card, no subscription.
      expect(find.byKey(const ValueKey('sennit-ai-card')), findsNothing);
      expect(find.text(en.proBuyMonthly('€5.99')), findsNothing);
      expect(find.text(en.proSubscriptionNote), findsNothing);

      await tester.tap(find.text(en.proBuyLifetime('€24.99')));
      await tester.pumpAndSettle();
      expect(store.bought, [ProProduct.lifetime.id]);

      await tester.tap(find.text(en.proRestore));
      await tester.pumpAndSettle();
      expect(store.restores, greaterThan(0));
    });

    testWidgets('Pro and Sennit AI are two cards, each with its own price', (
      tester,
    ) async {
      final store = await pump(tester, const ProScreen(), sennitAi: true);

      final pro = find.byKey(const ValueKey('pro-card'));
      final ai = find.byKey(const ValueKey('sennit-ai-card'));
      expect(pro, findsOneWidget);
      expect(ai, findsOneWidget);
      // Pro says it is paid once and brings no model.
      expect(
        find.descendant(of: pro, matching: find.text(en.proOneTimeTag)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: pro, matching: find.text(en.proIntro)),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: pro,
          matching: find.text(en.proBuyLifetime('€24.99')),
        ),
        findsOneWidget,
      );
      // The subscription's prices are on its own card, monthly first.
      expect(
        find.descendant(of: ai, matching: find.text(en.sennitAiTag)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: ai, matching: find.text(en.proBuyMonthly('€5.99'))),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: ai,
          matching: find.text(en.sennitAiBuyYearly('€59.99')),
        ),
        findsOneWidget,
      );
      expect(find.text(en.sennitAiTrialNote), findsOneWidget);
      expect(find.text(en.proSubscriptionNote), findsOneWidget);
      // What the stores require beside a subscription's buy buttons.
      expect(
        find.descendant(of: ai, matching: find.text(en.sennitAiRenewalNote)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: ai, matching: find.text(en.sennitAiTermsLink)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: ai, matching: find.text(en.sennitAiPrivacyLink)),
        findsOneWidget,
      );

      await tester.tap(find.text(en.proBuyMonthly('€5.99')));
      await tester.pumpAndSettle();
      expect(store.bought, [ProProduct.sennitAiMonthly.id]);
    });

    testWidgets('the Sennit AI card stops spinning when the store is silent', (
      tester,
    ) async {
      final store = await pump(
        tester,
        const ProScreen(),
        sennitAi: true,
        setUpStore: (store) => store.silent = true,
      );
      // pumpAndSettle has run past the controller's timeout.
      final ai = find.byKey(const ValueKey('sennit-ai-card'));
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(
        find.descendant(of: ai, matching: find.text(en.proStoreUnavailable)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: ai, matching: find.text(en.sennitAiRestoreAccess)),
        findsOneWidget,
      );

      // Asking again reaches the store once it answers.
      store.silent = false;
      await tester.tap(
        find.descendant(of: ai, matching: find.text(en.proTryAgain)),
      );
      await tester.pumpAndSettle();
      expect(find.text(en.proBuyMonthly('€5.99')), findsOneWidget);
    });

    testWidgets('a store without the subscription says it is not on sale', (
      tester,
    ) async {
      await pump(
        tester,
        const ProScreen(),
        sennitAi: true,
        setUpStore: (store) => store.catalogue = [
          for (final o in store.catalogue)
            if (o.productId == ProProduct.lifetime.id) o,
        ],
      );
      final ai = find.byKey(const ValueKey('sennit-ai-card'));
      expect(
        find.descendant(of: ai, matching: find.text(en.sennitAiNotInStore)),
        findsOneWidget,
      );
      expect(find.text(en.proStoreUnavailable), findsNothing);
      // Pro is still for sale on its own card.
      expect(find.text(en.proBuyLifetime('€24.99')), findsOneWidget);
    });

    testWidgets('a live subscription shows as active, with a manage link', (
      tester,
    ) async {
      await pump(
        tester,
        const ProScreen(),
        sennitAi: true,
        subscription: ProOwnership(
          productId: ProProduct.sennitAiYearly.id,
          confirmedAt: DateTime.now(),
        ),
      );
      expect(find.text(en.sennitAiActive), findsOneWidget);
      expect(find.text(en.sennitAiManage), findsOneWidget);
      expect(find.text(en.sennitAiBuyYearly('€59.99')), findsNothing);
      // Pro is still for sale: the subscription does not buy it for good.
      expect(find.text(en.proBuyLifetime('€24.99')), findsOneWidget);
    });

    testWidgets('Sennit AI given to the account has nothing to manage here', (
      tester,
    ) async {
      await pump(
        tester,
        const ProScreen(),
        sennitAi: true,
        subscription: ProOwnership(
          productId: ProProduct.sennitAiMonthly.id,
          confirmedAt: DateTime.now(),
          viaAccount: true,
        ),
      );
      expect(find.text(en.sennitAiActiveOnAccount), findsOneWidget);
      expect(find.text(en.sennitAiActive), findsNothing);
      // Neither the store's page nor Stripe's: the store has no record of
      // it, and a store build names no other place to pay.
      expect(find.text(en.sennitAiManage), findsNothing);
    });

    testWidgets(
      'a store build restores Sennit AI access, buying nowhere else',
      (tester) async {
        var answer = 402;
        final store = await pump(
          tester,
          const ProScreen(),
          sennitAi: true,
          prover: () async =>
              (accessToken: 'openid', serverName: 'example.org'),
          gateway: SennitAiGateway(
            baseUrl: Uri.parse('https://ai.example/v1'),
            httpClient: MockClient(
              (_) async => answer == 200
                  ? http.Response('{"key": "sk-comp"}', 200)
                  : http.Response('', answer),
            ),
          ),
        );
        final ai = find.byKey(const ValueKey('sennit-ai-card'));
        final restore = find.descendant(
          of: ai,
          matching: find.text(en.sennitAiRestoreAccess),
        );
        expect(restore, findsOneWidget);
        // Nothing of the release page's web checkout.
        expect(find.text(en.sennitAiCheckSubscription), findsNothing);
        expect(find.text(en.sennitAiWebTrialNote), findsNothing);
        expect(find.text(en.sennitAiWebCancelNote), findsNothing);
        expect(find.text(en.sennitAiCheckoutUnavailable), findsNothing);

        await tester.ensureVisible(restore);
        await tester.tap(restore);
        await tester.pumpAndSettle();
        expect(store.restores, 1);
        expect(find.text(en.sennitAiNoAccess), findsOneWidget);

        // The toast has gone before the second tap.
        await tester.pump(const Duration(seconds: 10));
        await tester.pumpAndSettle();
        answer = 200;
        await tester.ensureVisible(restore);
        await tester.tap(restore);
        // The key goes to the keychain, which answers outside the fake clock.
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
        expect(find.text(en.sennitAiActiveOnAccount), findsOneWidget);
        expect(find.text(en.sennitAiManage), findsNothing);
      },
    );

    testWidgets('a subscriber sees how much of the month is used', (
      tester,
    ) async {
      await pump(
        tester,
        const ProScreen(),
        sennitAi: true,
        sennitAiKey: 'sk-sennit',
        gateway: SennitAiGateway(
          baseUrl: Uri.parse('https://ai.example/v1'),
          httpClient: MockClient(
            (_) async => http.Response(
              '{"used_percent": 100, "resets_at": "2026-12-01T00:00:00Z"}',
              200,
            ),
          ),
        ),
        subscription: ProOwnership(
          productId: ProProduct.sennitAiMonthly.id,
          confirmedAt: DateTime.now(),
        ),
      );
      expect(find.text(en.sennitAiUsage(100)), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(find.textContaining('December'), findsOneWidget);
    });

    testWidgets('a build that cannot sell Sennit AI says so on its card', (
      tester,
    ) async {
      await pump(
        tester,
        const ProScreen(),
        edition: SennitEdition.community,
        sennitAi: true,
      );
      expect(find.text(en.proIncluded), findsOneWidget);
      expect(find.text(en.sennitAiNotHere), findsOneWidget);
      // Sennit AI given to the account still works here.
      expect(find.text(en.sennitAiRestoreAccess), findsOneWidget);
    });

    testWidgets('a direct build sells Sennit AI through the web checkout', (
      tester,
    ) async {
      await pump(
        tester,
        const ProScreen(),
        edition: SennitEdition.direct,
        sennitAi: true,
        gateway: SennitAiGateway(
          baseUrl: Uri.parse('https://ai.example/v1'),
          httpClient: MockClient((_) async => http.Response('', 402)),
        ),
      );
      final ai = find.byKey(const ValueKey('sennit-ai-card'));
      expect(
        find.descendant(of: ai, matching: find.text(en.proBuyMonthly('€5.99'))),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: ai,
          matching: find.text(en.sennitAiBuyYearly('€59.99')),
        ),
        findsOneWidget,
      );
      expect(find.text(en.sennitAiWebTrialNote), findsOneWidget);
      expect(find.text(en.sennitAiNotHere), findsNothing);

      // No sign-in to prove the account with in a test: nothing to check.
      await tester.ensureVisible(find.text(en.sennitAiCheckSubscription));
      await tester.tap(find.text(en.sennitAiCheckSubscription));
      await tester.pumpAndSettle();
      expect(find.text(en.sennitAiCheckoutUnavailable), findsOneWidget);
    });

    testWidgets('a direct build asks for a licence key instead of the store', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(600, 3000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final stores = WeftStores.inMemory();
      addTearDown(stores.dispose);
      final licences = _FakeLicenses();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storesProvider.overrideWithValue(stores),
            sennitEditionProvider.overrideWithValue(SennitEdition.direct),
            storeBillingPlatformProvider.overrideWithValue(false),
            licenseClientProvider.overrideWithValue(licences.client),
            licenseDeviceIdProvider.overrideWithValue(() async => _thisDevice),
            licenseCheckoutProvider.overrideWithValue(
              Uri.parse('https://shop.example/braid'),
            ),
          ],
          child: MaterialApp(
            localizationsDelegates: weftLocalizationsDelegates,
            supportedLocales: weftSupportedLocales,
            theme: WeftTheme.build(),
            home: const ProScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text(en.proBuyDirect), findsOneWidget);
      expect(find.text(en.proRestore), findsNothing);

      // The page itself may be in a screenshot, a typed key may not.
      final secret = find.ancestor(
        of: find.byType(TextField),
        matching: shownSecret,
      );
      expect(secret, findsNothing);
      await tester.enterText(
        find.byType(TextField),
        'BRAID-22222-22222-22222-22222',
      );
      await tester.pump();
      expect(secret, findsOneWidget);
      await tester.tap(find.text(en.proLicenseActivate));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      expect(find.text(en.proLicenseInvalid), findsOneWidget);

      await tester.enterText(find.byType(TextField), _FakeLicenses.good);
      await tester.tap(find.text(en.proLicenseActivate));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      expect(find.text(en.proOwnedLifetime), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
    });

    testWidgets('a key at its limit opens the devices to free a place', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(600, 3000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final stores = WeftStores.inMemory();
      addTearDown(stores.dispose);
      final licences = _FakeLicenses();
      for (var i = 0; i < 5; i++) {
        licences.addDevice(LicenseDevice.hash('other-$i'), name: 'PC $i');
      }
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storesProvider.overrideWithValue(stores),
            sennitEditionProvider.overrideWithValue(SennitEdition.direct),
            storeBillingPlatformProvider.overrideWithValue(false),
            licenseClientProvider.overrideWithValue(licences.client),
            licenseDeviceIdProvider.overrideWithValue(() async => _thisDevice),
          ],
          child: MaterialApp(
            localizationsDelegates: weftLocalizationsDelegates,
            supportedLocales: weftSupportedLocales,
            theme: WeftTheme.build(),
            home: const ProScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(en.proLicenseDeviceNote), findsOneWidget);

      Future<void> settle() async {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();
      }

      await tester.enterText(find.byType(TextField), _FakeLicenses.good);
      await tester.tap(find.text(en.proLicenseActivate));
      await settle();
      expect(find.text(en.proLicenseLimit(5)), findsOneWidget);

      await tester.tap(find.text(en.proLicenseManageDevices));
      await settle();
      expect(find.text(en.proLicenseDevicesTitle), findsOneWidget);
      expect(find.text(en.proLicenseDevicesCount(5, 5)), findsOneWidget);
      expect(find.text('PC 0'), findsOneWidget);

      await tester.tap(find.byTooltip(en.proLicenseRemoveDevice).first);
      await settle();
      expect(find.text(en.proLicenseDevicesCount(4, 5)), findsOneWidget);
      expect(find.text('PC 0'), findsNothing);

      Navigator.of(tester.element(find.text('PC 1'))).pop();
      await tester.pumpAndSettle();
      await tester.tap(find.text(en.proLicenseActivate));
      await settle();
      expect(find.text(en.proOwnedLifetime), findsOneWidget);
      expect(find.text(en.proLicenseManageDevices), findsOneWidget);
    });
  });
}
