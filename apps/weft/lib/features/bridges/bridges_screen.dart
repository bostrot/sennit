import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_bridges/weft_bridges.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_store/weft_store.dart';

import '../../app/a11y.dart';
import '../../app/billing_providers.dart';
import '../../app/bridge_endpoints.dart';
import '../../app/bridge_state_providers.dart';
import '../../app/first_start_page.dart';
import '../../app/first_steps.dart' show runsOnPhone;
import '../../app/l10n_labels.dart';
import '../../app/localisation.dart';
import '../../app/show_more.dart';
import '../../app/providers.dart';
import '../../app/secret_on_screen.dart';
import '../../app/session_providers.dart';
import '../../app/stores.dart';
import '../auth/matrix_server_sheet.dart'
    show isCommunityServerUser, showServerPrivacySheet;
import '../chat/chat_view.dart';
import 'bridge_browser_sign_in.dart' show browserSignInAvailable;
import 'bridge_guides.dart' show connectNeeds, phoneNumberOf;
import 'bridge_login_flow.dart';
import 'connect_flow.dart';
import 'connect_messengers.dart' show ConnectMessengers;
import 'connect_question.dart';
import 'matrix_bot_channel.dart';
import 'network_connection.dart';
import 'simplex_address_sheet.dart';

export '../../app/bridge_endpoints.dart';

/// One configured bridge, as stored in settings.
typedef _StoredBridge = ({String id, String url, String networkId});

const String _bridgesKey = 'bridges.configured';

List<_StoredBridge> _loadBridges(SettingsStore settings) {
  final json = settings.getJson(_bridgesKey);
  final list = json?['bridges'];
  if (list is! List) return const [];
  return [
    for (final entry in list.whereType<Map>())
      (
        id: entry['id'] as String? ?? '',
        url: entry['url'] as String? ?? '',
        networkId: entry['network'] as String? ?? 'unknown',
      ),
  ];
}

/// The bridges added by hand under Advanced, by provisioning URL.
List<({String id, String url, String networkId})> configuredBridges(
  SettingsStore settings,
) => _loadBridges(settings);

void _saveBridges(SettingsStore settings, List<_StoredBridge> bridges) {
  settings.setJson(_bridgesKey, {
    'bridges': [
      for (final b in bridges)
        {'id': b.id, 'url': b.url, 'network': b.networkId},
    ],
  });
}

/// How long a bridge may take to answer before its row says so and offers to
/// try again. An answer that still comes after it counts.
const kBridgeStatusPatience = Duration(seconds: 20);

/// What one network's row knows about its connection.
///
/// [confirmed] when [whoami] is what the bridge answered here; otherwise it is
/// at most the last known state, and nothing is offered on the strength of it.
typedef _NetworkStatus = ({
  BridgeWhoami? whoami,
  bool confirmed,
  bool failed,
  bool checking,
});

/// The messengers this account can connect, and whether each one is.
///
/// Sennit hosts nothing — every bridge here is one the server runs. What a
/// person sees is not bridges, though: it is WhatsApp, Signal and Telegram,
/// each with a sentence saying whether it is connected and one button that
/// does the obvious next thing. Which door the connection goes through — the
/// bridge's provisioning API when the server publishes it, the bot's chat when
/// it does not — is decided here and never shown.
///
/// A bridge can still be added by its provisioning URL, for servers that
/// publish one nowhere Sennit can find it; that lives under the overflow menu
/// because nobody who has never heard of a provisioning URL needs to see it.
class BridgesScreen extends ConsumerStatefulWidget {
  const BridgesScreen({super.key});

  @override
  ConsumerState<BridgesScreen> createState() => _BridgesScreenState();
}

class _BridgesScreenState extends ConsumerState<BridgesScreen> {
  List<_StoredBridge> _bridges = const [];
  final Map<String, BridgeWhoami?> _health = {};
  final Map<String, String> _errors = {};
  List<DetectedBridge> _detected = const [];

  /// Bridges whose bot exists on the homeserver but shares no room yet.
  List<DetectedBridge> _probed = const [];

  /// Provisioning APIs the homeserver publishes, by [DetectedBridge.key],
  /// with the bridge each one is for.
  Map<String, ({DetectedBridge found, Uri url})> _endpoints = const {};

  /// By [DetectedBridge.key].
  final Map<String, _NetworkStatus> _status = {};

  bool _refreshing = false;

  /// The newest check of each row; an older one that answers later is dropped.
  final Map<String, int> _checks = {};
  final Set<Timer> _waiting = {};

  /// The hand-added bridges that have answered since the screen opened.
  final Set<String> _answered = {};

  /// Whether the look for messengers has taken longer than it should.
  bool _slow = false;

  /// Whether the look for messengers begun on open is still running.
  bool _searching = true;

  /// Counts the looks for bridges; only the latest one is taken.
  int _looks = 0;

  /// Whether the last look could not ask the server.
  bool _searchFailed = false;

  /// Whether the messengers after the best known ones are listed too.
  bool _showAll = false;

  /// The row that asks what stopped the person from connecting it: a
  /// [DetectedBridge.key] or the id of a bridge added by hand.
  String? _question;

  @override
  void initState() {
    super.initState();
    _bridges = _loadBridges(ref.read(storesProvider).settings);
    final known = ref.read(lastKnownStatesProvider);
    for (final bridge in _bridges) {
      _health[bridge.id] = known?.of(bridge.id);
    }
    _wait(() => setState(() => _slow = true));
    _detect();
    _probeAll();
    unawaited(_discover());
    // Detection walks the *local* room list, and right after a cold start
    // that list is still loading. One early call used to be the only call —
    // open Bridges in the first seconds of a fresh install and every bridge
    // read as absent until the screen was reopened. The inbox heartbeat
    // re-runs it until the rooms are there. Only with a live session: a
    // widget test (and demo mode) pumps this screen without one, and the
    // heartbeat provider cannot even be built then.
    try {
      if (ref.read(matrixSessionProvider).isInitialized) {
        ref.listenManual(chatsProvider, (_, _) {
          if (!mounted) return;
          final before = _networks.map((found) => found.key).toSet();
          _detect();
          final added = _networks.where((found) => !before.contains(found.key));
          if (added.isEmpty) return;
          setState(() {});
          for (final found in added) {
            // While the server is still being asked which bridges have an
            // API, only one with its address known can be asked rightly; the
            // others are asked when the look is through.
            if (_searching && !_endpoints.containsKey(found.key)) continue;
            unawaited(_check(found));
          }
        });
      }
    } on Object {
      // No heartbeat, no retries — the single detect above already ran.
    }
  }

  @override
  void dispose() {
    for (final timer in _waiting) {
      timer.cancel();
    }
    super.dispose();
  }

  /// Runs [late] unless the returned timer is cancelled within
  /// [kBridgeStatusPatience].
  Timer _wait(VoidCallback late) {
    final timer = Timer(kBridgeStatusPatience, late);
    _waiting.add(timer);
    return timer;
  }

