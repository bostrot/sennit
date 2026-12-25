import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_domain/weft_domain.dart';

import '../../app/l10n_labels.dart';
import '../../app/localisation.dart';
import '../../app/lost_sign_in_providers.dart';
import '../../services/bridges/lost_sign_ins.dart';
import 'inbox_note.dart';

/// Opens a network's own app on this device.
typedef OpenNetworkApp = void Function();

/// Says that a connected messenger is signed out, with the way back in, or
/// that it soon will be unless its app is opened.
///
/// It stays until the account is connected again or the user puts it away.
/// Somebody who has seen it here is not notified about it as well.
class SignInNote extends ConsumerWidget {
  const SignInNote({super.key, required this.onSignIn, this.openerOf});

  /// Opens the sign-in for one account.
  final void Function(LostSignIn loss) onSignIn;

  /// What opens a network's app, null where this device cannot.
  final OpenNetworkApp? Function(ChatNetwork network)? openerOf;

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
    final all = signInWordsFrom(l10n);
    final name = loss.network.label;
    final words = (loss.phoneAway ? all.phoneAway : all.lost)(
      name,
      note.account,
    );
    final open = loss.phoneAway ? openerOf?.call(loss.network) : null;
    return Semantics(
      liveRegion: true,
      container: true,
      child: InboxNote(
        icon: loss.phoneAway
            ? Icons.phone_android_rounded
            : Icons.link_off_rounded,
        title: words.title,
        body: words.body,
        action: !loss.phoneAway
            ? l10n.signInLostAction
            : open == null
            ? null
            : l10n.phoneAwayAction(name),
        actionKey: signInKey,
        onAction: loss.phoneAway ? open : () => onSignIn(loss),
        closeKey: closeKey,
        onClose: () => unawaited(service?.dismiss(loss)),
      ),
    );
  }
}
