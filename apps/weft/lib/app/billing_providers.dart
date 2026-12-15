import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_domain/weft_domain.dart' show ChatNetwork;

import 'package:weft_store/weft_store.dart' show SecretStore, WeftSettings;

import '../services/ai/sennit_ai.dart';
import '../services/analytics/usage_stats.dart' show ProPurchaseSource;
import '../services/billing/billing_store.dart';
import '../services/billing/entitlements.dart';
import '../services/billing/license_client.dart';
import 'ai_sources.dart' show AiSource, changeAiSources, setAiMainSource;
import 'session_providers.dart';
import 'stores.dart';
import 'usage_stats_providers.dart';

/// Where the last confirmed Pro purchase is kept, so a launch with no network
/// still knows what was bought.
const kProOwnershipSetting = 'billing.pro_ownership';

/// The last confirmed Sennit AI subscription, apart from the Pro purchase.
const kSennitAiSubscriptionSetting = 'billing.sennit_ai';

/// When the gateway last answered whether the Matrix account has Sennit AI
/// without a store purchase, so launches and resumes ask at most every
/// [ProController.accountRecheck].
const kSennitAiAccountCheckSetting = 'billing.sennit_ai_account_checked';

/// The licence key a direct build was unlocked with, and when the licence
/// service last confirmed it.
const kProLicenseSetting = 'billing.pro_license';

/// This install's licence id, only when the keychain would not keep it.
const kLicenseInstallSetting = 'billing.license_install';

/// The build's edition. A provider so tests can be the store build.
final sennitEditionProvider = Provider<SennitEdition>(
  (_) => SennitEdition.current,
);

/// Whether this platform takes payment through a store: Play on Android, the
/// App Store on iOS.
final storeBillingPlatformProvider = Provider<bool>(
  (_) =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS),
);

/// The store, or null in a build that does not charge.
///
/// Decided from the edition and the platform themselves, not from
/// [proControllerProvider]'s state. The controller reads this provider to
/// reach the store, so watching the controller here made each depend on the
/// other: a debug build threw `CircularDependencyError` from
/// `ProController.start` the moment the session came up, on every launch.
/// The answer is the same one — it is how [ProStatus.charges] is defined.
final billingStoreProvider = Provider<BillingStore?>((ref) {
  final charges =
      ref.watch(sennitEditionProvider) == SennitEdition.store &&
      ref.watch(storeBillingPlatformProvider);
  return charges ? InAppPurchaseBillingStore() : null;
});

/// Whether this build offers Sennit AI: a gateway address was built in. A
/// provider so tests can switch it on.
final sennitAiEnabledProvider = Provider<bool>((_) => SennitAi.enabled);

/// Where a Sennit AI purchase is swapped for a key, or null while Sennit AI
/// is off.
final sennitAiGatewayProvider = Provider<SennitAiGateway?>(
  (ref) => ref.watch(sennitAiEnabledProvider) ? SennitAiGateway() : null,
);

/// Proves to the gateway which account is subscribing: an OpenID token from
/// the homeserver, or null when there is no Matrix session to ask (the demo,
/// Sennit Web, signed out). A provider so tests need no homeserver.
typedef SennitAiProver = Future<SennitAiProof?> Function();

final sennitAiProverProvider = Provider<SennitAiProver>(
  (ref) => () async {
    if (kDemoMode || kRemoteClient) return null;
    final session = ref.read(matrixSessionProvider);
    if (!session.isInitialized) return null;
    final client = session.client;
    final userId = client.userID;
    if (userId == null) return null;
    try {
      final token = await client.requestOpenIdToken(userId, {});
      return (
        accessToken: token.accessToken,
        serverName: token.matrixServerName,
      );
    } on Object catch (error) {
      debugPrint('weft: sennit ai: no openid token: $error');
      return null;
    }
  },
);

/// Bridges the hosted server keeps invite-only: the Bridges screen offers
/// one only to an account it was opened to, or that already uses it.
const kInviteOnlyNetworks = {ChatNetwork.kleinanzeigen};

