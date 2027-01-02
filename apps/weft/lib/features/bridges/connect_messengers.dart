import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_bridges/weft_bridges.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';

import '../../app/billing_providers.dart';
import '../../app/bridge_state_providers.dart';
import '../../app/first_steps.dart' show runsOnPhone;
import '../../app/localisation.dart';
import 'bridge_browser_sign_in.dart' show browserSignInAvailable;
import 'bridge_guides.dart' show connectNeeds;
import 'bridges_screen.dart';
import 'connect_flow.dart';
import 'connect_question.dart';
import 'network_connection.dart';

/// A messenger the server can connect, and its API where it publishes one.
typedef MessengerOffer = ({DetectedBridge bridge, Uri? url});

/// The messengers on offer to this account, best known first.
///
/// The same sources as [BridgesScreen], asked once: rooms, the server's
/// well-known and the bots that answer. Invite-only ones only for an account
/// they were opened to. [BridgeSearchFailed] when there are none because the
/// server could not be asked.
final messengerOffersProvider =
    FutureProvider.autoDispose<List<MessengerOffer>>(retry: (_, _) => null, (
      ref,
    ) async {
      var failed = false;
      Future<T> look<T>(Future<T> answer, T none) async {
        try {
          return await answer;
        } on BridgeSearchFailed {
          failed = true;
          return none;
        }
      }

      final rooms = ref.read(detectedBridgesProvider);
      final invitedTo = _invited(ref);
      final (published, bots) = await (
        ref.read(bridgeEndpointsProvider.future),
        look(
          ref.read(bridgeBotProbeProvider)({for (final b in rooms) b.network}),
          const <DetectedBridge>[],
        ),
      ).wait;
      var urls = _byNetwork(published);
      // A bot nobody published was most likely just added, after the copy here
      // was cached. No copy at all is as likely a request that failed.
      if (urls.isEmpty || bots.any((bot) => !urls.containsKey(bot.network))) {
        final fresh = _byNetwork(
          await look(ref.read(freshBridgeEndpointsProvider.future), const {}),
        );
        if (fresh.isNotEmpty) urls = fresh;
      }
      final found = <ChatNetwork, DetectedBridge>{
        for (final network in urls.keys)
          network: DetectedBridge(network: network),
        for (final bridge in [...bots, ...rooms])
          if (bridge.network != ChatNetwork.unknown) bridge.network: bridge,
      };
      // Asked of another server, which may be slow: only waited for when
      // something on offer depends on it.
      final invited = found.keys.any(kInviteOnlyNetworks.contains)
          ? await invitedTo
          : const <ChatNetwork>{};
      final offers = [
        for (final bridge in found.values)
          if (!kInviteOnlyNetworks.contains(bridge.network) ||
              invited.contains(bridge.network))
            if (bridge.botUserId != null || urls[bridge.network] != null)
              (bridge: bridge, url: urls[bridge.network]),
      ];
      offers.sort(
        (a, b) => a.bridge.network.index.compareTo(b.bridge.network.index),
      );
      if (offers.isEmpty && failed) throw const BridgeSearchFailed();
      return offers;
    });

Map<ChatNetwork, Uri> _byNetwork(Map<String, Uri> published) => {
  for (final MapEntry(:key, :value) in published.entries)
    if (ChatNetwork.fromBridgeProtocol(key) case final network
        when network != ChatNetwork.unknown)
      network: value,
};

Future<Set<ChatNetwork>> _invited(Ref ref) async {
  try {
    return await ref.read(invitedNetworksProvider.future);
  } on Object {
    return const {};
  }
}

/// The messengers most people look for, each with one button, and the way to
/// all of them.
class ConnectMessengers extends ConsumerStatefulWidget {
  const ConnectMessengers({super.key, required this.onConnected});

  /// Told once at least one is connected.
  final VoidCallback onConnected;

  /// How many are listed before "Show all".
  static const int shown = 5;

  @override
  ConsumerState<ConnectMessengers> createState() => _ConnectMessengersState();
}

class _ConnectMessengersState extends ConsumerState<ConnectMessengers> {
  /// What each messenger's bridge answered here. No entry: not known yet.
  final Map<ChatNetwork, List<BridgeLogin>> _logins = {};