  /// What the server already runs, from m.bridge state in joined rooms.
  void _detect() {
    final fromRooms = ref.read(detectedBridgesProvider);
    // The room scan is authoritative — it knows the room counts — so anything
    // it found keeps its entry and the probe's guess for that network is
    // dropped.
    final known = fromRooms.map((bridge) => bridge.key).toSet();
    _detected = [
      ...fromRooms,
      ..._probed.where((bridge) => !known.contains(bridge.key)),
    ];
  }

  /// Every network to offer: what detection found, plus what the server
  /// publishes an API for, minus what a hand-added bridge already covers.
  List<DetectedBridge> get _networks {
    final configured = _bridges.map((b) => b.networkId).toSet();
    // A hand-added bridge Sennit has no network for is stored as `unknown`,
    // which says nothing about which of those bridges it is.
    bool covered(DetectedBridge bridge) =>
        bridge.network != ChatNetwork.unknown &&
        configured.contains(bridge.network.id);
    final found = [
      for (final bridge in _detected)
        if (!covered(bridge)) bridge,
    ];
    final listed = found.map((bridge) => bridge.key).toSet();
    return [
      ...found,
      for (final endpoint in _endpoints.values)
        if (!listed.contains(endpoint.found.key) && !covered(endpoint.found))
          endpoint.found,
    ];
  }

  /// [found]'s bridge as the inbox shows it, picture ready to fetch, when
  /// Sennit has no network for it.
  BridgeIdentity? _bridgeOf(DetectedBridge found) {
    final bridge = found.bridge;
    if (bridge == null) return null;
    try {
      for (final entry in ref.read(availableNetworksProvider)) {
        if (entry.bridge?.id == bridge.id) return entry.bridge;
      }
    } on Object {
      // No chats to look in (a widget test, the demo); the name will do.
    }
    // The state event's picture is an `mxc://` URI, which nothing can fetch.
    return BridgeIdentity(id: bridge.id, name: bridge.name);
  }

  /// Finds every bridge the server runs, then asks each how it is doing.
  ///
  /// Which bridges exist is looked up on open and on Refresh, and with [fresh]
  /// past the copy kept here. What an earlier look found stays when this one
  /// finds nothing: that is a failed request, not a server without bridges.
  /// Failures are silent — a server that will not answer profile lookups for
  /// strangers, or publishes no bridges, is not an error to report.
  Future<void> _discover({bool fresh = false}) async {
    // A later look takes over: Try again while this one hangs.
    final turn = ++_looks;
    var failed = false;
    Future<T> look<T>(Future<T> answer, T none) async {
      try {
        return await answer;
      } on Object {
        failed = true;
        return none;
      }
    }

    Future<Map<String, Uri>> lookAfresh() => look(
      ref.read(freshBridgeEndpointsProvider.future),
      const <String, Uri>{},
    );
    final endpoints = fresh
        ? lookAfresh()
        : look(ref.read(bridgeEndpointsProvider.future), const <String, Uri>{});
    final probed = look(_probeBots(), const <DetectedBridge>[]);
    final invitedTo = _invitedNetworks();
    // A messenger whose API is published is asked as soon as that list is in,
    // without waiting for the bots or for the licence server.
    final asked = <String>{};
    unawaited(
      endpoints.then((published) {
        if (!mounted || turn != _looks || published.isEmpty) return;
        setState(() {
          _endpoints = _byKey({
            for (final MapEntry(:key, :value) in published.entries)
              if (!kInviteOnlyNetworks.contains(
                ChatNetwork.fromBridgeProtocol(key),
              ))
                key: value,
          });
        });
        for (final network in _networks) {
          if (!_endpoints.containsKey(network.key)) continue;
          asked.add(network.key);
          unawaited(_check(network));
        }
      }, onError: (_) {}),
    );
    var (found, bots) = await (endpoints, probed).wait;
    final inviteOnly = [
      ...found.keys.map(ChatNetwork.fromBridgeProtocol),
      ...bots.map((bot) => bot.network),
    ].any(kInviteOnlyNetworks.contains);
    final invited = inviteOnly ? await invitedTo : const <ChatNetwork>{};
    if (!mounted || turn != _looks) return;
    // An invite-only bridge the server runs is offered only to an account it
    // was opened to. One the account already uses shows up through its rooms
    // instead, which this leaves alone.
    bool closed(ChatNetwork network) =>
        kInviteOnlyNetworks.contains(network) && !invited.contains(network);
    bots = [
      for (final bot in bots)
        if (!closed(bot.network)) bot,
    ];
    found = {
      for (final MapEntry(:key, :value) in found.entries)
        if (!closed(ChatNetwork.fromBridgeProtocol(key))) key: value,
    };
    // A server that publishes its bridges but not one whose bot answers has
    // most likely just added it, after the copy here was cached. Without the
    // fresh copy that bridge would go through its bot's chat, which cannot
    // do a sign-in in the browser. Nothing found at all is asked for afresh
    // too, before saying that there is nothing.
    final published = {
      for (final key in found.keys) ?_endpointBridge(key)?.key,
    };
    if (!fresh &&
        (found.isEmpty
            ? bots.isEmpty && _networks.isEmpty
            : bots.any((bot) => !published.contains(bot.key)))) {
      final fresh = await lookAfresh();
      if (!mounted || turn != _looks) return;
      if (fresh.isNotEmpty) {
        found = {
          for (final MapEntry(:key, :value) in fresh.entries)
            if (!closed(ChatNetwork.fromBridgeProtocol(key))) key: value,
        };
        ref.invalidate(bridgeEndpointsProvider);
      }
    }
    if (fresh && found.isNotEmpty) ref.invalidate(bridgeEndpointsProvider);
    setState(() {
      if (found.isNotEmpty || !fresh) _endpoints = _byKey(found);
      if (bots.isNotEmpty || !fresh) _probed = bots;
      _searching = false;
      _searchFailed = failed;
      _detect();
    });
    await Future.wait(
      _networks.where((network) => !asked.contains(network.key)).map(_check),
    );
  }

  Map<String, ({DetectedBridge found, Uri url})> _byKey(
    Map<String, Uri> published,
  ) => {
    for (final MapEntry(:key, :value) in published.entries)
      if (_endpointBridge(key) case final bridge?)
        bridge.key: (found: bridge, url: value),
  };

  /// The bridge a well-known key names: a network Sennit knows, or one
  /// under its own name.
  static DetectedBridge? _endpointBridge(String key) {
    final network = ChatNetwork.fromBridgeProtocol(key);
    if (network != ChatNetwork.unknown) return DetectedBridge(network: network);
    final bridge = BridgeIdentity.fromProtocol(key);
    if (bridge == null) return null;
    return DetectedBridge(network: network, bridge: bridge);
  }

  /// The invite-only bridges this account may add; none when that cannot be
  /// told.
  Future<Set<ChatNetwork>> _invitedNetworks() async {
    try {
      return await ref.read(invitedNetworksProvider.future);
    } on Object {
      return const {};
    }
  }

