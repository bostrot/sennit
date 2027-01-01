import 'dart:async';

import 'package:weft/services/models/model_catalog.dart';
import 'package:weft/services/models/model_installer.dart';

/// An installer that finds [installed] on disk and never touches it: the
/// local models screens show a model's switches only once it is installed,
/// and a test has no gigabyte to download.
class FakeModelInstaller extends ModelInstaller {
  FakeModelInstaller({
    this.installed = const {},
    Set<String> partial = const {},
  }) : partial = {...partial};

  /// The ids of the models that are installed.
  final Set<String> installed;

  /// The ids of those whose download did not finish. [delete] takes one out.
  final Set<String> partial;

  @override
  ModelState stateOf(ModelSpec spec) => ModelState(
    phase: installed.contains(spec.id)
        ? ModelPhase.installed
        : ModelPhase.notInstalled,
    isPartial: partial.contains(spec.id),
  );

  @override
  Future<void> refresh() async {}

  @override
  Stream<String> get updates => _changes.stream;
  // As long as the test.
  // ignore: close_sinks
  final _changes = StreamController<String>.broadcast();

  @override
  Future<void> delete(ModelSpec spec) async {
    partial.remove(spec.id);
    _changes.add(spec.id);
  }
}
