import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show DateFormat, NumberFormat;
import 'package:url_launcher/url_launcher.dart';
import 'package:weft_design/weft_design.dart';

import '../../app/a11y.dart';
import '../../app/billing_providers.dart';
import '../../app/localisation.dart';
import '../../services/ai/sennit_ai.dart';
import '../../services/billing/billing_store.dart';
import '../../services/billing/entitlements.dart';
import '../../services/billing/license_client.dart';
import 'license_devices_sheet.dart';

/// Opens [ProScreen]; [preferYearly] puts Sennit AI's yearly plan first,
/// as the button to press.
void pushProScreen(BuildContext context, {bool preferYearly = false}) {
  Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => ProScreen(preferYearly: preferYearly),
    ),
  );
}

/// The small "Pro" mark a locked settings row carries instead of its chevron.
class ProBadge extends StatelessWidget {
  const ProBadge({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: WeftSpace.sm,
        vertical: WeftSpace.xxs,
      ),
      decoration: BoxDecoration(
        color: colors.primaryContainer,
        borderRadius: BorderRadius.circular(WeftSpace.sm),
      ),
      child: Text(
        context.l10n.proBadge,
        style: context.text.labelSmall?.copyWith(
          color: colors.onPrimaryContainer,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

/// What Sennit Pro unlocks, what it costs, and the buttons to buy or restore.
///
/// Prices come from the store, already in the user's currency; nothing here
/// knows an amount. A build that does not charge never links here, but the
/// screen still reads sensibly if it is opened anyway: it says Pro is on.
class ProScreen extends ConsumerStatefulWidget {
  const ProScreen({super.key, this.preferYearly = false});

  /// Whether Sennit AI's yearly plan comes first, as the filled button: the
  /// trial offered when the free requests run out.
  final bool preferYearly;

  @override
  ConsumerState<ProScreen> createState() => _ProScreenState();
}

class _ProScreenState extends ConsumerState<ProScreen> {
  /// The store's offers; null when the store could not be reached.
  late Future<List<StoreOffer>?> _offers = _load();

  /// Set from the tap until the store answers, so a second tap cannot open a
  /// second purchase sheet before the first one has reported anything.
  bool _opening = false;

  Future<List<StoreOffer>?> _load() async {
    try {
      return await ref.read(proControllerProvider.notifier).offers();
    } on Object catch (error) {
      debugPrint('weft: billing: could not load offers: $error');
      return null;
    }
  }

  Future<void> _buy(StoreOffer offer) async {
    if (_opening) return;
    setState(() => _opening = true);
    var opened = false;
    try {
      opened = await ref
          .read(proControllerProvider.notifier)
          .buy(offer.productId);
    } on Object catch (error) {
      // StoreKit refuses a second purchase while one is in flight, and Play
      // an item already owned; both arrive as exceptions, not as events.
      debugPrint('weft: billing: buy failed: $error');
    } finally {
      if (mounted) setState(() => _opening = false);
    }
    if (!opened && mounted) {
      showWeftMessage(context, context.l10n.proStoreUnavailable);
    }
  }

  Future<void> _restore() async {
    try {
      await ref.read(proControllerProvider.notifier).restore();
    } on Object catch (error) {
      debugPrint('weft: billing: restore failed: $error');
      if (mounted) showWeftMessage(context, context.l10n.proStoreUnavailable);
      return;
    }
    if (mounted) showWeftMessage(context, context.l10n.proRestoreRequested);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final status = ref.watch(proControllerProvider);
    final checkout = ref.watch(proCheckoutProvider);
    final sennitAi = ref.watch(sennitAiEnabledProvider);

    return Scaffold(
      appBar: WeftAppBar(title: Text(l10n.proTitle)),
      body: WeftReadingPane(
        child: ListView(
          padding: const EdgeInsets.all(WeftSpace.lg),
          children: [
            // Two cards, because they are two different things: Pro is the
            // app, paid once; Sennit AI is a model we run, paid monthly.
            _PlanCard(
              key: const ValueKey('pro-card'),
              title: l10n.proTitle,
              tag: l10n.proOneTimeTag,
              intro: l10n.proIntro,
              features: [
                (Icons.smart_toy_outlined, l10n.proFeatureAi),
                (Icons.manage_search_rounded, l10n.proFeatureSearch),
                (Icons.graphic_eq_rounded, l10n.proFeatureTranscription),
                (Icons.terminal_rounded, l10n.proFeatureMcp),
                (Icons.home_outlined, l10n.proFeatureIntegrations),
              ],
              action: _proAction(status, checkout),
            ),
            if (sennitAi) ...[
              const SizedBox(height: WeftSpace.lg),
              _PlanCard(
                key: const ValueKey('sennit-ai-card'),
                title: l10n.sennitAiTitle,
                tag: l10n.sennitAiTag,
                intro: l10n.sennitAiIntro,
                features: [
                  (Icons.auto_awesome_outlined, l10n.sennitAiFeatureText),
                  (Icons.image_search_rounded, l10n.sennitAiFeatureVision),
                  (Icons.shield_outlined, l10n.sennitAiFeaturePrivacy),
                ],
                action: _sennitAiAction(status, checkout),
              ),
            ],
            if (checkout.phase == CheckoutPhase.pending) ...[
              const SizedBox(height: WeftSpace.md),
              Text(l10n.proPending),
            ],
            if (checkout.phase == CheckoutPhase.failed) ...[
              const SizedBox(height: WeftSpace.md),
              Text(
                l10n.proFailed(checkout.error ?? ''),
                style: TextStyle(color: context.colors.error),
              ),
            ],
            if (status.sellsInStore) ...[
              const SizedBox(height: WeftSpace.lg),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton(
                  onPressed: _restore,
                  child: Text(l10n.proRestore),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// The store's offers, or what to say while they load, when the store
  /// does not answer, or when it answers without this card's products.
  /// [build] is given the products this card sells, in order; [notSold] is
  /// what to say when the store sells none of them.
  Widget _offerList(
    bool Function(ProProduct product) sells,
    Widget Function(List<StoreOffer> offers) build, {
    required String notSold,
  }) {
    final l10n = context.l10n;
    return FutureBuilder<List<StoreOffer>?>(
      future: _offers,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          // The controller gives up after a while, so this ends.
          return const Center(child: CircularProgressIndicator());
        }
        final all = snapshot.data;
        final offers = [
          for (final o in all ?? const <StoreOffer>[])
            if (ProProduct.byId(o.productId) case final p? when sells(p)) o,
        ];
        if (offers.isEmpty) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(all == null ? l10n.proStoreUnavailable : notSold),
              TextButton(
                // A block, not an arrow: setState refuses a callback that
                // returns the Future.
                onPressed: () => setState(() {
                  _offers = _load();
                }),
                child: Text(l10n.proTryAgain),
              ),
            ],
          );
        }
        return build(offers);
      },
    );
  }

  Widget _proAction(ProStatus status, CheckoutState checkout) {
    final l10n = context.l10n;
    if (status.owned()) {
      if (!status.sellsByLicense) {
        // Given to the Matrix account, not bought: nothing to thank for.
        final fromAccount = status.ownership!.viaAccount;
        return Text(
          fromAccount ? l10n.proActiveOnAccount : l10n.proOwnedLifetime,
          style: context.text.titleMedium,
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l10n.proOwnedLifetime, style: context.text.titleMedium),
          TextButton(
            onPressed: () => showLicenseDevices(context),
            child: Text(l10n.proLicenseManageDevices),
          ),
        ],
      );
    }
    if (!status.charges) {
      return Text(l10n.proIncluded, style: context.text.titleMedium);
    }
    if (status.sellsByLicense) {
      final pause = status.licensePause;
      return pause == null ? const _LicenseForm() : _LicensePaused(pause);
    }
    final busy = _opening || checkout.phase == CheckoutPhase.pending;
    return _offerList(
      (p) => p.kind == ProProductKind.lifetime,
      (offers) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final offer in offers)
            FilledButton(
              onPressed: busy ? null : () => _buy(offer),
              child: Text(l10n.proBuyLifetime(offer.price)),
            ),
        ],
      ),
      notSold: l10n.proStoreUnavailable,
    );
  }

  bool _monthly(StoreOffer offer) =>
      offer.productId == ProProduct.sennitAiMonthly.id;

  /// The plan to press: monthly, or yearly when [ProScreen.preferYearly].
  bool _primary(StoreOffer offer) => _monthly(offer) != widget.preferYearly;

  /// The plans with the one to press first.
  List<StoreOffer> _ordered(List<StoreOffer> offers) => widget.preferYearly
      ? [...offers.where((o) => !_monthly(o)), ...offers.where(_monthly)]
      : offers;

  String _offerLabel(StoreOffer offer) => _monthly(offer)
      ? context.l10n.proBuyMonthly(offer.price)
      : context.l10n.sennitAiBuyYearly(offer.price);

  Widget _sennitAiAction(ProStatus status, CheckoutState checkout) {
    final l10n = context.l10n;
    if (status.subscribed()) {
      final subscription = status.aiSubscription!;
      final productId = subscription.productId;
      // Given to the account, or bought where this build cannot manage it:
      // a store build names no other place to pay or manage.
      final fromAccount = subscription.viaAccount && !status.sellsByLicense;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            fromAccount ? l10n.sennitAiActiveOnAccount : l10n.sennitAiActive,
            style: context.text.titleMedium,
          ),
          const SennitAiUsageLine(),
          if (status.sellsInStore && !fromAccount)
            TextButton(
              onPressed: () => _manage(productId),
              child: Text(l10n.sennitAiManage),
            )
          else if (status.sellsByLicense)
            TextButton(
              onPressed: _manageOnWeb,
              child: Text(l10n.sennitAiManage),
            ),
        ],
      );
    }
    // Play and the App Store sell it in their builds, Stripe in the builds
    // from the release page. A build from source sells nothing.
    if (status.sellsByLicense) {
      return _WebCheckout(preferYearly: widget.preferYearly);
    }
    if (!status.sellsInStore) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l10n.sennitAiNotHere, style: context.text.bodyMedium),
          const _RestoreAccess(),
        ],
      );
    }
    final busy = _opening || checkout.phase == CheckoutPhase.pending;
    final offers = _offerList(
      (p) => p.kind == ProProductKind.subscription,
      (offers) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final offer in _ordered(offers))
            Padding(
              padding: const EdgeInsets.only(bottom: WeftSpace.sm),
              child: _primary(offer)
                  ? FilledButton(
                      onPressed: busy ? null : () => _buy(offer),
                      child: Text(_offerLabel(offer)),
                    )
                  : OutlinedButton(
                      onPressed: busy ? null : () => _buy(offer),
                      child: Text(_offerLabel(offer)),
                    ),
            ),
          if (offers.any((o) => o.freeTrial))
            Text(l10n.sennitAiTrialNote, style: context.text.bodySmall),
          // What a subscription screen must say before the purchase (App
          // Store guideline 3.1.2, Play's subscription policy): that it
          // renews by itself, how to stop it, and where the terms and the
          // privacy policy are.
          Text(l10n.sennitAiRenewalNote, style: context.text.bodySmall),
          Text(l10n.proSubscriptionNote, style: context.text.bodySmall),
          Wrap(
            spacing: WeftSpace.sm,
            children: [
              TextButton(
                onPressed: () => _open(SennitAi.terms),
                child: Text(l10n.sennitAiTermsLink),
              ),
              TextButton(
                onPressed: () => _open(SennitAi.privacy),
                child: Text(l10n.sennitAiPrivacyLink),
              ),
            ],
          ),
        ],
      ),
      // The store answered but does not sell the subscription: the plans
      // are not live there yet, or this version predates them.
      notSold: l10n.sennitAiNotInStore,
    );
    // Outside the offers, so it is there when the store is not.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [offers, const _RestoreAccess()],
    );
  }

  Future<void> _open(Uri uri) async {
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } on Object catch (error) {
      debugPrint('weft: could not open $uri: $error');
    }
  }

  /// Opens Stripe's page for the web subscription.
  Future<void> _manageOnWeb() async {
    final page = await ref.read(proControllerProvider.notifier).webPortal();
    final opened = page != null && await _launch(page);
    if (!opened && mounted) {
      showWeftMessage(context, context.l10n.sennitAiCheckoutUnavailable);
    }
  }

  /// Opens the store's own subscriptions page: neither store lets an app
  /// cancel a subscription itself.
  Future<void> _manage(String productId) async {
    var opened = false;
    try {
      opened = await launchUrl(
        manageSubscriptionsUri(
          productId,
          android: defaultTargetPlatform == TargetPlatform.android,
        ),
        mode: LaunchMode.externalApplication,
      );
    } on Object catch (error) {
      debugPrint('weft: billing: could not open the store: $error');
    }
    if (!opened && mounted) {
      showWeftMessage(context, context.l10n.proStoreUnavailable);
    }
  }
}

