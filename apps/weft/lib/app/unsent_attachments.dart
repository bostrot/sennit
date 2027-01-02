import 'dart:async';

import 'package:flutter/widgets.dart';

import '../data/chat_repository.dart';
import '../data/matrix_chat_repository.dart';
import 'a11y.dart' show showWeftMessage;
import 'localisation.dart';

/// Says outside the chats which attachments did not go out: because their chat
/// is gone, or because they waited too long.
///
/// [context] is asked each time; without one, nothing can be said.
class UnsentAttachmentNotices {
  UnsentAttachmentNotices(this._context);

  final BuildContext? Function() _context;
  final _subs = <StreamSubscription<int>>[];

  /// Listens to [repository] instead of the one before.
  void follow(ChatRepository repository) {
    stop();
    if (repository is! MatrixChatRepository) return;
    _subs
      ..add(
        repository.filesLeftBehind.listen(
          (count) => _say((l10n) => l10n.uploadChatGone(count)),
        ),
      )
      ..add(
        repository.filesTooOld.listen(
          (count) => _say((l10n) => l10n.uploadsTooOld(count)),
        ),
      );
  }

  void _say(String Function(AppL10n l10n) text) {
    final context = _context();
    if (context == null || !context.mounted) return;
    showWeftMessage(context, text(context.l10n));
  }

  void stop() {
    for (final sub in _subs) {
      unawaited(sub.cancel());
    }
    _subs.clear();
  }
}
