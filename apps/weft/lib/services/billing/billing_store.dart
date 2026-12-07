import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:in_app_purchase_android/billing_client_wrappers.dart'
    show PricingPhaseWrapper;
import 'package:in_app_purchase_android/in_app_purchase_android.dart';

/// Where a store purchase stands, in the words Sennit acts on.
enum StorePurchaseStatus { pending, purchased, restored, canceled, error }

/// One update from the store about one product.
@immutable
class StorePurchase {
  const StorePurchase({
    required this.productId,
    required this.status,
    this.needsCompletion = false,
    this.error,
    this.token,
    this.raw,
  });

  final String productId;
  final StorePurchaseStatus status;

  /// The store wants an acknowledgement. Play refunds a purchase that is not
  /// acknowledged within three days, so this must be answered even when the
  /// purchase is one Sennit does not recognise.
  final bool needsCompletion;

  final String? error;

  /// What a server checks the purchase with: Play's purchase token, or
  /// StoreKit 2's signed transaction. Sennit AI's gateway takes it in
  /// exchange for a key.
  final String? token;

  /// The plugin's own object, handed back on [BillingStore.complete].
  final Object? raw;
}

/// A product as the store prices it for this user.
@immutable
class StoreOffer {
  const StoreOffer({
    required this.productId,
    required this.title,
    required this.price,
    this.freeTrial = false,
  });

  final String productId;
  final String title;

  /// Already formatted in the user's currency by the store. For a
  /// subscription, what each renewal costs — not a trial's nothing.
  final String price;

  /// The store offers this user a free trial of it. Only Play says so
  /// before the purchase sheet; StoreKit shows its trial in the sheet.
  final bool freeTrial;
}

/// The store could not be asked for prices: it is missing, unavailable, or
/// did not answer in time. Distinct from an answer that lists no products.
class StoreUnreachable implements Exception {
  const StoreUnreachable(this.reason);

  final String reason;

  @override
  String toString() => 'StoreUnreachable: $reason';
}

/// One way Play sells a subscription: a base plan, or an offer on it.
@immutable
class PlaySubscriptionOffer {
  const PlaySubscriptionOffer({
    required this.index,
    required this.phasePrices,
    required this.renewalPrice,
  });

  /// The offer's position in the product's list, as the plugin numbers it.
  final int index;

  /// Each pricing phase's amount in micros, first phase first.
  final List<int> phasePrices;

  /// The last phase's formatted price: what the plan renews at.
  final String renewalPrice;

  bool get freeTrial => phasePrices.length > 1 && phasePrices.first == 0;
}

/// The one offer to show and to buy among the ones Play lists for a
/// subscription: a free trial when this user may have one — Play lists
/// only the offers a user is eligible for — and otherwise the base plan.
///
/// Buying through the base plan's offer would skip a trial the user is
/// owed, and showing every offer would list one plan several times.
PlaySubscriptionOffer pickPlayOffer(List<PlaySubscriptionOffer> offers) {
  for (final o in offers) {
    if (o.freeTrial) return o;
  }
  return offers.firstWhere(
    (o) => o.phasePrices.length == 1,
    orElse: () => offers.first,
  );
}

/// The store, behind the few calls Sennit makes.
///
/// An interface so the purchase flow is testable without Play or StoreKit:
/// the plugin's types need a platform channel to construct.
abstract interface class BillingStore {
  Stream<List<StorePurchase>> get purchases;
  Future<bool> isAvailable();
  Future<List<StoreOffer>> offers(Set<String> productIds);

  /// Starts the store's own purchase sheet. The outcome arrives on
  /// [purchases], never here; false means the sheet could not be opened.
  Future<bool> buy(String productId);
  Future<void> restore();
  Future<void> complete(StorePurchase purchase);
}

/// The page where Play or the App Store lets the user change or cancel a
/// subscription. Neither store allows an app to cancel one itself.
Uri manageSubscriptionsUri(String productId, {required bool android}) => android
    ? Uri.https('play.google.com', '/store/account/subscriptions', {
        'sku': productId,
        'package': kAndroidPackage,
      })
    : Uri.https('apps.apple.com', '/account/subscriptions');

