import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/inbox_shortcuts.dart';
import '../../app/localisation.dart';
import '../../app/providers.dart';
import '../../app/stores.dart';
import '../../services/contacts/separated_chats.dart';
import 'inbox_note.dart';
import 'inbox_shortcut_bar.dart';

/// Says once which chats are no longer part of a contact they had been merged
/// with by themselves.
class SeparatedNote extends ConsumerWidget {
  const SeparatedNote({super.key});

  static const showKey = ValueKey('separated-note-show');
  static const closeKey = ValueKey('separated-note-close');

  /// So many are named; the rest are counted.
  static const int _named = 5;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final chats = ref.watch(separatedChatsProvider);
    if (chats.isEmpty) return const SizedBox.shrink();
    final l10n = context.l10n;
    void close() {
      SeparatedChats(ref.read(storesProvider).settings).clear();
      ref.read(settingsRevisionProvider.notifier).bump();
    }

    return InboxNote(
      icon: Icons.call_split_rounded,
      title: l10n.separatedNoteTitle(chats.length),
      body: l10n.separatedNoteBody(
        [
          for (final chat in chats.take(_named)) chat.label,
          if (chats.length > _named) '+${chats.length - _named}',
        ].join(l10n.listSeparator),
      ),
      action: l10n.commonMergedChats,
      actionKey: showKey,
      onAction: () {
        close();
        InboxShortcut.merge.open(context, ref);
      },
      closeKey: closeKey,
      onClose: close,
    );
  }
}
