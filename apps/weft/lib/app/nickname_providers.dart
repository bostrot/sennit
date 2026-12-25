import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_domain/weft_domain.dart';

import '../data/chat_nicknames.dart';
import 'stores.dart';

export '../data/chat_nicknames.dart' show ChatNicknames;

/// The user's private nicknames and pictures, re-read when settings change —
/// including when device sync brings one in from another device.
final chatNicknamesProvider = Provider<ChatNicknames>((ref) {
  ref.watch(settingsRevisionProvider);
  try {
    return ChatNicknames.fromSettings(ref.read(storesProvider).settings.all());
  } on Object {
    // Stores not bootstrapped: a widget test, or a launch still starting.
    return const ChatNicknames();
  }
});

/// Gives [chat] the private nickname [name], or takes it away when [name] is
/// null or blank. Written under every room the chat has; see [ChatNicknames].
void setChatNickname(WidgetRef ref, Chat chat, String? name) =>
    _write(ref, chat, ChatNicknames.namePrefix, name?.trim());

/// Gives [chat] the private picture [photo] (a `data:` uri), or takes it away.
void setChatNicknamePhoto(WidgetRef ref, Chat chat, String? photo) =>
    _write(ref, chat, ChatNicknames.photoPrefix, photo);

void _write(WidgetRef ref, Chat chat, String prefix, String? value) {
  final settings = ref.read(storesProvider).settings;
  for (final room in {chat.id, ...chat.roomIds}) {
    if (value == null || value.isEmpty) {
      settings.remove('$prefix$room');
    } else {
      settings.setString('$prefix$room', value);
    }
  }
  ref.read(settingsRevisionProvider.notifier).bump();
}
