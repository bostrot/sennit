import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_matrix/weft_matrix.dart';

import '../../app/a11y.dart';
import '../../app/account_keys_setup.dart';
import '../../app/device_unlock_providers.dart';
import '../../app/localisation.dart';
import '../../app/recovery_keys.dart';
import '../../app/session_providers.dart';
import '../../app/text_prompt_dialog.dart';
import '../components/qr_card.dart';
import '../components/qr_scanner.dart';

/// Confirms a device: this one, so that the account's older messages open on
/// it, or another one of the user's.
///
/// For this device it is a question only somebody with older messages can
/// answer, so it says what it is for, where the key is found, and what is
/// missing when it is put off. An account without keys is offered to set them
/// up instead; asking it for a key it never had was a dead end.
class VerificationScreen extends ConsumerStatefulWidget {
  const VerificationScreen({
    super.key,
    required this.onContinue,
    this.deviceId,
    this.incoming,
    this.skipWhenReady = false,
  });

  /// Whether to go on by itself when it turns out that nothing is left to
  /// unlock, for the question of an earlier start. Never once the user began.
  final bool skipWhenReady;

  /// Invoked when the user proceeds, verified or not.
  final VoidCallback onContinue;

  /// A verification the *other* device started — Element on the laptop
  /// asking this phone to confirm. Non-null skips the start button: the
  /// request is already on the table and the first step is accepting it.
  final KeyVerification? incoming;

  /// Which device to verify against, or null for this one, against whichever
  /// other device answers.
  ///
  /// Set from the devices screen, where the user has already picked the session
  /// they mean. Same flow, same machinery; only the addressee differs.
  final String? deviceId;

  @override
  ConsumerState<VerificationScreen> createState() => _VerificationScreenState();
}

class _VerificationScreenState extends ConsumerState<VerificationScreen> {
  KeyVerification? _verification;
  String? _error;
  bool _starting = false;

  /// Whether the user chose to type their recovery key rather than bring in
  /// another device.
  bool _usingRecoveryKey = false;

  /// The recovery key fitted; only going on is left.
  bool _keyAccepted = false;

  /// Whether new keys are being made, and whether they were.
  bool _makingKeys = false;
  bool _keysMade = false;

  /// This device and nobody's request: the question about older messages.
  bool get _aboutThisDevice =>
      widget.deviceId == null && widget.incoming == null;

  @override
  void initState() {
    super.initState();
    final incoming = widget.incoming;
    if (incoming != null) _attach(incoming);
  }

  @override
  void dispose() {
    if (_verification case final verification?) leaveVerification(verification);
    super.dispose();
  }

  /// Wires [verification] into this screen — ours or the other side's.
  void _attach(KeyVerification verification) {
    ref.read(matrixSessionProvider).followVerification(verification, () {
      if (!mounted) return;
      setState(() {});
      // Every step of this flow replaces the body with a different one, and
      // several of the transitions are driven by the *other* device rather
      // than by anything the user here did. Without this, a screen-reader
      // user watching for emoji to compare is given a page that quietly
      // became the emoji page while they were still on the previous one.
      final next = verification.state;
      if (next == _announcedState) return;
      _announcedState = next;
      announce(context, verificationStateLabel(context.l10n, next));
    });
    _verification = verification;
  }

