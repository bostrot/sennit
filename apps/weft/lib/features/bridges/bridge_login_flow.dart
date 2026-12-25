import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:weft_bridges/weft_bridges.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_richtext/weft_richtext.dart';

import '../../app/a11y.dart';
import '../../app/l10n_labels.dart' show isolatedAccount;
import '../../app/localisation.dart';
import '../components/qr_card.dart';
import 'bridge_browser_sign_in.dart';
import 'bridge_external_sign_in.dart';
import 'bridge_guides.dart';

/// Connecting an account, as one guided flow.
///
/// A bridge login is a conversation: pick how to sign in, type a phone number,
/// read back a code the network texted you, scan a QR with the phone in your
/// hand. What the protocol hands the client is a chain of declarative steps —
/// `user_input` with typed fields, `display_and_wait` with a QR payload — and
/// what the user needs is a screen that reads like the task rather than like
/// the protocol.
///
/// So this screen owns the whole journey, from "how do you want to connect" to
/// "you are connected". Everything the *bridge* decides still comes from the
/// bridge: which ways exist, the fields, their validation patterns. What is
/// decided here is how those read to someone who has never heard of a bridge:
/// [bridge_guides.dart] names the methods in plain words, says what to tap on
/// the phone while a code is on screen, and turns error codes into sentences.
/// The bridge's own words are kept for whatever the guide does not cover, and
/// under "Details" when something fails.
///
/// It does not know which door it came through. [client] is the bridge's
/// provisioning API when the server publishes it and the bot's chat when it
/// does not; both produce the same steps.
class BridgeLoginFlowScreen extends StatefulWidget {
  const BridgeLoginFlowScreen({
    super.key,
    required this.client,
    required this.network,
    this.flows,
    this.bridgeLabel,
    this.reloginId,
    this.reloginPhone,
    this.onUseAdminRoom,
    this.browserSignIn,
    this.externalSignIn,
    this.onPhone,
    this.openUrl,
  });

  final BridgeLoginBackend client;
  final ChatNetwork network;

  /// The ways this bridge offers to sign in, when already known. Null asks
  /// the bridge.
  final List<BridgeLoginFlow>? flows;

  /// The bridge's own name, when it differs from the network's.
  final String? bridgeLabel;

  /// An account to sign in again rather than adding a new one.
  final String? reloginId;

  /// The phone number of that account, when it is known: it is then sent
  /// without asking, and the first thing on screen is the code.
  final String? reloginPhone;

  /// Opens the bot's chat, for the few things only it can do.
  final VoidCallback? onUseAdminRoom;

  /// Opens a network's sign-in page for a `cookies` step. Defaults to the
  /// in-app browser where the platform has one; tests hand in a fake.
  final BrowserSignIn? browserSignIn;

  /// Signs in to a network's single sign-on in the person's own browser, for
  /// a `cookies` step. Defaults to Mattermost's where the platform can catch
  /// the redirect; tests hand in a fake.
  final ExternalSignIn? externalSignIn;

  /// Whether Sennit runs on a phone, which most likely holds the account too
  /// and so cannot scan a QR code on its own screen. Null asks the platform;
  /// tests say.
  final bool? onPhone;

  /// Opens a link from a bridge's instructions, or the network's app after a
  /// pairing code is copied, and says whether anything opened. Defaults to
  /// the platform; tests hand in a fake.
  final Future<bool> Function(Uri url)? openUrl;

  @override
  State<BridgeLoginFlowScreen> createState() => _BridgeLoginFlowScreenState();
}

