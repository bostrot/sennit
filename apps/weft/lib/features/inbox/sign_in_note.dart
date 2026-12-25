import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/l10n_labels.dart';
import '../../app/localisation.dart';
import '../../app/lost_sign_in_providers.dart';
import '../../services/bridges/lost_sign_ins.dart';
import 'inbox_note.dart';

/// Says that a connected messenger is signed out, with the way back in.
///
/// It stays until the account is connected again or the user puts it away.
/// Somebody who has seen it here is not notified about it as well.
class SignInNote extends ConsumerWidget {
  const SignInNote({super.key, required this.onSignIn});

  /// Opens the sign-in for one account.
  final void Function(LostSignIn loss) onSignIn;

  static const signInKey = ValueKey('sign-in-note-action');
  static const closeKey = ValueKey('sign-in-note-close');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final note = ref.watch(signInNoteProvider);
    if (note == null) return const SizedBox.shrink();
    final service = ref.watch(lostSignInsProvider);
    final loss = note.loss;

    if (!loss.told && (ModalRoute.of(context)?.isCurrent ?? true)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final state = WidgetsBinding.instance.lifecycleState;
        if (state == null || state == AppLifecycleState.resumed) {
          unawaited(service?.seen(loss));
        }
      });
    }

    final l10n = context.l10n;
    final words = signInWordsFrom(l10n).lost(loss.network.label, note.account);
    return Semantics(
      liveRegion: true,
      container: true,
      child: InboxNote(
        icon: Icons.link_off_rounded,
        title: words.title,
        body: words.body,
        action: l10n.signInLostAction,
        actionKey: signInKey,
        onAction: () => onSignIn(loss),
        closeKey: closeKey,
        onClose: () => unawaited(service?.dismiss(loss)),
      ),
    );
  }
}