  Future<List<DetectedBridge>> _probeBots() => ref.read(bridgeBotProbeProvider)(
    ref.read(detectedBridgesProvider).map((bridge) => bridge.network).toSet(),
  );

  /// The way in for [found]: its published API when there is one, its bot's
  /// chat otherwise. Null when there is neither.
  BridgeLoginBackend? _backendFor(DetectedBridge found) {
    try {
      return ref.read(bridgeBackendFactoryProvider)(
        found.network,
        botUserId: found.botUserId,
        provisioningUrl: _endpoints[found.key]?.url,
      );
    } on Object {
      return null;
    }
  }

  /// What [found]'s row goes by: this visit's answer, or until there is one
  /// what was last known.
  _NetworkStatus? _statusOf(DetectedBridge found) {
    if (_status[found.key] case final status?) return status;
    final known = ref.read(lastKnownStatesProvider)?.of(found.key);
    if (known == null) return null;
    return (whoami: known, confirmed: false, failed: false, checking: false);
  }

  /// Asks one network whether it is connected, and as whom.
  Future<void> _check(DetectedBridge found) async {
    final backend = _backendFor(found);
    if (backend == null && kDemoMode) return;
    final turn = _checks[found.key] = (_checks[found.key] ?? 0) + 1;
    final previous = _statusOf(found);
    final failure = (
      whoami: previous?.whoami,
      confirmed: false,
      failed: true,
      checking: false,
    );
    if (backend == null) {
      // Nothing to ask with: only said once there was a way in to use.
      if (found.botUserId != null || _endpoints.containsKey(found.key)) {
        setState(() => _status[found.key] = failure);
      }
      return;
    }
    setState(() {
      _status[found.key] = (
        whoami: previous?.whoami,
        confirmed: previous?.confirmed ?? false,
        failed: false,
        checking: true,
      );
    });
    final patience = _wait(() {
      if (_checks[found.key] != turn) return;
      setState(() => _status[found.key] = failure);
      announce(context, '${found.label}: ${context.l10n.bridgesStatusOffline}');
    });
    _NetworkStatus result;
    try {
      final whoami = await backend.whoami();
      // With the server's list unread, a bot nobody has a chat with says
      // nothing about a sign-in made through the API.
      result =
          _searchFailed &&
              whoami.logins.isEmpty &&
              !_endpoints.containsKey(found.key)
          ? failure
          : (whoami: whoami, confirmed: true, failed: false, checking: false);
    } on Object {
      result = failure;
    } finally {
      patience.cancel();
      _waiting.remove(patience);
      backend.dispose();
    }
    if (!mounted || _checks[found.key] != turn) return;
    setState(() => _status[found.key] = result);
    // The chats on this network, and the inbox's menu, read the same answer.
    if (result.confirmed) {
      if (found.bridge == null) {
        ref
            .read(signedOutNetworksProvider.notifier)
            .record(found.network, result.whoami!);
      } else {
        ref.read(lastKnownStatesProvider)?.save(found.key, result.whoami!);
      }
    }
    if (found.bridge == null) {
      ref
          .read(failingBridgesProvider.notifier)
          .mark(found.network, failing: result.failed);
    }
    // A check finishing is a spinner giving way to a sentence, in a row that
    // may be well off screen — and this screen exists to answer "is it
    // working?", so the answer is said out loud.
    announce(
      context,
      '${found.label}: ${_statusLine(context.l10n, found, result)}',
    );
  }

  /// Asks under [row] what stopped the person, if it is time to.
  void _askWhatStopped(String row, ChatNetwork network, BridgeWhoami? whoami) {
    if (!takeConnectQuestion(
      context,
      ref,
      network,
      connected: whoami?.logins.isNotEmpty ?? false,
    )) {
      return;
    }
    setState(() => _question = row);
  }

  Widget _questionFor(ChatNetwork network, VoidCallback onRetry) =>
      ConnectQuestion(
        network: network,
        onRetry: onRetry,
        onPrivacy: () => unawaited(showBridgePrivacy(context, ref)),
        onClose: () => setState(() => _question = null),
      );

  /// Signs in to [found], or back in to [relogin].
  Future<void> _connect(DetectedBridge found, {BridgeLogin? relogin}) async {
    final backend = _backendFor(found);
    if (backend == null) return;
    setState(() => _question = null);
    ConnectOutcome? outcome;
    final botUserId = found.botUserId ?? _status[found.key]?.whoami?.botUserId;
    void openChat(NavigatorState flow) {
      flow.pop(false);
      unawaited(_openBotChat(botUserId!));
    }

    if (relogin == null) {
      outcome = await connectMessenger(
        context,
        ref,
        backend: backend,
        network: found.network,
        bridgeLabel: found.bridge?.name,
        onUseAdminRoom: botUserId == null ? null : openChat,
      );
    } else {
      await Navigator.of(context).push(
        MaterialPageRoute<bool>(
          builder: (flowContext) => BridgeLoginFlowScreen(
            client: backend,
            network: found.network,
            bridgeLabel: found.bridge?.name,
            reloginId: relogin.id,
            reloginPhone: phoneNumberOf(relogin),
            onUseAdminRoom: botUserId == null
                ? null
                : () => openChat(Navigator.of(flowContext)),
          ),
        ),
      );
    }
    backend.dispose();
    if (mounted) await _check(found);
    // After the check: it may have worked after all.
    if (mounted && outcome == ConnectOutcome.left) {
      _askWhatStopped(found.key, found.network, _status[found.key]?.whoami);
    }
  }

  Future<void> _disconnect(DetectedBridge found, BridgeLogin login) async {
    if (!await _confirmDisconnect(found.label, login.label)) return;
    final backend = _backendFor(found);
    if (backend == null) return;
    try {
      await backend.logout(login.id);
    } on BridgeException {
      if (mounted) {
        showWeftMessage(
          context,
          context.l10n.bridgesDisconnectFailed(found.label),
        );
      }
    } finally {
      backend.dispose();
    }
    if (mounted) await _check(found);
  }