class _BridgeLoginFlowScreenState extends State<BridgeLoginFlowScreen>
    with WidgetsBindingObserver {
  List<LoginMethod>? _methods;
  BridgeException? _loadError;

  /// Whether the chooser is showing: a person picks only when there is a real
  /// choice, and comes back to it from "Try another way".
  bool _choosing = false;

  LoginMethod? _method;
  BridgeLoginSession? _session;
  StreamSubscription<BridgeLoginSession>? _updates;

  final Map<String, TextEditingController> _inputs = {};

  /// What was typed into each step, by step id, so a step that comes back
  /// after going back or starting over is filled in again: a person who
  /// mistyped one digit of a phone number fixes that digit rather than typing
  /// the number afresh. Secrets and one-time codes are never kept.
  final Map<String, Map<String, String>> _remembered = {};

  /// Which field the user has been told about.
  ///
  /// Errors appear on submit, not on the first keystroke: a phone number is
  /// invalid for as long as it is being typed, and a field that goes red at
  /// character one is a field that shouts at someone doing nothing wrong.
  final Map<String, String> _fieldErrors = {};
  bool _submitted = false;

  /// Which step id the current inputs belong to.
  ///
  /// A two-step flow reuses this screen: the phone number's controllers must
  /// not survive into the verification code's step, or the code field arrives
  /// pre-filled with a phone number.
  String? _inputsForStep;

  /// The number to answer the next question for a phone number with, instead
  /// of asking: the account's own when signing in again, and the one typed a
  /// moment ago when its code ran out. Used once.
  String? _phoneToSend;

  /// The number that was sent that way, shown with a way to change it.
  String? _phoneSent;

  /// The refresh count last announced, so each fresh QR is said once.
  int _announcedRefreshes = 0;

  /// The browser sign-ins the `cookies` step on screen offers, once asked,
  /// and which step they were asked for.
  List<ExternalSignInProvider>? _providers;
  String? _providersForStep;

  /// Whether the app has been out of sight since it was last in front.
  bool _wasAway = false;

  /// A browser sign-in is open; its buttons wait for it.
  bool _externalBusy = false;

  late final ExternalSignIn _defaultExternal = MattermostExternalSignIn();

  String get _networkName => widget.bridgeLabel ?? widget.network.label;

  bool get _onPhone =>
      widget.onPhone ?? (!kIsWeb && (Platform.isAndroid || Platform.isIOS));

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.reloginId != null) _phoneToSend = widget.reloginPhone;
    final flows = widget.flows;
    if (flows != null) {
      _offer(flows);
    } else {
      unawaited(_loadFlows());
    }
  }

  /// Coming back is usually coming back from the network's own app, where the
  /// sign-in was just confirmed, with the request that waited for it cut by
  /// the phone. So the bridge is asked at once.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.hidden || AppLifecycleState.paused:
        _wasAway = true;
      case AppLifecycleState.resumed when _wasAway:
        _wasAway = false;
        _session?.recheck();
      case _:
        break;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_updates?.cancel());
    final session = _session;
    if (session != null && !session.isComplete) session.cancel();
    unawaited(session?.dispose());
    for (final controller in _inputs.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _loadFlows() async {
    setState(() {
      _loadError = null;
      _methods = null;
    });
    try {
      final flows = await widget.client.loginFlows();
      if (!mounted) return;
      _offer(flows);
    } on BridgeException catch (e) {
      if (mounted) setState(() => _loadError = e);
    }
  }

  void _offer(List<BridgeLoginFlow> flows) {
    final methods = loginMethodsFor(
      widget.network,
      flows,
      withUnlisted: widget.client.acceptsUnlistedFlows,
      browser: _browser != null,
      onPhone: _onPhone,
    );
    setState(() => _methods = methods);
    final everyday = methods.where((m) => !m.advanced).toList();
    // One everyday way in skips the chooser: Signal has exactly one, and
    // asking "how do you want to connect?" with one answer is a pointless
    // tap. A way that works on this one phone skips it too, since the other
    // everyday way is a QR code it cannot scan. The rest stay reachable from
    // "Try another way" and "Use a QR code from another device".
    if (methods.isNotEmpty && methods.first.sameDevice) {
      _choose(methods.first);
    } else if (methods.length == 1 || everyday.length == 1) {
      _choose(methods.length == 1 ? methods.single : everyday.single);
    } else {
      setState(() => _choosing = true);
    }
  }

  void _choose(LoginMethod method) {
    unawaited(_updates?.cancel());
    final previous = _session;
    if (previous != null && !previous.isComplete) previous.cancel();
    unawaited(previous?.dispose());

    final session = BridgeLoginSession(
      client: widget.client,
      flowId: method.flow.id,
      reloginId: widget.reloginId,
    );
    _announcedRefreshes = 0;
    _phoneSent = null;
    if (method.flow.id != _method?.flow.id) _lastPhone = null;
    _updates = session.updates.listen((_) {
      if (!mounted) return;
      setState(_syncInputsToStep);
      _sendKnownPhone();
      if (session.refreshes > _announcedRefreshes) {
        _announcedRefreshes = session.refreshes;
        announce(context, context.l10n.bridgeFlowRefreshed);
      }
    });
    setState(() {
      _method = method;
      _session = session;
      _choosing = false;
      _inputsForStep = null;
    });
    unawaited(_startAfter(previous?.settled, session));
  }

  /// Starts [session] once the bridge has dropped the attempt before it, so
  /// the restart is not refused as "already in progress".
  Future<void> _startAfter(
    Future<void>? previous,
    BridgeLoginSession session,
  ) async {
    if (previous != null) await previous;
    if (!mounted || !identical(_session, session)) return;
    await session.start();
  }

  /// Whether the attempt that stopped connected the account after all, which
  /// the screen then shows. Asked before anything starts another attempt, so
  /// that "Try again" never signs in a second time.
  Future<bool> _connectedAfterAll() async {
    final session = _session;
    if (session == null) return false;
    return await session.connectedAfterAll() ||
        !mounted ||
        !identical(session, _session);
  }

  /// "Try again" after a failure: goes on with the same sign-in when only the
  /// connection was lost, and otherwise starts a new one, with a fresh code.
  Future<void> _retry() async {
    final session = _session;
    if (session != null && session.canResume) return session.resume();
    // The number was right; only its code ran out.
    final phone = _expired ? _lastPhone : null;
    if (await _connectedAfterAll()) return;
    _phoneToSend = phone;
    _restart();
  }

  /// Whether the attempt on screen failed for nothing but time.
  bool get _expired =>
      isExpiredCode(errorCode: _session?.errorCode, problem: _session?.problem);

  /// The phone number the attempt on screen was started with.
  String? _lastPhone;

  /// Answers a step that asks for nothing but a phone number with the one
  /// already known, if the bridge would take it. Otherwise it is asked for,
  /// with the number filled in.
  void _sendKnownPhone() {
    final session = _session;
    final step = session?.currentStep;
    final phone = _phoneToSend;
    if (phone == null ||
        step == null ||
        session!.status != BridgeLoginStatus.waitingForUser) {
      return;
    }
    _phoneToSend = null;
    final field = step.fields.length == 1 ? step.fields.single : null;
    if (step.type != LoginStepType.userInput || field?.type != 'phone_number') {
      return;
    }
    _controllerFor(field!).text = phone;
    if (!field.validate(phone)) return;
    _submit(step);
    setState(() => _phoneSent = phone);
  }

  /// Back to the question for the number, filled in with the one that was
  /// sent.
  void _changePhone() => _restart();

  Future<void> _tryAnotherAfterFailure() async {
    if (!await _connectedAfterAll()) _chooseAnother();
  }

  Future<void> _useQrAfterFailure(LoginMethod qr) async {
    if (!await _connectedAfterAll()) _choose(qr);
  }

  void _chooseAnother() {
    unawaited(_updates?.cancel());
    final session = _session;
    if (session != null && !session.isComplete) session.cancel();
    unawaited(session?.dispose());
    setState(() {
      _session = null;
      _updates = null;
      _choosing = true;
    });
  }

  bool get _hasAlternatives => (_methods?.length ?? 0) > 1;

  /// The QR code to fall back to from a way that works on this phone, when
  /// the person has a second device after all.
  LoginMethod? get _qrFallback {
    if (_method?.sameDevice != true) return null;
    return _methods?.where((m) => m.kind == LoginMethodKind.qr).firstOrNull;
  }

  VoidCallback? get _onUseQr {
    final qr = _qrFallback;
    return qr == null ? null : () => _choose(qr);
  }

  /// "Try another way", unless the QR code is the only other way and has a
  /// button of its own.
  VoidCallback? get _onTryAnother {
    if (!_hasAlternatives) return null;
    if (_qrFallback != null && _methods!.length <= 2) return null;
    return _chooseAnother;
  }

  /// How a `cookies` step is done here, or null when it cannot be.
  ///
  /// It takes both ends: a browser on this device, and a backend that can
  /// hand the bridge what the browser collected — the provisioning API can,
  /// the bot chat cannot (it never says which cookies it wants).
  BrowserSignIn? get _browser {
    if (!widget.client.supportsCookies) return null;
    return widget.browserSignIn ??
        (browserSignInAvailable ? openBrowserSignIn : null);
  }

  /// How a `cookies` step is done in the person's own browser, or null when
  /// it cannot be. Like [_browser], it needs a backend that takes cookies.
  ExternalSignIn? get _external {
    if (!widget.client.supportsCookies) return null;
    return widget.externalSignIn ??
        (externalSignInAvailable ? _defaultExternal : null);
  }

  /// The browser sign-ins for [step], or none while they are being asked.
  List<ExternalSignInProvider> _providersFor(LoginStep step) =>
      _providersForStep == step.stepId ? _providers ?? const [] : const [];

  /// Whether [step]'s browser sign-ins are still being asked for.
  bool _askingProviders(LoginStep step) =>
      _external != null && _providersForStep != step.stepId;

  Future<void> _loadProviders(LoginStep step) async {
    final external = _external;
    final params = step.cookies;
    if (external == null || params == null) return;
    final found = await external.providers(params);
    if (!mounted || _session?.currentStep?.stepId != step.stepId) return;
    setState(() {
      _providers = found;
      _providersForStep = step.stepId;
    });
  }

  Future<void> _openExternal(
    LoginStep step,
    ExternalSignInProvider provider,
  ) async {
    final external = _external;
    final params = step.cookies;
    if (external == null || params == null || _externalBusy) return;
    setState(() => _externalBusy = true);
    try {
      final values = await external.signIn(
        params,
        provider,
        confirmAccount: _confirmExternalAccount,
      );
      if (!mounted || values == null) return;
      unawaited(_session?.submitCookies(values));
    } on ExternalSignInException {
      if (mounted) {
        showWeftMessage(context, context.l10n.bridgeBrowserExternalFailed);
      }
    } finally {
      if (mounted) setState(() => _externalBusy = false);
    }
  }

  /// Whether [account] on [server] is the person's, before its session goes
  /// to the bridge: the browser's answer could have come from another app.
  Future<bool> _confirmExternalAccount(String account, Uri server) async {
    if (!mounted) return false;
    final answer = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.l10n.bridgeBrowserExternalConfirmTitle(account)),
        content: Text(
          context.l10n.bridgeBrowserExternalConfirmBody(account, server.host),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(context.l10n.commonCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(context.l10n.commonContinue),
          ),
        ],
      ),
    );
    return answer ?? false;
  }

  Future<void> _openBrowser(LoginStep step) async {
    final browser = _browser;
    final params = step.cookies;
    if (browser == null || params == null) return;
    final values = await browser(context, params, _networkName);
    if (!mounted || values == null) return;
    unawaited(_session?.submitCookies(values));
  }

  /// Drops the controllers when the step they belonged to is gone.
  void _syncInputsToStep() {
    final step = _session?.currentStep;
    if (step == null || step.stepId == _inputsForStep) return;
    for (final controller in _inputs.values) {
      controller.dispose();
    }
    _inputs.clear();
    _fieldErrors.clear();
    _submitted = false;
    _inputsForStep = step.stepId;
    _providers = null;
    _providersForStep = null;
    if (step.type == LoginStepType.cookies) unawaited(_loadProviders(step));
  }

  TextEditingController _controllerFor(LoginInputField field) =>
      _inputs.putIfAbsent(
        field.id,
        () => TextEditingController(
          text: _remembered[_inputsForStep]?[field.id] ?? field.defaultValue,
        ),
      );

  /// Whether what is typed into [field] may be kept for the step's return.
  static bool _rememberable(LoginInputField field) =>
      !field.isSecret && !field.isPin && !field.type.contains('2fa');

  void _submit(LoginStep step) {
    setState(() {
      _submitted = true;
      _fieldErrors
        ..clear()
        ..addEntries(
          step.fields
              .where((f) => !f.validate(_inputs[f.id]?.text ?? ''))
              .map((f) => MapEntry(f.id, _messageFor(f))),
        );
    });
    if (_fieldErrors.isNotEmpty) return;

    _remembered[step.stepId] = {
      for (final field in step.fields)
        if (_rememberable(field)) field.id: _inputs[field.id]?.text ?? '',
    };
    for (final field in step.fields) {
      if (field.type == 'phone_number') {
        _lastPhone = _inputs[field.id]?.text.trim();
      }
    }
    unawaited(
      _session!.submitInput({
        for (final field in step.fields)
          field.id: _inputs[field.id]?.text.trim() ?? '',
      }),
    );
  }

  /// What to say about a field the bridge would reject.
  ///
  /// The bridge supplies a regex, not a sentence, so the sentence is this
  /// screen's job. An empty field and a malformed one are different mistakes
  /// and get different words.
  String _messageFor(LoginInputField field) {
    final l10n = context.l10n;
    final value = _inputs[field.id]?.text.trim() ?? '';
    if (value.isEmpty) return l10n.bridgeFieldRequired(field.name);
    if (field.isPin) return l10n.bridgeFieldPinInvalid;
    return switch (field.type) {
      'phone_number' => l10n.bridgeFieldPhoneInvalid,
      'email' => l10n.bridgeFieldEmailInvalid,
      '2fa_code' => l10n.bridgeFieldCodeInvalid,
      _ => l10n.bridgeFieldInvalid(field.name),
    };
  }

  void _restart() {
    final method = _method;
    if (method != null) _choose(method);
  }

  /// Back, from wherever the person is.
  ///
  /// A bridge's login process only goes forward, so a step cannot be undone
  /// on the bridge. From the second step, going back is starting the process
  /// again, which lands one step back on the first, filled in as it was left.
  /// Further in, the same restart is offered as "Start over". From the first
  /// step it is back to the choice of ways in, when there is one, and out of
  /// the flow when there is not.
  void _back() {
    final session = _session;
    if (session != null && session.isComplete) {
      Navigator.of(context).pop(true);
    } else if (_stepBack != null) {
      _restart();
    } else if (session != null && !_choosing && _hasAlternatives) {
      _chooseAnother();
    } else {
      _leave(false);
    }
  }

  /// The words for going back within a method, or null on its first step,
  /// where [_back] leaves the method instead.
  String? get _stepBack {
    final session = _session;
    if (session == null || _choosing) return null;
    if (session.status == BridgeLoginStatus.failed || session.isComplete) {
      return null;
    }
    if (session.stepNumber < 2) return null;
    // The number was never asked for: the code is the first step here.
    if (session.stepNumber == 2 && _phoneSent != null) return null;
    return session.stepNumber == 2
        ? context.l10n.commonBack
        : context.l10n.bridgeFlowStartOver;
  }

  Future<bool> _open(Uri url) async {
    final open = widget.openUrl;
    if (open != null) return open(url);
    try {
      return await launchUrl(url, mode: LaunchMode.externalApplication);
    } on PlatformException {
      return false;
    }
  }

  void _openLink(Uri url) => unawaited(_open(url));

  /// Copies a pairing code and opens the network's app to type it into, on
  /// a phone where the app can be opened by link; null elsewhere, where the
  /// plain copy is all there is.
  ValueChanged<String>? get _copyAndOpen {
    if (!_onPhone) return null;
    final app = phoneAppUri(
      widget.network,
      ios: defaultTargetPlatform == TargetPlatform.iOS,
    );
    if (app == null) return null;
    return (code) async {
      await Clipboard.setData(ClipboardData(text: code));
      if (!mounted) return;
      showWeftMessage(context, context.l10n.bridgeFlowCodeCopied);
      await _open(app);
    };
  }

  void _leave(bool connected) {
    final session = _session;
    if (session != null && !session.isComplete) session.cancel();
    Navigator.of(context).pop(connected);
  }

  static bool _alreadyConnected(String? code) =>
      code == BridgeCommandClient.errorAlreadyLoggedIn;

  /// The bot got the command and said nothing: its chat is the place to look.
  static bool _noReply(String? code) =>
      code == BridgeCommandClient.errorNoReply;

  String get _title => widget.reloginId != null
      ? context.l10n.bridgeFlowReconnectTitle(_networkName)
      : context.l10n.botLoginTitle(_networkName);

  @override
  Widget build(BuildContext context) {
    final session = _session;
    final step = session?.currentStep;
    final methods = _methods;

    final Widget body;
    if (_alreadyConnected(_loadError?.errorCode) ||
        (session?.status == BridgeLoginStatus.failed &&
            _alreadyConnected(session?.errorCode))) {
      // The bridge already holds a session: that is where the person wanted
      // to end up, not a failure to explain.
      body = _Done(
        network: widget.network,
        alreadyConnected: true,
        onClose: () => Navigator.of(context).pop(true),
      );
    } else if (_loadError != null) {
      body = _Failed(
        networkName: _networkName,
        message: friendlyLoginError(
          context.l10n,
          widget.network,
          errorCode: _loadError!.errorCode,
          failure: _loadError!.failure,
          details: _loadError!.message,
        ),
        details: _loadError!.message,
        onRetry: _loadFlows,
        onClose: () => _leave(false),
        onUseAdminRoom: _noReply(_loadError!.errorCode)
            ? widget.onUseAdminRoom
            : null,
      );
    } else if (methods == null) {
      body = _Working(
        label: context.l10n.bridgeFlowLoadingMethods(_networkName),
      );
    } else if (methods.isEmpty) {
      body = _Failed(
        networkName: _networkName,
        message: context.l10n.bridgeFlowNoMethods(_networkName),
        onClose: () => _leave(false),
        onUseAdminRoom: widget.onUseAdminRoom,
      );
    } else if (_choosing || session == null) {
      body = _ChooseMethod(
        network: widget.network,
        networkName: _networkName,
        methods: methods,
        onPick: _choose,
      );
    } else {
      body = switch ((session.status, step)) {
        (BridgeLoginStatus.complete, _) => _Done(
          network: widget.network,
          onClose: () => Navigator.of(context).pop(true),
        ),
        (BridgeLoginStatus.failed, _) => _Failed(
          networkName: _networkName,
          message: friendlyLoginError(
            context.l10n,
            widget.network,
            errorCode: session.errorCode,
            failure: session.failure,
            problem: session.problem,
            details: session.error,
          ),
          details: session.error,
          onRetry: _retry,
          retryLabel: _expired ? context.l10n.bridgeFlowNewCode : null,
          onTryAnother: _onTryAnother == null ? null : _tryAnotherAfterFailure,
          onUseQr: switch (_qrFallback) {
            final qr? => () => _useQrAfterFailure(qr),
            null => null,
          },
          onClose: () => _leave(false),
          onUseAdminRoom: _noReply(session.errorCode)
              ? widget.onUseAdminRoom
              : null,
        ),
        // Which buttons the step gets depends on what the server offers in
        // the browser, so it waits for that answer — a moment, and only on
        // the platforms that can open one.
        (BridgeLoginStatus.waitingForUser, final s?)
            when s.type == LoginStepType.cookies && _askingProviders(s) =>
          _Working(label: context.l10n.bridgeFlowLoadingMethods(_networkName)),
        (BridgeLoginStatus.waitingForUser, final s?)
            when s.type == LoginStepType.cookies &&
                (_browser != null || _providersFor(s).isNotEmpty) =>
          _BrowserStep(
            network: widget.network,
            networkName: _networkName,
            onOpen: _browser != null ? () => _openBrowser(s) : null,
            providers: _providersFor(s),
            onOpenExternal: (provider) => _openExternal(s, provider),
            externalBusy: _externalBusy,
            onTryAnother: _onTryAnother,
            onUseQr: _onUseQr,
            backLabel: _stepBack,
            onBack: _back,
          ),
        (BridgeLoginStatus.waitingForUser, final s?)
            when s.type == LoginStepType.cookies =>
          _CookiesUnsupported(
            networkName: _networkName,
            onTryAnother: _onTryAnother,
            onUseAdminRoom: widget.onUseAdminRoom,
          ),
        (BridgeLoginStatus.waitingForUser, final s?) => _InputStep(
          step: s,
          network: widget.network,
          networkName: _networkName,
          controllerFor: _controllerFor,
          errors: _fieldErrors,
          showErrors: _submitted,
          bridgeError: session.problem == BridgeLoginProblem.invalidInput
              ? session.error
              : null,
          onChanged: () => setState(() {}),
          onSubmit: () => _submit(s),
          onTryAnother: _onTryAnother,
          onUseQr: _onUseQr,
          backLabel: _stepBack,
          onBack: _back,
          onLink: _openLink,
          // Not under the question for the number itself.
          sentPhone: s.fields.any((f) => f.type == 'phone_number')
              ? null
              : _phoneSent,
          onChangePhone: _changePhone,
        ),
        (BridgeLoginStatus.waitingForRemote, final s?) => _WaitStep(
          step: s,
          network: widget.network,
          networkName: _networkName,
          flowName: _method?.flow.name ?? '',
          refreshes: session.refreshes,
          reconnecting: session.reconnecting,
          onPhone: _onPhone,
          onTryAnother: _onTryAnother,
          onUseQr: _onUseQr,
          onCancel: () => _leave(false),
          backLabel: _stepBack,
          onBack: _back,
          onLink: _openLink,
          onCopyAndOpen: _copyAndOpen,
          sentPhone: _phoneSent,
          onChangePhone: _changePhone,
        ),
        _ => _Working(label: context.l10n.bridgeFlowConnecting),
      };
    }

    // The system's back goes where the app bar's does: one step back where
    // there is one, rather than out of the whole flow.
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: Scaffold(
        appBar: WeftAppBar(
          title: Text(_title),
          // Leaving mid-flow abandons the attempt rather than backgrounding it:
          // a half-finished login holds a slot on some bridges, and one left
          // running would fail the *next* attempt with "already in progress".
          leading: BackButton(onPressed: _back),
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: Padding(
                padding: const EdgeInsets.all(WeftSpace.xl),
                child: body,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Which way to sign in.
///
/// A screen rather than a sheet of list tiles, because this is a real decision
/// with real consequences: scanning a QR with the phone that holds the account
/// and typing a phone number to be texted a code are different amounts of
/// work. The easiest is marked; the technical ones wait behind a fold.
class _ChooseMethod extends StatefulWidget {
  const _ChooseMethod({
    required this.network,
    required this.networkName,
    required this.methods,
    required this.onPick,
  });

  final ChatNetwork network;
  final String networkName;
  final List<LoginMethod> methods;
  final ValueChanged<LoginMethod> onPick;

  @override
  State<_ChooseMethod> createState() => _ChooseMethodState();
}

class _ChooseMethodState extends State<_ChooseMethod> {
  bool _showAdvanced = false;

  @override
  Widget build(BuildContext context) {
    final everyday = widget.methods.where((m) => !m.advanced).toList();
    final advanced = widget.methods.where((m) => m.advanced).toList();
    // Nothing everyday at all: the advanced ones are all there is, so they
    // are not hidden behind a fold.
    final showAdvanced = _showAdvanced || everyday.isEmpty;

    return ListView(
      shrinkWrap: true,
      children: [
        _Header(
          network: widget.network,
          title: context.l10n.bridgeFlowConnectTitle(widget.networkName),
        ),
        const SizedBox(height: WeftSpace.lg),
        for (final method in everyday) ...[
          _MethodCard(
            network: widget.network,
            method: method,
            onTap: () => widget.onPick(method),
          ),
          const SizedBox(height: WeftSpace.sm),
        ],
        if (advanced.isNotEmpty && everyday.isNotEmpty)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              onPressed: () => setState(() => _showAdvanced = !_showAdvanced),
              icon: Icon(
                showAdvanced
                    ? Icons.expand_less_rounded
                    : Icons.expand_more_rounded,
                size: 18,
              ),
              label: Text(context.l10n.bridgeMethodMoreOptions),
            ),
          ),
        if (showAdvanced)
          for (final method in advanced) ...[
            _MethodCard(
              network: widget.network,
              method: method,
              onTap: () => widget.onPick(method),
            ),
            const SizedBox(height: WeftSpace.sm),
          ],
      ],
    );
  }
}

class _MethodCard extends StatelessWidget {
  const _MethodCard({
    required this.network,
    required this.method,
    required this.onTap,
  });

  final ChatNetwork network;
  final LoginMethod method;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final title = methodTitle(l10n, network, method);
    final subtitle = methodSubtitle(l10n, network, method);
    return WeftFocusable(
      onTap: onTap,
      label: semanticsSentence([
        title,
        if (method.recommended) l10n.bridgeMethodRecommended,
        subtitle,
      ]),
      borderRadius: WeftRadius.allMd,
      child: Container(
        padding: const EdgeInsets.all(WeftSpace.md),
        decoration: BoxDecoration(
          color: context.colors.surfaceContainerLow,
          borderRadius: WeftRadius.allMd,
          border: Border.all(
            color: method.recommended
                ? context.colors.primary
                : context.palette.border,
            width: method.recommended ? 1.2 : 0.5,
          ),
        ),
        child: Row(
          children: [
            Icon(method.icon, size: 24, color: context.colors.primary),
            const SizedBox(width: WeftSpace.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Wrap(
                    spacing: WeftSpace.sm,
                    runSpacing: 2,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(title, style: context.text.titleSmall),
                      if (method.recommended)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: context.colors.primaryContainer,
                            borderRadius: WeftRadius.allSm,
                          ),
                          child: Text(
                            l10n.bridgeMethodRecommended,
                            style: context.text.labelSmall?.copyWith(
                              color: context.colors.onPrimaryContainer,
                            ),
                          ),
                        ),
                    ],
                  ),
                  if (subtitle != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: context.text.bodySmall?.copyWith(
                        color: context.colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            WeftMirroredIcon(
              Icons.chevron_right_rounded,
              size: 20,
              color: context.colors.onSurfaceVariant,
            ),
          ],
        ),
      ),
    );
  }
}

/// A step that asks the user for something.
class _InputStep extends StatelessWidget {
  const _InputStep({
    required this.step,
    required this.network,
    required this.networkName,
    required this.controllerFor,
    required this.errors,
    required this.showErrors,
    required this.onChanged,
    required this.onSubmit,
    this.bridgeError,
    this.onTryAnother,
    this.onUseQr,
    this.backLabel,
    this.onBack,
    this.onLink,
    this.sentPhone,
    this.onChangePhone,
  });

  final LoginStep step;
  final ChatNetwork network;
  final String networkName;
  final TextEditingController Function(LoginInputField) controllerFor;
  final Map<String, String> errors;
  final bool showErrors;
  final VoidCallback onChanged;
  final VoidCallback onSubmit;

  /// What the bridge said about the last value, when it refused it and kept
  /// the step open.
  final String? bridgeError;
  final VoidCallback? onTryAnother;
  final VoidCallback? onUseQr;

  /// "Back" or "Start over" past the first step, with what it does.
  final String? backLabel;
  final VoidCallback? onBack;

  /// Opens a link in the bridge's instructions.
  final ValueChanged<Uri>? onLink;

  /// The number sent without asking, and the way back to typing it.
  final String? sentPhone;
  final VoidCallback? onChangePhone;

  /// The heading, from what is being asked for.
  String _heading(BuildContext context) {
    final l10n = context.l10n;
    if (network == ChatNetwork.simplex) return l10n.bridgeInputSimplexHeading;
    if (step.fields.length == 1) {
      if (step.fields.single.isPin) return l10n.bridgeInputPinHeading;
      return switch (step.fields.single.type) {
        'phone_number' => l10n.bridgeInputPhoneHeading,
        '2fa_code' => l10n.bridgeInputCodeHeading,
        'email' => l10n.bridgeInputEmailHeading,
        'password' => l10n.bridgeInputPasswordHeading,
        'token' => l10n.bridgeInputTokenHeading,
        _ => step.fields.single.name,
      };
    }
    return l10n.bridgeInputGenericHeading(networkName);
  }

  /// Whether the bridge's instruction is saying the last try was wrong —
  /// Telegram's "Incorrect code" arrives as a fresh step whose only
  /// explanation is that line, and it deserves more than grey small print.
  bool get _isRetry => RegExp(
    'incorrect|invalid|wrong|try again',
    caseSensitive: false,
  ).hasMatch(step.instructions ?? '');

  /// The bridge's words with a capital, since they are shown as a sentence
  /// and mautrix writes its validation errors in lower case.
  static String? _sentence(String? text) {
    if (text == null || text.isEmpty) return text;
    return text[0].toUpperCase() + text.substring(1);
  }

  @override
  Widget build(BuildContext context) {
    final single = step.fields.length == 1 ? step.fields.single : null;
    final hint = single == null
        ? null
        : fieldHint(context.l10n, network, single);
    // The guide's words lead; the bridge's instruction is kept when the guide
    // has none, and promoted to a warning when it reports a failed try.
    final subtitle = _isRetry ? hint : (hint ?? step.instructions);
    final warning = _sentence(
      bridgeError ?? (_isRetry ? step.instructions : null),
    );

    return ListView(
      shrinkWrap: true,
      children: [
        _Header(
          network: network,
          title: _heading(context),
          subtitle: subtitle,
          onLink: onLink,
        ),
        // Said before anything is created, in Sennit's words rather than the
        // bridge's: where the messages are decrypted, and that this is not
        // the profile on the person's phone.
        if (network == ChatNetwork.simplex) ...[
          const SizedBox(height: WeftSpace.md),
          _Notice(text: context.l10n.bridgeSimplexPrivacyNote, info: true),
          const SizedBox(height: WeftSpace.sm),
          _Notice(text: context.l10n.bridgeSimplexNewProfileNote, info: true),
        ],
        if (warning != null) ...[
          const SizedBox(height: WeftSpace.md),
          _Notice(text: warning, onLink: onLink),
        ],
        const SizedBox(height: WeftSpace.lg),
        for (final field in step.fields) ...[
          if (field.isSelect)
            _SelectField(
              field: field,
              controller: controllerFor(field),
              onChanged: onChanged,
            )
          else
            _LoginField(
              field: field,
              controller: controllerFor(field),
              error: showErrors ? errors[field.id] : null,
              autofocus: field == step.fields.first,
              last: field == step.fields.last,
              onChanged: onChanged,
              onSubmit: onSubmit,
            ),
          const SizedBox(height: WeftSpace.md),
        ],
        const SizedBox(height: WeftSpace.sm),
        FilledButton(
          // Always pressable: a disabled button explains nothing, and pressing
          // this one is what puts the reason under the field that is wrong.
          onPressed: onSubmit,
          child: Text(context.l10n.commonContinue),
        ),
        if (sentPhone != null) ...[
          const SizedBox(height: WeftSpace.sm),
          _SentPhone(number: sentPhone!, onChange: onChangePhone!),
        ],
        if (onUseQr != null) ...[
          const SizedBox(height: WeftSpace.sm),
          _UseQrButton(onPressed: onUseQr!),
        ],
        if (onTryAnother != null) ...[
          const SizedBox(height: WeftSpace.sm),
          TextButton(
            onPressed: onTryAnother,
            child: Text(context.l10n.bridgeFlowTryAnotherWay),
          ),
        ],
        if (backLabel != null && onBack != null) ...[
          const SizedBox(height: WeftSpace.sm),
          _BackButton(label: backLabel!, onPressed: onBack!),
        ],
      ],
    );
  }
}

/// A bridge-supplied choice between fixed options.
class _SelectField extends StatefulWidget {
  const _SelectField({
    required this.field,
    required this.controller,
    required this.onChanged,
  });

  final LoginInputField field;
  final TextEditingController controller;
  final VoidCallback onChanged;

  @override
  State<_SelectField> createState() => _SelectFieldState();
}

class _SelectFieldState extends State<_SelectField> {
  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(widget.field.name, style: context.text.labelLarge),
        const SizedBox(height: WeftSpace.sm),
        Wrap(
          spacing: WeftSpace.sm,
          runSpacing: WeftSpace.sm,
          children: [
            for (final option in widget.field.options)
              ChoiceChip(
                label: Text(option),
                selected: widget.controller.text == option,
                onSelected: (_) {
                  setState(() => widget.controller.text = option);
                  widget.onChanged();
                },
              ),
          ],
        ),
      ],
    );
  }
}