  /// The messengers whose bridge failed, or has not answered in time.
  final Set<ChatNetwork> _failed = {};
  final Set<ChatNetwork> _asked = {};
  final Set<Timer> _waiting = {};

  /// The messenger whose row asks what stopped the person.
  ChatNetwork? _question;

  BridgeLoginBackend? _backend(MessengerOffer offer) {
    try {
      return ref.read(bridgeBackendFactoryProvider)(
        offer.bridge.network,
        botUserId: offer.bridge.botUserId,
        provisioningUrl: offer.url,
      );
    } on Object {
      return null;
    }
  }

  @override
  void dispose() {
    for (final timer in _waiting) {
      timer.cancel();
    }
    super.dispose();
  }

  /// Asks whether [offer] is connected already.
  Future<void> _check(MessengerOffer offer) async {
    final network = offer.bridge.network;
    final backend = _backend(offer);
    if (backend == null) {
      setState(() => _failed.add(network));
      return;
    }
    setState(() => _failed.remove(network));
    final patience = Timer(kBridgeStatusPatience, () {
      setState(() {
        _logins.remove(network);
        _failed.add(network);
      });
    });
    _waiting.add(patience);
    try {
      final whoami = await backend.whoami();
      final logins = whoami.logins;
      if (!mounted) return;
      // The chat list then knows what is on its way.
      ref.read(signedOutNetworksProvider.notifier).record(network, whoami);
      setState(() {
        _logins[network] = logins;
        _failed.remove(network);
      });
      if (logins.isNotEmpty) widget.onConnected();
    } on Object {
      if (!mounted) return;
      setState(() {
        _logins.remove(network);
        _failed.add(network);
      });
    } finally {
      patience.cancel();
      _waiting.remove(patience);
      backend.dispose();
    }
  }

  Future<void> _connect(MessengerOffer offer) async {
    final backend = _backend(offer);
    if (backend == null) return;
    setState(() => _question = null);
    final network = offer.bridge.network;
    final outcome = await connectMessenger(
      context,
      ref,
      backend: backend,
      network: network,
    );
    backend.dispose();
    if (outcome == ConnectOutcome.connected && mounted) widget.onConnected();
    if (mounted) await _check(offer);
    if (!mounted || outcome != ConnectOutcome.left) return;
    // After the check: it may have worked after all.
    if (takeConnectQuestion(
      context,
      ref,
      network,
      connected: _logins[network]?.isNotEmpty ?? false,
    )) {
      setState(() => _question = network);
    }
  }

  _OfferState _stateOf(ChatNetwork network) {
    if (_logins[network] case final logins?) {
      return logins.isEmpty ? _OfferState.open : _OfferState.connected;
    }
    if (_failed.contains(network)) return _OfferState.failed;
    return switch (ref.watch(lastKnownStatesProvider)?.of(network.id)) {
      null => _OfferState.checking,
      BridgeWhoami(logins: []) => _OfferState.wasOpen,
      _ => _OfferState.connected,
    };
  }