  Future<bool> _confirmDisconnect(String network, String account) async {
    final answer = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.l10n.bridgesDisconnectTitle(network, account)),
        content: Text(context.l10n.bridgesDisconnectBody(network)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(context.l10n.commonCancel),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: context.colors.error,
              foregroundColor: context.colors.onError,
            ),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(context.l10n.bridgesDisconnect),
          ),
        ],
      ),
    );
    return answer ?? false;
  }

  BridgeProvisioningClient _clientFor(_StoredBridge bridge) {
    final client = ref.read(matrixSessionProvider).client;
    return BridgeProvisioningClient(
      baseUrl: Uri.parse(bridge.url),
      accessToken: client.accessToken ?? '',
      userId: client.userID,
    );
  }

  // All at once: one that does not answer holds up no other.
  Future<void> _probeAll() => Future.wait(_bridges.map(_probe));

  Future<void> _refresh() async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
    try {
      await Future.wait([_probeAll(), _discover(fresh: true)]);
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  Future<void> _probe(_StoredBridge bridge) async {
    final name = ChatNetwork.fromId(bridge.networkId).label;
    BridgeLoginBackend? client;
    try {
      client = ref.read(bridgeBackendFactoryProvider)(
        ChatNetwork.fromId(bridge.networkId),
        provisioningUrl: Uri.parse(bridge.url),
      );
    } on Object {
      client = null;
    }
    if (client == null) return;
    setState(() => _errors.remove(bridge.id));
    final patience = _wait(() {
      setState(() {
        _answered.remove(bridge.id);
        _errors[bridge.id] = context.l10n.bridgesStatusOffline;
      });
    });
    try {
      final whoami = await client.whoami();
      if (!mounted) return;
      setState(() {
        _health[bridge.id] = whoami;
        _answered.add(bridge.id);
        _errors.remove(bridge.id);
      });
      ref.read(lastKnownStatesProvider)?.save(bridge.id, whoami);
      announce(
        context,
        '${whoami.networkName ?? name}: ${_reachedLabel(whoami)}',
      );
    } on Object catch (e) {
      if (!mounted) return;
      // The bridge's own sentence when it sent one — it is specific and
      // already in whatever language the bridge speaks — and Sennit's
      // translated one for a status code the bridge said nothing about.
      final reason = e is BridgeException
          ? context.l10n.bridgeFailure(e) ?? e.message
          : context.l10n.bridgesStatusOffline;
      setState(() {
        _answered.remove(bridge.id);
        _errors[bridge.id] = reason;
      });
      announce(context, context.l10n.bridgesUnreachable(name, reason));
    } finally {
      patience.cancel();
      _waiting.remove(patience);
      client.dispose();
    }
  }

  Future<void> _addBridge() async {
    final url = TextEditingController();
    final added = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.l10n.bridgesAddTitle),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ShortText(
              context.l10n.bridgesAddBody,
              more: context.l10n.bridgesAddMore,
              below: WeftSpace.md,
            ),
            WeftLabelledField(
              label: context.l10n.bridgesProvisioningUrlField,
              child: TextField(
                controller: url,
                inputFormatters: const [TabMovesFocusFormatter()],
                autofocus: true,
                autocorrect: false,
                keyboardType: TextInputType.url,
                decoration: InputDecoration(
                  hintText: context.l10n.bridgesProvisioningUrlField,
                ),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(context.l10n.commonCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(url.text.trim()),
            child: Text(context.l10n.commonAdd),
          ),
        ],
      ),
    );
    // Disposed after the dialog's exit animation completes — tearing the
    // controller down while the closing TextField still listens to it is a
    // teardown-order crash.
    Future<void>.delayed(const Duration(seconds: 1), url.dispose);

    if (added == null || added.isEmpty) return;
    final parsed = Uri.tryParse(added);
    if (parsed == null || parsed.host.isEmpty) {
      if (mounted) showWeftMessage(context, context.l10n.bridgesNotAUrl);
      return;
    }

    final bridge = (
      id: 'bridge_${DateTime.now().millisecondsSinceEpoch}',
      url: added,
      networkId: 'unknown',
    );
    setState(() => _bridges = [..._bridges, bridge]);
    _saveBridges(ref.read(storesProvider).settings, _bridges);

    // The bridge itself reports which network it serves.
    await _probe(bridge);
    final whoami = _health[bridge.id];
    if (whoami?.networkId != null) {
      final updated = (
        id: bridge.id,
        url: bridge.url,
        networkId: ChatNetwork.fromBridgeProtocol(whoami!.networkId).id,
      );
      setState(() {
        _bridges = [
          for (final b in _bridges)
            if (b.id == bridge.id) updated else b,
        ];
      });
      _saveBridges(ref.read(storesProvider).settings, _bridges);
    }
  }

  void _removeBridge(_StoredBridge bridge) {
    setState(() {
      _bridges = _bridges.where((b) => b.id != bridge.id).toList();
      _health.remove(bridge.id);
    });
    _saveBridges(ref.read(storesProvider).settings, _bridges);
  }

  /// Opens (creating if needed) the DM with the bridge's bot.
  ///
  /// Kept for what the guided flow does not cover — a bridge's settings, its
  /// help, a sign-in that needs a browser — and kept out of the way under
  /// "Advanced", because reading a bot's replies is exactly what the guided
  /// flow exists to spare people.
  Future<void> _openBotChat(String botUserId) async {
    final client = ref.read(matrixSessionProvider).client;
    final repository = ref.read(chatRepositoryProvider);

    final String roomId;
    try {
      // The SDK's own lookup can answer with a contact's chat, where what is
      // typed goes to the contact; see [bridgeManagementRoomId].
      roomId =
          bridgeManagementRoomId(client, botUserId) ??
          await client.startDirectChat(botUserId, skipExistingChat: true);
    } on Exception catch (e) {
      if (mounted) {
        showWeftMessage(context, context.l10n.bridgesOpenChatFailed('$e'));
      }
      return;
    }

    // A just-created room reaches the inbox with the next sync; opening the
    // view before then would render "unknown chat". Give it a moment, then
    // open regardless — the view copes.
    for (var i = 0; i < 20 && repository.chatForRoom(roomId) == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }

    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        // Marked here too: this bot is known whatever it is called.
        builder: (_) => SecretOnScreen(
          child: ChatView(chatId: repository.chatForRoom(roomId)?.id ?? roomId),
        ),
      ),
    );
  }

  Future<void> _startLogin(_StoredBridge bridge, {BridgeLogin? relogin}) async {
    final client = _clientFor(bridge);
    final network = ChatNetwork.fromId(bridge.networkId);
    setState(() => _question = null);
    ConnectOutcome? outcome;
    final botUserId =
        _health[bridge.id]?.botUserId ??
        _detected
            .where((d) => d.network.id == bridge.networkId)
            .map((d) => d.botUserId)
            .firstWhere((id) => id != null, orElse: () => null);

    final known = _health[bridge.id]?.flows ?? const <BridgeLoginFlow>[];
    final flows = known.isEmpty ? null : known;
    void openChat(NavigatorState flow) {
      flow.pop(false);
      unawaited(_openBotChat(botUserId!));
    }

    if (relogin == null) {
      outcome = await connectMessenger(
        context,
        ref,
        backend: client,
        network: network,
        flows: flows,
        bridgeLabel: _health[bridge.id]?.networkName,
        onUseAdminRoom: botUserId == null ? null : openChat,
      );
    } else {
      await Navigator.of(context).push(
        MaterialPageRoute<bool>(
          builder: (flowContext) => BridgeLoginFlowScreen(
            client: client,
            network: network,
            flows: flows,
            bridgeLabel: _health[bridge.id]?.networkName,
            reloginId: relogin.id,
            reloginPhone: phoneNumberOf(relogin),
            onUseAdminRoom: botUserId == null
                ? null
                : () => openChat(Navigator.of(flowContext)),
          ),
        ),
      );
    }
    client.dispose();
    if (mounted) await _probe(bridge);
    if (mounted && outcome == ConnectOutcome.left) {
      _askWhatStopped(bridge.id, network, _health[bridge.id]);
    }
  }

  Future<void> _logoutStored(_StoredBridge bridge, BridgeLogin login) async {
    final name =
        _health[bridge.id]?.networkName ??
        ChatNetwork.fromId(bridge.networkId).label;
    if (!await _confirmDisconnect(name, login.label)) return;
    final client = _clientFor(bridge);
    try {
      await client.logout(login.id);
    } on BridgeException {
      if (mounted) {
        showWeftMessage(context, context.l10n.bridgesDisconnectFailed(name));
      }
    } finally {
      client.dispose();
    }
    if (mounted) await _probe(bridge);
  }

  @override
  Widget build(BuildContext context) {
    final networks = _networks;
    return Scaffold(
      appBar: WeftAppBar(
        title: Text(context.l10n.commonBridges),
        actions: [
          IconButton(
            tooltip: context.l10n.commonRefresh,
            icon: _refreshing
                ? const SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.refresh_rounded),
            onPressed: _refreshing ? null : _refresh,
          ),
          WeftMenuButton<VoidCallback>(
            tooltip: context.l10n.bridgesAdvanced,
            onSelected: (run) => run(),
            groups: (_) => [
              [
                WeftMenuEntry(
                  value: _addBridge,
                  icon: Icons.add_link_rounded,
                  label: context.l10n.bridgesAddManually,
                ),
              ],
            ],
          ),
        ],
      ),
      body: networks.isEmpty && _bridges.isEmpty
          ? Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Padding(
                  padding: const EdgeInsets.all(WeftSpace.xl),
                  child: _searching || _refreshing
                      ? const MessengersSearching()
                      : Text(
                          _searchFailed
                              ? context.l10n.bridgesSearchFailed
                              : context.l10n.bridgesNoneOffered,
                          textAlign: TextAlign.center,
                          style: context.text.bodyMedium?.copyWith(
                            color: context.colors.onSurfaceVariant,
                          ),
                        ),
                ),
              ),
            )
          : WeftReadingPane(
              child: ListView(
                padding:
                    const EdgeInsets.all(WeftSpace.lg) +
                    EdgeInsets.only(
                      bottom: MediaQuery.paddingOf(context).bottom,
                    ),
                children: _content(networks),
              ),
            ),
    );
  }

  /// Whether [found] belongs to the ones in use, over those on offer: an
  /// account is on it, or was, and its chats are here.
  bool _inUse(DetectedBridge found) {
    final whoami = _statusOf(found)?.whoami;
    return whoami == null ? found.roomCount > 0 : whoami.logins.isNotEmpty;
  }

  List<Widget> _content(List<DetectedBridge> networks) {
    final l10n = context.l10n;
    final used = networks.where(_inUse).toList();
    // Best known first; a bridge Sennit has no network for comes last.
    int rank(DetectedBridge found) => found.network == ChatNetwork.unknown
        ? ChatNetwork.values.length
        : found.network.index;
    final offered = networks.where((found) => !_inUse(found)).toList()
      ..sort((a, b) => rank(a).compareTo(rank(b)));
    const shown = ConnectMessengers.shown;
    final listed = _showAll ? offered : offered.take(shown).toList();
    final community = _onCommunityServer(ref);

    Widget row(DetectedBridge found) => _NetworkRow(
      key: ValueKey(found.key),
      found: found,
      bridge: _bridgeOf(found),
      imageHeaders: ref.watch(mediaHeadersProvider),
      status: _statusOf(found),
      canConnect: found.botUserId != null || _endpoints.containsKey(found.key),
      searching: _searching && !_slow,
      searchFailed: _searchFailed || (_searching && _slow),
      onConnect: () => _connect(found),
      onReconnect: (login) => _connect(found, relogin: login),
      onDisconnect: (login) => _disconnect(found, login),
      // A look that failed is what has to be tried again.
      onRetry: () => _searchFailed || _searching ? _refresh() : _check(found),
      onOpenChat: found.botUserId == null
          ? null
          : () => _openBotChat(found.botUserId!),
      onAddUrl: _addBridge,
    );

    return [
      if (used.isNotEmpty) ...[
        _NetworkGroup(
          children: [
            for (final found in used) ...[
              row(found),
              if (_question == found.key)
                _questionFor(found.network, () => _connect(found)),
            ],
          ],
        ),
        const SizedBox(height: WeftSpace.lg),
      ],
      if (offered.isNotEmpty) ...[
        Padding(
          padding: const EdgeInsetsDirectional.only(
            start: WeftSpace.xs,
            bottom: WeftSpace.md,
          ),
          child: used.isEmpty
              ? Text(
                  l10n.bridgesPick,
                  style: context.text.bodyLarge?.copyWith(
                    color: context.colors.onSurfaceVariant,
                  ),
                )
              : Semantics(
                  header: true,
                  child: Text(
                    l10n.bridgesPickNext,
                    style: context.text.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
        ),
        _NetworkGroup(
          children: [
            for (final found in listed) ...[
              row(found),
              if (_question == found.key)
                _questionFor(found.network, () => _connect(found)),
            ],
            if (listed.length < offered.length)
              TextButton(
                onPressed: () => setState(() => _showAll = true),
                child: Text(l10n.firstMessengersAll),
              ),
          ],
        ),
        const SizedBox(height: WeftSpace.md),
      ],
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: WeftSpace.xs),
        child: FirstStartNote(
          icon: Icons.lock_outline_rounded,
          text: community
              ? l10n.bridgesServerReadsCommunity
              : l10n.bridgesServerReadsOwn,
          link: l10n.bridgePrivacyLearnMore,
          onLink: () => showBridgePrivacy(context, ref),
        ),
      ),
      if (_bridges.isNotEmpty) const Divider(height: WeftSpace.xl),
      for (final bridge in _bridges) ...[
        _BridgeCard(
          bridge: bridge,
          whoami: _health[bridge.id],
          confirmed: _answered.contains(bridge.id),
          error: _errors[bridge.id],
          onRetry: () => _probe(bridge),
          onLogin: () => _startLogin(bridge),
          onReconnect: (login) => _startLogin(bridge, relogin: login),
          onRemove: () => _removeBridge(bridge),
          onLogout: (login) => _logoutStored(bridge, login),
        ),
        if (_question == bridge.id)
          _questionFor(
            ChatNetwork.fromId(bridge.networkId),
            () => _startLogin(bridge),
          ),
      ],
    ];
  }
}

