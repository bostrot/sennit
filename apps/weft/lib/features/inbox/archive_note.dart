import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_store/weft_store.dart';

import '../../app/labels.dart';
import '../../app/localisation.dart';
import '../../app/providers.dart';
import '../../app/stores.dart';
import 'inbox_note.dart';

/// Says once, after the update that reads the archive tag, how many chats
/// left the inbox for the archive. Nothing when none did.
///
/// A row like the ones for requests and threads beside it. Closed here, or by
/// opening the archive from it, it stays closed on every device.
class ArchiveNote extends ConsumerWidget {
  const ArchiveNote({super.key});

  static const showKey = ValueKey('archive-note-show');
  static const closeKey = ValueKey('archive-note-close');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final count = ref.watch(archiveNoteCountProvider);
    if (count == 0 || ref.watch(showArchivedProvider)) {
      return const SizedBox.shrink();
    }

    final l10n = context.l10n;
    return InboxNote(
      icon: Icons.archive_outlined,
      title: l10n.archiveNoteTitle(count),
      body: l10n.archiveNoteBody(l10n.settingsKeepArchivedTitle),
      action: l10n.archiveNoteShow,
      actionKey: showKey,
      onAction: () => _show(ref),
      closeKey: closeKey,
      onClose: () => _close(ref),
    );
  }

  /// The whole archive, whatever the inbox was narrowed to.
  void _show(WidgetRef ref) {
    if (ref.read(inboxQuickFilterProvider) case final quick?) {
      ref.read(inboxQuickFilterProvider.notifier).toggle(quick);
    }
    if (ref.read(labelFilterProvider) case final label?) {
      ref.read(labelFilterProvider.notifier).select(label);
    }
    ref.read(networkFilterProvider.notifier).clear();
    if (!ref.read(showArchivedProvider)) {
      ref.read(showArchivedProvider.notifier).toggle();
    }
    _close(ref);
  }

  void _close(WidgetRef ref) {
    ref
        .read(storesProvider)
        .settings
        .setBool(WeftSettings.archiveNoteClosed, value: true);
    ref.read(settingsRevisionProvider.notifier).bump();
  }
}
