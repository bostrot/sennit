import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show TextInput;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_store/weft_store.dart' show SettingsStore, WeftSettings;

import '../../app/first_start.dart';
import '../../app/first_start_page.dart';
import '../../app/localisation.dart';
import '../../app/session_providers.dart';
import '../../app/stores.dart';
import '../../services/account/account_deletion.dart'
    show forgetAccountProvider;
import '../bridges/bridge_external_sign_in.dart' show ExternalSignInException;
import 'browser_login.dart';
import 'login_look.dart';
import 'matrix_server_sheet.dart';

/// Where someone new lands unless they name a server of their own.
const String kDefaultHomeserver = 'matrix.aachen.dev';

/// What [LoginScreen] shows.
enum LoginPage { welcome, create, signIn }

/// Before anybody is signed in: a welcome with the two ways on, creating an
/// account, and signing in to one.
///
/// The server is looked up by itself as soon as either form opens, and named
/// in a card with a way to change it. It is still checked on its own: telling
/// someone their password is wrong when the real problem was the server
/// address is how people end up believing their account is broken.
class LoginScreen extends ConsumerStatefulWidget {
  const LoginScreen({super.key, this.start = LoginPage.welcome, this.ended});

  /// Where it opens; somebody whose session has run out signs in straight
  /// away.
  final LoginPage start;

