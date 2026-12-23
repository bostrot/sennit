import 'package:weft_domain/weft_domain.dart';

import 'contributions.dart';
import 'feature_context.dart';

/// One feature of Sennit, as the shell sees it.
///
/// Every contribution defaults to none and every hook to doing nothing, so a
/// feature overrides only what it has. The shell calls these instead of
/// naming the feature: adding one is a line in the registry's list, removing
/// one is deleting that line.
abstract class SennitFeature {
  const SennitFeature();

  /// Stable id, also the prefix of the feature's settings entries and routes.
  String get id;

  /// Named screens other features may open.
  List<FeatureRoute> routes(FeatureContext c) => const [];

  /// Settings pages and the rows that lead to them.
  List<SettingsEntry> settingsEntries(FeatureContext c) => const [];

  /// Ways into the feature from the inbox.
  List<InboxAction> inboxActions(FeatureContext c) => const [];

  /// Places beside the chats, for a design that has room for them.
  List<HomePlace> homePlaces(FeatureContext c) => const [];

  /// A session became ready. Called again on every reconnection, so it must
  /// be idempotent.
  Future<void> onSignedIn(FeatureContext c) async {}

  /// The session went away: take back whatever the feature left outside the
  /// app.
  Future<void> onSignedOut(FeatureContext c) async {}

  /// The chat list, on every tick while a session is ready. Cheap on a tick
  /// that changes nothing for the feature; work it starts runs unawaited.
  void onChats(FeatureContext c, List<Chat> chats) {}
}
