import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_store/weft_store.dart';

import '../../app/labels.dart';
import '../../app/localisation.dart';
import '../../app/providers.dart';
import '../../app/stores.dart';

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
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: WeftSpace.lg,
        vertical: WeftSpace.xs,
      ),
      child: Container(
        padding: const EdgeInsetsDirectional.only(start: WeftSpace.md),
        decoration: BoxDecoration(
          color: context.colors.surfaceContainerHigh,
          borderRadius: WeftRadius.allMd,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: WeftSpace.sm),
              child: Icon(
                Icons.archive_outlined,
                size: 20,
                color: context.colors.primary,
              ),
            ),
            const SizedBox(width: WeftSpace.sm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const SizedBox(height: WeftSpace.sm),
                  Text(
                    l10n.archiveNoteTitle(count),
                    style: context.text.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    l10n.archiveNoteBody(l10n.settingsKeepArchivedTitle),
                    style: context.text.bodySmall?.copyWith(
                      color: context.colors.onSurfaceVariant,
                    ),
                  ),
                  // Its label in line with the text above it.
                  TextButton(
                    key: showKey,
                    style: TextButton.styleFrom(
                      padding: const EdgeInsetsDirectional.only(
                        end: WeftSpace.md,
                      ),
                      alignment: AlignmentDirectional.centerStart,
                    ),
                    onPressed: () => _show(ref),
                    child: Text(l10n.archiveNoteShow),
                  ),
                ],
              ),
            ),
            IconButton(
              key: closeKey,
              onPressed: () => _close(ref),
              tooltip: l10n.commonClose,
              color: context.colors.onSurfaceVariant,
              icon: const Icon(Icons.close_rounded, size: 20),
            ),
          ],
        ),
      ),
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
