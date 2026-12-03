import 'package:flutter/foundation.dart';

/// Which build this is: the open-source one, the one the stores carry, or
/// the one downloaded from the release page.
///
/// Chosen at build time with `--dart-define=BRAID_EDITION=store` or
/// `=direct`. Anything else — including no define at all — is [community],
/// which unlocks every feature and never touches a store. That default is
/// deliberate: a source checkout, a contributor's debug build and an
/// F-Droid-style rebuild all get the whole app, and only the release pipeline
/// opts into charging. See `docs/decisions/adr-004-sennit-pro.md`.
enum SennitEdition {
  community,

  /// Uploaded to Play and the App Store; Pro is an in-app purchase.
  store,

  /// Downloaded from the release page; Pro is a licence key bought on the
  /// web. The stores do not allow this route, which is why it is its own
  /// edition rather than a second button in [store].
  direct;

  static SennitEdition parse(String value) =>
      switch (value.trim().toLowerCase()) {
        'store' => store,
        'direct' => direct,
        _ => community,
      };

  static final SennitEdition current = parse(
    const String.fromEnvironment('BRAID_EDITION'),
  );
}

/// What Sennit Pro and Sennit AI unlock.
///
/// The Pro purchase unlocks every one but [hostedAi]; a live Sennit AI
/// subscription unlocks all of them. The split exists so every gate names
/// what it guards.
enum ProFeature {
  /// Anything that sends a conversation to the user's LLM endpoint:
  /// auto-replies, reply suggestions on notifications, quick messages, the
  /// to-do assistant.
  aiReplies,

  /// Meaning-based search, on-device or through an embedding endpoint.
  /// Keyword search stays free.
  semanticSearch,

  /// Voice-note transcription, on-device or through an endpoint.
  transcription,

  /// The MCP server that lets the user's own agents read and send.
  mcpServer,

  /// Home Assistant, paperless-ngx and the shared calendar.
  integrations,

  /// Sennit AI, the model Sennit runs in Germany. Pro never unlocks it: Pro
  /// is the app, bought once, and every request here costs a server.
  hostedAi;

  /// Whether the one-time Pro purchase unlocks this.
  bool get inPro => this != hostedAi;
}

/// How a product is sold.
enum ProProductKind { lifetime, subscription }

/// The store products Sennit Pro and Sennit AI are sold as.
///
/// The ids must match what is set up in Play Console and App Store Connect —
/// the same id on both, which is what lets one table serve both stores.
@immutable
class ProProduct {
  const ProProduct._(this.id, this.kind);

  /// Sennit Pro: a one-time purchase (non-consumable on both stores) for the
  /// app's features, forever. It brings no model.
  static const lifetime = ProProduct._(
    'braid_pro_lifetime',
    ProProductKind.lifetime,
  );

  /// Sennit AI, billed monthly: an auto-renewing subscription in the group
  /// `sennit_ai` on the App Store, and a subscription with the base plan
  /// `monthly` and the free-trial offer `trial-7d` on Play.
  static const sennitAiMonthly = ProProduct._(
    'sennit_ai_monthly',
    ProProductKind.subscription,
  );

  /// Sennit AI, billed yearly: the same group, base plan `yearly`.
  static const sennitAiYearly = ProProduct._(
    'sennit_ai_yearly',
    ProProductKind.subscription,
  );

  static const all = [lifetime, sennitAiMonthly, sennitAiYearly];

  /// The Sennit AI plans, monthly first.
  static const sennitAi = [sennitAiMonthly, sennitAiYearly];

  static Set<String> get ids => {for (final p in all) p.id};

  static ProProduct? byId(String id) {
    for (final p in all) {
      if (p.id == id) return p;
    }
    return null;
  }

  final String id;
  final ProProductKind kind;
}

/// A purchase this device has seen confirmed by the store.
///
/// A subscription's renewal date is not something the store plugin reports
/// without server-side receipt checks, so a subscription counts for
/// [subscriptionGrace] after the store last confirmed it. Every launch asks
/// the store to restore purchases, which re-confirms a live subscription; a
/// cancelled one stops counting at most that long after it lapses.
@immutable
class ProOwnership {
  const ProOwnership({
    required this.productId,
    required this.confirmedAt,
    this.viaAccount = false,
  });

  static const subscriptionGrace = Duration(days: 7);

  /// How long Pro given to the account (not bought) counts after the
  /// gateway last confirmed it. Launches and resumes ask every few hours;
  /// a revoked or ended grant stops at the next answer, and at the latest
  /// this long after the last one.
  static const accountGrantGrace = Duration(days: 14);

  final String productId;
  final DateTime confirmedAt;

  /// Confirmed by the gateway for the Matrix account rather than by this
  /// device's store: a web subscription, or Sennit AI or Sennit Pro given to
  /// the account. The store has no record of it, so it has nothing to manage
  /// or restore.
  final bool viaAccount;

  ProProduct? get product => ProProduct.byId(productId);

  bool isActive(DateTime now) => switch (product?.kind) {
    ProProductKind.lifetime =>
      !viaAccount || now.difference(confirmedAt) <= accountGrantGrace,
    ProProductKind.subscription =>
      now.difference(confirmedAt) <= subscriptionGrace,
    null => false,
  };