  /// The account the server ended the session of, whose chats and keys are
  /// still on this device. It is the one to sign in to again.
  final EndedSession? ended;

  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen> {
  final _homeserver = TextEditingController(text: kDefaultHomeserver);
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _inviteCode = TextEditingController();

  late LoginPage _page = widget.start;

  HomeserverDiscovery? _discovery;

  /// How the server lets people in; null until it has been asked.
  LoginMethods? _methods;

  /// What the server wants from a new account; null when it could not be
  /// asked, in which case the form is offered and the server answers on
  /// submit.
  RegistrationOffer? _offer;

  /// Creating an account rather than signing in to one.
  bool get _creating => _page == LoginPage.create;
  bool _busy = false;

  /// The server being looked up right now; the form can be filled in
  /// meanwhile.
  Future<void>? _lookup;

  /// Why the server could not be looked up.
  String? _serverError;

  bool _showPassword = false;

  /// A sign-in is open in the browser; the screen waits for it to come back.
  bool _inBrowser = false;
  String? _error;
  _At _errorAt = _At.form;

  /// The username this device signed in or up with before, offered under
  /// the error when an e-mail address was tried on a server that takes none.
  String? _suggestedUsername;

  @override
  void initState() {
    super.initState();
    if (widget.ended case final ended?) {
      if (ended.homeserver.isNotEmpty) _homeserver.text = ended.homeserver;
      _username.text = switch (LoginIdentifier.parse(ended.userId)) {
        MatrixIdLogin(:final localpart) => localpart,
        _ => ended.userId,
      };
    }
    if (_page != LoginPage.welcome) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_resolveServer());
      });
    }
  }

  @override
  void dispose() {
    _homeserver.dispose();
    _username.dispose();
    _password.dispose();
    _inviteCode.dispose();
    super.dispose();
  }

  bool get _serverResolved => _discovery != null;

  /// A server that named no way in at all is offered the password form, as
  /// it always was: most of those take one and only forgot to say so.
  bool get _supportsPassword {
    final methods = _methods;
    if (methods == null) return true;
    return methods.password || (!methods.any && !methods.unsupported);
  }

  bool get _supportsSso => _methods?.sso ?? false;

  OAuthServer? get _oauth => _methods?.oauth;

  /// The server named its ways in and Sennit can do none of them.
  bool get _unsupported => _methods?.unsupported ?? false;

  /// New accounts are made on the OAuth server's own page, when it has one.
  bool get _createsInBrowser => _oauth?.canRegister ?? false;

  /// Whether the create form has anything to submit to.
  bool get _canCreate =>
      _createsInBrowser ||
      (_oauth == null &&
          _offer != RegistrationOffer.closed &&
          _offer != RegistrationOffer.unsupported);

  /// The server as the user knows it, for sentences about it.
  String get _serverName =>
      _discovery?.serverName ?? _discovery?.baseUrl.host ?? _homeserver.text;

  /// The server field names the community server, typed or resolved.
  bool get _onCommunityServer =>
      _serverName.trim().toLowerCase() == kDefaultHomeserver;

  /// The localpart as the server will store it. Matrix localparts are
  /// lowercase, and a phone keyboard capitalises the first letter of a name.
  String get _newLocalpart => _username.text.trim().toLowerCase();

  /// Notes whether the account being signed in to is a new one, which decides
  /// the pages that follow and the design they start with.
  void _noteCreated(bool created) {
    if (_settings case final settings?) {
      final start = FirstStart(settings);
      created ? start.creating() : start.notCreated();
      ref.read(settingsRevisionProvider.notifier).bump();
    }
  }

  SettingsStore? get _settings {
    try {
      return ref.read(storesProvider).settings;
    } on Object {
      return null;
    }
  }

  /// Whether [server], from a typed `@name:server`, is the one resolved.
  bool _isResolvedServer(String server) {
    final name = server.toLowerCase();
    return name == _serverName.toLowerCase() ||
        name == _discovery?.baseUrl.host.toLowerCase();
  }

  /// Looks the server up, once at a time; [_serverError] says when it failed.
  Future<void> _resolveServer() {
    return _lookup ??= () async {
      setState(() => _serverError = null);
      try {
        await _lookUpServer();
      } on Exception catch (e) {
        if (mounted) setState(() => _serverError = _humanize(e));
      } finally {
        _lookup = null;
        if (mounted) setState(() {});
      }
    }();
  }

  /// Whether the server is known, waiting for the look-up when it is not.
  Future<bool> _serverReady() async {
    if (!_serverResolved) await _resolveServer();
    return mounted && _serverResolved;
  }

  /// Resolves the server field and asks it how it lets people in.
  Future<void> _lookUpServer() async {
    final session = ref.read(matrixSessionProvider);
    final discovery = await session.checkHomeserver(_homeserver.text);
    final methods = await session.loginMethods();
    // Asked now rather than on the way into the create form, so that form
    // opens already knowing whether it has an invite-code field.
    RegistrationOffer? offer;
    try {
      offer = await session.registrationOffer();
    } on Exception {
      offer = null;
    }
    if (!mounted) return;
    setState(() {
      _discovery = discovery;
      _methods = methods;
      _offer = offer;
    });
  }

  /// Another server for either form, looked up straight away.
  void _useServer(String address) {
    setState(() {
      _homeserver.text = address.trim();
      _discovery = null;
      _methods = null;
      _offer = null;
      _error = null;
      _errorAt = _At.form;
    });
    unawaited(_resolveServer());
  }

  Future<void> _changeServer() async {
    final address = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _ServerSheet(
        address: _homeserver.text,
        community: _onCommunityServer,
      ),
    );
    if (address != null && mounted) _useServer(address);
  }

  void _go(LoginPage page) {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _page = page;
      _error = null;
      _errorAt = _At.form;
      _suggestedUsername = null;
      _showPassword = false;
    });
    if (page != LoginPage.welcome && !_serverResolved) {
      unawaited(_resolveServer());
    }
  }

  Future<void> _signIn() async {
    final l10n = context.l10n;
    final identifier = LoginIdentifier.parse(_username.text);
    if (identifier == null || _password.text.isEmpty) {
      setState(() => _sayMissing(name: identifier == null));
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _errorAt = _At.form;
      _suggestedUsername = null;
    });
    final session = ref.read(matrixSessionProvider);
    // An account from before, whatever an earlier try here was for.
    _noteCreated(false);
    try {
      final String? userId;
      switch (identifier) {
        case EmailLogin(:final address):
          await session.loginWithEmail(
            email: address,
            password: _password.text,
          );
          userId = null;
        case MatrixIdLogin(:final server, userId: final id):
          // The address names its own server: sign in there, not on the one
          // the field happened to hold.
          if (!_isResolvedServer(server)) {
            _homeserver.text = server;
            await _lookUpServer();
          }
          await session.loginWithPassword(
            username: id,
            password: _password.text,
          );
          userId = id;
        case LocalpartLogin(:final localpart):
          await session.loginWithPassword(
            username: localpart,
            password: _password.text,
          );
          userId = '@$localpart:$_serverName';
      }
      // A successful login is the moment the password manager should offer to
      // save what was typed; without this commit it never asks.
      TextInput.finishAutofillContext();
      if (userId != null) _settings?.setString(WeftSettings.lastUserId, userId);
      // The auth gate reacts to the session state change; nothing to do here.
    } on PasswordLoginException catch (e) {
      if (!mounted) return;
      setState(() => _showPasswordFailure(l10n, e.reason, identifier));
    } on Exception catch (e) {
      if (!mounted) return;
      setState(() => _error = _humanize(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _showPasswordFailure(
    AppL10n l10n,
    PasswordLoginFailure reason,
    LoginIdentifier identifier,
  ) {
    final email = identifier is EmailLogin;
    final (at, message) = switch (reason) {
      .emailUnsupported => (_At.username, _emailHint(l10n)),
      .noSuchUser when !email => (_At.username, l10n.loginErrorNoSuchUser),
      .wrongPassword when !email => (
        _At.password,
        l10n.loginErrorWrongPassword,
      ),
      .wrongCredentials when email => (_At.password, l10n.loginErrorEmailWrong),
      .deactivated => (_At.form, l10n.loginErrorDeactivated),
      .rateLimited => (_At.form, l10n.loginErrorRateLimited),
      _ => (_At.password, l10n.loginErrorWrongCredentials),
    };
    _errorAt = at;
    _error = message;
  }

  /// The e-mail address was not something the server signs in with: name
  /// the username instead, and offer it when this device knows it.
  String _emailHint(AppL10n l10n) {
    final known = LoginIdentifier.parse(
      _settings?.getString(WeftSettings.lastUserId) ?? '',
    );
    if (known case MatrixIdLogin(
      :final localpart,
      :final server,
    ) when _isResolvedServer(server)) {
      _suggestedUsername = localpart;
      return l10n.loginErrorUseKnownUsername(localpart);
    }
    return l10n.loginErrorUseUsername;
  }

  void _useSuggestedUsername() {
    final username = _suggestedUsername;
    if (username == null) return;
    setState(() {
      _username.text = username;
      _suggestedUsername = null;
      _error = null;
      _errorAt = _At.form;
    });
  }

  /// Gives the kept account up, for somebody who wants a different one here.
  /// The only place its data goes, and only after they were told what goes.
  Future<void> _useAnotherAccount(EndedSession ended) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) {
        final l10n = context.l10n;
        return AlertDialog(
          title: Text(l10n.sessionOtherAccountTitle),
          content: Text(l10n.sessionOtherAccountBody(ended.userId)),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(l10n.commonCancel),
            ),
            TextButton(
              style: TextButton.styleFrom(
                foregroundColor: context.colors.error,
              ),
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(l10n.sessionOtherAccountAction),
            ),
          ],
        );
      },
    );
    if (sure != true || !mounted) return;
    setState(() => _busy = true);
    try {
      await ref.read(forgetAccountProvider)();
      // The gate shows the welcome page now.
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _forgotPassword() async {
    final l10n = context.l10n;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.loginForgotPassword),
        content: Text(l10n.loginForgotPasswordBody(_serverName)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(l10n.commonClose),
          ),
        ],
      ),
    );
  }

  /// Signs in — or, with [create], signs up — on the server's own page in
  /// the browser: next-gen OAuth when the server has it, the legacy SSO
  /// redirect otherwise, with [ssoProvider] picking one of its buttons.
  Future<void> _signInInBrowser({
    bool create = false,
    String? ssoProvider,
  }) async {
    final l10n = context.l10n;
    final session = ref.read(matrixSessionProvider);
    final browser = ref.read(browserLoginProvider);
    setState(() {
      _busy = true;
      _inBrowser = true;
      _error = null;
      _errorAt = _At.form;
    });
    try {
      if (_oauth != null) {
        OidcLoginSession? attempt;
        final callback = await browser.run((redirect) async {
          attempt = await session.beginOAuthLogin(redirect, create: create);
          return attempt!.authenticationUri;
        }, doneText: l10n.loginBrowserDone);
        if (callback == null || attempt == null) return;
        if (mounted) setState(() => _inBrowser = false);
        _noteCreated(create);
        await session.completeOAuthLogin(attempt!, callback);
      } else {
        final callback = await browser.run(
          (redirect) async => session.ssoRedirectUrl(
            redirect.toString(),
            providerId: ssoProvider,
          ),
          doneText: l10n.loginBrowserDone,
        );
        if (callback == null) return;
        if (mounted) setState(() => _inBrowser = false);
        _noteCreated(false);
        await session.completeSsoLogin(callback);
      }
      // The auth gate reacts to the session state change; nothing to do here.
    } on BrowserLoginException catch (e) {
      if (!mounted) return;
      setState(
        () => _error = switch (e.reason) {
          BrowserLoginFailure.denied => l10n.loginBrowserDenied,
          BrowserLoginFailure.mismatch ||
          BrowserLoginFailure.incomplete => l10n.loginBrowserIncomplete,
        },
      );
    } on ExternalSignInException catch (e) {
      if (!mounted) return;
      setState(() => _error = e.message);
    } on Exception catch (e) {
      if (!mounted) return;
      setState(() => _error = _humanize(e));
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _inBrowser = false;
        });
      }
    }
  }

  Future<void> _createAccount() async {
    if (_createsInBrowser) return _signInInBrowser(create: true);
    final l10n = context.l10n;
    final username = _newLocalpart;
    if (username.isEmpty || _password.text.isEmpty) {
      setState(() => _sayMissing(name: username.isEmpty));
      return;
    }
    if (_offer == RegistrationOffer.needsToken &&
        _inviteCode.text.trim().isEmpty) {
      setState(() {
        _errorAt = _At.inviteCode;
        _error = l10n.loginErrorInviteMissing;
      });
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
      _errorAt = _At.form;
    });
    _noteCreated(true);
    try {
      await ref
          .read(matrixSessionProvider)
          .register(
            username: username,
            password: _password.text,
            registrationToken: _inviteCode.text,
          );
      // The password manager keeps what the field holds, and the account is
      // the localpart as registered: not a capitalised or space-padded
      // version of it, which is not what the server knows.
      _username.text = username;
      // The moment the password manager should offer to keep the new
      // credentials — the one login nobody has anywhere else yet.
      TextInput.finishAutofillContext();
      _settings?.setString(WeftSettings.lastUserId, '@$username:$_serverName');
    } on Exception catch (e) {
      _noteCreated(false);
      if (!mounted) return;
      setState(() => _showRegistrationFailure(l10n, e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Says why the account could not be made, at the field it is about.
  void _showRegistrationFailure(AppL10n l10n, Exception e) {
    final text = e.toString();
    final (at, message) = switch (e) {
      RegistrationException(:final reason) => switch (reason) {
        RegistrationFailure.closed => (
          _At.form,
          l10n.loginCreateClosed(_serverName),
        ),
        RegistrationFailure.unsupported => (
          _At.form,
          l10n.loginCreateUnsupported(_serverName),
        ),
        RegistrationFailure.tokenRequired => (
          _At.inviteCode,
          l10n.loginErrorInviteMissing,
        ),
        RegistrationFailure.tokenRejected => (
          _At.inviteCode,
          l10n.loginErrorInviteRejected,
        ),
      },
      _ when text.contains('M_USER_IN_USE') || text.contains('M_EXCLUSIVE') => (
        _At.username,
        l10n.loginErrorUsernameTaken,
      ),
      _ when text.contains('M_INVALID_USERNAME') => (
        _At.username,
        l10n.loginErrorUsernameInvalid,
      ),
      _ when text.contains('M_WEAK_PASSWORD') || text.contains('M_PASSWORD_') =>
        (_At.password, l10n.loginErrorPasswordWeak),
      _ => (_At.form, _humanize(e)),
    };
    _errorAt = at;
    _error = message;
  }

  /// What is wrong with a field is over once it is being corrected.
  void _corrected(_At at) {
    if (_error == null || _errorAt != at) return;
    setState(() {
      _error = null;
      _suggestedUsername = null;
    });
  }

  void _sayMissing({required bool name}) {
    _suggestedUsername = null;
    _errorAt = name ? _At.username : _At.password;
    _error = name
        ? context.l10n.loginErrorUsernameMissing
        : context.l10n.loginErrorPasswordMissing;
  }

  /// Turns SDK and network errors into something a person can act on.
  String _humanize(Exception e) {
    final l10n = context.l10n;
    final text = e.toString();
    if (e is FormatException) return l10n.loginErrorServerAddress;
    if (e is OtherAccountException) {
      return l10n.loginErrorOtherAccount(e.kept.userId);
    }
    if (text.contains('M_FORBIDDEN')) return l10n.loginErrorWrongCredentials;
    if (text.contains('M_USER_DEACTIVATED')) return l10n.loginErrorDeactivated;
    if (text.contains('M_LIMIT_EXCEEDED')) return l10n.loginErrorRateLimited;
    if (text.contains('SocketException') ||
        text.contains('Failed host lookup')) {
      return l10n.loginErrorUnreachable;
    }
    debugPrint('weft: signing in failed: $e');
    return l10n.loginErrorTryAgain;
  }

  /// The server's named SSO buttons are the only way in; a main button would
  /// have nothing of its own to do.
  bool get _ssoButtonsOnly =>
      _serverResolved &&
      !_supportsPassword &&
      _oauth == null &&
      _supportsSso &&
      _methods!.ssoProviders.isNotEmpty;

  String get _primaryLabel => _creating
      ? context.l10n.loginCreateAccount
      : _supportsPassword || _unsupported
      ? context.l10n.loginSignIn
      : _oauth != null
      ? context.l10n.loginContinueWith(_serverName)
      : context.l10n.loginSso;

  /// What the main button does; null when the server leaves it nothing.
  VoidCallback? get _primaryAction {
    if (_busy) return null;
    if (_creating) return _canCreate ? () => unawaited(_submit()) : null;
    if (_unsupported) return null;
    return () => unawaited(_submit());
  }

  /// Sends the form, once the server it is for has answered. The answer can
  /// change the form, and then it is the reader's turn again.
  Future<void> _submit() async {
    if (_busy) return;
    final waited = !_serverResolved;
    if (waited) {
      setState(() => _busy = true);
      final ready = await _serverReady();
      if (!mounted) return;
      setState(() => _busy = false);
      if (!ready) return;
    }
    if (_creating) {
      if (waited && (!_canCreate || _createsInBrowser)) return;
      return _createAccount();
    }
    if (_supportsPassword) return _signIn();
    if (waited) return;
    return _signInInBrowser();
  }

  @override
  Widget build(BuildContext context) => LoginBackdrop(
    child: PopScope(
      canPop: _back == null,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _back?.call();
      },
      child: Scaffold(
        backgroundColor: Colors.transparent,
        // The colours stay; only what is on them changes.
        body: Builder(
          builder: (context) => AnimatedSwitcher(
            duration: context.motion.slow,
            switchInCurve: WeftMotion.enter,
            switchOutCurve: WeftMotion.enter.flipped,
            transitionBuilder: (child, animation) => FadeTransition(
              opacity: animation,
              child: SlideTransition(
                position: Tween(
                  begin: const Offset(0, 0.04),
                  end: Offset.zero,
                ).animate(animation),
                child: child,
              ),
            ),
            child: KeyedSubtree(
              key: ValueKey(_page),
              child: switch (_page) {
                LoginPage.welcome => LoginWelcome(
                  onCreate: () => _go(LoginPage.create),
                  onSignIn: () => _go(LoginPage.signIn),
                ),
                LoginPage.create => _create(context),
                LoginPage.signIn => _signInPage(context),
              },
            ),
          ),
        ),
      ),
    ),
  );

  VoidCallback? get _back =>
      _busy || _page == LoginPage.welcome || widget.start != LoginPage.welcome
      ? null
      : () => _go(LoginPage.welcome);

  Widget _create(BuildContext context) {
    final l10n = context.l10n;
    final form = _canCreate && !_createsInBrowser;
    final needsCode = _offer == RegistrationOffer.needsToken;
    return LoginFormPage(
      title: l10n.loginCreateAccount,
      onBack: _back,
      footer: [_serverLine(context), _links(context)],
      children: [
        if (_createsInBrowser)
          _Said(l10n.loginCreateInBrowser(_serverName))
        else if (!_canCreate)
          _Said(
            _offer == RegistrationOffer.closed || _oauth != null
                ? l10n.loginCreateClosed(_serverName)
                : l10n.loginCreateUnsupported(_serverName),
          ),
        if (form)
          // The `new…` hints are what tell a password manager this is a
          // sign-up: it offers to generate a password instead of offering the
          // ones it has for other accounts.
          AutofillGroup(
            // Saved on success only; see [_signInPage].
            onDisposeAction: AutofillContextAction.cancel,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _usernameField(context, AutofillHints.newUsername),
                const SizedBox(height: WeftSpace.md),
                _passwordField(
                  context,
                  AutofillHints.newPassword,
                  last: !needsCode,
                ),
              ],
            ),
          ),
        if (form && needsCode) ...[
          const SizedBox(height: WeftSpace.md),
          TextField(
            controller: _inviteCode,
            onChanged: (_) => _corrected(_At.inviteCode),
            inputFormatters: const [TabMovesFocusFormatter()],
            enabled: !_busy,
            autocorrect: false,
            enableSuggestions: false,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => unawaited(_submit()),
            decoration: _decoration(
              context,
              _At.inviteCode,
              l10n.loginInviteCodeField,
            ),
          ),
          if (_errorAt != _At.inviteCode) ...[
            const SizedBox(height: WeftSpace.xs),
            Text(
              l10n.loginInviteCodeHelp,
              style: context.text.bodySmall?.copyWith(
                color: context.colors.onSurfaceVariant,
              ),
            ),
          ],
        ],
        const SizedBox(height: WeftSpace.xl),
        ..._formError(),
        _mainButton(),
        ..._browserWait(context),
      ],
    );
  }

  Widget _signInPage(BuildContext context) {
    final l10n = context.l10n;
    return LoginFormPage(
      title: l10n.loginWelcomeBack,
      onBack: _back,
      footer: [
        if (widget.ended case final ended?)
          Center(
            child: TextButton(
              onPressed: _busy
                  ? null
                  : () => unawaited(_useAnotherAccount(ended)),
              child: Text(l10n.sessionOtherAccount),
            ),
          ),
        _serverLine(context),
      ],
      children: [
        if (widget.ended case final ended?) ...[
          _Said(l10n.sessionEndedBody(ended.userId)),
          const SizedBox(height: WeftSpace.lg),
        ],
        if (_unsupported)
          _Said(l10n.loginNoSupportedMethod(_serverName))
        else if (!_supportsPassword)
          _Said(l10n.loginBrowserHint(_serverName))
        else
          // One autofill group over both fields, with the standard hints:
          // this is the entire contract a password manager needs to offer
          // credentials here and to prompt to save them.
          AutofillGroup(
            // Saved on a successful sign-in only. The default commits whenever
            // the form goes away, which offered to save — or to overwrite a
            // good saved password with — whatever was in the fields, before
            // the server had said a word.
            onDisposeAction: AutofillContextAction.cancel,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _usernameField(context, AutofillHints.username),
                if (_suggestedUsername case final username?)
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton(
                      onPressed: _busy ? null : _useSuggestedUsername,
                      child: Text(l10n.loginUseUsername(username)),
                    ),
                  ),
                const SizedBox(height: WeftSpace.md),
                _passwordField(context, AutofillHints.password, last: true),
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: TextButton(
                    onPressed: _busy ? null : _forgotPassword,
                    child: Text(l10n.loginForgotPassword),
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: WeftSpace.md),
        ..._formError(),
        if (!_ssoButtonsOnly) _mainButton(),
        // One button per identity provider the server names, or — on a server
        // with a password form beside it — one generic one. A passkey is one
        // of the ways on the server's own page.
        if (_serverResolved) ...[
          if (_supportsPassword && _oauth != null)
            ..._browserButton(l10n.loginContinueWith(_serverName)),
          if (_supportsSso) ...[
            for (final provider in _methods!.ssoProviders)
              ..._browserButton(
                l10n.loginContinueWith(provider.name),
                provider: provider.id,
              ),
            if (_supportsPassword && _methods!.ssoProviders.isEmpty)
              ..._browserButton(l10n.loginSso),
          ],
        ],
        ..._browserWait(context),
      ],
    );
  }

  InputDecoration _decoration(
    BuildContext context,
    _At at,
    String label, {
    Widget? suffix,
  }) => loginFieldDecoration(
    context,
    label: label,
    suffix: suffix,
    error: _errorAt == at ? _error : null,
    errorLabel: _failed,
  );

  String _failed(String message) => _creating
      ? context.l10n.loginCreateFailed(message)
      : context.l10n.loginFailed(message);

  Widget _usernameField(BuildContext context, String autofill) => TextField(
    controller: _username,
    onChanged: (_) => _corrected(_At.username),
    inputFormatters: const [TabMovesFocusFormatter()],
    enabled: !_busy,
    autocorrect: false,
    autofillHints: [autofill],
    keyboardType: TextInputType.name,
    textInputAction: TextInputAction.next,
    decoration: _decoration(
      context,
      _At.username,
      context.l10n.loginUsernameField,
    ),
  );

  Widget _passwordField(
    BuildContext context,
    String autofill, {
    required bool last,
  }) => TextField(
    controller: _password,
    onChanged: (_) => _corrected(_At.password),
    inputFormatters: const [TabMovesFocusFormatter()],
    enabled: !_busy,
    obscureText: !_showPassword,
    autocorrect: false,
    enableSuggestions: false,
    autofillHints: [autofill],
    textInputAction: last ? TextInputAction.done : TextInputAction.next,
    onSubmitted: last ? (_) => unawaited(_submit()) : null,
    decoration: _decoration(
      context,
      _At.password,
      context.l10n.loginPasswordField,
      // Out of the Tab order: Tab leads from the password on to the next
      // field or the button.
      suffix: ExcludeFocusTraversal(
        child: Padding(
          padding: const EdgeInsetsDirectional.only(end: WeftSpace.xs),
          child: IconButton(
            tooltip: _showPassword
                ? context.l10n.loginHidePassword
                : context.l10n.loginShowPassword,
            icon: Icon(
              _showPassword
                  ? Icons.visibility_off_outlined
                  : Icons.visibility_outlined,
              size: 22,
            ),
            onPressed: () => setState(() => _showPassword = !_showPassword),
          ),
        ),
      ),
    ),
  );

  /// The label outlives the spinner that replaces it, so a reader who comes
  /// back to the button is told more than "button".
  Widget _mainButton() => Semantics(
    label: _busy ? context.l10n.loginWorking : _primaryLabel,
    excludeSemantics: true,
    button: true,
    enabled: _primaryAction != null,
    onTap: _primaryAction,
    child: LoginMainButton(
      onPressed: _primaryAction,
      child: AnimatedSwitcher(
        duration: context.motion.fast,
        child: BusyLabel(_primaryLabel, key: ValueKey(_busy), busy: _busy),
      ),
    ),
  );

  List<Widget> _browserButton(String label, {String? provider}) => [
    const SizedBox(height: WeftSpace.md),
    LoginOtherButton(
      label,
      onPressed: _busy
          ? null
          : () => unawaited(_signInInBrowser(ssoProvider: provider)),
    ),
  ];

  List<Widget> _browserWait(BuildContext context) => [
    if (_inBrowser) ...[
      const SizedBox(height: WeftSpace.md),
      Text(
        context.l10n.loginBrowserWaiting,
        textAlign: TextAlign.center,
        style: context.text.bodyMedium?.copyWith(
          color: context.colors.onSurfaceVariant,
        ),
      ),
      TextButton(
        onPressed: ref.read(browserLoginProvider).cancel,
        child: Text(context.l10n.commonCancel),
      ),
    ],
  ];

  /// What went wrong and belongs to no field.
  List<Widget> _formError() => [
    if (_error case final message? when _errorAt == _At.form) ...[
      LoginError(message, label: _failed(message)),
      const SizedBox(height: WeftSpace.md),
    ],
  ];

  /// Where the account is or will be, in one small line.
  Widget _serverLine(BuildContext context) {
    final failed = _serverError;
    final style = context.text.bodyMedium;
    final quiet = style?.copyWith(color: context.colors.onSurfaceVariant);
    return Center(
      child: TextButton(
        onPressed: _busy ? null : _changeServer,
        child: Wrap(
          alignment: WrapAlignment.center,
          children: [
            if (failed != null)
              Semantics(
                liveRegion: true,
                child: Text(
                  failed,
                  textAlign: TextAlign.center,
                  style: style?.copyWith(color: context.colors.error),
                ),
              )
            else
              Text(_serverName, style: quiet),
            Text('  ·  ', style: quiet, semanticsLabel: ''),
            Text(
              context.l10n.loginChange,
              style: style?.copyWith(
                color: _busy ? null : context.colors.primary,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// The terms and the privacy of the server the account is made on.
  Widget _links(BuildContext context) {
    final style = TextButton.styleFrom(
      foregroundColor: context.colors.onSurfaceVariant,
      textStyle: context.text.bodySmall?.copyWith(fontWeight: FontWeight.w600),
    );
    return Wrap(
      alignment: WrapAlignment.center,
      children: [
        if (_onCommunityServer)
          TextButton(
            style: style,
            onPressed: () => unawaited(openCommunityTerms(context)),
            child: Text(context.l10n.communityServerTerms),
          ),
        TextButton(
          style: style,
          onPressed: () => unawaited(
            showServerPrivacySheet(context, community: _onCommunityServer),
          ),
          child: Text(context.l10n.loginPrivacy),
        ),
      ],
    );
  }
}

/// What an error belongs to, and so where it is said.
enum _At { username, password, inviteCode, form }

/// A sentence in place of a form.
class _Said extends StatelessWidget {
  const _Said(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: context.text.bodyLarge?.copyWith(
      color: context.colors.onSurfaceVariant,
      height: 1.4,
    ),
  );
}

/// Asks for another server's address.
class _ServerSheet extends StatefulWidget {
  const _ServerSheet({required this.address, required this.community});

  final String address;

  /// Whether the server in use is the community server.
  final bool community;

  @override
  State<_ServerSheet> createState() => _ServerSheetState();
}

class _ServerSheetState extends State<_ServerSheet> {
  late final _address = TextEditingController(text: widget.address)
    ..selection = TextSelection(
      baseOffset: 0,
      extentOffset: widget.address.length,
    );

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  void _use() {
    if (_address.text.trim().isEmpty) return;
    Navigator.of(context).pop(_address.text);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsetsDirectional.only(
          start: WeftSpace.xl,
          end: WeftSpace.xl,
          bottom: WeftSpace.xl + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              l10n.loginChangeServer,
              style: context.text.titleLarge?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: WeftSpace.lg),
            TextField(
              controller: _address,
              inputFormatters: const [TabMovesFocusFormatter()],
              autocorrect: false,
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.go,
              onSubmitted: (_) => _use(),
              decoration: loginFieldDecoration(
                context,
                label: l10n.loginServerField,
              ),
            ),
            const SizedBox(height: WeftSpace.lg),
            LoginMainButton(onPressed: _use, child: Text(l10n.commonContinue)),
            const SizedBox(height: WeftSpace.lg),
            if (widget.community) const CommunityServerNote(),
            Wrap(
              children: [
                FirstStartLink(
                  l10n.loginPrivacy,
                  onPressed: () => unawaited(
                    showServerPrivacySheet(
                      context,
                      community: widget.community,
                    ),
                  ),
                ),
                FirstStartLink(
                  l10n.loginWhatIsServer,
                  onPressed: () => unawaited(
                    showMatrixServerSheet(
                      context,
                      onUseDefault: () =>
                          Navigator.of(context).pop(kDefaultHomeserver),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
