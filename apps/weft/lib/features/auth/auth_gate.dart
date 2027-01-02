import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_store/weft_store.dart'
    show
        IndexKeyUnavailableException,
        IndexUnreadableException,
        SecretsUnavailable,
        SettingsStore,
        WeftSettings;
import '../../app/localisation.dart';

import '../../app/account_keys_setup.dart';
import '../../app/first_start.dart';
import '../../app/session_providers.dart';
import '../../app/stores.dart';
import '../inbox/inbox_shell.dart';
import '../whats_new/whats_new.dart';
import '../../services/account/account_deletion.dart'
    show LocalErase, localEraseProvider;
import '../../services/web/phone_connection_errors.dart';
import 'connect_phone_screen.dart';
import 'first_start_screen.dart';
import 'index_screens.dart';
import 'login_screen.dart';
import 'verification_screen.dart';

/// Chooses the screen for the current session state.
///
/// After sign-in the steps come in one order: unlocking the account's older
/// messages, for somebody who has any (see [VerificationScreen]), then the
/// first start, then the inbox — and only then does anything else get to ask
/// the user something; see [signInStepsDoneProvider].
///
/// Only an account the server says has keys this device does not hold gets
/// that question. A new one never does; its keys are made in the background,
/// by [AccountKeysSetup]. The step is skippable, and that choice is remembered
/// until the next sign-in — otherwise every sync that re-emits `unverified` would
/// yank the user back out of their inbox. Once shown it also stays until the
/// user verifies or skips, even if the state turns `ready` underneath it:
/// a step that vanished by itself read as having been skipped for them.
class AuthGate extends ConsumerStatefulWidget {
  const AuthGate({super.key});