/// The account lives on the community server, whose bridges we run.
bool _onCommunityServer(WidgetRef ref) {
  // A widget test and the demo pump this screen without a session.
  try {
    final session = ref.read(matrixSessionProvider);
    return session.isInitialized &&
        isCommunityServerUser(session.client.userID);
  } on Object {
    return false;
  }
}

/// Who can read the chats a connected messenger brings.
Future<void> showBridgePrivacy(BuildContext context, WidgetRef ref) =>
    showServerPrivacySheet(context, community: _onCommunityServer(ref));

/// The sentence under a network's name.
String _statusLine(AppL10n l10n, DetectedBridge found, _NetworkStatus? status) {
  if (status?.failed ?? false) return l10n.bridgesStatusOffline;
  final whoami = status?.whoami;
  if (whoami == null) return l10n.bridgesStatusChecking;
  if (whoami.logins.isEmpty) return l10n.bridgesStatusNotConnected;
  return [
    for (final login in whoami.logins) _loginLine(l10n, found.label, login),
  ].join('\n');
}

String _loginLine(AppL10n l10n, String network, BridgeLogin login) =>
    switch (login.state) {
      _ when login.phoneAway => l10n.bridgesStatusPhoneAway(
        login.label,
        network,
      ),
      BridgeLoginState.connected => l10n.bridgesStatusConnectedAs(login.label),
      BridgeLoginState.connecting => l10n.bridgesStatusConnecting(login.label),
      BridgeLoginState.transientDisconnect => l10n.bridgesStatusInterrupted(
        login.label,
      ),
      BridgeLoginState.badCredentials ||
      BridgeLoginState.unknown => l10n.bridgesStatusNeedsLogin(login.label),
    };