Future<bool> _launch(Uri uri) async {
  try {
    return await launchUrl(uri, mode: LaunchMode.externalApplication);
  } on Object catch (error) {
    debugPrint('weft: could not open $uri: $error');
    return false;
  }
}

/// "Restore access" on the Sennit AI card outside the release page's
/// builds: asks the store to restore, where there is one, and the gateway
/// whether the account already has Sennit AI — given to it, or bought on
/// another device. It names no other place to buy: Play and the App Store
/// allow honouring access granted elsewhere, not pointing to it.
class _RestoreAccess extends ConsumerStatefulWidget {
  const _RestoreAccess();

  @override
  ConsumerState<_RestoreAccess> createState() => _RestoreAccessState();
}

class _RestoreAccessState extends ConsumerState<_RestoreAccess> {
  bool _checking = false;

  Future<void> _check() async {
    if (_checking) return;
    setState(() => _checking = true);
    final result = await ref
        .read(proControllerProvider.notifier)
        .restoreAccess();
    if (!mounted) return;
    setState(() => _checking = false);
    if (result == SennitAiActivation.activated) return;
    showWeftMessage(
      context,
      result == SennitAiActivation.rejected
          ? context.l10n.sennitAiNoAccess
          : context.l10n.sennitAiAccessUnreachable,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!ref.watch(sennitAiEnabledProvider)) return const SizedBox.shrink();
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: TextButton(
        key: const ValueKey('sennit-ai-restore-access'),
        onPressed: _checking ? null : _check,
        child: Text(context.l10n.sennitAiRestoreAccess),
      ),
    );
  }
}

