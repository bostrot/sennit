import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// The way out of the sample chats: to the welcome page, to a new account, or
/// to signing in.
typedef SampleChatsExits = ({
  VoidCallback onLeave,
  VoidCallback onCreate,
  VoidCallback onSignIn,
});

/// Invented chats to look around in before there is an account, for the
/// welcome page. Null in a build without them, which then does not offer them.
/// Bound in `main.dart`.
final sampleChatsProvider = Provider<Widget Function(SampleChatsExits exits)?>(
  (ref) => null,
);

/// The sample chats while they are open, for the menu bar above them, whose
/// items are about the account there is none of yet.
class SampleChatsHandle {
  Object? _owner;
  VoidCallback? _explain;

  /// Claims the handle for [owner]. [explain] says that an account is needed.
  void register(Object owner, VoidCallback explain) {
    _owner = owner;
    _explain = explain;
  }

  /// Releases it, if [owner] still holds it.
  void release(Object owner) {
    if (!identical(_owner, owner)) return;
    _owner = null;
    _explain = null;
  }

  bool get isOpen => _owner != null;

  void explain() => _explain?.call();
}

final sampleChatsHandleProvider = Provider<SampleChatsHandle>(
  (ref) => SampleChatsHandle(),
);
