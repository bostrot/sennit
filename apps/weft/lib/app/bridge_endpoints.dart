/// Where each bridge answers for itself, as the homeserver publishes it.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_bridges/weft_bridges.dart';

import 'session_providers.dart';

/// Provisioning APIs the homeserver publishes in its well-known, keyed by the
/// network id it names them under.
///
/// Empty on a server that publishes none, which is every server today but the
/// ones set up for Sennit — and then every network goes through its bot's
/// chat instead, which works everywhere.
///
/// Only an answer with something in it is kept. An empty one is as likely a
/// request that failed, and kept it would say "no messengers" until a restart.
final bridgeEndpointsProvider = FutureProvider.autoDispose<Map<String, Uri>>((
  ref,
) async {
  final kept = ref.keepAlive();
  final found = await ref.read(bridgeWellKnownProvider)(
    const Duration(hours: 1),
  );
  if (found.isEmpty) kept.close();
  return found;
});

/// [bridgeEndpointsProvider] read past the cache, for when a bridge bot
/// answers that the cached copy does not list: the server has just added it.
final freshBridgeEndpointsProvider =
    FutureProvider.autoDispose<Map<String, Uri>>((ref) async {
      final kept = ref.keepAlive();
      try {
        return await ref.read(bridgeWellKnownProvider)(Duration.zero);
      } finally {
        kept.close();
      }
    });

/// Reads the server's well-known, no older than asked for. A provider so tests
/// can answer for the server; empty when it does not.
final bridgeWellKnownProvider =
    Provider<Future<Map<String, Uri>> Function(Duration maxAge)>(
      (ref) =>
          (maxAge) => _fetchBridgeEndpoints(ref, maxAge),
    );

Future<Map<String, Uri>> _fetchBridgeEndpoints(
  Ref ref,
  Duration cacheLifetime,
) async {
  if (kDemoMode) return const {};
  try {
    final session = ref.read(matrixSessionProvider);
    if (!session.isInitialized) return const {};
    final client = session.client;
    final homeserver = client.homeserver;
    if (homeserver == null) return const {};
    // An hour, not the SDK's three days: a server that starts publishing its
    // bridges should reach people who signed in last week the same day. A
    // failed refresh still falls back to the cached copy.
    final wellKnown = await client.getWellknown(cacheLifetime: cacheLifetime);
    return parseBridgeWellKnown(wellKnown.toJson(), homeserver: homeserver);
  } on Object {
    return const {};
  }
}