  Future<void> _start() async {
    setState(() {
      _starting = true;
      _error = null;
    });
    try {
      final verification = await ref
          .read(matrixSessionProvider)
          .startVerification(deviceId: widget.deviceId);
      if (verification == null) {
        setState(
          () => _error = widget.deviceId == null
              ? context.l10n.unlockNoDevice
              : context.l10n.unlockNoDeviceKeys,
        );
        return;
      }
      if (!mounted) return;
      setState(() => _attach(verification));
    } on Object catch (error) {
      debugPrint('weft: verification not started: ${error.runtimeType}');
      if (mounted) setState(() => _error = context.l10n.unlockFailed);
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  /// Drops a finished, failed verification and asks again.
  ///
  /// Only for one this screen started: an incoming request is the other
  /// device's to repeat, so there the result offers just the way out.
  void _retry() {
    _verification?.onUpdate = null;
    setState(() {
      _verification = null;
      _announcedState = null;
    });
    unawaited(_start());
  }

  /// Swaps the device flow for the recovery-key field.
  ///
  /// A request nobody has answered is withdrawn first: left open, a device
  /// that accepts it later would be talking to a screen that has moved on.
  void _useRecoveryKey() {
    final pending = _verification;
    pending?.onUpdate = null;
    pending?.cancel();
    setState(() {
      _verification = null;
      _error = null;
      _usingRecoveryKey = true;
    });
    announce(context, context.l10n.securityEnterKeyOrPassphrase);
  }

  /// Reads the other device's code and hands its bytes to the SDK.
  ///
  /// The scan is the whole of this side's contribution: `verifyQrData` checks
  /// the keys inside the payload against what we already hold, so a code from
  /// the wrong device fails here rather than after a user has confirmed
  /// something.
  /// The step last spoken, so a rebuild that changes nothing stays quiet.
  KeyVerificationState? _announcedState;

  Future<void> _scan(KeyVerification verification) async {
    final bytes = await ref.read(qrScannerProvider).scan(context);
    // Null is a cancelled scan, not a failure — nothing has been sent.
    if (bytes == null || !mounted) return;
    try {
      await chooseVerification(
        verification,
        VerificationChoice.scanQr,
        qrBytes: bytes,
      );
    } on Object catch (error) {
      debugPrint('weft: verification code not taken: ${error.runtimeType}');
      if (mounted) setState(() => _error = context.l10n.unlockFailed);
    }
  }

  /// For somebody with neither another device nor the key: says what is lost
  /// and replaces the keys only on a clear yes.
  Future<void> _startOver() async {
    final l10n = context.l10n;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.unlockNeitherTitle),
        content: SingleChildScrollView(child: Text(l10n.unlockNeitherBody)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l10n.commonCancel),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: context.colors.error,
              foregroundColor: context.colors.onError,
            ),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l10n.unlockNeitherAction),
          ),
        ],
      ),
    );
    if (confirmed ?? false) await _makeKeys(replaceExisting: true);
  }

  Future<void> _makeKeys({required bool replaceExisting}) async {
    if (!mounted) return;
    setState(() {
      _makingKeys = true;
      _error = null;
    });
    final session = ref.read(matrixSessionProvider)
      ..onPasswordStage = _askPassword;
    try {
      await ref
          .read(keyBackupProvider)
          .createRecovery(replaceExisting: replaceExisting);
      ref.invalidate(keptRecoveryKeyProvider);
      if (!mounted) return;
      setState(() => _keysMade = true);
      announce(context, context.l10n.unlockKeysMade);
    } on Object catch (error) {
      if (mounted) setState(() => _error = keyErrorText(context.l10n, error));
    } finally {
      session.onPasswordStage = null;
      if (mounted) setState(() => _makingKeys = false);
    }
  }

  Future<String?> _askPassword() async => mounted
      ? showDialog<String>(
          context: context,
          builder: (_) => TextPromptDialog(
            title: context.l10n.devicesConfirmItIsYouTitle,
            message: context.l10n.devicesConfirmItIsYouMessage,
            fieldLabel: context.l10n.devicesPasswordField,
            confirmLabel: context.l10n.commonConfirm,
            obscure: true,
          ),
        )
      : null;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final verification = _verification;
    if (widget.skipWhenReady && _aboutThisDevice) {
      ref.listen(accountKeysProvider, (_, next) {
        final started = _verification != null || _usingRecoveryKey || _keysMade;
        if (next.value?.state == AccountKeysState.ready && !started) {
          widget.onContinue();
        }
      });
    }
    // Until the server has said which ways there are, both are offered.
    final keys = _aboutThisDevice
        ? ref.watch(accountKeysProvider).value ?? AccountKeys.unknown
        : AccountKeys.unknown;
    final nothingYet =
        keys.state == AccountKeysState.none ||
        keys.state == AccountKeysState.unfinished;
    final known = keys.state == AccountKeysState.locked && keys.needsAnswer;
    // Another way is open only until another device has answered; after that
    // there is a flow in progress that is quicker to finish than to abandon.
    final open =
        verification == null ||
        verification.state == KeyVerificationState.waitingAccept;
    final offersKey =
        _aboutThisDevice &&
        !_usingRecoveryKey &&
        open &&
        (!known || keys.hasRecoveryKey);
    final offersDevice =
        verification == null &&
        !_usingRecoveryKey &&
        (!known || keys.hasOtherDevices);
    final busy = _starting || _makingKeys;
    final finished =
        _keyAccepted || verification?.state == KeyVerificationState.done;

    final (title, body) = switch (widget.deviceId) {
      final device? => (
        l10n.verifyNamedDeviceTitle(device),
        l10n.verifyOtherDeviceBody,
      ),
      _ when widget.incoming != null => (
        l10n.verifyThisDeviceTitle,
        l10n.verifyOtherDeviceBody,
      ),
      _ when nothingYet || _keysMade => (
        l10n.unlockSetUpTitle,
        _keysMade ? null : l10n.unlockSetUpBody,
      ),
      _ => (
        l10n.unlockTitle,
        finished
            ? null
            : _usingRecoveryKey
            ? l10n.unlockWithKeyHint
            : l10n.unlockBody,
      ),
    };

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(WeftSpace.xl),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Icon(
                    nothingYet || _keysMade
                        ? Icons.lock_outline_rounded
                        : Icons.lock_open_rounded,
                    size: 48,
                    color: context.colors.primary,
                  ),
                  const SizedBox(height: WeftSpace.lg),
                  Text(
                    title,
                    textAlign: TextAlign.center,
                    style: context.text.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (body != null) ...[
                    const SizedBox(height: WeftSpace.sm),
                    Text(
                      body,
                      textAlign: TextAlign.center,
                      style: context.text.bodyMedium?.copyWith(
                        color: context.colors.onSurfaceVariant,
                        height: 1.4,
                      ),
                    ),
                  ],
                  const SizedBox(height: WeftSpace.xl),
                  if (_error case final message?) ...[
                    _ErrorNote(message),
                    const SizedBox(height: WeftSpace.lg),
                  ],
                  if (_keysMade || _keyAccepted)
                    _Result(
                      icon: Icons.check_circle_rounded,
                      message: _keysMade
                          ? l10n.unlockKeysMade
                          : l10n.verifyDone,
                      onDone: widget.onContinue,
                      success: true,
                    )
                  else if (nothingYet) ...[
                    FilledButton(
                      style: verificationButtonStyle,
                      onPressed: busy
                          ? null
                          : () => _makeKeys(replaceExisting: false),
                      child: _makingKeys
                          ? const _ButtonSpinner()
                          : Text(l10n.unlockSetUpTitle),
                    ),
                    const SizedBox(height: WeftSpace.sm),
                    TextButton(
                      onPressed: widget.onContinue,
                      child: Text(l10n.unlockLater),
                    ),
                  ] else ...[
                    if (_usingRecoveryKey)
                      RecoveryKeyVerification(
                        onDone: widget.onContinue,
                        onAccepted: () => setState(() => _keyAccepted = true),
                        onBack: () => setState(() => _usingRecoveryKey = false),
                        otherDevice: !known || keys.hasOtherDevices,
                      ),
                    if (verification != null)
                      _VerificationBody(
                        verification: verification,
                        onDone: widget.onContinue,
                        onRetry: widget.incoming == null ? _retry : null,
                        canScan: ref.read(qrScannerProvider).available,
                        onScan: () => _scan(verification),
                      ),
                    if (verification?.state == KeyVerificationState.done &&
                        ref.watch(unlockWaitingProvider))
                      _Hint(
                        '${l10n.unlockWaitingTitle}. ${l10n.unlockWaitingBody}',
                      ),
                    if (offersDevice) ...[
                      FilledButton(
                        style: verificationButtonStyle,
                        onPressed: busy ? null : _start,
                        child: _starting
                            ? const _ButtonSpinner()
                            : Text(
                                _aboutThisDevice
                                    ? l10n.unlockWithDevice
                                    : l10n.verifyStart,
                              ),
                      ),
                      if (_aboutThisDevice) _Hint(l10n.unlockWithDeviceHint),
                    ],
                    if (offersKey) ...[
                      if (offersDevice) ...[
                        const SizedBox(height: WeftSpace.md),
                        OutlinedButton(
                          style: verificationButtonStyle,
                          onPressed: busy ? null : _useRecoveryKey,
                          child: Text(l10n.unlockWithKey),
                        ),
                      ] else
                        FilledButton(
                          style: verificationButtonStyle,
                          onPressed: busy ? null : _useRecoveryKey,
                          child: Text(l10n.unlockWithKey),
                        ),
                      _Hint(l10n.unlockWithKeyHint),
                    ],
                    if (!finished) ...[
                      const SizedBox(height: WeftSpace.md),
                      TextButton(
                        onPressed: _makingKeys ? null : widget.onContinue,
                        child: Text(
                          _aboutThisDevice
                              ? l10n.unlockLater
                              : l10n.commonNotNow,
                        ),
                      ),
                    ],
                    if (_aboutThisDevice && open && !_usingRecoveryKey) ...[
                      _Hint(l10n.unlockLaterHint),
                      if (known) ...[
                        const SizedBox(height: WeftSpace.lg),
                        TextButton(
                          onPressed: busy ? null : _startOver,
                          child: _makingKeys
                              ? const _ButtonSpinner()
                              : Text(l10n.unlockNeither),
                        ),
                      ],
                    ],
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ButtonSpinner extends StatelessWidget {
  const _ButtonSpinner();

  @override
  Widget build(BuildContext context) => const SizedBox(
    height: 18,
    width: 18,
    child: CircularProgressIndicator(strokeWidth: 2),
  );
}

/// The small print under a button.
class _Hint extends StatelessWidget {
  const _Hint(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: WeftSpace.sm),
    child: Text(
      text,
      textAlign: TextAlign.center,
      style: context.text.bodySmall?.copyWith(
        color: context.colors.onSurfaceVariant,
        height: 1.4,
      ),
    ),
  );
}

class _ErrorNote extends StatelessWidget {
  const _ErrorNote(this.message);

  final String message;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Container(
      padding: const EdgeInsets.all(WeftSpace.md),
      decoration: BoxDecoration(
        color: context.colors.errorContainer,
        borderRadius: WeftRadius.allMd,
      ),
      child: Text(
        message,
        style: context.text.bodySmall?.copyWith(
          color: context.colors.onErrorContainer,
        ),
      ),
    ),
  );
}