/// The bridges this homeserver appears to run.
///
/// A provider rather than a call inside the screen, and that is the whole
/// point of it: reading the session directly meant this list was empty in
/// every build that has no session — a demo run, a widget test, a golden — so
/// the only state anyone could ever *look* at was the empty one. The section
/// went unexamined for exactly as long as it stayed unfillable, and a person
/// running five bridges saw a layout nobody had seen.
///
/// Looked up anew each time it is asked for: the rooms arrive with the syncs.
final detectedBridgesProvider = Provider.autoDispose<List<DetectedBridge>>((
  ref,
) {
  if (kDemoMode) return _demoDetected;
  try {
    final session = ref.read(matrixSessionProvider);
    if (!session.isInitialized) return const [];
    return detectBridges(session.client);
  } on Object {
    // No session, or a half-loaded room mid-sync. The screen's heartbeat asks
    // again.
    return const [];
  }
});

/// What a homeserver with bridges on it looks like, for the demo build.
///
/// Several, because that is the case worth drawing: one is a row and a handful
/// is a list with rhythm to get wrong. The three states a row can be in are all
/// present — busy, found-but-unused, and no bot to sign in through.
const List<DetectedBridge> _demoDetected = [
  DetectedBridge(
    network: ChatNetwork.whatsapp,
    botUserId: '@whatsappbot:example.org',
    roomCount: 64,
  ),
  DetectedBridge(
    network: ChatNetwork.signal,
    botUserId: '@signalbot:example.org',
    roomCount: 31,
  ),
  DetectedBridge(
    network: ChatNetwork.telegram,
    botUserId: '@telegrambot:example.org',
    roomCount: 39,
  ),
  DetectedBridge(
    network: ChatNetwork.instagram,
    botUserId: '@instagrambot:example.org',
    roomCount: 12,
  ),
  // Not signed into yet: found by its bot alone, with no portal rooms behind
  // it. This is what every bridge looks like before its first login, and the
  // shape that used to be missing from the screen entirely.
  DetectedBridge(
    network: ChatNetwork.discord,
    botUserId: '@discordbot:example.org',
  ),
  // No bot id: the case that offers a provisioning URL instead of a sign-in.
  DetectedBridge(network: ChatNetwork.slack, roomCount: 7),
];

/// Says that Sennit is still asking the server which messengers it offers.
class MessengersSearching extends StatelessWidget {
  const MessengersSearching({super.key});

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      const SizedBox.square(
        dimension: 24,
        child: CircularProgressIndicator(strokeWidth: 2),
      ),
      const SizedBox(height: WeftSpace.md),
      Text(
        context.l10n.bridgesSearching,
        textAlign: TextAlign.center,
        style: context.text.bodyMedium?.copyWith(
          color: context.colors.onSurfaceVariant,
        ),
      ),
    ],
  );
}

/// Asks the server which bridge bots exist, skipping the networks already
/// known. A provider so tests can hand the screen bots of their own. Throws
/// [BridgeSearchFailed] when the server could not be asked.
final bridgeBotProbeProvider =
    Provider<Future<List<DetectedBridge>> Function(Set<ChatNetwork> skip)>((
      ref,
    ) {
      return (skip) async {
        if (kDemoMode) return const [];
        try {
          final session = ref.read(matrixSessionProvider);
          if (!session.isInitialized) return const [];
          final client = session.client;
          final homeserver = client.homeserver;
          final ownUserId = client.userID;
          if (homeserver == null || ownUserId == null) return const [];
          return await probeBridgeBots(
            homeserver: homeserver,
            ownUserId: ownUserId,
            httpClient: client.httpClient,
            accessToken: client.accessToken,
            skip: skip,
          );
        } on BridgeSearchFailed {
          rethrow;
        } on Object {
          return const [];
        }
      };
    });

/// Builds the way in to one network's bridge.
typedef BridgeBackendFactory =
    BridgeLoginBackend? Function(
      ChatNetwork network, {
      String? botUserId,
      Uri? provisioningUrl,
    });

/// The bridge's own API when its address is known, its bot's chat when only
/// the bot is. A provider so tests can hand the screen a scripted bridge.
final bridgeBackendFactoryProvider = Provider<BridgeBackendFactory>((ref) {
  return (network, {botUserId, provisioningUrl}) {
    if (kDemoMode) return null;
    final session = ref.read(matrixSessionProvider);
    if (!session.isInitialized) return null;
    final client = session.client;
    if (provisioningUrl != null) {
      return BridgeProvisioningClient(
        baseUrl: provisioningUrl,
        accessToken: client.accessToken ?? '',
        userId: client.userID,
      );
    }
    if (botUserId != null) {
      return BridgeCommandClient(
        channel: MatrixBotChannel(client: client, botUserId: botUserId),
        commandPrefix: _commandPrefixes[network],
      );
    }
    return null;
  };
});

/// The command prefixes Sennit types for bridges whose chat may not be their
/// management room.
///
/// Discord only: its legacy bridge ignores bare commands in any chat but the
/// one in its database, and its prefix is the one every install keeps. A
/// prefix guessed wrong would be ignored the same way, so the bridgev2 bots,
/// which register any new chat with them, stay bare.
const _commandPrefixes = {ChatNetwork.discord: '!discord'};