/// How a build from the release page sells Sennit AI: Stripe's checkout in
/// the browser, made out to the signed-in account. The app then asks the
/// gateway every few seconds until the subscription shows up, and offers to
/// ask again by hand — also the way to pick up a subscription on another
/// computer.
class _WebCheckout extends ConsumerStatefulWidget {
  const _WebCheckout({this.preferYearly = false});

  /// Whether the yearly plan comes first, as the filled button.
  final bool preferYearly;

  /// The prices Stripe charges, in euros, including VAT. Stripe's page shows
  /// the same before anything is paid.
  static const monthly = 5.99;
  static const yearly = 59.99;

  /// How long the app keeps asking after the checkout opened.
  static const waitFor = Duration(minutes: 15);
  static const every = Duration(seconds: 5);

  @override
  ConsumerState<_WebCheckout> createState() => _WebCheckoutState();
}

class _WebCheckoutState extends ConsumerState<_WebCheckout> {
  bool _opening = false;
  bool _checking = false;
  Timer? _poll;
  DateTime? _waitingSince;

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _subscribe(String plan) async {
    if (_opening) return;
    setState(() => _opening = true);
    final page = await ref
        .read(proControllerProvider.notifier)
        .webCheckout(plan);
    final opened = page != null && await _launch(page);
    if (!mounted) return;
    setState(() => _opening = false);
    if (!opened) {
      showWeftMessage(context, context.l10n.sennitAiCheckoutUnavailable);
      return;
    }
    _waitingSince = DateTime.now();
    _poll?.cancel();
    _poll = Timer.periodic(_WebCheckout.every, (_) => _check(quiet: true));
    setState(() {});
  }