/// Renders whichever step the verification is currently at.
class _VerificationBody extends StatelessWidget {
  const _VerificationBody({
    required this.verification,
    required this.onDone,
    required this.onRetry,
    required this.canScan,
    required this.onScan,
  });

  final KeyVerification verification;
  final VoidCallback onDone;

  /// Starts over after a failure; null where this side cannot.
  final VoidCallback? onRetry;

  /// Whether this build can read a code off another screen.
  final bool canScan;
  final VoidCallback onScan;

  @override
  Widget build(BuildContext context) {
    return switch (verification.state) {
      KeyVerificationState.waitingAccept => _Waiting(
        message: context.l10n.verifyWaitingAccept,
      ),
      KeyVerificationState.askAccept => _Prompt(
        message: context.l10n.verifyAskAccept,
        confirmLabel: context.l10n.commonAccept,
        onConfirm: verification.acceptVerification,
        onReject: verification.rejectVerification,
      ),
      KeyVerificationState.askChoice => _Choice(
        verification: verification,
        canScan: canScan,
        onScan: onScan,
      ),
      // Cross-signing exists but its secrets are not on this device, so there
      // is nothing here to sign the other device *with* until the recovery key
      // unlocks them.
      KeyVerificationState.askSSSS => _UnlockPrompt(verification: verification),
      KeyVerificationState.askSas || KeyVerificationState.waitingSas =>
        _EmojiCompare(verification: verification),
      // We scanned their code and it checked out. They still have to confirm
      // they can see that, which is what stops a code photographed over
      // somebody's shoulder from verifying itself.
      KeyVerificationState.showQRSuccess => _Waiting(
        message: context.l10n.verifyQrSuccess,
        icon: Icons.verified_rounded,
      ),
      // They scanned ours. Confirming is a statement about the physical world,
      // so the question names what to look at rather than asking for a yes.
      KeyVerificationState.confirmQRScan => _Prompt(
        message: context.l10n.verifyConfirmQrScan,
        confirmLabel: context.l10n.verifyYesItIs,
        rejectLabel: context.l10n.verifyNoItIsNot,
        onConfirm: verification.acceptQRScanConfirmation,
        // The spec has no "no" for this step but a cancel. Rejecting would be
        // ignored here: the last step was their start, not a request.
        onReject: () => verification.cancel('m.user'),
      ),
      KeyVerificationState.done => _Result(
        icon: Icons.check_circle_rounded,
        message: context.l10n.verifyDone,
        onDone: onDone,
        success: true,
      ),
      KeyVerificationState.error => _Result(
        icon: Icons.error_rounded,
        message: switch (verificationFailure(verification.canceledCode)) {
          VerificationFailure.cancelled => context.l10n.verifyCancelled,
          VerificationFailure.timedOut => context.l10n.verifyTimedOut,
          VerificationFailure.mismatch => context.l10n.verifyMismatch,
          VerificationFailure.other => context.l10n.verifyFailed,
        },
        onDone: onDone,
        onRetry: onRetry,
        success: false,
      ),
    };
  }
}

