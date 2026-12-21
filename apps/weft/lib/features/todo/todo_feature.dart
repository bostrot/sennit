import 'package:weft_core/weft_core.dart';

/// The to-do list, as the shell sees it.
///
/// Registered so the registry knows the id, but with nothing to contribute
/// yet: its settings live in a sheet on its own screen, not under Settings,
/// and it follows the message stream rather than the chat list. Its way in
/// from the inbox becomes an inbox action, and its assistant a lifecycle
/// hook, in later steps of `docs/architecture/modularization.md`.
class TodoFeature extends SennitFeature {
  const TodoFeature();

  @override
  String get id => 'todo';
}
