import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:weft_bridges/weft_bridges.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/a11y.dart';
import '../../app/bridge_state_providers.dart';
import '../../app/localisation.dart';
import '../../app/lost_sign_in_providers.dart';
import '../../app/providers.dart' show connectedNetworksProvider;
import '../../app/session_providers.dart';
import '../../services/bridges/lost_sign_ins.dart';
import 'bridge_guides.dart';
import 'bridge_login_flow.dart';
import 'bridges_screen.dart';

/// The networks whose bridge has said the account is signed out, with the
/// login to sign back in to.
///
/// One answer for the whole app. The Bridges screen asks every network when it
/// opens; a conversation asks its own when it opens and again when the bridge
/// refuses something sent in it. Whoever asked last, the inbox, the chat and
/// the settings screen agree.
final signedOutNetworksProvider =
    NotifierProvider<SignedOutNetworks, Map<ChatNetwork, BridgeLogin>>(
      SignedOutNetworks.new,
    );

class SignedOutNetworks extends Notifier<Map<ChatNetwork, BridgeLogin>> {
  final Map<ChatNetwork, DateTime> _checkedAt = {};

  /// How long one answer holds before a conversation opening asks again.
  static const _fresh = Duration(minutes: 2);

  @override
  Map<ChatNetwork, BridgeLogin> build() {
    // Another account starts from nothing.
    ref.watch(bridgeAccountProvider);
    _checkedAt.clear();
    return const {};
  }

  /// Takes in what [network]'s bridge answered.
  ///
  /// Signed out means every account on it needs a new sign-in. With one of
  /// two accounts still connected the chat may well be on that one, and a
  /// banner saying it is cut off would be a banner that lies.
  void record(ChatNetwork network, BridgeWhoami whoami) {
    if (network == ChatNetwork.unknown) return;
    _checkedAt[network] = DateTime.now();
    ref.read(lastKnownStatesProvider)?.save(network.id, whoami);
    ref
        .read(connectedNetworksProvider.notifier)
        .mark(network, connected: whoami.hasActiveLogin);
    // Account by account, for the notice above the chats and the notification.
    unawaited(ref.read(lostSignInsProvider)?.answered(network, whoami.logins));
    final lost = whoami.hasActiveLogin
        ? null
        : whoami.logins
              .where((login) => login.state == BridgeLoginState.badCredentials)
              .firstOrNull;
    if (lost == null) {
      if (!state.containsKey(network)) return;
      state = {...state}..remove(network);
    } else if (state[network]?.id != lost.id) {
      state = {...state, network: lost};
    }
  }

  /// Asks [network]'s bridge how its sign-in is doing.
  ///
  /// Only through the bridge's API unless [askBot]: asking through the bot's
  /// chat types a command into it, which is fine once something sent has
  /// bounced, and not every time a conversation opens. Failures are quiet — a
  /// bridge that cannot be asked has told nothing about the account.
  ///
  /// Answers whether the bridge did.
  Future<bool> check(
    ChatNetwork network, {
    bool askBot = false,
    bool force = false,
  }) async {
    if (network == ChatNetwork.unknown) return false;
    final last = _checkedAt[network];
    if (!force && last != null && DateTime.now().difference(last) < _fresh) {
      return true;
    }
    final backend = await backendFor(network, askBot: askBot);
    if (backend == null) return false;
    _checkedAt[network] = DateTime.now();
    final failing = ref.read(failingBridgesProvider.notifier);
    try {
      record(network, await backend.whoami());
      failing.mark(network, failing: false);
      return true;
    } on BridgeException catch (e) {
      // The bridge answered, with an error: that is a bridge in trouble. Any
      // other failure is more likely this phone being offline.
      debugPrint('weft: the ${network.id} bridge refused: $e');
      failing.mark(network, failing: true);
    } on Object catch (e) {
      debugPrint('weft: could not ask the ${network.id} bridge: $e');
    } finally {
      backend.dispose();
    }
    return false;
  }

  /// Asks every bridge on the homeserver, through its API only, so the
  /// overflow menu can say which networks need attention without anyone
  /// having opened the Bridges screen first.
  Future<void> checkAll() async {
    // The bridges the server publishes an API for count too: a sign-in made
    // through that API leaves no room behind until the first chat arrives,
    // and an account with no chats yet is still one to show in the rail.
    Map<String, Uri> endpoints;
    try {
      endpoints = await ref.read(bridgeEndpointsProvider.future);
    } on Object {
      endpoints = const {};
    }
    final networks = {
      for (final found in ref.read(detectedBridgesProvider))
        if (found.bridge == null) found.network,
      for (final id in endpoints.keys) ChatNetwork.fromBridgeProtocol(id),
    }..remove(ChatNetwork.unknown);
    await Future.wait([for (final network in networks) check(network)]);
  }

