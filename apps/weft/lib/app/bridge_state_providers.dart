/// The account the bridges' answers belong to, and what they last said.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/bridges/last_known_states.dart';
import 'session_providers.dart';
import 'stores.dart';

/// The signed-in Matrix id, or null without a session. Invalidated by the app
/// when the session starts or ends.
final bridgeAccountProvider = Provider<String?>((ref) {
  if (kDemoMode) return null;
  try {
    final session = ref.read(matrixSessionProvider);
    return session.isInitialized ? session.client.userID : null;
  } on Object {
    return null;
  }
});

/// Null without an account or before the stores are open.
final lastKnownStatesProvider = Provider<LastKnownStates?>((ref) {
  final account = ref.watch(bridgeAccountProvider);
  final settings = storesOrNull(ref)?.settings;
  if (account == null || settings == null) return null;
  return LastKnownStates(settings, account);
});