/// Both sides are ready and the user picks how to prove it is them.
///
/// The QR code is rendered rather than offered behind a button: showing it
/// sends nothing, costs nothing, and is the option that works when only one of
/// the two devices has a camera — which is the usual case, since one of them is
/// generally a laptop.
class _Choice extends StatelessWidget {
  const _Choice({
    required this.verification,
    required this.canScan,
    required this.onScan,
  });

  final KeyVerification verification;
  final bool canScan;
  final VoidCallback onScan;

  @override
  Widget build(BuildContext context) {
    final choices = verificationChoices(verification.possibleMethods);
    final qrBytes = verificationQrBytes(verification);
    final showQr = choices.contains(VerificationChoice.showQr);
    final scanQr = choices.contains(VerificationChoice.scanQr);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showQr && qrBytes != null) ...[
          Text(
            context.l10n.verifyScanThis,
            textAlign: TextAlign.center,
            style: context.text.bodyMedium,
          ),
          const SizedBox(height: WeftSpace.md),
          // Unlike the bridge flow there is no text fallback to point at: the
          // payload is two ed25519 keys and a shared secret, and rendering it
          // as characters would be a string nobody can read out and nothing can
          // scan. The honest label says so and names the path that does work.
          Center(
            child: QrCard.bytes(
              qrBytes,
              semanticsLabel: context.l10n.verifyQrSemantics,
            ),
          ),
          const SizedBox(height: WeftSpace.lg),
        ],
        if (scanQr) ...[
          if (canScan)
            FilledButton.icon(
              style: verificationButtonStyle,
              onPressed: onScan,
              icon: const Icon(Icons.qr_code_scanner_rounded, size: 18),
              label: Text(context.l10n.verifyScanOther),
            )
          else
            Text(
              context.l10n.verifyNoCamera,
              textAlign: TextAlign.center,
              style: context.text.bodySmall?.copyWith(
                color: context.colors.onSurfaceVariant,
              ),
            ),
          const SizedBox(height: WeftSpace.md),
        ],
        if (choices.contains(VerificationChoice.emoji))
          OutlinedButton(
            style: verificationButtonStyle,
            onPressed: () =>
                chooseVerification(verification, VerificationChoice.emoji),
            child: Text(
              showQr || scanQr
                  ? context.l10n.verifyCompareEmojiInstead
                  : context.l10n.verifyCompareEmoji,
            ),
          ),
        const SizedBox(height: WeftSpace.lg),
      ],
    );
  }
}