  Future<void> _check({bool quiet = false}) async {
    if (_checking) return;
    setState(() => _checking = true);
    final result = await ref
        .read(proControllerProvider.notifier)
        .checkAccount();
    if (!mounted) return;
    setState(() => _checking = false);
    final since = _waitingSince;
    if (result == SennitAiActivation.activated ||
        since == null ||
        DateTime.now().difference(since) > _WebCheckout.waitFor) {
      _poll?.cancel();
      _poll = null;
      _waitingSince = null;
    }
    if (quiet || result == SennitAiActivation.activated) return;
    showWeftMessage(
      context,
      result == SennitAiActivation.rejected
          ? context.l10n.sennitAiNotFound
          : context.l10n.sennitAiCheckoutUnavailable,
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final euro = NumberFormat.simpleCurrency(
      locale: Localizations.localeOf(context).toLanguageTag(),
      name: 'EUR',
    );
    final busy = _opening || _poll != null;
    final monthly = Text(l10n.proBuyMonthly(euro.format(_WebCheckout.monthly)));
    final yearly = Text(
      l10n.sennitAiBuyYearly(euro.format(_WebCheckout.yearly)),
    );
    void buyMonthly() => _subscribe('monthly');
    void buyYearly() => _subscribe('yearly');
    final plans = widget.preferYearly
        ? [
            FilledButton(onPressed: busy ? null : buyYearly, child: yearly),
            OutlinedButton(onPressed: busy ? null : buyMonthly, child: monthly),
          ]
        : [
            FilledButton(onPressed: busy ? null : buyMonthly, child: monthly),
            OutlinedButton(onPressed: busy ? null : buyYearly, child: yearly),
          ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final plan in plans)
          Padding(
            padding: const EdgeInsets.only(bottom: WeftSpace.sm),
            child: plan,
          ),
        if (_poll != null)
          Padding(
            padding: const EdgeInsets.only(bottom: WeftSpace.sm),
            child: Text(l10n.sennitAiCheckoutWaiting),
          ),
        Text(l10n.sennitAiWebTrialNote, style: context.text.bodySmall),
        Text(l10n.sennitAiRenewalNote, style: context.text.bodySmall),
        Text(l10n.sennitAiWebCancelNote, style: context.text.bodySmall),
        Wrap(
          spacing: WeftSpace.sm,
          children: [
            TextButton(
              onPressed: _checking ? null : _check,
              child: Text(l10n.sennitAiCheckSubscription),
            ),
            TextButton(
              onPressed: () => _launch(SennitAi.terms),
              child: Text(l10n.sennitAiTermsLink),
            ),
            TextButton(
              onPressed: () => _launch(SennitAi.privacy),
              child: Text(l10n.sennitAiPrivacyLink),
            ),
          ],
        ),
      ],
    );
  }
}

