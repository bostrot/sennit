/// The features this build has, and the registry the shell asks for them.
///
/// Part of the composition root, next to `main.dart`: the one place that
/// names every feature. Settings, the inbox lifecycle and, in later steps,
/// the inbox shells and notification actions iterate the registry instead.
/// Adding a feature is a line in [sennitFeatures]; removing one is deleting
/// it. See `docs/architecture/modularization.md`.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_core/weft_core.dart';

import 'features/companion/companion_feature.dart';
import 'features/greetings/greetings_feature.dart';
import 'features/now/now_feature.dart';
import 'features/reply_reminders/reply_reminders_feature.dart';
import 'features/tips/tips_feature.dart';
import 'features/todo/todo_feature.dart';

/// In the order the shell shows their settings and calls their hooks.
const List<SennitFeature> sennitFeatures = [
  TodoFeature(),
  ReplyRemindersFeature(),
  GreetingsFeature(),
  CompanionFeature(),
  NowFeature(),
  TipsFeature(),
];

/// The registry of [sennitFeatures]. A test overrides it with a registry of
/// just the features it is about.
final featureRegistryProvider = Provider<FeatureRegistry>((ref) {
  final registry = FeatureRegistry(sennitFeatures);
  ref.onDispose(registry.events.close);
  return registry;
});

/// A [FeatureContext] that reads with [read], `ref.read` of a `Ref` or a
/// `WidgetRef`.
FeatureContext featureContext(ProviderReader read) =>
    FeatureContext(read: read, events: read(featureRegistryProvider).events);