/// The invite-only bridges ([kInviteOnlyNetworks]) the signed-in account
/// may add, as the gateway says from the licence admin's grants. Empty when
/// it does not say: no gateway in this build, no account, offline.
final invitedNetworksProvider = FutureProvider.autoDispose<Set<ChatNetwork>>((
  ref,
) async {
  final gateway = ref.watch(sennitAiGatewayProvider);
  if (gateway == null) return const {};
  final proof = await ref.read(sennitAiProverProvider)();
  if (proof == null) return const {};
  final ids = await gateway.networksGranted(proof);
  if (ids == null) return const {};
  return {
    for (final network in kInviteOnlyNetworks)
      if (ids.contains(network.id)) network,
  };
});

/// This month's Sennit AI use, for the settings and the Pro screen. Null
/// while Sennit AI is off, there is no key yet, or the gateway does not say.
final sennitAiUsageProvider = FutureProvider.autoDispose<SennitAiUsage?>((
  ref,
) async {
  ref.watch(settingsRevisionProvider);
  final gateway = ref.watch(sennitAiGatewayProvider);
  final key = storesOrNull(ref)?.sennitAiKey;
  if (gateway == null || key == null || key.isEmpty) return null;
  return gateway.usage(key);
});

/// This month's free Sennit AI requests, for the AI settings. Null while
/// Sennit AI is off, the free requests are not turned on, or the gateway
/// does not say.
final sennitAiFreeUsageProvider = FutureProvider.autoDispose<SennitAiFree?>((
  ref,
) async {
  ref.watch(settingsRevisionProvider);
  final gateway = ref.watch(sennitAiGatewayProvider);
  final stores = storesOrNull(ref);
  final key = stores?.sennitAiFreeKey;
  if (gateway == null || key == null || key.isEmpty) return null;
  if (!stores!.settings.getBool(WeftSettings.sennitAiFree)) return null;
  return (await gateway.usage(key))?.free;
});

/// What turning on Sennit AI's free requests came to.
enum SennitAiFreeResult {
  /// The free key is stored and Sennit AI answers.
  on,

  /// The gateway offers no free requests now.
  notOffered,

  /// No Matrix account to ask with, or no answer.
  unavailable,
}

/// Turns on Sennit AI's free requests, after the user agreed to the step
/// that says what is sent where: asks the gateway for the account's free
/// key, stores it, and makes Sennit AI where the AI features run. Nothing
/// is sent to Sennit AI before this (or a subscription).
Future<SennitAiFreeResult> turnOnSennitAiFree(WidgetRef ref) async {
  final gateway = ref.read(sennitAiGatewayProvider);
  final WeftStores stores;
  try {
    stores = ref.read(storesProvider);
  } on Object {
    return SennitAiFreeResult.unavailable;
  }
  if (gateway == null) return SennitAiFreeResult.unavailable;
  final proof = await ref.read(sennitAiProverProvider)();
  if (proof == null) return SennitAiFreeResult.unavailable;
  final answer = await gateway.freeKey(proof);
  if (answer == null) return SennitAiFreeResult.notOffered;
  try {
    await stores.setSennitAiFreeKey(answer.key);
  } on Object catch (error) {
    // Kept for this run; the next turn-on asks again for the same key.
    debugPrint('weft: sennit ai: free key not stored: ${error.runtimeType}');
  }
  stores.settings.setBool(WeftSettings.sennitAiFree, value: true);
  changeAiSources(stores, (s) => setAiMainSource(s, AiSource.sennitAi));
  ref.read(settingsRevisionProvider.notifier).bump();
  return SennitAiFreeResult.on;
}

/// The licence service, or null in a build that is not unlocked by a key.
final licenseClientProvider = Provider<LicenseClient?>(
  (ref) => ref.watch(sennitEditionProvider) == SennitEdition.direct
      ? LicenseClient()
      : null,
);

/// This install's anonymous id for the licence service — see
/// [LicenseDevice]. A provider so tests need no keychain.
typedef LicenseDeviceId = Future<String> Function();

