import 'package:weft/services/models/model_catalog.dart';
import 'package:weft/services/models/model_installer.dart';

/// An installer that finds [installed] on disk and never touches it: the
/// local models screens show a model's switches only once it is installed,
/// and a test has no gigabyte to download.
class FakeModelInstaller extends ModelInstaller {
  FakeModelInstaller({this.installed = const {}});

  /// The ids of the models that are installed.
  final Set<String> installed;

  @override
  ModelState stateOf(ModelSpec spec) => ModelState(
    phase: installed.contains(spec.id)
        ? ModelPhase.installed
        : ModelPhase.notInstalled,
  );

  @override
  Future<void> refresh() async {}

  @override
  Future<void> delete(ModelSpec spec) async {}
}