/// One field, dressed for what it holds.
class _LoginField extends StatefulWidget {
  const _LoginField({
    required this.field,
    required this.controller,
    required this.onChanged,
    required this.onSubmit,
    this.error,
    this.autofocus = false,
    this.last = true,
  });

  final LoginInputField field;
  final TextEditingController controller;
  final VoidCallback onChanged;
  final VoidCallback onSubmit;
  final String? error;
  final bool autofocus;

  /// Whether Enter submits the step, or moves on to the field after this one.
  final bool last;

  @override
  State<_LoginField> createState() => _LoginFieldState();
}

class _LoginFieldState extends State<_LoginField> {
  bool _revealed = false;

  @override
  Widget build(BuildContext context) {
    final field = widget.field;
    // A PIN is typed like a code but kept like a password: hidden until
    // asked, and never filled in from a text message.
    final isCode = field.type.contains('2fa') && !field.isPin;

    return TextField(
      controller: widget.controller,
      autofocus: widget.autofocus,
      autocorrect: false,
      enableSuggestions: false,
      obscureText: field.isSecret && !isCode && !_revealed,
      onChanged: (_) => widget.onChanged(),
      onSubmitted: widget.last ? (_) => widget.onSubmit() : null,
      textInputAction: widget.last
          ? TextInputAction.done
          : TextInputAction.next,
      // Only what is the person's own wherever they sign in: their number,
      // their address, a code just texted to them. A username and password
      // here are another network's, and saying so to the password manager
      // has it offer the one it keeps for this app — the person's Sennit
      // account, typed into a form for Instagram. Null keeps it out.
      autofillHints: switch (field.type) {
        _ when field.isPin => null,
        'phone_number' => const [AutofillHints.telephoneNumber],
        'email' => const [AutofillHints.email],
        '2fa_code' => const [AutofillHints.oneTimeCode],
        _ => null,
      },
      // The last field brings the Continue button under it into view with
      // it, so the keyboard covers neither.
      scrollPadding: widget.last
          ? const EdgeInsets.only(top: 20, bottom: 96) +
                const EdgeInsets.symmetric(horizontal: 20)
          : const EdgeInsets.all(20),
      keyboardType: switch (field.keyboardHint) {
        'phone' => TextInputType.phone,
        'email' => TextInputType.emailAddress,
        'number' => TextInputType.number,
        'url' => TextInputType.url,
        _ => TextInputType.text,
      },
      // A verification code is read off another screen a digit at a time, so
      // it is set wide and tracked; a token is pasted and read back to check
      // it, so it is monospace.
      style: switch (field.type) {
        'token' => context.text.bodyMedium?.copyWith(fontFamily: 'monospace'),
        _ when isCode || field.isPin => context.text.titleMedium?.copyWith(
          letterSpacing: 6,
        ),
        _ => null,
      },
      inputFormatters: [
        // First: digitsOnly would otherwise eat the tab before it is seen.
        const TabMovesFocusFormatter(),
        if (field.keyboardHint == 'number')
          FilteringTextInputFormatter.digitsOnly,
      ],
      decoration: InputDecoration(
        labelText: field.name,
        hintText: field.placeholder,
        helperText: field.description,
        helperMaxLines: 3,
        errorText: widget.error,
        errorMaxLines: 3,
        suffixIcon: field.isSecret && !isCode
            ? IconButton(
                tooltip: _revealed
                    ? context.l10n.commonHide
                    : context.l10n.commonShow,
                icon: Icon(
                  _revealed
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                  size: 18,
                ),
                onPressed: () => setState(() => _revealed = !_revealed),
              )
            : null,
      ),
    );
  }
}