/// One thing to buy: its name, how it is paid, what it brings, and the
/// buttons for it.
class _PlanCard extends StatelessWidget {
  const _PlanCard({
    super.key,
    required this.title,
    required this.tag,
    required this.intro,
    required this.features,
    required this.action,
  });

  final String title;
  final String tag;
  final String intro;
  final List<(IconData, String)> features;
  final Widget action;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(WeftSpace.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: WeftSpace.sm,
              runSpacing: WeftSpace.xs,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Semantics(
                  header: true,
                  child: Text(title, style: context.text.titleLarge),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: WeftSpace.sm,
                    vertical: WeftSpace.xxs,
                  ),
                  decoration: BoxDecoration(
                    color: colors.secondaryContainer,
                    borderRadius: BorderRadius.circular(WeftSpace.sm),
                  ),
                  child: Text(
                    tag,
                    style: context.text.labelSmall?.copyWith(
                      color: colors.onSecondaryContainer,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: WeftSpace.md),
            Text(intro, style: context.text.bodyLarge),
            const SizedBox(height: WeftSpace.sm),
            for (final (icon, label) in features)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(icon),
                title: Text(label),
              ),
            const SizedBox(height: WeftSpace.md),
            action,
          ],
        ),
      ),
    );
  }
}

/// How a direct build sells Pro: a button to the checkout page, and a field
/// for the licence key that arrives by email afterwards.
/// The terms' section on licence keys: five devices, how they are freed.
final Uri _proTerms = Uri.parse(
  'https://erictrenkel.com/apps/sennit/terms.html#pro',
);