/// The networks as one list on a card.
class _NetworkGroup extends StatelessWidget {
  const _NetworkGroup({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(vertical: WeftSpace.sm),
    clipBehavior: Clip.antiAlias,
    decoration: BoxDecoration(
      color: context.colors.surfaceContainerLow,
      borderRadius: WeftRadius.allLg,
    ),
    child: Column(children: children),
  );
}

/// One messenger: whether it is connected, and the one obvious next step.
///
/// The button is whatever the state calls for — Connect when nothing is,
/// Reconnect when an account was signed out, nothing when all is well — and
/// the rarer things (a second account, disconnecting, the bridge's own chat)
/// wait in the row's menu.
class _NetworkRow extends StatelessWidget {
  const _NetworkRow({
    super.key,
    required this.found,
    required this.status,
    required this.canConnect,
    required this.searching,
    required this.searchFailed,
    required this.onConnect,
    required this.onReconnect,
    required this.onDisconnect,
    required this.onRetry,
    required this.onAddUrl,
    this.onOpenChat,
    this.bridge,
    this.imageHeaders,
  });

  final DetectedBridge found;
  final _NetworkStatus? status;

  /// [found]'s bridge with its picture, when Sennit has no network for it.
  final BridgeIdentity? bridge;
  final Map<String, String>? imageHeaders;

  /// Whether there is any way in at all: a bot to talk to or an API.
  final bool canConnect;

  /// Whether the server is still being asked what it offers, or could not be.
  final bool searching;
  final bool searchFailed;
  final VoidCallback onConnect;
  final ValueChanged<BridgeLogin> onReconnect;
  final ValueChanged<BridgeLogin> onDisconnect;
  final VoidCallback onRetry;
  final VoidCallback onAddUrl;
  final VoidCallback? onOpenChat;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final name = found.label;
    final logins = status?.whoami?.logins ?? const <BridgeLogin>[];
    final broken = logins.where((l) => l.state.needsAttention).firstOrNull;
    final checking = status?.checking ?? false;
    // The demo has no bridge to ask, and draws what its rooms say.
    final confirmed = kDemoMode || (status?.confirmed ?? false);
    // No way in, and nothing left that could turn one up.
    final noWayIn = !canConnect && !searching && !searchFailed;
    final failed =
        (status?.failed ?? false) ||
        (!canConnect && searchFailed) ||
        (searchFailed && !checking && status?.confirmed != true);

    // Beside each other a name and a button no longer fit in large text.
    final large = MediaQuery.textScalerOf(context).scale(10) > 14;

    // What it takes to connect says more than that it is not connected.
    final idle = !failed && confirmed && logins.isEmpty;
    final String line;
    if (failed) {
      line = l10n.bridgesStatusOffline;
    } else if (status == null && (noWayIn || kDemoMode)) {
      line = found.roomCount > 0
          ? l10n.bridgesStatusChats(found.roomCount)
          : l10n.bridgesStatusNotConnected;
    } else {
      line =
          (idle && (status?.whoami != null || found.roomCount == 0)
              ? connectNeeds(
                  l10n,
                  found.network,
                  onPhone: runsOnPhone,
                  browser: browserSignInAvailable,
                )
              : null) ??
          _statusLine(l10n, found, status);
    }

    final openApp = logins.any((l) => l.phoneAway)
        ? networkAppOpener(context, found.network)
        : null;

    final Widget? primary;
    if (failed) {
      primary = OutlinedButton(
        onPressed: onRetry,
        child: Text(l10n.settingsTryAgain),
      );
    } else if (noWayIn) {
      primary = OutlinedButton(
        onPressed: onAddUrl,
        child: Text(l10n.bridgesAddManually),
      );
    } else if (!confirmed || !canConnect) {
      primary = null;
    } else if (broken != null) {
      primary = FilledButton(
        onPressed: () => onReconnect(broken),
        child: Text(l10n.bridgesReconnect),
      );
    } else if (logins.isEmpty) {
      // Named after its messenger: read out of the list, a dozen buttons
      // that all say "Connect" are one.
      primary = Semantics(
        label: l10n.firstMessengersConnectTo(name),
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
      );
    } else {
      primary = null;
    }

    final menu = <WeftMenuGroup<VoidCallback>>[
      [
        if (canConnect && confirmed && logins.isNotEmpty)
          WeftMenuEntry(
            value: onConnect,
            icon: Icons.person_add_alt_rounded,
            label: l10n.bridgesAddAnotherAccount,
          ),
        if (onOpenChat case final open?)
          WeftMenuEntry(
            value: open,
            icon: Icons.chat_bubble_outline_rounded,
            label: l10n.bridgesAdvancedOpenChat(name),
          ),
        for (final login in confirmed ? logins : const <BridgeLogin>[])
          WeftMenuEntry(
            value: () => onDisconnect(login),
            icon: Icons.link_off_rounded,
            label: logins.length == 1
                ? l10n.bridgesDisconnect
                : l10n.bridgesDisconnectAccount(login.label),
            destructive: true,
          ),
      ],
    ];

    final dotColor = failed || broken != null
        ? context.colors.error
        : logins.isEmpty
        ? null
        // Green only when everything is: a hiccup the bridge is retrying on
        // its own is neither fine nor the person's to fix.
        : logins.every(
            (l) => l.state == BridgeLoginState.connected && !l.phoneAway,
          )
        ? context.palette.online
        : context.colors.onSurfaceVariant;

    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: WeftSpace.md,
        vertical: WeftSpace.sm,
      ),
      child: Row(
        children: [
          NetworkGlyph(
            network: found.network,
            bridge: bridge,
            imageHeaders: imageHeaders,
            size: 36,
            semanticsLabel: '',
          ),
          const SizedBox(width: WeftSpace.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                MergeSemantics(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (found.network.isExperimental)
                        Wrap(
                          spacing: WeftSpace.xs,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(name, style: context.text.bodyLarge),
                            const ExperimentalTag(),
                          ],
                        )
                      else
                        Text(name, style: context.text.bodyLarge),
                      const SizedBox(height: 2),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (dotColor != null) ...[
                            // The colour half of what the sentence already says.
                            ExcludeSemantics(
                              child: Container(
                                width: 7,
                                height: 7,
                                margin: const EdgeInsets.only(top: 5),
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: dotColor,
                                ),
                              ),
                            ),
                            const SizedBox(width: WeftSpace.xs),
                          ],
                          Flexible(
                            child: Text(
                              line,
                              style: context.text.bodySmall?.copyWith(
                                color: failed || broken != null
                                    ? context.colors.error
                                    : context.colors.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                // Under the sentence, not beside it: both are long.
                if (openApp != null && broken == null && !failed)
                  Padding(
                    padding: const EdgeInsets.only(top: WeftSpace.xs),
                    child: FilledButton.tonal(
                      onPressed: openApp,
                      child: Text(l10n.phoneAwayAction(name)),
                    ),
                  ),
                if (large && primary != null)
                  Padding(
                    padding: const EdgeInsets.only(top: WeftSpace.xs),
                    child: primary,
                  ),
                // SimpleX has no user names: the address is how anyone
                // reaches the bridged profile, so it stays one tap away.
                for (final login in logins)
                  if (found.network == ChatNetwork.simplex &&
                      login.remoteUsername != null)
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: TextButton.icon(
                        style: TextButton.styleFrom(
                          padding: EdgeInsets.zero,
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed: () => unawaited(
                          showSimplexAddressSheet(
                            context,
                            login.remoteUsername!,
                          ),
                        ),
                        icon: const Icon(Icons.qr_code_2_rounded, size: 18),
                        label: Text(
                          logins.length == 1
                              ? l10n.simplexAddressButton
                              : l10n.simplexAddressButtonFor(login.label),
                        ),
                      ),
                    ),
              ],
            ),
          ),
          const SizedBox(width: WeftSpace.sm),
          if (checking)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: WeftSpace.sm),
              child: SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          if (!large) ?primary,
          if (menu.single.isNotEmpty)
            WeftMenuButton<VoidCallback>(
              tooltip: l10n.bridgesMoreActions(name),
              icon: const Icon(Icons.more_vert_rounded, size: 20),
              onSelected: (run) => run(),
              groups: (_) => menu,
            ),
        ],
      ),
    );
  }
}