  @override
  ConsumerState<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends ConsumerState<AuthGate> {
  _Verification _verification = _Verification.notAsked;

  /// When this start began to wait for the stores.
  final DateTime _openingSince = clock.now();

  /// Whether a question left open by an earlier start was looked for. Once,
  /// at the start: one that turns up later waits for the next.
  bool _lookedForOwed = false;

  void _settleVerification() {
    _settings?.setBool(WeftSettings.unlockOwed, value: false);
    setState(() => _verification = _Verification.settled);
  }

  /// Owes the account its keys from the moment the sign-in screen is up, so
  /// that a sign-up cut off anywhere after it is still finished.
  void _oweAccountKeys() {
    final settings = _settings;
    if (settings == null) return;
    if (settings.getBool(WeftSettings.accountKeysOwed)) return;
    settings.setBool(WeftSettings.accountKeysOwed, value: true);
  }

  /// Notes which question is open, and lets the rest be done quietly.
  void _signedIn(WeftSessionState state) {
    if (kNoMatrix) return;
    final settings = _settings;
    if (_verification == _Verification.notAsked) {
      if (state == WeftSessionState.unverified) {
        _verification = _Verification.owed;
        settings?.setBool(WeftSettings.unlockOwed, value: true);
      } else if (!_lookedForOwed &&
          (settings?.getBool(WeftSettings.unlockOwed) ?? false)) {
        _verification = _Verification.owed;
      }
    }
    _lookedForOwed = true;
    unawaited(ref.read(accountKeysSetupProvider).start());
  }

  SettingsStore? get _settings {
    try {
      return ref.read(storesProvider).settings;
    } on Object {
      return null;
    }
  }

  bool get _firstStartOpen {
    if (kNoMatrix) return false;
    final settings = _settings;
    // Stores not up yet: claim it is through rather than flashing it on the
    // way to the splash — the gate rebuilds when they open.
    return settings != null && FirstStart(settings).open;
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(sessionStateProvider);
    // Stores open before anything renders data: every provider below the gate
    // reads them synchronously.
    final stores = ref.watch(storesBootstrapProvider);
    final storesError = stores.error;
    if (storesError is IndexKeyUnavailableException) {
      // Before the loading state: it asks again by itself, and the screen
      // would flicker each time.
      return IndexLockedScreen(
        since: _openingSince,
        waiting: const _Splash(),
        debugLog: ref.watch(debugLogPageProvider),
        onRetry: () => openStoresAgain(ref),
      );
    }
    if (stores.isLoading) {
      final progress = ref.watch(indexEncryptionProgressProvider);
      return progress == null
          ? const _Splash(key: ValueKey('splash'))
          : IndexEncryptingScreen(progress: progress);
    }
    if (storesError is IndexUnreadableException) {
      return IndexUnreadableScreen(
        onStartNew: () async {
          await ref.read(setIndexAsideProvider)();
          ref.invalidate(storesBootstrapProvider);
        },
      );
    }
    if (stores.hasError) {
      return _StartupError(
        key: const ValueKey('error'),
        error: stores.error!,
        onRetry: () => ref.invalidate(storesBootstrapProvider),
      );
    }
    // Before anything that shows or takes an account. The note is looked at
    // too: another window of the app may have left it, or an earlier start.
    final erase = ref.watch(localEraseProvider);
    if (erase == LocalErase.running) return const _Splash();
    if (erase == LocalErase.owed || (stores.value?.db.eraseOwed ?? false)) {
      return EraseOwedScreen(
        onRetry: () => ref.read(localEraseProvider.notifier).erase(),
      );
    }
    if (state.error is SecretsUnavailable) {
      // The Matrix database's key is in the same place. Before the loading
      // state, as above.
      return IndexLockedScreen(
        since: _openingSince,
        waiting: const _Splash(),
        debugLog: ref.watch(debugLogPageProvider),
        onRetry: () => ref.invalidate(sessionBootstrapProvider),
      );
    }
    if (state.error case PhoneConnectionException(
      problem: final problem &&
          (PhoneConnectionProblem.crowded ||
              PhoneConnectionProblem.unreachable),
    )) {
      // Tries again by itself, as above.
      return ConnectPhoneScreen(
        key: const ValueKey('connect'),
        problem: problem,
        isTrying: state.isLoading,
        onRetry: () => ref.invalidate(remoteRepositoryProvider),
      );
    }

    return AnimatedSwitcher(
      duration: WeftMotion.normal,
      switchInCurve: WeftMotion.enter,
      child: switch (state) {
        AsyncLoading() => const _Splash(key: ValueKey('splash')),
        AsyncError(:final PhoneConnectionException error) => ConnectPhoneScreen(
          key: const ValueKey('connect'),
          problem: error.problem,
          onRetry: () => ref.invalidate(remoteRepositoryProvider),
        ),
        AsyncError(:final error) => _StartupError(
          key: const ValueKey('error'),
          error: error,
          onRetry: () => ref.invalidate(sessionBootstrapProvider),
        ),
        AsyncData(:final value) => _forState(value),
      },
    );
  }

  Widget _forState(WeftSessionState state) {
    if (state == WeftSessionState.loggedOut) {
      _oweAccountKeys();
      _verification = _Verification.notAsked;
    }
    if (state == WeftSessionState.unverified ||
        state == WeftSessionState.ready) {
      _signedIn(state);
    }
    final screen = switch (state) {
      WeftSessionState.loggedOut => const LoginScreen(key: ValueKey('login')),
      WeftSessionState.softLoggedOut => LoginScreen(
        key: const ValueKey('login-again'),
        start: LoginPage.signIn,
        ended: ref.read(matrixSessionProvider).endedSession,
      ),
      WeftSessionState.connecting => const _Splash(key: ValueKey('splash')),
      _ when _verification == _Verification.owed => VerificationScreen(
        key: const ValueKey('verify'),
        skipWhenReady: true,
        onContinue: _settleVerification,
      ),
      _ when _firstStartOpen => FirstStartScreen(
        key: const ValueKey('first-start'),
        onDone: () => setState(() {}),
      ),
      _ => const WhatsNewGate(key: ValueKey('inbox'), child: InboxShell()),
    };
    _reportStepsDone(screen is WhatsNewGate);
    return screen;
  }

  /// Tells [signInStepsDoneProvider] whether the inbox is up. After the
  /// frame, because a provider must not change while the tree is building.
  void _reportStepsDone(bool done) {
    if (ref.read(signInStepsDoneProvider) == done) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(signInStepsDoneProvider.notifier).report(done: done);
    });
  }
}

/// Where this sign-in is with verifying the device.
enum _Verification {
  /// Not shown yet: the session has not reported `unverified`.
  notAsked,

  /// Shown and waiting for the user to verify or skip.
  owed,

  /// Verified or skipped; not asked again until the next sign-in.
  settled,
}

class _Splash extends StatelessWidget {
  const _Splash({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const BrandMark(size: 72),
            const SizedBox(height: WeftSpace.xl),
            SizedBox(
              height: 20,
              width: 20,
              // A slow start is a blank screen with a spinner on it, and a
              // spinner with no label is a screen with nothing on it at all.
              child: Semantics(
                label: context.l10n.authStarting,
                child: const CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StartupError extends StatelessWidget {
  const _StartupError({super.key, required this.error, required this.onRetry});

  final Object error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(WeftSpace.xl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.cloud_off_rounded,
                size: 40,
                color: context.colors.error,
              ),
              const SizedBox(height: WeftSpace.lg),
              Text(
                context.l10n.authStartupFailed,
                style: context.text.titleMedium,
              ),
              const SizedBox(height: WeftSpace.sm),
              Text(
                // l10n-ignore: the underlying error, in English, from the SDK.
                '$error',
                textAlign: TextAlign.center,
                style: context.text.bodySmall?.copyWith(
                  color: context.colors.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: WeftSpace.xl),
              FilledButton(
                onPressed: onRetry,
                child: Text(context.l10n.settingsTryAgain),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
