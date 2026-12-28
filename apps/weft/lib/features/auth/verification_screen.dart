import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_matrix/weft_matrix.dart';

import '../../app/a11y.dart';
import '../../app/account_keys_setup.dart';
import '../../app/device_unlock_providers.dart';
import '../../app/first_start_page.dart';
import '../../app/localisation.dart';
import '../../app/recovery_keys.dart';
import '../../app/session_providers.dart';
import '../../app/text_prompt_dialog.dart';
import '../components/qr_card.dart';
import '../components/qr_scanner.dart';
import 'login_look.dart';
import '../../app/secret_on_screen.dart';

/// Confirms a device: this one, so that the account's older messages open on
/// it, or another one of the user's.
///
/// For this device it is a question only somebody with older messages can
/// answer: one page with the ways there are, in the look of the sign-in, and
/// what they need to know on the page where they need it. An account without
/// keys is offered to set them up instead; asking it for a key it never had
/// was a dead end.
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

  /// How long the page about a success stays before it goes on by itself.
  static const Duration successStays = Duration(seconds: 3);

  /// The same while a screen reader is on, which first has to read it.
  static const Duration successStaysRead = Duration(seconds: 8);

  /// The same while the other device has still to hand over the keys: there is
  /// more to read then, and something to do.
  static const Duration waitingStays = Duration(seconds: 12);
  static const Duration waitingStaysRead = Duration(seconds: 20);

  /// How long to wait before saying what may keep the other device.
  static const Duration quietWait = Duration(seconds: 30);

  @override
  ConsumerState<VerificationScreen> createState() => _VerificationScreenState();
}

/// The pages of this flow. Those in between come from the verification.
enum _Page { start, device, key, failed, settingUp, keysMade, done }

/// Why a step did not work, and what trying again means.
typedef _Failure = ({String title, String message, VoidCallback? retry});

class _VerificationScreenState extends ConsumerState<VerificationScreen> {
  /// Below the theme of these pages, for what opens over them.
  BuildContext? _inside;

  KeyVerification? _verification;
  _Failure? _failure;
  bool _starting = false;

  /// Whether the user chose to type their recovery key rather than bring in
  /// another device.
  bool _usingRecoveryKey = false;

  /// A key is being tried, and what was wrong with the last one.
  bool _tryingKey = false;
  String? _keyError;

  /// The recovery key fitted; only going on is left.
  bool _keyAccepted = false;

  /// The other device and this one confirmed each other.
  bool _confirmed = false;

  /// Whether new keys are being made, and whether they were.
  bool _makingKeys = false;
  bool _keysMade = false;

  /// Whether the other device has been quiet for a while.
  bool _quiet = false;
  Timer? _quietTimer;