/// Asks for the recovery key so cross-signing can be used at all.
///
/// Stateful and owning its controller for the same reason the settings dialogs
/// are: a controller built at the call site is disposed while the widget that
/// reads it is still being rebuilt.
class _UnlockPrompt extends StatefulWidget {
  const _UnlockPrompt({required this.verification});

  final KeyVerification verification;

  @override
  State<_UnlockPrompt> createState() => _UnlockPromptState();
}

class _UnlockPromptState extends State<_UnlockPrompt> {
  final TextEditingController _controller = TextEditingController();
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _unlock() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.verification.openSSSS(
        keyOrPassphrase: _controller.text.trim(),
      );
    } catch (_) {
      // The SDK throws several unrelated types for a key that does not work,
      // and none of their messages is fit to show.
      if (mounted) {
        setState(() => _error = context.l10n.keyProblemWrongKey);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Text(
          context.l10n.verifyUnlockBody,
          textAlign: TextAlign.center,
          style: context.text.bodyMedium,
        ),
        const SizedBox(height: WeftSpace.md),
        TextField(
          controller: _controller,
          inputFormatters: const [TabMovesFocusFormatter()],
          autofocus: true,
          enabled: !_busy,
          decoration: InputDecoration(
            labelText: context.l10n.securityKeyOrPassphraseField,
          ),
        ),
        if (_error case final message?) ...[
          const SizedBox(height: WeftSpace.sm),
          // Live: a wrong recovery key leaves the field, the button and the
          // whole screen exactly as they were apart from this line.
          Semantics(
            liveRegion: true,
            child: Text(
              message,
              textAlign: TextAlign.center,
              style: context.text.bodySmall?.copyWith(
                color: context.colors.error,
              ),
            ),
          ),
        ],
        const SizedBox(height: WeftSpace.lg),
        FilledButton(
          style: verificationButtonStyle,
          onPressed: _busy ? null : _unlock,
          child: Text(context.l10n.verifyUnlock),
        ),
        const SizedBox(height: WeftSpace.sm),
        TextButton(
          // Skipping still verifies the two devices against each other; what it
          // gives up is signing them into the account's chain of trust.
          onPressed: _busy
              ? null
              : () => widget.verification.openSSSS(skip: true),
          child: Text(context.l10n.verifyContinueWithoutKey),
        ),
        const SizedBox(height: WeftSpace.lg),
      ],
    );
  }
}