final licenseDeviceIdProvider = Provider<LicenseDeviceId>(
  (ref) => () async {
    final stores = storesOrNull(ref);
    String? id;
    try {
      id = await stores?.secrets.read(SecretStore.licenseInstallId);
    } on Object catch (error) {
      debugPrint('weft: billing: no install id from the keychain: $error');
    }
    // Where it went when the keychain refused: a new id on every launch
    // would take a new place on the licence each time.
    id ??= stores?.settings.getString(kLicenseInstallSetting);
    if (id == null || id.isEmpty) {
      id = LicenseDevice.newInstallId();
      try {
        await stores?.secrets.write(SecretStore.licenseInstallId, id);
      } on Object catch (error) {
        debugPrint('weft: billing: install id kept in settings: $error');
        stores?.settings.setString(kLicenseInstallSetting, id);
      }
    }
    return LicenseDevice.hash(id);
  },
);

/// The web page a direct build sends people to to buy a licence, or null.
final licenseCheckoutProvider = Provider<Uri?>(
  (_) => LicenseEndpoints.checkout.isEmpty
      ? null
      : Uri.tryParse(LicenseEndpoints.checkout),
);

/// Decides whether a store purchase is genuine before it unlocks anything.
///
/// Trusts the store's own answer for now. This is the seam for server-side
/// receipt checks — needed before subscriptions are sold on iOS, where a
/// restore can replay transactions of a subscription that has since lapsed.
typedef PurchaseVerifier = Future<bool> Function(StorePurchase purchase);

final purchaseVerifierProvider = Provider<PurchaseVerifier>(
  (_) =>
      (_) async => true,
);

/// What the Pro screen shows while a purchase is under way.
enum CheckoutPhase { idle, pending, failed }

@immutable
class CheckoutState {
  const CheckoutState(this.phase, {this.error});

  static const idle = CheckoutState(CheckoutPhase.idle);

  final CheckoutPhase phase;
  final String? error;
}

class ProCheckout extends Notifier<CheckoutState> {
  @override
  CheckoutState build() => CheckoutState.idle;

  void set(CheckoutState next) => state = next;
}

final proCheckoutProvider = NotifierProvider<ProCheckout, CheckoutState>(
  ProCheckout.new,
);

/// Whether Sennit Pro and Sennit AI are unlocked, and the purchase flow that
/// changes them.
class ProController extends Notifier<ProStatus> {
  StreamSubscription<List<StorePurchase>>? _purchases;
  Timer? _expiry;

  @override
  ProStatus build() {
    // Reset as well as cancelled: the notifier outlives a rebuild, and a
    // cancelled subscription left in the field would make [start] a no-op.
    ref.onDispose(() {
      unawaited(_purchases?.cancel());
      _purchases = null;
      _expiry?.cancel();
      _expiry = null;
      _licenseTimer?.cancel();
      _licenseTimer = null;
    });
    final status = ProStatus(
      edition: ref.watch(sennitEditionProvider),
      storeBillingPlatform: ref.watch(storeBillingPlatformProvider),
      ownership: ProOwnership.fromJson(
        storesOrNull(ref)?.settings.getJson(kProOwnershipSetting),
      ),
      aiSubscription: ProOwnership.fromJson(
        storesOrNull(ref)?.settings.getJson(kSennitAiSubscriptionSetting),
      ),
      licensePause: ref.watch(sennitEditionProvider) == SennitEdition.direct
          ? _pauseOf(
              storesOrNull(ref)?.settings.getJson(kProLicenseSetting),
              DateTime.now(),
            )
          : null,
    );
    _scheduleExpiry(status.aiSubscription);
    return status;
  }