  Timer? _goOn;
  bool _left = false;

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
    _goOn?.cancel();
    _drop();
    super.dispose();
  }

  void _leave() {
    if (_left) return;
    _left = true;
    widget.onContinue();
  }

  /// Leaves the page about a success after a moment, unless something else is
  /// open over it by then.
  void _goOnSoon() {
    final read = MediaQuery.accessibleNavigationOf(context);
    _goOn?.cancel();
    _goOn = Timer(
      switch (ref.read(unlockWaitingProvider)) {
        true when read => VerificationScreen.waitingStaysRead,
        true => VerificationScreen.waitingStays,
        false when read => VerificationScreen.successStaysRead,
        false => VerificationScreen.successStays,
      },
      () {
        if (!mounted) return;
        if (ModalRoute.of(context)?.isCurrent ?? true) {
          _leave();
        } else {
          _goOnSoon();
        }
      },
    );
  }

  /// What the page about a success says. The older messages only open once the
  /// other device has handed over the keys.
  String _successText(AppL10n l10n, {required bool waiting}) => waiting
      ? '${l10n.unlockWaitingTitle}. ${l10n.unlockWaitingBody}'
      : _aboutThisDevice
      ? l10n.verifyDone
      : l10n.verifyDoneBoth;

  /// The keys arrived while the page about the success was up, or it turned
  /// out that they are still to come: says so, and leaves time to read it.
  void _waitingChanged(bool waiting) {
    if (_page != _Page.done || _left) return;
    _goOnSoon();
    announce(context, _successText(context.l10n, waiting: waiting));
  }

  /// Wires [verification] into this screen — ours or the other side's.
  ///
  /// Its `onUpdate` belongs to the session from here on, which writes down
  /// what the steps prove. It is never set or cleared here, not even when this
  /// screen lets go of the verification.
  void _attach(KeyVerification verification) {
    ref.read(matrixSessionProvider).followVerification(verification, () {
      // Whatever the other device does once this is through changes nothing
      // here, nor do the last steps of one this screen has let go of.
      if (!mounted || _confirmed || !identical(verification, _verification)) {
        return;
      }
      setState(() {});
      // Every step of this flow replaces the body with a different one, and
      // several of the transitions are driven by the *other* device rather
      // than by anything the user here did. Without this, a screen-reader
      // user watching for emoji to compare is given a page that quietly
      // became the emoji page while they were still on the previous one.
      final next = verification.state;
      if (next == _announcedState) return;
      _announcedState = next;
      if (next == KeyVerificationState.done) {
        _confirmed = true;
        _goOnSoon();
      }
      announce(
        context,
        next == KeyVerificationState.done
            ? _successText(
                context.l10n,
                waiting: ref.read(unlockWaitingProvider),
              )
            : verificationStateLabel(context.l10n, next),
      );
    });
    _verification = verification;
    _quiet = false;
    _quietTimer?.cancel();
    _quietTimer = Timer(VerificationScreen.quietWait, () {
      if (mounted) setState(() => _quiet = true);
    });
  }

  /// Lets go of a verification that is over or no longer wanted.
  ///
  /// A request nobody has answered is withdrawn: left open, a device that
  /// accepts it later would be talking to a screen that has moved on.
  void _drop() {
    final verification = _verification;
    _quietTimer?.cancel();
    _verification = null;
    if (verification != null) leaveVerification(verification);
    _announcedState = null;
  }

  Future<void> _start() async {
    if (_starting) return;
    final l10n = context.l10n;
    setState(() {
      _drop();
      _starting = true;
      _failure = null;
    });
    try {
      final verification = await ref
          .read(matrixSessionProvider)
          .startVerification(deviceId: widget.deviceId);
      if (!mounted) {
        unawaited(verification?.cancel());
        return;
      }
      setState(() {
        if (verification == null) {
          _fail(
            widget.deviceId == null
                ? l10n.unlockNoDevice
                : l10n.unlockNoDeviceKeys,
            retry: _start,
          );
        } else {
          _attach(verification);
        }
      });
    } on Object catch (error) {
      debugPrint('weft: verification not started: ${error.runtimeType}');
      if (mounted) setState(() => _fail(l10n.unlockFailed, retry: _start));
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  void _fail(String message, {VoidCallback? retry}) {
    _failure = (
      title: context.l10n.verifyNotYetTitle,
      message: message,
      retry: retry,
    );
    announce(context, message);
  }

  /// Swaps the device flow for the recovery-key field.
  void _useRecoveryKey() {
    setState(() {
      _drop();
      _failure = null;
      _keyError = null;
      _usingRecoveryKey = true;
    });
  }

  /// Back to the page with the ways there are.
  void _toStart() => setState(() {
    _drop();
    _failure = null;
    _usingRecoveryKey = false;
  });

  /// The step last spoken, so a rebuild that changes nothing stays quiet.
  KeyVerificationState? _announcedState;

  /// Reads the other device's code and hands its bytes to the SDK.
  ///
  /// The scan is the whole of this side's contribution: `verifyQrData` checks
  /// the keys inside the payload against what we already hold, so a code from
  /// the wrong device fails here rather than after a user has confirmed
  /// something.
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
      if (!mounted) return;
      setState(
        () => _fail(
          context.l10n.unlockFailed,
          retry: widget.incoming == null ? _start : null,
        ),
      );
    }
  }

  /// Confirms this device with the account's recovery key, no other device
  /// needed.
  Future<void> _restore(String input) => _tryKey(input, () async {
    await ref.read(keyBackupProvider).restore(input);
    if (!mounted) return;
    _keyAccepted = true;
    _goOnSoon();
    announce(
      context,
      _successText(context.l10n, waiting: ref.read(unlockWaitingProvider)),
    );
  });

  /// Unlocks the keys that sign the other device.
  Future<void> _unlockSigning(KeyVerification verification, String input) =>
      _tryKey(input, () async {
        try {
          await verification.openSSSS(keyOrPassphrase: input);
        } on Object {
          // The SDK throws several unrelated types for a key that does not
          // work, and none of their messages is fit to show.
          throw const KeyBackupException.of(KeyBackupProblem.wrongKey);
        }
      });

  Future<void> _tryKey(String input, Future<void> Function() use) async {
    final l10n = context.l10n;
    if (input.isEmpty) {
      setState(() => _keyError = l10n.securityEnterKeyOrPassphrase);
      return;
    }
    setState(() {
      _tryingKey = true;
      _keyError = null;
    });
    try {
      await use();
    } on Object catch (error) {
      _keyError = error is KeyBackupException
          ? keyErrorText(l10n, error)
          : l10n.unlockFailed;
    } finally {
      if (mounted) setState(() => _tryingKey = false);
    }
  }

  /// Says what stays closed until it is done, and goes on without it.
  ///
  /// [orNewKeys] adds the way for somebody with neither another device nor
  /// the key.
  Future<void> _later({required bool orNewKeys}) async {
    final choice = await showModalBottomSheet<_LaterChoice>(
      context: _inside ?? context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _LaterSheet(orNewKeys: orNewKeys),
    );
    if (!mounted || choice == null) return;
    switch (choice) {
      case _LaterChoice.later:
        _leave();
      case _LaterChoice.neither:
        await _startOver();
    }
  }

  /// For somebody with neither another device nor the key: says what is lost
  /// and replaces the keys only on a clear yes.
  Future<void> _startOver() async {
    final l10n = context.l10n;
    final confirmed = await showDialog<bool>(
      context: _inside ?? context,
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
      _drop();
      _makingKeys = true;
      _failure = null;
      _usingRecoveryKey = false;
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
      if (!mounted) return;
      setState(
        () => _fail(
          keyErrorText(context.l10n, error),
          // Replacing keys is asked about again each time.
          retry: replaceExisting
              ? _startOver
              : () => _makeKeys(replaceExisting: false),
        ),
      );
    } finally {
      session.onPasswordStage = null;
      if (mounted) setState(() => _makingKeys = false);
    }
  }

  Future<String?> _askPassword() async => mounted
      ? showDialog<String>(
          context: _inside ?? context,
          builder: (_) => TextPromptDialog(
            title: context.l10n.devicesConfirmItIsYouTitle,
            message: context.l10n.devicesConfirmItIsYouMessage,
            fieldLabel: context.l10n.devicesPasswordField,
            confirmLabel: context.l10n.commonConfirm,
            obscure: true,
          ),
        )
      : null;

  _Page get _page {
    if (_keysMade) return _Page.keysMade;
    if (_keyAccepted || _confirmed) return _Page.done;
    if (_makingKeys) return _Page.settingUp;
    if (_failure != null) return _Page.failed;
    if (_usingRecoveryKey) return _Page.key;
    return switch (_verification?.state) {
      null => _Page.start,
      KeyVerificationState.error => _Page.failed,
      _ => _Page.device,
    };
  }

  @override
  Widget build(BuildContext context) {
    if (widget.skipWhenReady && _aboutThisDevice) {
      ref.listen(accountKeysProvider, (_, next) {
        final started = _page != _Page.start || _starting;
        if (next.value?.state == AccountKeysState.ready && !started) _leave();
      });
    }
    ref.listen(unlockWaitingProvider, (_, next) => _waitingChanged(next));
    // Until the server has said which ways there are, both are offered.
    final keys = _aboutThisDevice
        ? ref.watch(accountKeysProvider).value ?? AccountKeys.unknown
        : AccountKeys.unknown;
    final page = _page;
    final deeper = switch (page) {
      _Page.device
          when _verification?.state == KeyVerificationState.showQRSuccess =>
        false,
      _Page.device || _Page.key || _Page.failed => widget.incoming == null,
      _ => false,
    };
    final back = deeper && !_tryingKey ? _toStart : null;
    return LoginPages(
      page: switch (_verification?.state) {
        // One page with an answer in between.
        KeyVerificationState.waitingSas when page == _Page.device =>
          KeyVerificationState.askSas,
        final state? when page == _Page.device => state,
        _ => page,
      },
      onBack: back,
      builder: (context) {
        _inside = context;
        // On the first page the arrow leaves, where there is a page below.
        final leaves =
            !_tryingKey &&
            switch (page) {
              _Page.done || _Page.keysMade || _Page.settingUp => false,
              _ => Navigator.of(context).canPop(),
            };
        return _content(
          context,
          page,
          keys,
          back ??
              (leaves
                  ? () => unawaited(Navigator.of(context).maybePop())
                  : null),
        );
      },
    );
  }

  Widget _content(
    BuildContext context,
    _Page page,
    AccountKeys keys,
    VoidCallback? onBack,
  ) {
    final l10n = context.l10n;
    final nothingYet =
        keys.state == AccountKeysState.none ||
        keys.state == AccountKeysState.unfinished;
    final known = keys.state == AccountKeysState.locked && keys.needsAnswer;
    final hasKey = _aboutThisDevice && (!known || keys.hasRecoveryKey);
    final hasDevice = !known || keys.hasOtherDevices;

    // The way out without an answer.
    final later = _aboutThisDevice && !nothingYet
        ? _Quiet(
            l10n.unlockLater,
            onPressed: _tryingKey
                ? null
                : () => unawaited(_later(orNewKeys: known)),
          )
        : _Quiet(
            _aboutThisDevice ? l10n.unlockLater : l10n.commonNotNow,
            onPressed: _tryingKey ? null : _leave,
          );

    switch (page) {
      case _Page.start when !_aboutThisDevice:
        return LoginFormPage(
          title: l10n.verifyNamedDeviceTitle(widget.deviceId!),
          onBack: onBack,
          footer: [later],
          children: [
            _Words(l10n.verifyOtherDeviceBody),
            const SizedBox(height: WeftSpace.xl),
            LoginMainButton(
              onPressed: _starting ? null : _start,
              child: BusyLabel(l10n.verifyStart, busy: _starting),
            ),
          ],
        );

      case _Page.start when nothingYet:
        return LoginPicturePage(
          top: LoginTopBar(onBack: onBack),
          picture: const LoginChats.locked(unlocked: false),
          title: l10n.unlockSetUpTitle,
          lead: l10n.unlockSetUpBody,
          actions: [
            LoginLightButton(
              l10n.unlockSetUpTitle,
              onPressed: () => _makeKeys(replaceExisting: false),
            ),
          ],
          foot: _Quiet(l10n.unlockLater, light: true, onPressed: _leave),
        );

      case _Page.start:
        return LoginPicturePage(
          top: LoginTopBar(onBack: onBack),
          picture: const LoginChats.locked(unlocked: false),
          title: l10n.unlockTitle,
          lead: l10n.unlockBody,
          actions: [
            if (hasDevice)
              LoginLightButton(
                l10n.unlockWithDevice,
                busy: _starting,
                onPressed: _starting ? null : _start,
              ),
            if (hasKey && hasDevice)
              LoginOutlineButton(
                l10n.unlockWithKey,
                onPressed: _starting ? null : _useRecoveryKey,
              )
            else if (hasKey)
              LoginLightButton(l10n.unlockWithKey, onPressed: _useRecoveryKey),
          ],
          foot: _Quiet(
            l10n.unlockLater,
            light: true,
            onPressed: _starting
                ? null
                : () => unawaited(_later(orNewKeys: known)),
          ),
        );

      case _Page.key:
        return _KeyPage(
          title: l10n.unlockKeyTitle,
          help: l10n.unlockWithKeyHint,
          error: _keyError,
          busy: _tryingKey,
          onEdited: _edited,
          onKey: _restore,
          onBack: onBack,
          other: hasDevice
              ? (label: l10n.unlockWithDevice, onPressed: _start)
              : null,
          footer: later,
        );

      case _Page.device:
        return _step(
          context,
          _verification!,
          onBack: onBack,
          later: later,
          hasKey: hasKey,
        );

      case _Page.failed:
        final failure = _failure ?? _ended(l10n, _verification!);
        return LoginFormPage(
          title: failure.title,
          onBack: onBack,
          footer: [if (failure.retry != null) later],
          children: [
            const _Mark(Icons.priority_high_rounded, failed: true),
            _Words(failure.message, centre: true),
            const SizedBox(height: WeftSpace.xl),
            if (failure.retry case final retry?)
              LoginMainButton(
                onPressed: _starting ? null : retry,
                child: BusyLabel(l10n.commonRetry, busy: _starting),
              )
            else
              LoginMainButton(
                onPressed: _leave,
                child: Text(l10n.commonContinue),
              ),
            if (hasKey && !nothingYet) ...[
              const SizedBox(height: WeftSpace.md),
              LoginOtherButton(
                l10n.unlockWithKey,
                onPressed: _starting ? null : _useRecoveryKey,
              ),
            ],
          ],
        );

      case _Page.settingUp:
        return LoginFormPage(
          title: l10n.unlockSetUpTitle,
          footer: const [],
          children: const [_Mark(Icons.key_rounded, waiting: true)],
        );

      case _Page.done when ref.watch(unlockWaitingProvider):
        return LoginPicturePage(
          top: const LoginTopBar(onBack: null),
          picture: const LoginChats.locked(unlocked: false),
          title: l10n.unlockWaitingTitle,
          lead: l10n.unlockWaitingBody,
          actions: [LoginLightButton(l10n.commonContinue, onPressed: _leave)],
        );

      case _Page.keysMade || _Page.done:
        return LoginPicturePage(
          top: const LoginTopBar(onBack: null),
          picture: const LoginChats.locked(unlocked: true),
          title: l10n.verifyDoneTitle,
          lead: page == _Page.keysMade
              ? l10n.unlockKeysMade
              : _successText(l10n, waiting: false),
          actions: [LoginLightButton(l10n.commonContinue, onPressed: _leave)],
        );
    }
  }

  void _edited() {
    if (_keyError != null) setState(() => _keyError = null);
  }

  /// Why a verification is over without a result.
  _Failure _ended(AppL10n l10n, KeyVerification verification) {
    final (title, message) = switch (verificationFailure(
      verification.canceledCode,
    )) {
      VerificationFailure.cancelled => (
        l10n.verifyNotYetTitle,
        l10n.verifyCancelled,
      ),
      VerificationFailure.timedOut => (
        l10n.verifyNoAnswerTitle,
        l10n.verifyTimedOut,
      ),
      VerificationFailure.mismatch => (
        l10n.verifyMismatchTitle,
        l10n.verifyMismatch,
      ),
      VerificationFailure.other => (l10n.verifyNotYetTitle, l10n.verifyFailed),
    };
    return (
      title: title,
      message: message,
      // An incoming request is the other device's to repeat, so there the
      // result offers just the way out.
      retry: widget.incoming == null ? _start : null,
    );
  }

  /// Whichever step the verification is currently at.
  Widget _step(
    BuildContext context,
    KeyVerification verification, {
    required VoidCallback? onBack,
    required Widget later,
    required bool hasKey,
  }) {
    final l10n = context.l10n;
    switch (verification.state) {
      case KeyVerificationState.askAccept:
        return _QuestionPage(
          title: l10n.verifyAskTitle,
          icon: Icons.devices_rounded,
          question: l10n.verifyAskAccept,
          yes: l10n.commonAccept,
          no: l10n.verifyReject,
          onYes: verification.acceptVerification,
          onNo: verification.rejectVerification,
          onBack: onBack,
        );

      case KeyVerificationState.askChoice:
        return _ChoicePage(
          verification: verification,
          canScan: ref.read(qrScannerProvider).available,
          onScan: () => _scan(verification),
          onBack: onBack,
        );

      // Cross-signing exists but its secrets are not on this device, so there
      // is nothing here to sign the other device *with* until the recovery key
      // unlocks them.
      case KeyVerificationState.askSSSS:
        return _KeyPage(
          title: l10n.unlockKeyTitle,
          lead: l10n.verifyUnlockBody,
          help: l10n.unlockWithKeyHint,
          error: _keyError,
          busy: _tryingKey,
          onEdited: _edited,
          onKey: (input) => _unlockSigning(verification, input),
          onBack: onBack,
          // Skipping still verifies the two devices against each other; what
          // it gives up is signing them into the account's chain of trust.
          other: (
            label: l10n.verifyContinueWithoutKey,
            onPressed: () => unawaited(verification.openSSSS(skip: true)),
          ),
        );

      case KeyVerificationState.askSas || KeyVerificationState.waitingSas:
        return _EmojiPage(verification: verification, onBack: onBack);

      // They scanned ours. Confirming is a statement about the physical world,
      // so the question names what to look at rather than asking for a yes.
      case KeyVerificationState.confirmQRScan:
        return _QuestionPage(
          title: l10n.verifyAlmostTitle,
          icon: Icons.qr_code_scanner_rounded,
          question: l10n.verifyConfirmQrScan,
          yes: l10n.verifyYesItIs,
          no: l10n.verifyNoItIsNot,
          onYes: verification.acceptQRScanConfirmation,
          // The spec has no "no" for this step but a cancel. Rejecting would
          // be ignored here: the last step was their start, not a request.
          onNo: () => verification.cancel('m.user'),
          onBack: onBack,
        );

      // We scanned their code and it checked out. They still have to confirm
      // they can see that, which is what stops a code photographed over
      // somebody's shoulder from verifying itself.
      case KeyVerificationState.showQRSuccess:
        return LoginFormPage(
          title: l10n.verifyAlmostTitle,
          onBack: onBack,
          footer: const [],
          children: [
            const _Mark(Icons.check_rounded, waiting: true),
            _Words(l10n.verifyQrSuccess, centre: true),
          ],
        );

      case KeyVerificationState.waitingAccept ||
          KeyVerificationState.done ||
          KeyVerificationState.error:
        return LoginFormPage(
          title: l10n.verifyWaitingTitle,
          onBack: onBack,
          footer: [later],
          children: [
            const _Mark(Icons.devices_rounded, waiting: true),
            Semantics(
              liveRegion: true,
              child: _Words(
                _quiet ? l10n.verifyQuiet : l10n.unlockWithDeviceHint,
                centre: true,
              ),
            ),
            if (hasKey) ...[
              const SizedBox(height: WeftSpace.xl),
              LoginOtherButton(l10n.unlockWithKey, onPressed: _useRecoveryKey),
            ],
          ],
        );
    }
  }
}