/// What a completed health probe found, in one clause.
///
/// The card draws this as a progress bar giving way to a row of dots and
/// sentences. Neither of those is an answer to "did it work?", which is the
/// only question this screen is ever open for.
String _reachedLabel(BridgeWhoami whoami) {
  if (whoami.logins.isEmpty) return 'reachable, but not signed in yet';
  final active = whoami.logins.where((l) => l.isActive).length;
  final total = whoami.logins.length;
  if (active == total) {
    return total == 1
        ? 'connected as ${whoami.logins.single.label}'
        : 'connected, $total accounts';
  }
  return '$active of $total accounts connected';
}

class _BridgeCard extends StatelessWidget {
  const _BridgeCard({
    required this.bridge,
    required this.whoami,
    required this.confirmed,
    required this.error,
    required this.onRetry,
    required this.onLogin,
    required this.onReconnect,
    required this.onRemove,
    required this.onLogout,
  });

  final _StoredBridge bridge;
  final BridgeWhoami? whoami;

  /// Whether [whoami] was answered here, rather than last known.
  final bool confirmed;
  final String? error;
  final VoidCallback onRetry;
  final VoidCallback onLogin;
  final ValueChanged<BridgeLogin> onReconnect;
  final VoidCallback onRemove;
  final ValueChanged<BridgeLogin> onLogout;

  @override
  Widget build(BuildContext context) {
    final network = ChatNetwork.fromId(bridge.networkId);
    final palette = context.palette;

    return Card(
      margin: const EdgeInsets.only(bottom: WeftSpace.md),
      child: Padding(
        padding: const EdgeInsets.all(WeftSpace.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                NetworkGlyph(network: network, size: 32, semanticsLabel: ''),
                const SizedBox(width: WeftSpace.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        // Names the network in words, which is why the glyph
                        // beside it is silent.
                        whoami?.networkName ?? network.label,
                        style: context.text.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        Uri.parse(bridge.url).host,
                        style: context.text.labelSmall?.copyWith(
                          color: context.colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                WeftMenuButton<String>(
                  // Material's default is "Show menu", which on a screen with
                  // four bridge cards is four identical buttons for four
                  // different bridges — and the one action behind it deletes.
                  tooltip: context.l10n.bridgesActionsFor(
                    whoami?.networkName ?? network.label,
                  ),
                  onSelected: (choice) {
                    if (choice == 'remove') onRemove();
                  },
                  groups: (_) => [
                    [
                      WeftMenuEntry(
                        value: 'remove',
                        icon: Icons.delete_outline_rounded,
                        label: context.l10n.bridgesRemove,
                        destructive: true,
                      ),
                    ],
                  ],
                ),
              ],
            ),
            const SizedBox(height: WeftSpace.md),
            if (error != null)
              // One node, and the glyph is decoration: a red cloud says
              // "unreachable" to someone who can see it and nothing at all
              // otherwise, so the state is named in the sentence.
              MergeSemantics(
                child: Row(
                  children: [
                    ExcludeSemantics(
                      child: Icon(
                        Icons.cloud_off_rounded,
                        size: 16,
                        color: context.colors.error,
                      ),
                    ),
                    const SizedBox(width: WeftSpace.sm),
                    Expanded(
                      child: Semantics(
                        label: context.l10n.bridgesNotReachable(error!),
                        excludeSemantics: true,
                        child: Text(
                          error!,
                          style: context.text.bodySmall?.copyWith(
                            color: context.colors.error,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              )
            else if (whoami == null)
              Semantics(
                label: context.l10n.bridgesChecking(network.label),
                excludeSemantics: true,
                child: Text(
                  context.l10n.bridgesStatusChecking,
                  style: context.text.bodySmall,
                ),
              )
            else if (whoami!.logins.isEmpty)
              Text(
                context.l10n.bridgesNotSignedIn(
                  whoami!.networkName ?? network.label,
                ),
                style: context.text.bodySmall,
              )
            else
              for (final login in whoami!.logins)
                Padding(
                  padding: const EdgeInsets.only(bottom: WeftSpace.xs),
                  child: Row(
                    children: [
                      // The dot is the colour-only half of a state the sentence
                      // beside it already spells out; it says nothing a reader
                      // has not already been told.
                      ExcludeSemantics(
                        child: Container(
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: login.isActive
                                ? palette.online
                                : context.colors.error,
                          ),
                        ),
                      ),
                      const SizedBox(width: WeftSpace.sm),
                      Expanded(
                        child: Text(
                          context.l10n.bridgesLoginState(
                            login.label,
                            login.state.name,
                            login.errorMessage == null
                                ? ''
                                : ' (${login.errorMessage})',
                          ),
                          style: context.text.bodySmall,
                        ),
                      ),
                      // Three accounts on one bridge is three buttons reading
                      // "Sign out", and signing out of the wrong one costs a
                      // full re-pairing.
                      if (confirmed && login.state.needsAttention)
                        TextButton(
                          onPressed: () => onReconnect(login),
                          child: Text(context.l10n.bridgesReconnect),
                        ),
                      if (confirmed)
                        NamedButton(
                          label: context.l10n.bridgesSignOutOf(login.label),
                          onPressed: () => onLogout(login),
                          child: TextButton(
                            onPressed: () => onLogout(login),
                            child: Text(context.l10n.bridgesDisconnect),
                          ),
                        ),
                    ],
                  ),
                ),
            const SizedBox(height: WeftSpace.sm),
            if (error != null)
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: OutlinedButton(
                  onPressed: onRetry,
                  child: Text(context.l10n.settingsTryAgain),
                ),
              )
            else if (confirmed)
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: FilledButton.tonalIcon(
                  onPressed: onLogin,
                  // `login_rounded` is one of the two arrows in this app that
                  // Material does not mirror for itself — see [WeftMirroredIcon].
                  icon: const WeftMirroredIcon(Icons.login_rounded, size: 18),
                  label: Text(
                    (whoami?.logins.isEmpty ?? true)
                        ? context.l10n.loginSignIn
                        : context.l10n.bridgesAddAnotherAccount,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