  /// A subscription lapses with the clock, not with a state change, so the
  /// gates that already said yes would keep saying it. At the end of the
  /// grace window this asks the store again — which also covers a launch
  /// that found it unreachable — and re-publishes the state so every gate
  /// re-evaluates; a confirmation that arrives afterwards unlocks again.
  void _scheduleExpiry(ProOwnership? ownership) {
    _expiry?.cancel();
    _expiry = null;
    if (ownership?.product?.kind != ProProductKind.subscription) return;
    final left = ownership!.confirmedAt
        .add(ProOwnership.subscriptionGrace)
        .difference(DateTime.now());
    _expiry = Timer(left.isNegative ? Duration.zero : left, () async {
      _expiry = null;
      try {
        await _store?.restore();
        if (ref.mounted) await checkAccount();
      } on Object catch (error) {
        debugPrint('weft: billing: restore failed: $error');
      }
      if (ref.mounted) state = state.withAiSubscription(state.aiSubscription);
    });
  }

  BillingStore? get _store => ref.read(billingStoreProvider);

  /// Listens for store updates and asks for a restore, which re-confirms a
  /// live subscription. Safe to call more than once.
  ///
  /// Must run on every launch, not only when the Pro screen opens: a purchase
  /// that finished while the app was closed — a pending one approved later,
  /// or one bought on another device — arrives on this stream and nowhere
  /// else, and Play refunds it if it is never acknowledged.
  Future<void> start() async {
    unawaited(_recheckLicense(minAge: licenseLaunchRecheck));
    unawaited(checkAccountIfDue());
    final store = _store;
    if (store == null || _purchases != null) return;
    _purchases = store.purchases.listen(
      (list) => unawaited(handle(list)),
      onError: (Object error) => debugPrint('weft: billing: $error'),
    );
    try {
      if (await store.isAvailable()) await store.restore();
    } on Object catch (error) {
      debugPrint('weft: billing: restore failed: $error');
    }
  }

  /// Applies one batch of store updates.
  @visibleForTesting
  Future<void> handle(List<StorePurchase> purchases) async {
    final checkout = ref.read(proCheckoutProvider.notifier);
    for (final purchase in purchases) {
      switch (purchase.status) {
        case StorePurchaseStatus.pending:
          checkout.set(const CheckoutState(CheckoutPhase.pending));
        case StorePurchaseStatus.canceled:
          checkout.set(CheckoutState.idle);
        case StorePurchaseStatus.error:
          checkout.set(
            CheckoutState(CheckoutPhase.failed, error: purchase.error),
          );
        case StorePurchaseStatus.purchased || StorePurchaseStatus.restored:
          if (ProProduct.byId(purchase.productId) != null &&
              await ref.read(purchaseVerifierProvider)(purchase) &&
              await _activateSennitAi(purchase)) {
            _record(purchase.productId);
            // A purchase, not a restore on a new device.
            if (purchase.status == StorePurchaseStatus.purchased &&
                ref.mounted) {
              ref
                  .read(usageStatsProvider)
                  .proPurchased(ProPurchaseSource.store);
            }
          }
          checkout.set(CheckoutState.idle);
      }
      if (purchase.needsCompletion) {
        try {
          await _store?.complete(purchase);
        } on Object catch (error) {
          debugPrint('weft: billing: completing a purchase failed: $error');
        }
      }
    }
  }

  /// Saves a confirmed purchase: Pro and the Sennit AI subscription each in
  /// their own record, so neither replaces the other.
  void _record(String productId, {bool viaAccount = false}) {
    if (!ref.mounted) return;
    var next = ProOwnership(
      productId: productId,
      confirmedAt: DateTime.now(),
      viaAccount: viaAccount,
    );
    final subscription = next.product?.kind == ProProductKind.subscription;
    final current = subscription ? state.aiSubscription : state.ownership;
    if (current != null) next = next.strongest(current);
    storesOrNull(ref)?.settings.setJson(
      subscription ? kSennitAiSubscriptionSetting : kProOwnershipSetting,
      next.toJson(),
    );
    if (subscription) {
      state = state.withAiSubscription(next);
      _scheduleExpiry(next);
    } else {
      state = state.withOwnership(next);
    }
  }

