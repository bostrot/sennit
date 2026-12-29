import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_store/weft_store.dart';

import '../../app/localisation.dart';
import '../../app/providers.dart';
import '../../app/stores.dart';
import 'inbox_note.dart';
import 'inbox_shortcut_bar.dart';

/// Asks, once, to look through the contacts merged by name alone. Closing it
/// is "later": the list stays under the merged chats.
class NameMergesNote extends ConsumerWidget {
  const NameMergesNote({super.key});

  static const checkKey = ValueKey('name-merges-note-check');
  static const closeKey = ValueKey('name-merges-note-close');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final count = ref.watch(nameMergesProvider).merges.length;
    void close() {
      ref
          .read(storesProvider)
          .settings
          .setBool(WeftSettings.nameMergesClosed, value: true);
      ref.read(settingsRevisionProvider.notifier).bump();
    }

    return InboxNote(
      icon: Icons.people_outline_rounded,
      title: l10n.nameMergesCount(count),
      body: l10n.nameMergesNoteBody,
      action: l10n.nameMergesCheck,
      actionKey: checkKey,
      onAction: () {
        close();
        openNameMerges(context);
      },
      closeKey: closeKey,
      onClose: close,
    );
  }
}