/// A step where the user does something on the phone: scan a QR, type a
/// pairing code into WhatsApp, tap an emoji.
class _WaitStep extends StatefulWidget {
  const _WaitStep({
    required this.step,
    required this.network,
    required this.networkName,
    required this.flowName,
    required this.refreshes,
    required this.onCancel,
    this.reconnecting = false,
    this.onPhone = false,
    this.onTryAnother,
    this.onUseQr,
    this.backLabel,
    this.onBack,
    this.onLink,
    this.onCopyAndOpen,
    this.sentPhone,
    this.onChangePhone,
  });

  final LoginStep step;
  final ChatNetwork network;
  final String networkName;
  final String flowName;
  final int refreshes;
  final VoidCallback onCancel;

  /// The connection is gone and Sennit is getting it back: said, so that a
  /// code that does nothing is not a mystery, but nothing to act on.
  final bool reconnecting;

  /// A QR code here is most likely on the very phone that should scan it, so
  /// it is offered to share to another screen.
  final bool onPhone;
  final VoidCallback? onTryAnother;
  final VoidCallback? onUseQr;

  /// "Back" or "Start over" past the first step, with what it does.
  final String? backLabel;
  final VoidCallback? onBack;

  /// Opens a link in the bridge's instructions.
  final ValueChanged<Uri>? onLink;