  /// Has the gateway check a Sennit AI purchase with the store and swaps it
  /// for the account's key. Runs on every purchase and every launch's
  /// restore: the answer is also the check that the subscription is still
  /// live. False only on the gateway's definite "no".
  ///
  /// The gateway binds the purchase to the signed-in Matrix account, proven
  /// by an OpenID token, so the same key comes back on every device of that
  /// account.
  Future<bool> _activateSennitAi(StorePurchase purchase) async {
    if (ProProduct.byId(purchase.productId)?.kind !=
        ProProductKind.subscription) {
      return true;
    }
    final gateway = ref.read(sennitAiGatewayProvider);
    final stores = storesOrNull(ref);
    final token = purchase.token;
    if (gateway == null || stores == null || token == null) return true;
    final proof = await ref.read(sennitAiProverProvider)();
    if (proof == null || !ref.mounted) return true;
    final answer = await gateway.activate(
      platform: defaultTargetPlatform == TargetPlatform.iOS ? 'ios' : 'android',
      proof: proof,
      productId: purchase.productId,
      token: token,
    );
    switch (answer.result) {
      case SennitAiActivation.activated:
        await _keepKey(stores, answer.key);
        return true;
      case SennitAiActivation.rejected:
        // The store's own answer, through the gateway: lapsed, refunded or
        // not genuine. What a StoreKit restore replays is not a live
        // subscription, so it unlocks nothing.
        debugPrint('weft: sennit ai: the gateway rejected the purchase');
        return false;
      case SennitAiActivation.unreachable:
        // Offline is not a "no": the store said yes, and the next launch
        // asks again.
        debugPrint('weft: sennit ai: activation unreachable');
        return true;
    }
  }

  Future<void> _keepKey(WeftStores stores, String? key) async {
    if (key == stores.sennitAiKey) return;
    try {
      await stores.setSennitAiKey(key);
    } on Object catch (error) {
      debugPrint('weft: sennit ai: key not stored: $error');
    }
    if (ref.mounted) ref.read(settingsRevisionProvider.notifier).bump();
  }

  /// How often a launch or a resume asks the gateway about the account.
  static const accountRecheck = Duration(hours: 6);

  /// [checkAccount], unless the gateway answered within [accountRecheck].
  /// Runs on every launch and resume, in every edition: Sennit AI given to
  /// an account reaches it this way, with nothing bought.
  Future<void> checkAccountIfDue() async {
    if (ref.read(sennitAiGatewayProvider) == null) return;
    final last = DateTime.tryParse(
      '${storesOrNull(ref)?.settings.getString(kSennitAiAccountCheckSetting)}',
    );
    if (last != null && DateTime.now().difference(last) < accountRecheck) {
      return;
    }
    await checkAccount();
  }

  /// Asks the gateway, without a store purchase, whether the signed-in
  /// account has Sennit AI: a subscription bought through Stripe, Sennit AI
  /// given to the account, or a store subscription bought on another
  /// device. The web's restore, and how a finished checkout reaches the app.
  ///
  /// A definite "no" ends a recorded subscription the gateway vouched for;
  /// one this device's store confirmed is the store's to end, except in a
  /// build from the release page, where no store sells. No answer changes
  /// nothing.
  Future<SennitAiActivation> checkAccount() async {
    final gateway = ref.read(sennitAiGatewayProvider);
    final stores = storesOrNull(ref);
    if (gateway == null || stores == null) {
      return SennitAiActivation.unreachable;
    }
    final proof = await ref.read(sennitAiProverProvider)();
    if (proof == null || !ref.mounted) return SennitAiActivation.unreachable;
    await _checkProGrant(gateway, stores, proof);
    if (!ref.mounted) return SennitAiActivation.unreachable;
    // No store to name: without a token the gateway asks none.
    final answer = await gateway.activate(platform: 'desktop', proof: proof);
    if (!ref.mounted) return answer.result;
    switch (answer.result) {
      case SennitAiActivation.activated:
        await _keepKey(stores, answer.key);
        if (!ref.mounted) return answer.result;
        // A live subscription from this device's store stays the store's,
        // so it can still be managed there; the gateway's yes only renews
        // it. Otherwise the gateway does not say which plan; both unlock
        // the same.
        final current = state.aiSubscription;
        final fromStore =
            current != null &&
            !current.viaAccount &&
            current.isActive(DateTime.now());
        _record(
          fromStore ? current.productId : ProProduct.sennitAiMonthly.id,
          viaAccount: !fromStore,
        );
      case SennitAiActivation.rejected:
        final current = state.aiSubscription;
        if (current != null && (current.viaAccount || state.sellsByLicense)) {
          stores.settings.remove(kSennitAiSubscriptionSetting);
          state = state.withAiSubscription(null);
        }
      case SennitAiActivation.unreachable:
        return answer.result;
    }
    stores.settings.setString(
      kSennitAiAccountCheckSetting,
      DateTime.now().toUtc().toIso8601String(),
    );
    return answer.result;
  }