  Future<void> _all() async {
    await Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => const BridgesScreen()));
    if (!mounted) return;
    // Whatever was connected over there shows here too.
    final offers = ref.read(messengerOffersProvider).value ?? const [];
    // The full list may have found what was missing here.
    if (offers.isEmpty) ref.invalidate(messengerOffersProvider);
    await Future.wait(offers.map(_check));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final offers = ref.watch(messengerOffersProvider);
    ref.listen(messengerOffersProvider, (_, next) {
      for (final offer in (next.value ?? const <MessengerOffer>[]).take(
        ConnectMessengers.shown,
      )) {
        if (_asked.add(offer.bridge.network)) unawaited(_check(offer));
      }
    });

    final list = offers.value ?? const <MessengerOffer>[];
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: context.colors.surfaceContainerLow,
        borderRadius: WeftRadius.allLg,
      ),
      padding: const EdgeInsets.symmetric(vertical: WeftSpace.xs),
      child: Column(
        children: [
          if (offers.isLoading)
            const Padding(
              padding: EdgeInsets.all(WeftSpace.xl),
              child: MessengersSearching(),
            )
          else if (list.isEmpty)
            Padding(
              padding: const EdgeInsets.all(WeftSpace.lg),
              child: Column(
                children: [
                  Text(
                    offers.hasError
                        ? l10n.bridgesSearchFailed
                        : l10n.bridgesNoneOffered,
                    style: context.text.bodyMedium?.copyWith(
                      color: context.colors.onSurfaceVariant,
                    ),
                  ),
                  TextButton(
                    onPressed: () => ref.invalidate(messengerOffersProvider),
                    child: Text(l10n.commonRefresh),
                  ),
                ],
              ),
            ),
          for (final offer in list.take(ConnectMessengers.shown)) ...[
            _OfferRow(
              network: offer.bridge.network,
              state: _stateOf(offer.bridge.network),
              onConnect: () => unawaited(_connect(offer)),
              onRetry: () => unawaited(_check(offer)),
            ),
            if (_question == offer.bridge.network)
              ConnectQuestion(
                network: offer.bridge.network,
                onRetry: () => unawaited(_connect(offer)),
                onPrivacy: () => unawaited(showBridgePrivacy(context, ref)),
                onClose: () => setState(() => _question = null),
              ),
          ],
          if (!offers.isLoading)
            TextButton(
              onPressed: () => unawaited(_all()),
              child: Text(l10n.firstMessengersAll),
            ),
        ],
      ),
    );
  }
}

/// What is known of one offered messenger. Only [open], an answer given now,
/// has the Connect button.
enum _OfferState { checking, wasOpen, failed, open, connected }

class _OfferRow extends StatelessWidget {
  const _OfferRow({
    required this.network,
    required this.state,
    required this.onConnect,
    required this.onRetry,
  });

  final ChatNetwork network;
  final _OfferState state;
  final VoidCallback onConnect;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final large = MediaQuery.textScalerOf(context).scale(10) > 14;
    final line = switch (state) {
      _OfferState.checking => l10n.bridgesStatusChecking,
      _OfferState.wasOpen => l10n.bridgesStatusNotConnected,
      _OfferState.failed => l10n.bridgesStatusOffline,
      _OfferState.open => connectNeeds(
        l10n,
        network,
        onPhone: runsOnPhone,
        browser: browserSignInAvailable,
      ),
      _OfferState.connected => null,
    };
    final action = switch (state) {
      _OfferState.checking || _OfferState.wasOpen => null,
      _OfferState.connected => _Connected(l10n.firstMessengersConnected),
      _OfferState.failed => OutlinedButton(
        // Room around a label that large text breaks into two lines.
        style: OutlinedButton.styleFrom(
          padding: const EdgeInsets.symmetric(
            horizontal: WeftSpace.lg,
            vertical: WeftSpace.sm,
          ),
        ),
        onPressed: onRetry,
        child: Text(l10n.settingsTryAgain, textAlign: TextAlign.center),
      ),
      _OfferState.open => Semantics(
        label: l10n.firstMessengersConnectTo(network.label),
        button: true,
        excludeSemantics: true,
        onTap: onConnect,
        child: FilledButton.tonal(
          style: FilledButton.styleFrom(
            backgroundColor: context.colors.primary.withValues(alpha: 0.12),
            foregroundColor: context.colors.primary,
          ),
          onPressed: onConnect,
          child: Text(l10n.bridgesConnect),
        ),
      ),
    };
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: WeftSpace.md,
        vertical: WeftSpace.xs,
      ),
      child: Row(
        children: [
          NetworkGlyph(network: network, size: 36, semanticsLabel: ''),
          const SizedBox(width: WeftSpace.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(network.label, style: context.text.bodyLarge),
                if (line != null)
                  Text(
                    line,
                    style: context.text.bodyMedium?.copyWith(
                      color: context.colors.onSurfaceVariant,
                    ),
                  ),
                // Under the name once the two do not fit beside each other.
                if (large) ?action,
              ],
            ),
          ),
          if (!large) ...[const SizedBox(width: WeftSpace.sm), ?action],
        ],
      ),
    );
  }
}

class _Connected extends StatelessWidget {
  const _Connected(this.label);

  final String label;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          Icons.check_circle_rounded,
          size: 20,
          color: context.palette.online,
        ),
        const SizedBox(width: WeftSpace.xs),
        Text(label, style: context.text.labelLarge),
      ],
    ),
  );
}
