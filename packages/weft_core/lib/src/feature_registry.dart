import 'dart:async';

import 'package:weft_domain/weft_domain.dart';

import 'app_events.dart';
import 'contributions.dart';
import 'feature.dart';
import 'feature_context.dart';

/// The features this build has, in the order the shell shows and calls them.
///
/// A plain list on purpose: easy to read, works in a headless isolate and on
/// the web, and a test can build a registry with exactly one feature in it.
class FeatureRegistry {
  /// Throws an [ArgumentError] when two features share an id.
  FeatureRegistry(Iterable<SennitFeature> features, {AppEvents? events})
    : features = List.unmodifiable(features),
      events = events ?? AppEvents() {
    final seen = <String>{};
    for (final feature in this.features) {
      if (!seen.add(feature.id)) {
        throw ArgumentError.value(feature.id, 'features', 'duplicate id');
      }
    }
  }

  final List<SennitFeature> features;

  /// The app's events, handed to every feature through its [FeatureContext].
  final AppEvents events;

  /// The feature with [id], or null when this build does not have it.
  SennitFeature? operator [](String id) {
    for (final feature in features) {
      if (feature.id == id) return feature;
    }
    return null;
  }

  /// Every feature's settings entries, in registry order; only those on
  /// [section] when given.
  List<SettingsEntry> settingsEntries(
    FeatureContext c, {
    SettingsSection? section,
  }) => [
    for (final feature in features)
      for (final entry in feature.settingsEntries(c))
        if (section == null || entry.section == section) entry,
  ];

  /// Every feature's inbox actions, in registry order.
  List<InboxAction> inboxActions(FeatureContext c) => [
    for (final feature in features) ...feature.inboxActions(c),
  ];

  /// The place with [id], or null when no feature has it.
  HomePlace? homePlace(FeatureContext c, String id) {
    for (final feature in features) {
      for (final place in feature.homePlaces(c)) {
        if (place.id == id) return place;
      }
    }
    return null;
  }

  /// The route named [name], or null when no feature has it.
  FeatureRoute? route(FeatureContext c, String name) {
    for (final feature in features) {
      for (final route in feature.routes(c)) {
        if (route.name == name) return route;
      }
    }
    return null;
  }

  /// Tells every feature a session is ready.
  ///
  /// Every hook starts, in order, before any is awaited, so one slow feature
  /// never holds up the next. A hook that fails is reported to the zone, as
  /// an unawaited call would be, and never stops the others.
  Future<void> onSignedIn(FeatureContext c) async {
    events.emit(const SignedIn());
    await _all([for (final feature in features) feature.onSignedIn(c)]);
  }

  /// Tells every feature the session went away; see [onSignedIn].
  Future<void> onSignedOut(FeatureContext c) async {
    events.emit(const SignedOut());
    await _all([for (final feature in features) feature.onSignedOut(c)]);
  }

  /// Hands [chats] to every feature, in order.
  void onChats(FeatureContext c, List<Chat> chats) {
    for (final feature in features) {
      feature.onChats(c, chats);
    }
    events.emit(ChatsChanged(chats));
  }

  static Future<void> _all(List<Future<void>> pending) => Future.wait([
    for (final future in pending)
      future.catchError(Zone.current.handleUncaughtError),
  ]);
}