  /// Asks whether Sennit Pro is given to the account: what store builds,
  /// which take no licence key, get instead of one. A yes records Pro as
  /// the account's (a purchase of the user's own stays as it is); a no ends
  /// only Pro the account vouched for; no answer changes nothing. Builds
  /// from the release page unlock Pro with a key, and do not ask.
  Future<void> _checkProGrant(
    SennitAiGateway gateway,
    WeftStores stores,
    SennitAiProof proof,
  ) async {
    if (state.edition != SennitEdition.store) return;
    final granted = await gateway.proGranted(proof);
    if (!ref.mounted || granted == null) return;
    final current = state.ownership;
    if (granted) {
      _record(ProProduct.lifetime.id, viaAccount: true);
    } else if (current != null && current.viaAccount) {
      stores.settings.remove(kProOwnershipSetting);
      state = state.withOwnership(null);
    }
  }

  /// The Sennit AI card's "Restore access": the store's restore where a
  /// store sells, and the gateway's answer for the account everywhere.
  Future<SennitAiActivation> restoreAccess() async {
    final store = _store;
    if (store != null) {
      try {
        if (await store.isAvailable()) await store.restore();
      } on Object catch (error) {
        debugPrint('weft: billing: restore failed: $error');
      }
    }
    return checkAccount();
  }

  /// Stripe's checkout page for [plan] (`monthly` or `yearly`), made out to
  /// the signed-in account, or null when it cannot be had.
  Future<Uri?> webCheckout(String plan) async {
    final gateway = ref.read(sennitAiGatewayProvider);
    if (gateway == null) return null;
    final proof = await ref.read(sennitAiProverProvider)();
    if (proof == null) return null;
    return gateway.checkout(plan: plan, proof: proof);
  }

  /// Stripe's page for changing or cancelling the web subscription.
  Future<Uri?> webPortal() async {
    final gateway = ref.read(sennitAiGatewayProvider);
    if (gateway == null) return null;
    final proof = await ref.read(sennitAiProverProvider)();
    if (proof == null) return null;
    return gateway.portal(proof);
  }

  /// How long a confirmed licence goes before the running app asks again.
  /// A launch asks as well, unless the last answer is fresher than
  /// [licenseLaunchRecheck].
  static const licenseRecheck = Duration(days: 7);
  static const licenseLaunchRecheck = Duration(hours: 6);

  /// How long Pro keeps working on a licence the service cannot confirm —
  /// offline, or the service down. After that it pauses until the next
  /// answer; nothing else changes.
  static const licenseOfflineGrace = Duration(days: 14);

  /// The key this install was unlocked with, for the Pro screen to show.
  String? get licenseKey {
    final key = storesOrNull(ref)?.settings.getJson(kProLicenseSetting)?['key'];
    return key is String ? key : null;
  }