  /// Copies a pairing code and opens the network's app, where it can.
  final ValueChanged<String>? onCopyAndOpen;

  /// The number sent without asking, and the way back to typing it.
  final String? sentPhone;
  final VoidCallback? onChangePhone;

  @override
  State<_WaitStep> createState() => _WaitStepState();
}

class _WaitStepState extends State<_WaitStep> {
  bool _trouble = false;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final step = widget.step;
    final type = step.displayType ?? 'nothing';
    final data = step.displayData;
    final steps = phoneSteps(l10n, widget.network, type);

    final title = switch (type) {
      'qr' => l10n.bridgeFlowQrTitle(widget.networkName),
      'code' => l10n.bridgeFlowPairingCodeTitle(widget.networkName),
      'emoji' => l10n.bridgeFlowEmojiTitle,
      _ => step.instructions ?? l10n.bridgeFlowConfirmOnOther,
    };

    return ListView(
      shrinkWrap: true,
      children: [
        Semantics(
          header: true,
          child: Text(
            title,
            textAlign: TextAlign.center,
            style: context.text.titleMedium,
          ),
        ),
        const SizedBox(height: WeftSpace.lg),
        if (widget.reconnecting) ...[
          Semantics(
            liveRegion: true,
            child: _Notice(text: l10n.bridgeFlowReconnecting, info: true),
          ),
          const SizedBox(height: WeftSpace.md),
        ],
        if (data != null && type == 'qr' && widget.onPhone) ...[
          _Notice(
            text: l10n.bridgeFlowQrOnThisPhone(widget.networkName),
            info: true,
          ),
          const SizedBox(height: WeftSpace.md),
        ],
        if (data != null && type == 'qr')
          Center(child: QrCard.data(data, size: 240, semanticsLabel: title)),
        if (data != null && type == 'qr' && widget.onPhone)
          Center(
            child: Builder(
              builder: (button) => TextButton.icon(
                onPressed: () => unawaited(_shareQr(button, data)),
                icon: const Icon(Icons.ios_share_rounded, size: 16),
                label: Text(l10n.bridgeFlowShareQr),
              ),
            ),
          ),
        if (data != null && type == 'code')
          _BigCode(
            code: data,
            networkName: widget.networkName,
            onCopyAndOpen: widget.onCopyAndOpen,
          ),
        if (data != null && type == 'emoji')
          Center(
            child: Text(
              data,
              style: const TextStyle(fontSize: 64),
              semanticsLabel: data,
            ),
          ),
        if (widget.sentPhone != null)
          _SentPhone(
            number: widget.sentPhone!,
            onChange: widget.onChangePhone!,
          ),
        const SizedBox(height: WeftSpace.lg),
        if (steps != null)
          _PhoneSteps(steps: steps)
        else if (step.instructions != null && type != 'nothing')
          _LinkedText(
            step.instructions!,
            textAlign: TextAlign.center,
            style: context.text.bodyMedium,
            onLink: widget.onLink,
          ),
        if (type == 'qr') ...[
          const SizedBox(height: WeftSpace.md),
          Text(
            widget.refreshes > 0
                ? l10n.bridgeFlowRefreshed
                : l10n.bridgeFlowRefreshes,
            textAlign: TextAlign.center,
            style: context.text.bodySmall?.copyWith(
              color: context.colors.onSurfaceVariant,
            ),
          ),
        ],
        const SizedBox(height: WeftSpace.lg),
        // One live node over the spinner and its caption. This step ends when
        // the *other* device does something, so the user is waiting on an
        // event they cannot see coming — and every transition out of here
        // replaces the whole body.
        Semantics(
          liveRegion: true,
          container: true,
          label: l10n.bridgeFlowWaitingSemantics,
          excludeSemantics: true,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: WeftSpace.sm),
              Text(
                l10n.bridgeFlowWaiting,
                style: context.text.bodySmall?.copyWith(
                  color: context.colors.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        if (type == 'qr') ...[
          const SizedBox(height: WeftSpace.md),
          Center(
            child: TextButton(
              onPressed: () => setState(() => _trouble = !_trouble),
              child: Text(l10n.bridgeFlowTroubleScanning),
            ),
          ),
          if (_trouble)
            Text(
              l10n.bridgeFlowTroubleScanningBody,
              textAlign: TextAlign.center,
              style: context.text.bodySmall?.copyWith(
                color: context.colors.onSurfaceVariant,
              ),
            ),
        ],
        if (widget.onUseQr != null) ...[
          const SizedBox(height: WeftSpace.md),
          _UseQrButton(onPressed: widget.onUseQr!),
        ],
        const SizedBox(height: WeftSpace.md),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: WeftSpace.sm,
          children: [
            if (widget.backLabel != null && widget.onBack != null)
              _BackButton(label: widget.backLabel!, onPressed: widget.onBack!),
            if (widget.onTryAnother != null)
              TextButton(
                onPressed: widget.onTryAnother,
                child: Text(l10n.bridgeFlowTryAnotherWay),
              ),
            TextButton(
              onPressed: widget.onCancel,
              child: Text(l10n.commonCancel),
            ),
          ],
        ),
      ],
    );
  }
}