class _LicenseForm extends ConsumerStatefulWidget {
  const _LicenseForm();

  @override
  ConsumerState<_LicenseForm> createState() => _LicenseFormState();
}

class _LicenseFormState extends ConsumerState<_LicenseForm> {
  final _key = TextEditingController();
  bool _checking = false;
  String? _error;

  /// Set when the key was good but full, so the devices can be opened.
  bool _atLimit = false;

  @override
  void dispose() {
    _key.dispose();
    super.dispose();
  }

  Future<void> _buy(Uri checkout) async {
    var opened = false;
    try {
      opened = await launchUrl(checkout, mode: LaunchMode.externalApplication);
    } on Object catch (error) {
      debugPrint('weft: billing: could not open the checkout: $error');
    }
    if (!opened && mounted) {
      showWeftMessage(context, context.l10n.proStoreUnavailable);
    }
  }

  Future<void> _activate() async {
    if (_checking) return;
    setState(() {
      _checking = true;
      _error = null;
      _atLimit = false;
    });
    final answer = await ref
        .read(proControllerProvider.notifier)
        .activateLicense(_key.text);
    if (!mounted) return;
    final l10n = context.l10n;
    setState(() {
      _checking = false;
      _atLimit = answer.verdict == LicenseVerdict.limit;
      _error = licenseError(l10n, answer);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final checkout = ref.watch(licenseCheckoutProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (checkout != null) ...[
          FilledButton(
            onPressed: () => _buy(checkout),
            child: Text(l10n.proBuyDirect),
          ),
          const SizedBox(height: WeftSpace.sm),
          Text(l10n.proLicenseNote, style: context.text.bodySmall),
          // The device rules belong in front of the buyer before paying, not
          // only in the email afterwards.
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton(
              onPressed: () => _launch(_proTerms),
              child: Text(l10n.sennitAiTermsLink),
            ),
          ),
          const SizedBox(height: WeftSpace.lg),
        ],
        TextField(
          controller: _key,
          inputFormatters: const [TabMovesFocusFormatter()],
          autocorrect: false,
          enableSuggestions: false,
          textCapitalization: TextCapitalization.characters,
          decoration: InputDecoration(
            labelText: l10n.proLicenseLabel,
            // l10n-ignore: the shape of a licence key, not prose.
            hintText: 'BRAID-XXXXX-XXXXX-XXXXX-XXXXX',
            errorText: _error,
          ),
          onSubmitted: (_) => _activate(),
        ),
        const SizedBox(height: WeftSpace.sm),
        OutlinedButton(
          onPressed: _checking ? null : _activate,
          child: Text(l10n.proLicenseActivate),
        ),
        if (_atLimit)
          TextButton(
            onPressed: () => showLicenseDevices(context, key: _key.text),
            child: Text(l10n.proLicenseManageDevices),
          ),
        const SizedBox(height: WeftSpace.sm),
        Text(l10n.proLicenseDeviceNote, style: context.text.bodySmall),
      ],
    );
  }
}