/// Verifies this device with the account's recovery key, no other device
/// needed.
///
/// Public for the reason [SasEmojiCell] is: the screen around it needs a live
/// session to pump, and this — the field, the wrong-key line, the result — is
/// the part worth pumping.
class RecoveryKeyVerification extends ConsumerStatefulWidget {
  const RecoveryKeyVerification({
    super.key,
    required this.onDone,
    required this.onBack,
    this.onAccepted,
    this.otherDevice = true,
  });

  /// Told as soon as the key fits, while the result is still on screen.
  final VoidCallback? onAccepted;

  /// Whether going back leads to another device that could confirm this one.
  final bool otherDevice;

  /// Invoked from the result once the device is verified.
  final VoidCallback onDone;

  /// Returns to the other ways.
  final VoidCallback onBack;

  @override
  ConsumerState<RecoveryKeyVerification> createState() =>
      _RecoveryKeyVerificationState();
}

class _RecoveryKeyVerificationState
    extends ConsumerState<RecoveryKeyVerification> {
  final TextEditingController _controller = TextEditingController();
  String? _error;
  bool _busy = false;
  bool _verified = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _verify() async {
    final input = _controller.text.trim();
    if (input.isEmpty) {
      setState(() => _error = context.l10n.securityEnterKeyOrPassphrase);
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(keyBackupProvider).restore(input);
      if (!mounted) return;
      setState(() => _verified = true);
      widget.onAccepted?.call();
      announce(context, context.l10n.verifyDone);
    } catch (error) {
      if (!mounted) return;
      setState(
        () => _error = switch (error) {
          KeyBackupException() => keyErrorText(context.l10n, error),
          _ => context.l10n.devicesUnreachableHomeserver,
        },
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_verified) {
      return _Result(
        icon: Icons.check_circle_rounded,
        message: context.l10n.verifyDone,
        onDone: widget.onDone,
        success: true,
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _controller,
          inputFormatters: const [TabMovesFocusFormatter()],
          autofocus: true,
          enabled: !_busy,
          autocorrect: false,
          enableSuggestions: false,
          onSubmitted: (_) => _verify(),
          decoration: InputDecoration(
            labelText: context.l10n.securityKeyOrPassphraseField,
          ),
        ),
        if (_error case final message?) ...[
          const SizedBox(height: WeftSpace.sm),
          // Live, as in [_UnlockPrompt]: a wrong key changes nothing on the
          // screen but this line.
          Semantics(
            liveRegion: true,
            child: Text(
              message,
              textAlign: TextAlign.center,
              style: context.text.bodySmall?.copyWith(
                color: context.colors.error,
              ),
            ),
          ),
        ],
        const SizedBox(height: WeftSpace.lg),
        FilledButton.icon(
          style: verificationButtonStyle,
          onPressed: _busy ? null : _verify,
          icon: _busy
              ? const SizedBox(
                  height: 16,
                  width: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.lock_open_rounded, size: 18),
          label: Text(context.l10n.commonVerify),
        ),
        const SizedBox(height: WeftSpace.sm),
        OutlinedButton(
          style: verificationButtonStyle,
          onPressed: _busy ? null : widget.onBack,
          child: Text(
            widget.otherDevice
                ? context.l10n.unlockWithDevice
                : context.l10n.commonBack,
          ),
        ),
        const SizedBox(height: WeftSpace.lg),
      ],
    );
  }
}

