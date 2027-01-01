import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'intents.dart';

/// Asks for the chats [payload] goes to, shows it once more and sends it.
/// Whether it was sent; false when the user went back.
typedef ShareOpener =
    Future<bool> Function(BuildContext context, SharedPayload payload);

/// How a feature outside the share sheet sends something to a chat.
///
/// A port like `chatOpenerProvider`: the app puts the share sheet behind it
/// (`main.dart`). Without that, the payload takes the way of one from another
/// app, and nobody can say whether it was sent.
final shareOpenerProvider = Provider<ShareOpener>((ref) {
  final intents = ref.watch(weftIntentsProvider);
  return (context, payload) async {
    intents.onShare?.call(payload);
    return false;
  };
});