/// Which number the code is for, when it was not typed just now.
class _SentPhone extends StatelessWidget {
  const _SentPhone({required this.number, required this.onChange});

  final String number;
  final VoidCallback onChange;

  @override
  Widget build(BuildContext context) => Wrap(
    alignment: WrapAlignment.center,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      Text(
        context.l10n.bridgeFlowForNumber(isolatedAccount(context.l10n, number)),
        style: context.text.bodySmall?.copyWith(
          color: context.colors.onSurfaceVariant,
        ),
      ),
      TextButton(
        onPressed: onChange,
        child: Text(context.l10n.bridgeFlowChangeNumber),
      ),
    ],
  );
}

/// A pairing code to read off this screen and type into the phone.
class _BigCode extends StatelessWidget {
  const _BigCode({
    required this.code,
    required this.networkName,
    this.onCopyAndOpen,
  });

  final String code;
  final String networkName;

  /// Copies the code and opens the network's app, on a phone that has it;
  /// the plain copy stays beside it for anyone typing it in elsewhere.
  final ValueChanged<String>? onCopyAndOpen;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Container(
          padding: const EdgeInsets.symmetric(
            horizontal: WeftSpace.lg,
            vertical: WeftSpace.md,
          ),
          decoration: BoxDecoration(
            color: context.colors.surfaceContainerHigh,
            borderRadius: WeftRadius.allMd,
          ),
          child: SelectableText(
            code,
            textAlign: TextAlign.center,
            style: context.text.headlineMedium?.copyWith(
              fontFamily: 'monospace',
              letterSpacing: 4,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        const SizedBox(height: WeftSpace.sm),
        if (onCopyAndOpen != null) ...[
          FilledButton.icon(
            onPressed: () => onCopyAndOpen!(code),
            icon: const Icon(Icons.open_in_new_rounded, size: 18),
            label: Text(context.l10n.bridgeFlowCopyAndOpen(networkName)),
          ),
          const SizedBox(height: WeftSpace.xs),
        ],
        TextButton.icon(
          onPressed: () {
            Clipboard.setData(ClipboardData(text: code));
            showWeftMessage(context, context.l10n.bridgeFlowCodeCopied);
          },
          icon: const Icon(Icons.copy_rounded, size: 16),
          label: Text(context.l10n.bridgeFlowCopyCode),
        ),
      ],
    );
  }
}

/// What to do on the phone, as a numbered list.
class _PhoneSteps extends StatelessWidget {
  const _PhoneSteps({required this.steps});

