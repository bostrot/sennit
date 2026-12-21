import 'package:flutter_riverpod/misc.dart' show ProviderListenable;

import 'app_events.dart';

/// Reads a provider once, the way `Ref.read` and `WidgetRef.read` do.
typedef ProviderReader = T Function<T>(ProviderListenable<T> provider);

/// What the shell hands a feature when it asks for a contribution or calls a
/// lifecycle hook.
///
/// For now a way to read the providers the app binds, and the app's events.
/// Ports (reading chats, sending, entitlements) join it in later steps.
class FeatureContext {
  const FeatureContext({required ProviderReader read, required this.events})
    : _read = read;

  final ProviderReader _read;

  /// The app's event stream.
  final AppEvents events;

  /// Reads [provider] once, without listening.
  T read<T>(ProviderListenable<T> provider) => _read<T>(provider);
}