/// The SAS emoji comparison — the step the user actually performs.
class _EmojiCompare extends StatelessWidget {
  const _EmojiCompare({required this.verification});

  final KeyVerification verification;

  @override
  Widget build(BuildContext context) {
    final emojis = verification.sasEmojis;

    return Column(
      children: [
        Text(
          context.l10n.verifyEmojiQuestion,
          textAlign: TextAlign.center,
          style: context.text.bodyMedium,
        ),
        const SizedBox(height: WeftSpace.lg),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: WeftSpace.md,
          runSpacing: WeftSpace.md,
          children: [
            for (final (index, emoji) in emojis.indexed)
              SasEmojiCell(
                emoji: emoji.emoji,
                name: emoji.name,
                index: index,
                total: emojis.length,
              ),
          ],
        ),
        const SizedBox(height: WeftSpace.xl),
        Row(
          children: [
            Expanded(
              child: OutlinedButton(
                style: verificationButtonStyle,
                onPressed: verification.rejectSas,
                child: Text(context.l10n.verifyEmojiNoMatch),
              ),
            ),
            const SizedBox(width: WeftSpace.md),
            Expanded(
              child: FilledButton(
                style: verificationButtonStyle,
                onPressed: verification.acceptSas,
                child: Text(context.l10n.verifyEmojiMatch),
              ),
            ),
          ],
        ),
        const SizedBox(height: WeftSpace.lg),
      ],
    );
  }
}

/// One cell of the SAS comparison: an emoji over the name it goes by.
///
/// Public, and a widget rather than a closure inside [_EmojiCompare], because
/// it is the only way this box is measurable. A [KeyVerification] cannot be
/// built without an `Encryption` and a live client, so the screen around it
/// cannot be pumped in a widget test at all — and SCALE-11 is a question about
/// this box and nothing else.
class SasEmojiCell extends StatelessWidget {
  const SasEmojiCell({
    super.key,
    required this.emoji,
    required this.name,
    required this.index,
    required this.total,
  });

  final String emoji;
  final String name;
  final int index;
  final int total;

  /// The design width at 1.0×, before the text scaler.
  static const double extent = 74;

  @override
  Widget build(BuildContext context) {
    // SCALE-11. The cell holds two runs of real text — a 30dp emoji and a
    // caption — so it is a box around text and scales with it. Left at 74 the
    // caption had 66dp of content width to hold two lines of 22dp type at
    // 2.0×, which ellipsised most of the names the SAS table can produce; the
    // reader is being asked to compare *these words* against another screen,
    // and "screwdri…" is not a word they can compare.
    //
    // Clamped at 1.6× rather than unclamped: the cells sit in a `Wrap` seven
    // across, and past that the row breaks into a column on a phone, which
    // loses the left-to-right order the question depends on.
    final scaler = MediaQuery.textScalerOf(context);
    final width = extent * (scaler.scale(extent) / extent).clamp(1.0, 1.6);

    return Semantics(
      container: true,
      // Position and name as one node. Seven emoji and seven captions were
      // fourteen nodes, and the *order* is half of what the user is being
      // asked to check — "do these appear, in this order" is a question a
      // reader could not answer.
      label: context.l10n.verifyEmojiCell(index + 1, total, name),
      excludeSemantics: true,
      child: Container(
        width: width,
        padding: const EdgeInsets.symmetric(
          vertical: WeftSpace.sm,
          horizontal: WeftSpace.xs,
        ),
        decoration: BoxDecoration(
          color: context.colors.surfaceContainerHigh,
          borderRadius: WeftRadius.allMd,
        ),
        child: Column(
          children: [
            Text(emoji, style: const TextStyle(fontSize: 30)),
            const SizedBox(height: WeftSpace.xs),
            Text(
              name,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: context.text.labelSmall,
            ),
          ],
        ),
      ),
    );
  }
}

class _Waiting extends StatelessWidget {
  const _Waiting({required this.message, this.icon});

  final String message;

