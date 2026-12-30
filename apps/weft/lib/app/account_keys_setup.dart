import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_store/weft_store.dart';

import 'session_providers.dart';
import 'stores.dart';

/// Gives a newly signed-in account its encryption keys, in the background.
///
/// Owed from the moment the sign-in screen is shown until the server has
/// given a clear answer, across restarts: a sign-up that was cut off, or a
/// server that did not answer, is picked up on the next try. An install that
/// was signed in before this existed owes nothing and is left as it is.
class AccountKeysSetup {
  AccountKeysSetup({
    required this.settings,
    required this.settle,
    this.onSettled,
    this.retries = const [
      Duration(seconds: 10),
      Duration(seconds: 30),
      Duration(minutes: 2),
      Duration(minutes: 10),
    ],
  });

  final SettingsStore? Function() settings;

  /// Does what needs no question; see `AccountEncryption.settle`.
  final Future<AccountKeysState> Function() settle;

  final VoidCallback? onSettled;

  /// The waits between tries in one run of the app.
  final List<Duration> retries;

  bool _running = false;
  bool _stopped = false;
  Timer? _timer;
  Completer<void>? _wait;

  Future<void> start() async {
    if (_running || !_owed) return;
    _running = true;
    try {
      for (final wait in [...retries, null]) {
        final state = await _try();
        if (_stopped || !_owed) return;
        switch (state) {
          case AccountKeysState.ready:
            settings()?.setBool(WeftSettings.accountKeysOwed, value: false);
            onSettled?.call();
            return;
          case AccountKeysState.locked:
            // Theirs to answer. Asked right after the sign-in when that could
            // be told by then; otherwise on the next start, rather than over
            // whatever is on screen now.
            settings()
              ?..setBool(WeftSettings.accountKeysOwed, value: false)
              ..setBool(WeftSettings.unlockOwed, value: true);
            return;
          case AccountKeysState.none ||
              AccountKeysState.unfinished ||
              AccountKeysState.unknown ||
              null:
            break;
        }
        if (wait == null) return;
        _wait = Completer<void>();
        _timer = Timer(wait, _wait!.complete);
        await _wait!.future;
        if (_stopped) return;
      }
    } finally {
      _running = false;
    }
  }

  bool get _owed => settings()?.getBool(WeftSettings.accountKeysOwed) ?? false;

  Future<AccountKeysState?> _try() async {
    try {
      return await settle();
    } on Object catch (error) {
      debugPrint('weft: encryption not set up yet: ${error.runtimeType}');
      return null;
    }
  }

  void stop() {
    _stopped = true;
    _timer?.cancel();
    if (!(_wait?.isCompleted ?? true)) _wait!.complete();
  }
}

final accountKeysSetupProvider = Provider<AccountKeysSetup>((ref) {
  final session = ref.watch(matrixSessionProvider);
  final setup = AccountKeysSetup(
    settings: () => ref.read(storesBootstrapProvider).value?.settings,
    settle: () async {
      if (!session.isInitialized || !session.client.isLogged()) {
        return AccountKeysState.unknown;
      }
      return session.accountEncryption.settle();
    },
    onSettled: () {
      session.forgetPassword();
      ref.invalidate(keptRecoveryKeyProvider);
    },
  );
  ref.onDispose(setup.stop);
  return setup;
});

/// What keys the account has, asked of the server.
final accountKeysProvider = FutureProvider.autoDispose<AccountKeys>((
  ref,
) async {
  final session = ref.watch(matrixSessionProvider);
  if (kNoMatrix || !session.isInitialized) return AccountKeys.unknown;
  return session.accountEncryption.check();
});

/// The question for another device or the recovery key, as a page over the
/// current one; it calls back when it is through. Bound in `main.dart`.
final unlockScreenProvider = Provider<Widget Function(VoidCallback onDone)?>(
  (ref) => null,
);

/// The recovery key the user has not saved yet, or null.
final keptRecoveryKeyProvider = FutureProvider<String?>((ref) async {
  if (!kDemoMode && !ref.watch(matrixSessionProvider).isInitialized) {
    return null;
  }
  return ref.watch(keyBackupProvider).keptKey();
});
