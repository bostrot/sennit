import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_bridges/weft_bridges.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/first_start.dart';
import '../../app/first_steps.dart';
import '../../app/localisation.dart';
import '../../app/providers.dart';
import '../../app/stores.dart';
import '../../app/usage_stats_providers.dart';
import '../../services/notifications/call_apps.dart';
import 'bridge_login_flow.dart';
import 'connected_page.dart';

/// How [connectMessenger] ended.
enum ConnectOutcome {
  connected,

  /// The person went back without a connection.
  left,

  /// Closed for something else: the bot's chat, where connecting goes on, or
  /// a page that took the place of all others.
  elsewhere,
}

/// Connects a new account on [network] and says what comes next: the page
/// after it, the steps against double alerts, the way to the chats.
///
/// Answers how it ended, once every page of it is closed.
Future<ConnectOutcome> connectMessenger(
  BuildContext context,
  WidgetRef ref, {
  required BridgeLoginBackend backend,
  required ChatNetwork network,
  List<BridgeLoginFlow>? flows,
  String? bridgeLabel,
  void Function(NavigatorState flow)? onUseAdminRoom,
}) async {
  final navigator = Navigator.of(context);
  final settings = ref.read(storesProvider).settings;
  final firstStart = FirstStart(settings).open;
  // The bridges may not have been asked yet, but their chats are here.
  final wasFirst =
      ref.read(connectedNetworksProvider).isEmpty &&
      !(ref.read(chatsProvider).value ?? const <Chat>[]).any(
        (chat) => chat.networks.any((n) => n != ChatNetwork.matrix),
      );
  final stats = ref.read(usageStatsProvider);
  final networks = ref.read(connectedNetworksProvider.notifier);
  final now = ref.read(clockProvider);
  final revision = ref.read(settingsRevisionProvider.notifier);
  var toChats = false;
  var toAdminRoom = false;
  final connected = await navigator.push(
    MaterialPageRoute<bool>(
      builder: (flowContext) => BridgeLoginFlowScreen(
        client: backend,
        network: network,
        flows: flows,
        bridgeLabel: bridgeLabel,
        onUseAdminRoom: onUseAdminRoom == null
            ? null
            : () {
                toAdminRoom = true;
                onUseAdminRoom(Navigator.of(flowContext));
              },
        connectedPage: (_, close) => _AfterConnecting(
          network: network,
          firstStart: firstStart,
          onClose: () {
            toChats = !firstStart;
            close();
          },
        ),
      ),
    ),
  );
  if (connected == null || toAdminRoom) return ConnectOutcome.elsewhere;
  if (!connected) return ConnectOutcome.left;
  stats.bridgeConnected(network);
  // Said at once: whoever is left for the chats will not ask the bridge.
  networks.mark(network, connected: true);
  if (wasFirst) {
    AfterConnecting(settings).startSteps(now());
    revision.bump();
  }
  if (toChats && navigator.mounted) {
    navigator.popUntil((route) => route.isFirst);
  }
  return ConnectOutcome.connected;
}

/// The page after a first sign-in, with what only the app around it knows:
/// how many chats are here already, and whether the messenger's own app is on
/// this phone and would tell about every message a second time.
class _AfterConnecting extends ConsumerStatefulWidget {
  const _AfterConnecting({
    required this.network,
    required this.firstStart,
    required this.onClose,
  });

  final ChatNetwork network;

  /// The pages of the first start go on after this one, not the chats.
  final bool firstStart;
  final VoidCallback onClose;

  @override
  ConsumerState<_AfterConnecting> createState() => _AfterConnectingState();
}

class _AfterConnectingState extends ConsumerState<_AfterConnecting> {
  late final AfterConnecting _kept = AfterConnecting(
    ref.read(storesProvider).settings,
  );
  late final bool _leads = !_kept.quietOffered;
  InstalledCallApp? _app;
  bool _wentThrough = false;

  @override
  void initState() {
    super.initState();
    unawaited(_look());
  }

  Future<void> _look() async {
    if (!runsOnPhone || ref.read(afterConnectingPartsProvider) == null) return;
    final found = await ref.read(callAppSettingsProvider).installed({
      widget.network,
    });
    if (!mounted || found.isEmpty) return;
    setState(() => _app = found.first);
    _kept.noteQuietOffered();
  }

  Future<void> _quiet(InstalledCallApp app) async {
    final parts = ref.read(afterConnectingPartsProvider)!;
    await Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => parts.quietApp(app)));
    // Done or skipped, it has had its turn.
    if (mounted) setState(() => _wentThrough = true);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final network = widget.network;
    final here = ref.watch(
      chatsProvider.select(
        (chats) =>
            chats.value?.where((c) => c.networks.contains(network)).length ?? 0,
      ),
    );
    final app = _wentThrough ? null : _app;
    return ConnectedPage(
      network: network,
      body: network == ChatNetwork.simplex
          ? l10n.bridgeFlowSimplexConnectedBody
          : here == 0
          ? l10n.connectComing
          : l10n.connectComingSome(here),
      onClose: widget.onClose,
      closeLabel: !widget.firstStart
          ? l10n.connectGoToChats
          : app != null && _leads
          ? l10n.unlockLater
          : l10n.commonContinue,
      onQuiet: app == null ? null : () => unawaited(_quiet(app)),
      quietLeads: _leads,
    );
  }
}
