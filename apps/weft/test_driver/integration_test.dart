import 'package:integration_test/integration_test_driver.dart';

/// Runs an integration test that is already built, where `flutter test` cannot
/// build it itself.
Future<void> main() => integrationDriver();
