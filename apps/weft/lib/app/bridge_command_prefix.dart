import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_bridges/weft_bridges.dart';
import 'package:weft_domain/weft_domain.dart';

import '../data/matrix_chat_repository.dart';
import '../features/bridges/bridges_screen.dart' show bridgeEndpointsProvider;
import 'session_providers.dart';

/// Learns each bridge's command prefix from its provisioning API, once per
/// network for as long as the session lasts.
///
/// Null for a network whose bridge the server does not publish, one the user
/// has no login on, or one that does not answer. Nothing is guessed: the
/// prefix decides whether a command reaches the bridge or the contact.
final bridgeCommandPrefixProvider = Provider<BridgeCommandPrefixLookup>((ref) {
  final known = <ChatNetwork, String>{};
  return (network) async {
    final cached = known[network];
    if (cached != null) return cached;
    final endpoints = await ref.read(bridgeEndpointsProvider.future);
    Uri? url;
    for (final MapEntry(:key, :value) in endpoints.entries) {
      if (ChatNetwork.fromBridgeProtocol(key) == network) url = value;
    }
    if (url == null) return null;
    final client = ref.read(matrixSessionProvider).client;
    final provisioning = BridgeProvisioningClient(
      baseUrl: url,
      accessToken: client.accessToken ?? '',
      userId: client.userID,
    );
    try {
      final whoami = await provisioning.whoami();
      final prefix = whoami.commandPrefix?.trim();
      if (!whoami.hasActiveLogin || prefix == null) return null;
      // A prefix is one word starting with "!"; anything else is not one
      // Sennit should put at the front of a message.
      if (!RegExp(r'^![^\s]+$').hasMatch(prefix)) return null;
      return known[network] = prefix;
    } on Object {
      return null;
    } finally {
      provisioning.dispose();
    }
  };
});