  /// The pause a stored licence record implies before anything is asked.
  ///
  /// A record from before devices were counted has no `v`: its last check
  /// may be a month old, so the grace starts from the first launch of this
  /// version instead (see [_recheckLicense]).
  static LicensePause? _pauseOf(Map<String, Object?>? saved, DateTime now) {
    if (saved == null || saved['key'] is! String) return null;
    switch (saved['pause']) {
      case 'limit':
        return LicensePause.limit;
      case 'removed':
        return LicensePause.removed;
    }
    if (saved['v'] != 2) return null;
    final checked = DateTime.tryParse('${saved['checked']}');
    if (checked == null) return null;
    return now.difference(checked) > licenseOfflineGrace
        ? LicensePause.offline
        : null;
  }

  /// Checks a typed licence key with the licence service and, when it is
  /// good, takes a place on it for this device and unlocks Pro. Anything
  /// that is not shaped like a key is [LicenseVerdict.invalid] without a
  /// request.
  Future<LicenseAnswer> activateLicense(String input) async {
    final client = ref.read(licenseClientProvider);
    if (client == null) return LicenseAnswer.unreachable;
    final key = normalizeLicenseKey(input);
    if (key == null) return const LicenseAnswer(LicenseVerdict.invalid);
    final answer = await client.activate(
      key,
      device: await ref.read(licenseDeviceIdProvider)(),
    );
    if (answer.verdict == LicenseVerdict.valid && ref.mounted) {
      final fresh = licenseKey != key || state.ownership == null;
      _saveLicense(key);
      _record(ProProduct.lifetime.id);
      state = state.withLicensePause(null);
      if (fresh) {
        ref.read(usageStatsProvider).proPurchased(ProPurchaseSource.licence);
      }
    }
    return answer;
  }

  /// Takes this device's place back on the stored key — after the owner
  /// freed one, say. The answer is [activateLicense]'s.
  Future<LicenseAnswer> resumeLicense() async {
    final key = licenseKey;
    if (key == null) return const LicenseAnswer(LicenseVerdict.invalid);
    final answer = await activateLicense(key);
    if (answer.verdict == LicenseVerdict.unreachable) {
      await _recheckLicense(minAge: Duration.zero);
    }
    return answer;
  }

  void _saveLicense(String key, {LicensePause? pause, DateTime? checked}) =>
      storesOrNull(ref)?.settings.setJson(kProLicenseSetting, {
        'key': key,
        'checked': (checked ?? DateTime.now()).toUtc().toIso8601String(),
        'v': 2,
        if (pause == LicensePause.limit) 'pause': 'limit',
        if (pause == LicensePause.removed) 'pause': 'removed',
      });

  Timer? _licenseTimer;

  /// Asks the service about the stored key when the last answer is older
  /// than [minAge]: at launch, then about weekly while the app runs.
  Future<void> _recheckLicense({Duration minAge = licenseRecheck}) async {
    final client = ref.read(licenseClientProvider);
    final settings = storesOrNull(ref)?.settings;
    if (client == null || settings == null) return;
    final saved = settings.getJson(kProLicenseSetting);
    final key = saved?['key'];
    if (key is! String) return;
    _licenseTimer ??= Timer.periodic(const Duration(days: 1), (_) {
      if (ref.mounted) unawaited(_recheckLicense());
    });
    var checked = DateTime.tryParse('${saved?['checked']}');
    if (saved?['v'] != 2) {
      // The grace for an older record starts now; see [_pauseOf].
      checked = DateTime.now();
      _saveLicense(key, checked: checked);
    }
    final paused = state.licensePause;
    if (paused == null &&
        checked != null &&
        DateTime.now().difference(checked) < minAge) {
      return;
    }
    final answer = await client.activate(
      key,
      device: await ref.read(licenseDeviceIdProvider)(),
      revalidate: true,
    );
    if (!ref.mounted) return;
    switch (answer.verdict) {
      case LicenseVerdict.valid:
        _saveLicense(key);
        state = state.withLicensePause(null);
      case LicenseVerdict.invalid:
        settings.remove(kProLicenseSetting);
        settings.remove(kProOwnershipSetting);
        state = state.withOwnership(null).withLicensePause(null);
      case LicenseVerdict.limit || LicenseVerdict.removed:
        final pause = answer.verdict == LicenseVerdict.limit
            ? LicensePause.limit
            : LicensePause.removed;
        _saveLicense(key, pause: pause);
        state = state.withLicensePause(pause);
      case LicenseVerdict.unreachable:
        final pause = _pauseOf(
          settings.getJson(kProLicenseSetting),
          DateTime.now(),
        );
        if (pause != state.licensePause) state = state.withLicensePause(pause);
    }
  }

