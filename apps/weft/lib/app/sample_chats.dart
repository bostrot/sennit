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