/// The Android application id, for the Play subscriptions page.
const kAndroidPackage = 'com.bostrot.weft';

/// Play Billing on Android and StoreKit on iOS, through `in_app_purchase`.
class InAppPurchaseBillingStore implements BillingStore {
  InAppPurchaseBillingStore([InAppPurchase? plugin])
    : _plugin = plugin ?? InAppPurchase.instance;

  final InAppPurchase _plugin;

  /// Products from the last [offers] call. Buying needs the store's own
  /// object, not just an id.
  final Map<String, ProductDetails> _details = {};

  @override
  Stream<List<StorePurchase>> get purchases =>
      _plugin.purchaseStream.map((list) => [for (final p in list) _map(p)]);

  @override
  Future<bool> isAvailable() => _plugin.isAvailable();

  @override
  Future<List<StoreOffer>> offers(Set<String> productIds) async {
    final response = await _plugin.queryProductDetails(productIds);
    if (response.notFoundIDs.isNotEmpty) {
      debugPrint(
        'weft: billing: the store does not know ${response.notFoundIDs}',
      );
    }
    final offers = <StoreOffer>[];
    final play = <String, List<GooglePlayProductDetails>>{};
    for (final d in response.productDetails) {
      // Play lists a subscription once per base plan and offer.
      if (d is GooglePlayProductDetails && d.subscriptionIndex != null) {
        (play[d.id] ??= []).add(d);
        continue;
      }
      _details[d.id] = d;
      offers.add(StoreOffer(productId: d.id, title: d.title, price: d.price));
    }
    for (final MapEntry(key: id, value: list) in play.entries) {
      final options = [
        for (final d in list)
          PlaySubscriptionOffer(
            index: d.subscriptionIndex!,
            phasePrices: [
              for (final phase in _phases(d)) phase.priceAmountMicros,
            ],
            renewalPrice: _phases(d).last.formattedPrice,
          ),
      ];
      final pick = pickPlayOffer(options);
      final details = list.firstWhere((d) => d.subscriptionIndex == pick.index);
      _details[id] = details;
      offers.add(
        StoreOffer(
          productId: id,
          title: details.title,
          price: pick.renewalPrice,
          freeTrial: pick.freeTrial,
        ),
      );
    }
    return offers;
  }

  static List<PricingPhaseWrapper> _phases(GooglePlayProductDetails d) => d
      .productDetails
      .subscriptionOfferDetails![d.subscriptionIndex!]
      .pricingPhases;

  @override
  Future<bool> buy(String productId) async {
    var details = _details[productId];
    if (details == null) {
      await offers({productId});
      details = _details[productId];
    }
    if (details == null) return false;
    // Non-consumable covers both kinds: Play sells a subscription through the
    // same call, and StoreKit decides from the product itself.
    return _plugin.buyNonConsumable(
      purchaseParam: PurchaseParam(productDetails: details),
    );
  }

  @override
  Future<void> restore() => _plugin.restorePurchases();

  @override
  Future<void> complete(StorePurchase purchase) async {
    final raw = purchase.raw;
    if (raw is PurchaseDetails) await _plugin.completePurchase(raw);
  }

  static StorePurchase _map(PurchaseDetails p) => StorePurchase(
    productId: p.productID,
    status: switch (p.status) {
      PurchaseStatus.pending => StorePurchaseStatus.pending,
      PurchaseStatus.purchased => StorePurchaseStatus.purchased,
      PurchaseStatus.restored => StorePurchaseStatus.restored,
      PurchaseStatus.canceled => StorePurchaseStatus.canceled,
      PurchaseStatus.error => StorePurchaseStatus.error,
    },
    needsCompletion: p.pendingCompletePurchase,
    error: p.error?.message,
    token: p.verificationData.serverVerificationData,
    raw: p,
  );
}
