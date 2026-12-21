/// The contract between Sennit's shell and its features.
///
/// A feature exports one [SennitFeature]; the app collects them in a
/// [FeatureRegistry] and iterates it instead of naming each feature by hand.
/// Flutter-aware because settings entries and routes carry widget builders.
library;

export 'src/app_events.dart';
export 'src/contributions.dart';
export 'src/feature.dart';
export 'src/feature_context.dart';
export 'src/feature_registry.dart';