/// What is said on the sheet, in the size of the sign-in pages.
class _Words extends StatelessWidget {
  const _Words(this.text, {this.centre = false});

  final String text;
  final bool centre;

  @override
  Widget build(BuildContext context) => Text(
    text,
    textAlign: centre ? TextAlign.center : null,
    style: context.text.bodyLarge?.copyWith(
      color: context.colors.onSurface,
      height: 1.4,
    ),
  );
}

/// A way on in plain text.
class _Quiet extends StatelessWidget {
  const _Quiet(this.label, {required this.onPressed, this.light = false});

  final String label;
  final VoidCallback? onPressed;

  /// On the colours instead of on the sheet.
  final bool light;

  @override
  Widget build(BuildContext context) => Center(
    child: TextButton(
      style: TextButton.styleFrom(
        foregroundColor: light ? Colors.white : null,
        minimumSize: const Size(88, kMinInteractiveDimension),
        textStyle: context.text.titleMedium?.copyWith(
          fontWeight: FontWeight.w600,
        ),
      ),
      onPressed: onPressed,
      child: Text(label, textAlign: TextAlign.center),
    ),
  );
}

/// The one sign of a step, with a ring around it while something else has to
/// answer.
class _Mark extends StatelessWidget {
  const _Mark(this.icon, {this.waiting = false, this.failed = false});

