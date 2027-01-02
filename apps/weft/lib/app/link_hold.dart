import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'intents.dart';
import 'stores.dart';

/// Keeps a link that came before the stores were open, until they are.
///
/// A tap on a notification can be what starts the app. A page that reads the
/// stores in its first frame would then be an error page, and stay one.
class LinkHold {
  LinkHold(this._ref, this._open);

  final WidgetRef _ref;
  final void Function(WeftLink link) _open;

  WeftLink? _held;
  ProviderSubscription<AsyncValue<WeftStores>>? _waiting;

  /// Whether [link] has to wait. It is then opened later, unless another one
  /// comes first: the last tap is what the user wants to see.
  bool holds(WeftLink link) {
    // The update page needs no stores, and may be what repairs them.
    if (link is OpenUpdatesLink) return false;
    if (_ref.read(storesBootstrapProvider).value != null) {
      _held = null;
      return false;
    }
    _held = link;
    _waiting ??= _ref.listenManual(storesBootstrapProvider, (_, next) {
      if (next.value == null) return;
      _waiting?.close();
      _waiting = null;
      // Not in the middle of a build, which may be where this is told.
      WidgetsBinding.instance
        ..addPostFrameCallback((_) {
          final link = _held;
          _held = null;
          if (link != null && _ref.context.mounted) _open(link);
        })
        ..ensureVisualUpdate();
    });
    return true;
  }
}
