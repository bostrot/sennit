import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/localisation.dart';
import '../../app/waiting_separations.dart';
import 'inbox_note.dart';

/// Which of them were put away until the next start. What waits is still
/// there, so it asks again then.
class WaitingNoteLater extends Notifier<Set<String>> {
  @override
  Set<String> build() => const {};

  void later(String id) => state = {...state, id};
}

final waitingNoteLaterProvider =
    NotifierProvider<WaitingNoteLater, Set<String>>(WaitingNoteLater.new);

/// The one to ask about now.
final waitingNoteProvider = Provider<WaitingSeparation?>((ref) {
  final later = ref.watch(waitingNoteLaterProvider);
  return ref
      .watch(waitingSeparationsProvider)
      .where((waiting) => !later.contains(waiting.id))
      .firstOrNull;
});

/// Shows what was typed for a merged chat that came apart without a word about
/// who left, and asks whom it is for.
class WaitingSeparationNote extends ConsumerWidget {
  const WaitingSeparationNote({super.key});

  static const chooseKey = ValueKey('waiting-separation-choose');
  static const closeKey = ValueKey('waiting-separation-close');

  static const int _shown = 80;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final waiting = ref.watch(waitingNoteProvider);
    if (waiting == null) return const SizedBox.shrink();
    final l10n = context.l10n;
    final text = waiting.text?.replaceAll(RegExp(r'\s+'), ' ').trim();
    return InboxNote(
      icon: Icons.call_split_rounded,
      title: text == null ? l10n.separatedAskRest : l10n.separatedAskText,
      body: text == null
          ? l10n.separatedAskBody
          : text.characters.length > _shown
          ? '${text.characters.take(_shown)}…'
          : text,
      action: l10n.separatedAskChoose,
      actionKey: chooseKey,
      onAction: () => unawaited(askWhoStays(context, ref, waiting)),
      closeKey: closeKey,
      onClose: () =>
          ref.read(waitingNoteLaterProvider.notifier).later(waiting.id),
    );
  }
}