  /// The devices the stored key — or [key], typed in but not yet accepted —
  /// is in use on. Removes [remove] or renames [rename] first. Null when the
  /// service cannot be reached.
  ///
  /// Removing this device itself also forgets the key here: Pro locks, and
  /// typing the key in again takes a place again.
  Future<LicensedDevices?> licenseDevices({
    String? key,
    LicensedDevice? remove,
    ({int id, String name})? rename,
  }) async {
    final client = ref.read(licenseClientProvider);
    final which = key == null ? licenseKey : normalizeLicenseKey(key);
    if (client == null || which == null) return null;
    final result = await client.devices(
      which,
      device: await ref.read(licenseDeviceIdProvider)(),
      remove: remove?.id,
      rename: rename,
    );
    final removedSelf = remove?.current ?? false;
    if (result != null && removedSelf && which == licenseKey && ref.mounted) {
      final settings = storesOrNull(ref)?.settings;
      settings?.remove(kProLicenseSetting);
      settings?.remove(kProOwnershipSetting);
      state = state.withOwnership(null).withLicensePause(null);
    }
    return result;
  }

  /// How long the store may take to answer before the Pro screen stops
  /// waiting. Play's billing service can fail to connect without ever
  /// saying so, and a price that never comes must not spin for ever.
  static const storeAnswerTimeout = Duration(seconds: 15);

  /// The store's prices for every product this build sells, in the order
  /// [ProProduct.all] lists them. Sennit AI's only while it is switched on.
  ///
  /// Throws [StoreUnreachable] when there is no store, it says it is not
  /// available, or it does not answer within [storeAnswerTimeout]. An empty
  /// list means the store answered but sells none of the products.
  Future<List<StoreOffer>> offers() async {
    final store = _store;
    if (store == null) throw const StoreUnreachable('no store in this build');
    final List<StoreOffer> offers;
    try {
      if (!await store.isAvailable().timeout(storeAnswerTimeout)) {
        throw const StoreUnreachable('not available');
      }
      offers = await store
          .offers({
            ProProduct.lifetime.id,
            if (ref.read(sennitAiEnabledProvider))
              for (final p in ProProduct.sennitAi) p.id,
          })
          .timeout(storeAnswerTimeout);
    } on TimeoutException {
      throw const StoreUnreachable('no answer in time');
    }
    final order = [for (final p in ProProduct.all) p.id];
    return offers..sort(
      (a, b) =>
          order.indexOf(a.productId).compareTo(order.indexOf(b.productId)),
    );
  }

  /// Opens the store's purchase sheet. The result arrives through [handle].
  Future<bool> buy(String productId) async {
    final store = _store;
    if (store == null) return false;
    await start();
    ref.read(proCheckoutProvider.notifier).set(CheckoutState.idle);
    return store.buy(productId);
  }

  Future<void> restore() async {
    final store = _store;
    if (store == null) return;
    // The first start restores on its own.
    if (_purchases == null) {
      await start();
    } else {
      await store.restore();
    }
    // Pro given to the account has no store purchase to restore.
    if (ref.mounted) await checkAccount();
  }
}

final proControllerProvider = NotifierProvider<ProController, ProStatus>(
  ProController.new,
);

/// Whether [feature] may run. Every paid code path asks this.
bool proUnlocked(Ref ref, ProFeature feature) =>
    ref.watch(proControllerProvider).unlocks(feature);

/// [proUnlocked] for callbacks, which must read rather than watch.
bool proUnlockedNow(Ref ref, ProFeature feature) =>
    ref.read(proControllerProvider).unlocks(feature);
