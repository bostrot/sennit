import 'package:flutter/widgets.dart' show BuildContext;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_store/weft_store.dart';

import '../services/billing/entitlements.dart';
import '../services/integrations/home_assistant.dart';
import 'billing_providers.dart';
import 'stores.dart';

/// Where the user's Home Assistant is and the token for it, or null when it
/// is not set up. Compared by value, so what is built on it stays while other
/// settings change.
final homeAssistantAccessProvider = Provider<({Uri url, String token})?>((ref) {
  ref.watch(settingsRevisionProvider);
  if (!proUnlocked(ref, ProFeature.integrations)) return null;
  final stores = storesOrNull(ref);
  if (stores == null) return null;

  final url = stores.settings.getString(WeftSettings.homeAssistantUrl);
  final token = stores.homeAssistantToken;
  final uri = url == null ? null : Uri.tryParse(url);
  if (uri == null || uri.host.isEmpty || token == null || token.isEmpty) {
    return null;
  }
  return (url: uri, token: token);
});

/// The Home Assistant client as settings describe it, or null when unset.
final homeAssistantProvider = Provider<HomeAssistantClient?>((ref) {
  final access = ref.watch(homeAssistantAccessProvider);
  if (access == null) return null;
  final client = HomeAssistantClient(baseUrl: access.url, token: access.token);
  ref.onDispose(client.dispose);
  return client;
});

/// Opens where Home Assistant is connected, for a feature outside the
/// settings.
///
/// A port, so the to-do list does not import the settings' pages: the app puts
/// the page behind it (`main.dart`).
final integrationsOpenerProvider = Provider<void Function(BuildContext)?>(
  (ref) => null,
);