  final IconData icon;
  final bool waiting;
  final bool failed;

  static const double _size = 88;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.only(bottom: WeftSpace.xl),
      child: Center(
        child: SizedBox.square(
          dimension: _size + (waiting ? 2 * WeftSpace.sm : 0),
          child: Stack(
            fit: StackFit.expand,
            children: [
              Container(
                margin: EdgeInsets.all(waiting ? WeftSpace.sm : 0),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: failed
                      ? colors.errorContainer
                      : colors.primaryContainer,
                ),
                child: Icon(
                  icon,
                  size: 40,
                  color: failed
                      ? colors.onErrorContainer
                      : colors.onPrimaryContainer,
                ),
              ),
              if (waiting)
                CircularProgressIndicator(
                  strokeWidth: 3,
                  semanticsLabel: context.l10n.loginWorking,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Something only a look at the other device can answer.
class _QuestionPage extends StatelessWidget {
  const _QuestionPage({
    required this.title,
    required this.icon,
    required this.question,
    required this.yes,
    required this.no,
    required this.onYes,
    required this.onNo,
    required this.onBack,
  });

  final String title;
  final IconData icon;
  final String question;
  final String yes;
  final String no;
  final VoidCallback onYes;
  final VoidCallback onNo;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) => LoginFormPage(
    title: title,
    onBack: onBack,
    footer: const [],
    children: [
      _Mark(icon),
      _Words(question, centre: true),
      const SizedBox(height: WeftSpace.xl),
      LoginMainButton(
        onPressed: onYes,
        child: Text(yes, textAlign: TextAlign.center),
      ),
      const SizedBox(height: WeftSpace.md),
      LoginOtherButton(no, onPressed: onNo),
    ],
  );
}

/// Both sides are ready and the user picks how to prove it is them.
///
/// The QR code is rendered rather than offered behind a button: showing it
/// sends nothing, costs nothing, and is the option that works when only one of
/// the two devices has a camera — which is the usual case, since one of them is
/// generally a laptop.
class _ChoicePage extends StatelessWidget {
  const _ChoicePage({
    required this.verification,
    required this.canScan,
    required this.onScan,
    required this.onBack,
  });

  final KeyVerification verification;

  /// Whether this build can read a code off another screen.
  final bool canScan;
  final VoidCallback onScan;
  final VoidCallback? onBack;

  static const double _code = 200;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final choices = verificationChoices(verification.possibleMethods);
    final qrBytes = verificationQrBytes(verification);
    final showQr =
        choices.contains(VerificationChoice.showQr) && qrBytes != null;
    final scanQr = choices.contains(VerificationChoice.scanQr);
    final scans = scanQr && canScan;
    final emoji = choices.contains(VerificationChoice.emoji);
    void compare() =>
        unawaited(chooseVerification(verification, VerificationChoice.emoji));

    return LoginFormPage(
      title: showQr || scans ? l10n.verifyScanTitle : l10n.verifyCompareEmoji,
      onBack: onBack,
      footer: const [],
      children: [
        if (showQr) ...[
          _Words(l10n.verifyScanThis, centre: true),
          const SizedBox(height: WeftSpace.md),
          // There is no text version to point at: the payload is two keys and
          // a shared secret in bytes. The label names the way that works
          // without a camera.
          Center(
            // The code cannot say its own height, which the sheet asks for.
            child: SizedBox.square(
              dimension: _code + 2 * WeftSpace.md,
              child: QrCard.bytes(
                qrBytes,
                size: _code,
                semanticsLabel: l10n.verifyQrSemantics,
              ),
            ),
          ),
          const SizedBox(height: WeftSpace.lg),
        ] else if (scans) ...[
          const _Mark(Icons.qr_code_scanner_rounded),
          _Words(l10n.verifyScanHint, centre: true),
          const SizedBox(height: WeftSpace.xl),
        ] else ...[
          const _Mark(Icons.emoji_emotions_outlined),
          _Words(l10n.verifyEmojiLead, centre: true),
          const SizedBox(height: WeftSpace.xl),
        ],
        if (scans) ...[
          LoginMainButton(
            onPressed: onScan,
            child: Text(l10n.verifyScanOther, textAlign: TextAlign.center),
          ),
          const SizedBox(height: WeftSpace.md),
        ],
        if (emoji)
          if (showQr || scans)
            LoginOtherButton(l10n.verifyCompareEmojiInstead, onPressed: compare)
          else
            LoginMainButton(
              onPressed: compare,
              child: Text(l10n.verifyCompareEmoji, textAlign: TextAlign.center),
            )
        else if (scanQr && !canScan)
          _Words(l10n.verifyNoCamera, centre: true),
      ],
    );
  }
}

/// The SAS emoji comparison — the step the user actually performs. The emoji
/// stay up after the answer here, for whoever still has to answer over there.
class _EmojiPage extends StatelessWidget {
  const _EmojiPage({required this.verification, required this.onBack});

  final KeyVerification verification;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final emojis = verification.sasEmojis;
    final answered = verification.state == KeyVerificationState.waitingSas;
    return LoginFormPage(
      title: l10n.verifyCompareEmoji,
      onBack: onBack,
      footer: const [],
      children: [
        _Words(
          answered ? l10n.verifyNowOther : l10n.verifyEmojiQuestion,
          centre: true,
        ),
        const SizedBox(height: WeftSpace.lg),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: WeftSpace.sm,
          runSpacing: WeftSpace.sm,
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
        if (answered)
          Center(
            child: CircularProgressIndicator(semanticsLabel: l10n.loginWorking),
          )
        else ...[
          LoginMainButton(
            onPressed: verification.acceptSas,
            child: Text(l10n.verifyEmojiMatch, textAlign: TextAlign.center),
          ),
          const SizedBox(height: WeftSpace.md),
          LoginOtherButton(
            l10n.verifyEmojiNoMatch,
            onPressed: verification.rejectSas,
          ),
        ],
      ],
    );
  }
}

/// Where the recovery key is typed, with what it is and where to find it.
class _KeyPage extends StatefulWidget {
  const _KeyPage({
    required this.title,
    required this.help,
    required this.error,
    required this.busy,
    required this.onEdited,
    required this.onKey,
    required this.onBack,
    required this.other,
    this.lead,
    this.footer,
  });

  final String title;
  final String? lead;
  final String help;
  final String? error;
  final bool busy;
  final VoidCallback onEdited;
  final ValueChanged<String> onKey;
  final VoidCallback? onBack;

  /// Another way on, under the main button.
  final ({String label, VoidCallback onPressed})? other;
  final Widget? footer;

  @override
  State<_KeyPage> createState() => _KeyPageState();
}

/// Owns the controller, so that it lives as long as the field that reads it.
class _KeyPageState extends State<_KeyPage> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _use() => widget.onKey(_controller.text.trim());

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final busy = widget.busy;
    return SecretOnScreen(
      child: LoginFormPage(
        title: widget.title,
        onBack: widget.onBack,
        footer: [?widget.footer],
        children: [
          if (widget.lead case final lead?) ...[
            _Words(lead),
            const SizedBox(height: WeftSpace.lg),
          ],
          // Not focused by itself: the keyboard would cover where to find the
          // key.
          TextField(
            controller: _controller,
            inputFormatters: const [TabMovesFocusFormatter()],
            enabled: !busy,
            autocorrect: false,
            enableSuggestions: false,
            textInputAction: TextInputAction.done,
            onChanged: (_) => widget.onEdited(),
            onSubmitted: (_) => _use(),
            decoration: loginFieldDecoration(
              context,
              label: l10n.securityKeyOrPassphraseField,
              error: widget.error,
            ),
          ),
          const SizedBox(height: WeftSpace.lg),
          LoginMainButton(
            onPressed: busy ? null : _use,
            child: BusyLabel(l10n.verifyUnlock, busy: busy),
          ),
          if (widget.other case final other?) ...[
            const SizedBox(height: WeftSpace.md),
            LoginOtherButton(
              other.label,
              onPressed: busy ? null : other.onPressed,
            ),
          ],
          const SizedBox(height: WeftSpace.xl),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                Icons.key_rounded,
                size: 20,
                color: context.colors.onSurfaceVariant,
              ),
              const SizedBox(width: WeftSpace.md),
              Expanded(
                child: Text(
                  widget.help,
                  style: context.text.bodyMedium?.copyWith(
                    color: context.colors.onSurfaceVariant,
                    height: 1.4,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

enum _LaterChoice { later, neither }

/// What stays closed until the older messages are unlocked, and where to do
/// it, before somebody goes on without them.
class _LaterSheet extends StatelessWidget {
  const _LaterSheet({required this.orNewKeys});

  final bool orNewKeys;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsetsDirectional.fromSTEB(
          WeftSpace.xl,
          0,
          WeftSpace.xl,
          WeftSpace.md,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              header: true,
              child: Text(
                l10n.unlockLaterTitle,
                style: context.text.titleLarge?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(height: WeftSpace.md),
            _Words(l10n.unlockLaterHint),
            const SizedBox(height: WeftSpace.xl),
            LoginMainButton(
              onPressed: () => Navigator.of(context).pop(_LaterChoice.later),
              child: Text(l10n.unlockLaterAction, textAlign: TextAlign.center),
            ),
            if (orNewKeys) ...[
              const SizedBox(height: WeftSpace.xs),
              _Quiet(
                l10n.unlockNeither,
                onPressed: () =>
                    Navigator.of(context).pop(_LaterChoice.neither),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// One cell of the SAS comparison: an emoji over the name it goes by.
///
/// Public so that this box can be measured on its own (SCALE-11), and so that
/// the end-to-end tests can read the names off the screen.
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
              // Set tight, so that the longest names keep to one line.
              style: context.text.labelSmall?.copyWith(letterSpacing: 0),
            ),
          ],
        ),
      ),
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
      KeyVerificationState.askSas => l10n.verifyEmojiQuestion,
      KeyVerificationState.waitingSas => l10n.verifyNowOther,
      KeyVerificationState.showQRSuccess => l10n.verifyQrSuccess,
      KeyVerificationState.confirmQRScan => l10n.verifyConfirmQrScan,
      KeyVerificationState.done => l10n.verifyDone,
      KeyVerificationState.error => l10n.verifyFailed,
    };