  final List<String> steps;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(WeftSpace.md),
      decoration: BoxDecoration(
        color: context.colors.surfaceContainerLow,
        borderRadius: WeftRadius.allMd,
        border: Border.all(color: context.palette.border, width: 0.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            context.l10n.bridgeFlowOnYourPhone,
            style: context.text.labelMedium?.copyWith(
              color: context.colors.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: WeftSpace.sm),
          for (final (index, line) in steps.indexed)
            Padding(
              padding: const EdgeInsets.only(bottom: WeftSpace.xs),
              child: MergeSemantics(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 22,
                      height: 22,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: context.colors.primaryContainer,
                        shape: BoxShape.circle,
                      ),
                      // l10n-ignore: a step number, the same in every language.
                      child: Text(
                        '${index + 1}',
                        style: context.text.labelSmall?.copyWith(
                          color: context.colors.onPrimaryContainer,
                        ),
                      ),
                    ),
                    const SizedBox(width: WeftSpace.sm),
                    Expanded(child: Text(line, style: context.text.bodyMedium)),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// A warning line inside a step, for "that code was wrong".
class _Notice extends StatelessWidget {
  const _Notice({required this.text, this.info = false, this.onLink});

  final String text;

  /// Opens a link in [text], which is the bridge's words when it is a warning.
  final ValueChanged<Uri>? onLink;

  /// Advice rather than a warning: same shape, calmer colours.
  final bool info;

  @override
  Widget build(BuildContext context) {
    final background = info
        ? context.colors.secondaryContainer
        : context.colors.errorContainer;
    final foreground = info
        ? context.colors.onSecondaryContainer
        : context.colors.onErrorContainer;
    return Semantics(
      liveRegion: !info,
      child: Container(
        padding: const EdgeInsets.all(WeftSpace.sm),
        decoration: BoxDecoration(
          color: background,
          borderRadius: WeftRadius.allSm,
        ),
        child: Row(
          children: [
            ExcludeSemantics(
              child: Icon(
                info ? Icons.info_outline_rounded : Icons.error_outline_rounded,
                size: 18,
                color: foreground,
              ),
            ),
            const SizedBox(width: WeftSpace.sm),
            Expanded(
              child: _LinkedText(
                text,
                style: context.text.bodySmall?.copyWith(color: foreground),
                onLink: onLink,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The way back to a QR code from a way that works on one phone, for someone
/// who has a second device after all.
class _UseQrButton extends StatelessWidget {
  const _UseQrButton({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => TextButton.icon(
    onPressed: onPressed,
    icon: const Icon(Icons.qr_code_2_rounded, size: 18),
    label: Text(context.l10n.bridgeMethodQrOtherDeviceTitle),
  );
}

/// Back one step, or back to the first: the bridge's process starts again
/// and the first step returns as it was left.
class _BackButton extends StatelessWidget {
  const _BackButton({required this.label, required this.onPressed});

  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => TextButton.icon(
    onPressed: onPressed,
    icon: const WeftMirroredIcon(Icons.arrow_back_rounded, size: 18),
    label: Text(label),
  );
}

/// The web address in [url], or null for anything else.
///
/// Only pages: a bridge's instructions point at a help page or a settings
/// screen on the network's site. A phone number or an address in them is
/// part of the sentence, not something to dial from a login screen.
Uri? _webLink(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null || !previewableUrlSchemes.contains(uri.scheme)) return null;
  return uri;
}

/// A bridge's words, with the web addresses in them tappable.
///
/// What the bridge writes is plain text, and "Go to
/// https://example.org/settings and turn it on" is useless when the address
/// can only be read.
class _LinkedText extends StatefulWidget {
  const _LinkedText(this.text, {this.style, this.textAlign, this.onLink});

  final String text;
  final TextStyle? style;
  final TextAlign? textAlign;
  final ValueChanged<Uri>? onLink;

  /// Whether [text] has an address worth making tappable.
  static bool hasLink(String text) => linkifyPlainRun(
    text,
  ).any((span) => span is RichLink && _webLink(span.url) != null);

  @override
  State<_LinkedText> createState() => _LinkedTextState();
}

class _LinkedTextState extends State<_LinkedText> {
  final List<TapGestureRecognizer> _recognizers = [];
  List<InlineSpan>? _spans;

  @override
  void didUpdateWidget(_LinkedText old) {
    super.didUpdateWidget(old);
    if (old.text != widget.text || old.onLink != widget.onLink) _reset();
  }

  @override
  void dispose() {
    _reset();
    super.dispose();
  }

  void _reset() {
    for (final recognizer in _recognizers) {
      recognizer.dispose();
    }
    _recognizers.clear();
    _spans = null;
  }

  TapGestureRecognizer _tap(VoidCallback onTap) {
    final recognizer = TapGestureRecognizer()..onTap = onTap;
    _recognizers.add(recognizer);
    return recognizer;
  }

  List<InlineSpan>? _build(BuildContext context) {
    final onLink = widget.onLink;
    if (onLink == null) return null;
    final pieces = linkifyPlainRun(widget.text);
    if (!pieces.any((p) => p is RichLink && _webLink(p.url) != null)) {
      return null;
    }
    return [
      for (final piece in pieces)
        if (piece is RichLink && _webLink(piece.url) != null)
          TextSpan(
            text: piece.plainText,
            style: TextStyle(
              color: context.colors.primary,
              decoration: TextDecoration.underline,
              decorationColor: context.colors.primary,
            ),
            mouseCursor: SystemMouseCursors.click,
            recognizer: _tap(() => onLink(_webLink(piece.url)!)),
          )
        else
          TextSpan(text: piece.plainText),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final spans = _spans ??= _build(context);
    if (spans == null) {
      return Text(
        widget.text,
        style: widget.style,
        textAlign: widget.textAlign,
      );
    }
    return Text.rich(
      TextSpan(children: spans),
      style: widget.style,
      textAlign: widget.textAlign,
    );
  }
}

/// Hands the QR code to the share sheet as a picture, to show on a computer,
/// a tablet or a second phone: the phone that holds the account cannot scan
/// its own screen, and Signal and Telegram refuse the code's link when it is
/// opened there instead.
Future<void> _shareQr(BuildContext context, String data) async {
  final box = context.findRenderObject() as RenderBox?;
  final origin = box == null ? null : box.localToGlobal(Offset.zero) & box.size;
  final png = await qrPng(data);
  await SharePlus.instance.share(
    ShareParams(
      files: [XFile.fromData(png, mimeType: 'image/png', name: 'qr.png')],
      sharePositionOrigin: origin,
    ),
  );
}

/// [data] as a QR code in a PNG: dark modules on white with a quiet zone,
/// which is what scanners expect whatever the screen showing it does.
@visibleForTesting
Future<Uint8List> qrPng(String data, {double size = 720}) async {
  const margin = 48.0;
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder)
    ..drawRect(
      Rect.fromLTWH(0, 0, size + 2 * margin, size + 2 * margin),
      Paint()..color = Colors.white,
    )
    ..translate(margin, margin);
  QrPainter(
    data: data,
    version: QrVersions.auto,
    eyeStyle: const QrEyeStyle(color: Colors.black),
    dataModuleStyle: const QrDataModuleStyle(color: Colors.black),
  ).paint(canvas, Size.square(size));
  final side = (size + 2 * margin).round();
  final image = await recorder.endRecording().toImage(side, side);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return bytes!.buffer.asUint8List();
}

/// A sign-in on the network's own page, before it opens.
///
/// A screen of its own rather than the page at once: a login form for
/// Instagram appearing inside another app is exactly what a person should be
/// wary of, so this says whose page it is and what Sennit does with it first.
class _BrowserStep extends StatelessWidget {
  const _BrowserStep({
    required this.network,
    required this.networkName,
    required this.onOpen,
    this.providers = const [],
    this.onOpenExternal,
    this.externalBusy = false,
    this.onTryAnother,
    this.onUseQr,
    this.backLabel,
    this.onBack,
  });

  final ChatNetwork network;
  final String networkName;

  /// "Back" or "Start over" past the first step, with what it does.
  final String? backLabel;
  final VoidCallback? onBack;

  /// Opens the sign-in page inside Sennit; null where there is none.
  final VoidCallback? onOpen;

  /// The single sign-ons the server offers in the person's own browser.
  ///
  /// When there are any they lead: they are what most people on a company
  /// server sign in with, Google's refuses to open inside an app at all, and
  /// the browser usually remembers the person already. The page inside
  /// Sennit stays under them for a password.
  final List<ExternalSignInProvider> providers;
  final ValueChanged<ExternalSignInProvider>? onOpenExternal;
  final bool externalBusy;

  final VoidCallback? onTryAnother;
  final VoidCallback? onUseQr;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final external = providers.isNotEmpty && onOpenExternal != null;
    final onOpen = this.onOpen;
    return ListView(
      shrinkWrap: true,
      children: [
        _Header(
          network: network,
          title: l10n.bridgeMethodBrowserTitle(networkName),
          subtitle: external
              ? l10n.bridgeBrowserExternalIntro(networkName)
              : l10n.bridgeBrowserIntro(networkName),
        ),
        const SizedBox(height: WeftSpace.lg),
        if (external) ...[
          for (final provider in providers) ...[
            FilledButton.icon(
              onPressed: externalBusy ? null : () => onOpenExternal!(provider),
              icon: const Icon(Icons.open_in_browser_rounded, size: 18),
              label: Text(l10n.bridgeBrowserExternal(provider.label)),
            ),
            const SizedBox(height: WeftSpace.sm),
          ],
          if (onOpen != null)
            OutlinedButton(
              onPressed: externalBusy ? null : onOpen,
              child: Text(l10n.bridgeBrowserInApp),
            ),
        ] else if (onOpen != null)
          FilledButton.icon(
            onPressed: onOpen,
            icon: const Icon(Icons.open_in_new_rounded, size: 18),
            label: Text(l10n.bridgeBrowserContinue(networkName)),
          ),
        if (onUseQr != null) ...[
          const SizedBox(height: WeftSpace.sm),
          _UseQrButton(onPressed: onUseQr!),
        ],
        if (onTryAnother != null) ...[
          const SizedBox(height: WeftSpace.sm),
          TextButton(
            onPressed: onTryAnother,
            child: Text(l10n.bridgeFlowTryAnotherWay),
          ),
        ],
        if (backLabel != null && onBack != null) ...[
          const SizedBox(height: WeftSpace.sm),
          _BackButton(label: backLabel!, onPressed: onBack!),
        ],
      ],
    );
  }
}

/// The one step type Sennit cannot render.
class _CookiesUnsupported extends StatelessWidget {
  const _CookiesUnsupported({
    required this.networkName,
    this.onTryAnother,
    this.onUseAdminRoom,
  });

  final String networkName;

  final VoidCallback? onTryAnother;
  final VoidCallback? onUseAdminRoom;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ExcludeSemantics(
          child: Icon(
            Icons.public_rounded,
            size: 40,
            color: context.colors.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: WeftSpace.lg),
        Text(
          context.l10n.bridgeFlowCookiesTitle,
          style: context.text.titleSmall,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: WeftSpace.sm),
        Text(
          // "Pick another way" only when there is one to pick.
          onTryAnother != null
              ? context.l10n.bridgeFlowCookiesBody
              : context.l10n.bridgeFlowCookiesOnlyWay(networkName),
          textAlign: TextAlign.center,
          style: context.text.bodySmall?.copyWith(
            color: context.colors.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: WeftSpace.lg),
        if (onTryAnother != null)
          FilledButton(
            onPressed: onTryAnother,
            child: Text(context.l10n.bridgeFlowTryAnotherWay),
          ),
        if (onUseAdminRoom != null)
          TextButton(
            onPressed: onUseAdminRoom,
            child: Text(context.l10n.bridgesAdvancedOpenChat(networkName)),
          ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(context.l10n.commonBack),
        ),
      ],
    );
  }
}

class _Done extends StatelessWidget {
  const _Done({
    required this.network,
    required this.onClose,
    this.alreadyConnected = false,
  });

  final ChatNetwork network;
  final VoidCallback onClose;

  /// Nothing was signed in just now: the bridge had a session already.
  final bool alreadyConnected;

  @override
  Widget build(BuildContext context) {
    // Live, because the step before it was "waiting for something you cannot
    // see", and this is that something having happened.
    return Semantics(
      liveRegion: true,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ExcludeSemantics(
            child: Icon(
              Icons.check_circle_rounded,
              size: 44,
              color: context.palette.online,
            ),
          ),
          const SizedBox(height: WeftSpace.lg),
          Text(
            context.l10n.bridgeFlowConnected(network.label),
            style: context.text.titleSmall,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: WeftSpace.sm),
          Text(
            alreadyConnected
                ? context.l10n.bridgeFlowAlreadyConnectedBody(network.label)
                // A new SimpleX profile has no contacts yet: the next step is
                // handing out its address, which Messengers shows.
                : network == ChatNetwork.simplex
                ? context.l10n.bridgeFlowSimplexConnectedBody
                : context.l10n.bridgeFlowConnectedBody,
            textAlign: TextAlign.center,
            style: context.text.bodySmall?.copyWith(
              color: context.colors.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: WeftSpace.lg),
          FilledButton(
            onPressed: onClose,
            child: Text(context.l10n.commonDone),
          ),
        ],
      ),
    );
  }
}

class _Failed extends StatefulWidget {
  const _Failed({
    required this.networkName,
    required this.message,
    required this.onClose,
    this.details,
    this.onRetry,
    this.retryLabel,
    this.onTryAnother,
    this.onUseQr,
    this.onUseAdminRoom,
  });

  final String networkName;
  final String message;

  /// The bridge's own words, kept for whoever has to work out what happened.
  final String? details;
  final VoidCallback? onRetry;

  /// What [onRetry] gets the person, when that is more than another try.
  final String? retryLabel;
  final VoidCallback? onTryAnother;
  final VoidCallback? onUseQr;
  final VoidCallback? onUseAdminRoom;
  final VoidCallback onClose;

  @override
  State<_Failed> createState() => _FailedState();
}

class _FailedState extends State<_Failed> {
  bool _details = false;

  @override
  Widget build(BuildContext context) {
    // The bridge's own words can name the account too.
    final details = switch (widget.details) {
      final text? => withoutUserIds(text),
      null => null,
    };
    return Semantics(
      liveRegion: true,
      child: ListView(
        shrinkWrap: true,
        children: [
          ExcludeSemantics(
            child: Icon(
              Icons.error_rounded,
              size: 44,
              color: context.colors.error,
            ),
          ),
          const SizedBox(height: WeftSpace.lg),
          Text(
            context.l10n.bridgeFlowFailed,
            style: context.text.titleSmall,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: WeftSpace.sm),
          Text(
            widget.message,
            textAlign: TextAlign.center,
            style: context.text.bodyMedium,
          ),
          if (details != null &&
              details.isNotEmpty &&
              details != widget.message) ...[
            Center(
              child: TextButton(
                onPressed: () => setState(() => _details = !_details),
                child: Text(context.l10n.bridgeFlowDetails),
              ),
            ),
            if (_details)
              SelectableText(
                details,
                textAlign: TextAlign.center,
                style: context.text.bodySmall?.copyWith(
                  color: context.colors.onSurfaceVariant,
                  fontFamily: 'monospace',
                ),
              ),
          ],
          const SizedBox(height: WeftSpace.lg),
          // Retry first, because most of what lands here is recoverable: an
          // expired QR, a mistyped code, a bridge that was restarting.
          if (widget.onRetry != null)
            FilledButton(
              onPressed: widget.onRetry,
              child: Text(widget.retryLabel ?? context.l10n.settingsTryAgain),
            ),
          if (widget.onUseQr != null) _UseQrButton(onPressed: widget.onUseQr!),
          if (widget.onTryAnother != null)
            TextButton(
              onPressed: widget.onTryAnother,
              child: Text(context.l10n.bridgeFlowTryAnotherWay),
            ),
          if (widget.onUseAdminRoom != null)
            TextButton(
              onPressed: widget.onUseAdminRoom,
              child: Text(
                context.l10n.bridgesAdvancedOpenChat(widget.networkName),
              ),
            ),
          TextButton(
            onPressed: widget.onClose,
            child: Text(context.l10n.commonClose),
          ),
        ],
      ),
    );
  }
}

class _Working extends StatelessWidget {
  const _Working({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    label: label,
    excludeSemantics: true,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const SizedBox(
          width: 24,
          height: 24,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
        const SizedBox(height: WeftSpace.md),
        Text(
          label,
          textAlign: TextAlign.center,
          style: context.text.bodySmall?.copyWith(
            color: context.colors.onSurfaceVariant,
          ),
        ),
      ],
    ),
  );
}

/// The network's mark over a heading and a line of explanation.
class _Header extends StatelessWidget {
  const _Header({
    required this.network,
    required this.title,
    this.subtitle,
    this.onLink,
  });

  final ChatNetwork network;
  final String title;
  final String? subtitle;

  /// Opens a link in [subtitle], which can be the bridge's own instruction.
  final ValueChanged<Uri>? onLink;

  @override
  Widget build(BuildContext context) {
    final column = Column(
      children: [
        ExcludeSemantics(child: NetworkGlyph(network: network, size: 40)),
        const SizedBox(height: WeftSpace.md),
        Semantics(
          header: true,
          child: Text(
            title,
            textAlign: TextAlign.center,
            style: context.text.titleMedium,
          ),
        ),
        if (subtitle != null && subtitle!.trim().isNotEmpty) ...[
          const SizedBox(height: WeftSpace.sm),
          _LinkedText(
            subtitle!,
            textAlign: TextAlign.center,
            style: context.text.bodySmall?.copyWith(
              color: context.colors.onSurfaceVariant,
            ),
            onLink: onLink,
          ),
        ],
      ],
    );
    // One node for the heading and its line, unless a link in the line has
    // to stay a node of its own that can be tapped.
    final linked =
        onLink != null && subtitle != null && _LinkedText.hasLink(subtitle!);
    return linked ? column : MergeSemantics(child: column);
  }
}