  /// Shown instead of the spinner when the wait is for the *other* device to
  /// act and this side has already succeeded — a spinner there reads as
  /// "something might still go wrong here", which is no longer true.
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: WeftSpace.lg),
      child: Column(
        children: [
          if (icon case final icon?)
            Icon(icon, size: 32, color: context.palette.online)
          else
            const SizedBox(
              height: 22,
              width: 22,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          const SizedBox(height: WeftSpace.md),
          Text(
            message,
            textAlign: TextAlign.center,
            style: context.text.bodySmall,
          ),
        ],
      ),
    );
  }
}

class _Prompt extends StatelessWidget {
  const _Prompt({
    required this.message,
    required this.confirmLabel,
    required this.onConfirm,
    required this.onReject,
    this.rejectLabel,
  });

  final String message;
  final String confirmLabel;
  final String? rejectLabel;
  final VoidCallback onConfirm;
  final VoidCallback onReject;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Text(message, textAlign: TextAlign.center),
        const SizedBox(height: WeftSpace.lg),
        Row(
          children: [
            Expanded(
              child: OutlinedButton(
                style: verificationButtonStyle,
                onPressed: onReject,
                child: Text(rejectLabel ?? context.l10n.verifyReject),
              ),
            ),
            const SizedBox(width: WeftSpace.md),
            Expanded(
              child: FilledButton(
                style: verificationButtonStyle,
                onPressed: onConfirm,
                child: Text(confirmLabel),
              ),
            ),
          ],
        ),
        const SizedBox(height: WeftSpace.lg),
      ],
    );
  }
}

class _Result extends StatelessWidget {
  const _Result({
    required this.icon,
    required this.message,
    required this.onDone,
    required this.success,
    this.onRetry,
  });

  final IconData icon;
  final String message;
  final VoidCallback onDone;
  final bool success;

  /// Offered under a failure, above the way out.
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Icon(
          icon,
          size: 40,
          color: success ? context.palette.online : context.colors.error,
        ),
        const SizedBox(height: WeftSpace.md),
        Text(message, textAlign: TextAlign.center),
        const SizedBox(height: WeftSpace.lg),
        if (onRetry case final retry?) ...[
          FilledButton(
            style: verificationButtonStyle,
            onPressed: retry,
            child: Text(context.l10n.commonRetry),
          ),
          const SizedBox(height: WeftSpace.sm),
          OutlinedButton(
            style: verificationButtonStyle,
            onPressed: onDone,
            child: Text(context.l10n.commonContinue),
          ),
        ] else
          FilledButton(
            style: verificationButtonStyle,
            onPressed: onDone,
            child: Text(context.l10n.commonContinue),
          ),
        const SizedBox(height: WeftSpace.lg),
      ],
    );
  }
}

/// Where the verification has got to, in one sentence.
///
/// Public so the announcement and any future banner say the same thing: this
/// flow has nine states, several of which look almost identical on screen, and
/// two descriptions of the same step is how a user ends up comparing emoji they
/// were told to scan.
String verificationStateLabel(AppL10n l10n, KeyVerificationState state) =>
    switch (state) {
      KeyVerificationState.askAccept => l10n.verifyAskAccept,
      KeyVerificationState.waitingAccept => l10n.verifyWaitingAccept,
      KeyVerificationState.askChoice => l10n.verifyChooseHow,
      KeyVerificationState.askSSSS => l10n.securityEnterKeyOrPassphrase,
      KeyVerificationState.askSas ||
      KeyVerificationState.waitingSas => l10n.verifyEmojiQuestion,
      KeyVerificationState.showQRSuccess => l10n.verifyQrSuccess,
      KeyVerificationState.confirmQRScan => l10n.verifyConfirmQrScan,
      KeyVerificationState.done => l10n.verifyDone,
      KeyVerificationState.error => l10n.verifyFailed,
    };

/// The size of every button in this flow.
///
/// The desktop theme draws a button at the platform's 24pt push-button size,
/// which suits a toolbar but left these full-width, one-per-row buttons with
/// the label touching the edges. This flow is a handful of large choices on an
/// otherwise empty screen, so they get a comfortable height on every platform
/// (40pt on the desktop, after its compact density).
const ButtonStyle verificationButtonStyle = ButtonStyle(
  minimumSize: WidgetStatePropertyAll(Size(0, 44)),
  padding: WidgetStatePropertyAll(
    EdgeInsets.symmetric(horizontal: WeftSpace.lg, vertical: WeftSpace.sm),
  ),
);