  /// The way in to [network]'s bridge: its published API, or with [askBot]
  /// its bot's chat. Null when there is neither.
  Future<BridgeLoginBackend?> backendFor(
    ChatNetwork network, {
    bool askBot = true,
    String? knownBot,
  }) async {
    try {
      final endpoints = await ref.read(bridgeEndpointsProvider.future);
      final url = endpoints.entries
          .where((e) => ChatNetwork.fromBridgeProtocol(e.key) == network)
          .firstOrNull
          ?.value;
      final botUserId = askBot
          ? ref
                    .read(detectedBridgesProvider)
                    .where((b) => b.network == network && b.bridge == null)
                    .firstOrNull
                    ?.botUserId ??
                knownBot
          : null;
      if (url == null && botUserId == null) return null;
      return ref.read(bridgeBackendFactoryProvider)(
        network,
        botUserId: botUserId,
        provisioningUrl: url,
      );
    } on Object {
      return null;
    }
  }
}

/// The networks whose bridge answered its last status check with an error.
final failingBridgesProvider =
    NotifierProvider<FailingBridges, Set<ChatNetwork>>(FailingBridges.new);

class FailingBridges extends Notifier<Set<ChatNetwork>> {
  @override
  Set<ChatNetwork> build() {
    ref.watch(bridgeAccountProvider);
    return const {};
  }

  void mark(ChatNetwork network, {required bool failing}) {
    if (state.contains(network) == failing) return;
    state = failing ? {...state, network} : ({...state}..remove(network));
  }
}

/// The networks that need the person: signed out, or a bridge in error.
final networksNeedingAttentionProvider = Provider<Set<ChatNetwork>>(
  (ref) => {
    ...ref.watch(signedOutNetworksProvider).keys,
    ...ref.watch(failingBridgesProvider),
  },
);

/// Opens [network]'s own app, or null on a device that has none to open: a
/// computer, or a network without a link that does.
VoidCallback? networkAppOpener(BuildContext context, ChatNetwork network) {
  if (kIsWeb) return null;
  final platform = defaultTargetPlatform;
  if (platform != TargetPlatform.android && platform != TargetPlatform.iOS) {
    return null;
  }
  final app = phoneAppUri(network, ios: platform == TargetPlatform.iOS);
  if (app == null) return null;
  return () async {
    var opened = false;
    try {
      opened = await launchUrl(app, mode: LaunchMode.externalApplication);
    } on PlatformException {
      // Not installed here: the account's phone is another one.
    }
    if (!opened && context.mounted) {
      showWeftMessage(context, context.l10n.phoneAwayNotHere(network.label));
    }
  };
}

/// Signs [network] back in, from wherever the person noticed it was out.
///
/// The same flow the Bridges screen opens, signing in again to the login the
/// bridge lost so the chats and their history stay where they are: [loginId],
/// or the one the network's banner is about. [accountName] is that account as
/// the bridge names it; when it is a phone number, or the bridge last named
/// one, the number is not asked for again. [botUserId] is the bridge's bot
/// when the caller knows it.
Future<void> reconnectNetwork(
  BuildContext context,
  WidgetRef ref,
  ChatNetwork network, {
  String? loginId,
  String? accountName,
  String? botUserId,
}) async {
  final connections = ref.read(signedOutNetworksProvider.notifier);
  final backend = await connections.backendFor(network, knownBot: botUserId);
  if (backend == null || !context.mounted) {
    backend?.dispose();
    return;
  }
  final known = ref.read(signedOutNetworksProvider)[network];
  final relogin = loginId ?? known?.id;
  await Navigator.of(context).push(
    MaterialPageRoute<bool>(
      builder: (_) => BridgeLoginFlowScreen(
        client: backend,
        network: network,
        reloginId: relogin,
        reloginPhone:
            phoneNumberIn(accountName) ??
            (known?.id == relogin ? phoneNumberOf(known) : null),
      ),
    ),
  );
  backend.dispose();
  await connections.check(network, askBot: true, force: true);
}

/// Signs the account [loss] is about back in.
Future<void> reconnectLost(
  BuildContext context,
  WidgetRef ref,
  LostSignIn loss,
) => reconnectNetwork(
  context,
  ref,
  loss.network,
  loginId: loss.loginId,
  accountName: loss.accountName,
  botUserId: loss.botUserId,
);

/// A bridge refusing something sent in one of its rooms.
typedef BridgeRefusal = ({String roomId, String? reason});

/// Every refusal a bridge reports, as it arrives.
///
/// A bridge whose account is signed out still lets the message onto the
/// homeserver; the only sign it went nowhere is the bridge's status event
/// about it. Empty without a session.
final bridgeRefusalsProvider = StreamProvider<BridgeRefusal>((ref) {
  try {
    final session = ref.watch(matrixSessionProvider);
    if (!session.isInitialized) return const Stream.empty();
    return session.client.onTimelineEvent.stream
        .where(
          (e) =>
              e.type == bridgeSendStatusType &&
              (e.content['status'] == 'FAIL' ||
                  e.content['status'] == 'RETRIABLE'),
        )
        .map(
          (e) => (
            roomId: e.roomId ?? '',
            reason: (e.content['reason'] ?? e.content['message'])?.toString(),
          ),
        );
  } on Object {
    return const Stream.empty();
  }
});