/// What to say under the key when the licence service turned it down, or
/// null when it did not.
String? licenseError(AppL10n l10n, LicenseAnswer answer) =>
    switch (answer.verdict) {
      LicenseVerdict.valid => null,
      LicenseVerdict.invalid => l10n.proLicenseInvalid,
      LicenseVerdict.limit => l10n.proLicenseLimit(answer.limit ?? 5),
      LicenseVerdict.removed => l10n.proLicensePausedRemoved,
      LicenseVerdict.unreachable => l10n.proLicenseUnreachable,
    };

/// A licence key that unlocked Pro here and is paused for now: why, and the
/// way back. Pausing touches nothing but the Pro gates.
class _LicensePaused extends ConsumerStatefulWidget {
  const _LicensePaused(this.pause);

  final LicensePause pause;

  @override
  ConsumerState<_LicensePaused> createState() => _LicensePausedState();
}

class _LicensePausedState extends ConsumerState<_LicensePaused> {
  bool _checking = false;
  String? _error;

  Future<void> _resume() async {
    if (_checking) return;
    setState(() {
      _checking = true;
      _error = null;
    });
    final answer = await ref
        .read(proControllerProvider.notifier)
        .resumeLicense();
    if (!mounted) return;
    final l10n = context.l10n;
    setState(() {
      _checking = false;
      _error = licenseError(l10n, answer);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(switch (widget.pause) {
          LicensePause.offline => l10n.proLicensePausedOffline,
          LicensePause.limit => l10n.proLicensePausedLimit,
          LicensePause.removed => l10n.proLicensePausedRemoved,
        }),
        if (_error != null) ...[
          const SizedBox(height: WeftSpace.sm),
          Text(_error!, style: TextStyle(color: context.colors.error)),
        ],
        const SizedBox(height: WeftSpace.md),
        FilledButton(
          onPressed: _checking ? null : _resume,
          child: Text(
            widget.pause == LicensePause.offline
                ? l10n.proTryAgain
                : l10n.proLicenseUseHere,
          ),
        ),
        if (widget.pause != LicensePause.offline)
          TextButton(
            onPressed: () => showLicenseDevices(context),
            child: Text(l10n.proLicenseManageDevices),
          ),
      ],
    );
  }
}

/// "x % of this month's AI used", with a bar, and what happens once it is
/// all used. Nothing while the gateway has not said.
class SennitAiUsageLine extends ConsumerWidget {
  const SennitAiUsageLine({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final usage = ref.watch(sennitAiUsageProvider).value;
    if (usage == null) return const SizedBox.shrink();
    final l10n = context.l10n;
    final resets = usage.resetsAt;
    return Padding(
      key: const ValueKey('sennit-ai-usage'),
      padding: const EdgeInsets.symmetric(vertical: WeftSpace.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            l10n.sennitAiUsage(usage.usedPercent),
            style: context.text.bodyMedium,
          ),
          const SizedBox(height: WeftSpace.xs),
          LinearProgressIndicator(value: usage.usedPercent / 100),
          if (usage.usedPercent >= 100) ...[
            const SizedBox(height: WeftSpace.xs),
            Text(
              resets == null
                  ? l10n.sennitAiLimitMonthly
                  : l10n.sennitAiUsedUpUntil(DateFormat.MMMMd().format(resets)),
              style: context.text.bodySmall,
            ),
          ],
        ],
      ),
    );
  }
}