  /// The stronger of two records: a lifetime purchase beats a subscription,
  /// Pro bought beats Pro given to the account (which can be taken back),
  /// and otherwise the more recent confirmation wins.
  ProOwnership strongest(ProOwnership other) {
    final mine = product?.kind == ProProductKind.lifetime;
    final theirs = other.product?.kind == ProProductKind.lifetime;
    if (mine != theirs) return mine ? this : other;
    if (mine && viaAccount != other.viaAccount) {
      return viaAccount ? other : this;
    }
    return confirmedAt.isAfter(other.confirmedAt) ? this : other;
  }

  Map<String, Object?> toJson() => {
    'product': productId,
    'confirmed': confirmedAt.toUtc().toIso8601String(),
    if (viaAccount) 'via': 'account',
  };

  /// Null for anything that is not a record this code wrote.
  static ProOwnership? fromJson(Map<String, Object?>? json) {
    if (json == null) return null;
    final id = json['product'];
    final confirmed = json['confirmed'];
    if (id is! String || confirmed is! String) return null;
    final at = DateTime.tryParse(confirmed);
    if (at == null || ProProduct.byId(id) == null) return null;
    return ProOwnership(
      productId: id,
      confirmedAt: at,
      viaAccount: json['via'] == 'account',
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ProOwnership &&
      other.productId == productId &&
      other.confirmedAt == confirmedAt &&
      other.viaAccount == viaAccount;

  @override
  int get hashCode => Object.hash(productId, confirmedAt, viaAccount);
}

/// Why a licence key that unlocked Pro on this device has stopped doing so
/// for now. Pausing locks the Pro features and nothing else: no setting,
/// message or model is touched, and Pro comes back as it was.
enum LicensePause {
  /// The licence service has not confirmed the key for longer than
  /// `ProController.licenseOfflineGrace`.
  offline,

  /// The key is in use on as many devices as it covers, and this is not one
  /// of them.
  limit,

  /// The owner removed this device from the key.
  removed,
}

/// Everything a gate needs to answer "may this run?".
@immutable
class ProStatus {
  const ProStatus({
    required this.edition,
    required this.storeBillingPlatform,
    this.ownership,
    this.aiSubscription,
    this.licensePause,
  });

  final SennitEdition edition;

  /// Whether this platform sells Pro through a store at all — Android and
  /// iOS. A store build on a desktop has no way to take the payment, so
  /// locking features there would lock them for good.
  final bool storeBillingPlatform;

  /// The Pro purchase.
  final ProOwnership? ownership;

  /// The Sennit AI subscription, kept apart from [ownership]: someone who
  /// owns Pro and subscribes has both, and cancelling the one must leave the
  /// other.
  final ProOwnership? aiSubscription;

  /// Set while the licence key behind [ownership] is paused on this device.
  final LicensePause? licensePause;

  /// Whether this build asks for payment at all. False means every gate is
  /// open and no Pro screen is shown.
  bool get charges => sellsInStore || sellsByLicense;

  /// Pro is bought through Play or the App Store here.
  bool get sellsInStore =>
      edition == SennitEdition.store && storeBillingPlatform;

  /// Pro is unlocked with a licence key here, on every platform.
  bool get sellsByLicense => edition == SennitEdition.direct;

  /// Whether [feature] may run.
  ///
  /// A live Sennit AI subscription includes everything Pro does, so a
  /// subscriber buys one thing. [ProFeature.hostedAi] is never free: a build
  /// that does not charge has no way to subscribe, and so no Sennit AI.
  bool unlocks(ProFeature feature, {DateTime? now}) {
    final at = now ?? DateTime.now();
    if (subscribed(now: at)) return true;
    if (!feature.inPro) return false;
    if (!charges) return true;
    return owned(now: at);
  }

  /// True when the user owns Pro, as opposed to getting it for free, and it
  /// is not paused here.
  bool owned({DateTime? now}) =>
      licensePause == null &&
      (ownership?.isActive(now ?? DateTime.now()) ?? false);

  /// True while the Sennit AI subscription is live.
  bool subscribed({DateTime? now}) =>
      aiSubscription?.isActive(now ?? DateTime.now()) ?? false;

  ProStatus withOwnership(ProOwnership? next) => ProStatus(
    edition: edition,
    storeBillingPlatform: storeBillingPlatform,
    ownership: next,
    aiSubscription: aiSubscription,
    licensePause: licensePause,
  );

  ProStatus withAiSubscription(ProOwnership? next) => ProStatus(
    edition: edition,
    storeBillingPlatform: storeBillingPlatform,
    ownership: ownership,
    aiSubscription: next,
    licensePause: licensePause,
  );

  ProStatus withLicensePause(LicensePause? next) => ProStatus(
    edition: edition,
    storeBillingPlatform: storeBillingPlatform,
    ownership: ownership,
    aiSubscription: aiSubscription,
    licensePause: next,
  );
}

/// Thrown by a paid service asked to start without Pro.
class ProFeatureLocked implements Exception {
  const ProFeatureLocked(this.feature);

  final ProFeature feature;

  @override
  String toString() => 'ProFeatureLocked(${feature.name})';
}
