import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show TextInput;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_store/weft_store.dart' show SettingsStore, WeftSettings;

import '../../app/localisation.dart';

import '../../app/session_providers.dart';
import '../../app/stores.dart';
import '../bridges/bridge_external_sign_in.dart' show ExternalSignInException;
import 'browser_login.dart';
import 'matrix_server_sheet.dart';

/// Where someone new lands unless they name a server of their own.
const String kDefaultHomeserver = 'matrix.aachen.dev';

/// Sign-in: resolve a homeserver, then authenticate against it — or create
/// the account there first.
///
/// The server is validated as its own step. Telling someone their password is
/// wrong when the real problem was the server address is a bad experience, and
/// it is also how people end up believing their account is broken.
class LoginScreen extends ConsumerStatefulWidget {
  const LoginScreen({super.key});

  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen> {
  final _homeserver = TextEditingController(text: kDefaultHomeserver);
  final _username = TextEditingController();
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  final _inviteCode = TextEditingController();

  HomeserverDiscovery? _discovery;

  /// How the server lets people in; null until it has been asked.
  LoginMethods? _methods;

  /// What the server wants from a new account; null when it could not be
  /// asked, in which case the form is offered and the server answers on
  /// submit.
  RegistrationOffer? _offer;

  /// Creating an account rather than signing in to one.
  bool _creating = false;
  bool _busy = false;

  /// A sign-in is open in the browser; the screen waits for it to come back.
  bool _inBrowser = false;
  String? _error;

  /// The username this device signed in or up with before, offered under
  /// the error when an e-mail address was tried on a server that takes none.
  String? _suggestedUsername;

  @override
  void dispose() {
    _homeserver.dispose();
    _username.dispose();
    _password.dispose();
    _confirm.dispose();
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

  Future<void> _resolveServer() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _lookUpServer();
    } on Exception catch (e) {
      if (!mounted) return;
      setState(() => _error = _humanize(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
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

  /// Picked from the Matrix explainer: back to the server a new install
  /// starts with, resolved straight away.
  void _useDefaultServer() {
    setState(() {
      _homeserver.text = kDefaultHomeserver;
      _discovery = null;
      _methods = null;
      _offer = null;
    });
    _resolveServer();
  }

  Future<void> _signIn() async {
    final l10n = context.l10n;
    final identifier = LoginIdentifier.parse(_username.text);
    if (identifier == null || _password.text.isEmpty) {
      setState(() {
        _error = l10n.loginErrorSignInFieldsMissing;
        _suggestedUsername = null;
      });
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _suggestedUsername = null;
    });
    final session = ref.read(matrixSessionProvider);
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
    final userId = switch (identifier) {
      MatrixIdLogin(:final userId) => userId,
      LocalpartLogin(:final localpart) => '@$localpart:$_serverName',
      EmailLogin() => null,
    };
    _error = switch (reason) {
      PasswordLoginFailure.emailUnsupported => _emailHint(l10n),
      PasswordLoginFailure.wrongCredentials when identifier is EmailLogin =>
        l10n.loginErrorEmailWrong,
      PasswordLoginFailure.noSuchUser when userId != null =>
        l10n.loginErrorNoSuchUser(userId),
      PasswordLoginFailure.wrongPassword when userId != null =>
        l10n.loginErrorWrongPassword(userId),
      PasswordLoginFailure.deactivated => l10n.loginErrorDeactivated,
      PasswordLoginFailure.rateLimited => l10n.loginErrorRateLimited,
      _ => l10n.loginErrorWrongCredentials,
    };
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
    return l10n.loginErrorUseUsername(_serverName);
  }

  void _useSuggestedUsername() {
    final username = _suggestedUsername;
    if (username == null) return;
    setState(() {
      _username.text = username;
      _suggestedUsername = null;
      _error = null;
    });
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
    final String? problem;
    if (username.isEmpty || _password.text.isEmpty) {
      problem = l10n.loginErrorFieldsMissing;
    } else if (_password.text != _confirm.text) {
      problem = l10n.loginErrorPasswordMismatch;
    } else if (_offer == RegistrationOffer.needsToken &&
        _inviteCode.text.trim().isEmpty) {
      problem = l10n.loginErrorInviteMissing;
    } else {
      problem = null;
    }
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
    });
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
      if (!mounted) return;
      setState(() => _error = _humanizeRegistration(l10n, e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _setCreating(bool creating) {
    setState(() {
      _creating = creating;
      _error = null;
    });
  }

  String _humanizeRegistration(AppL10n l10n, Exception e) {
    if (e is RegistrationException) {
      return switch (e.reason) {
        RegistrationFailure.closed => l10n.loginCreateClosed(_serverName),
        RegistrationFailure.unsupported => l10n.loginCreateUnsupported(
          _serverName,
        ),
        RegistrationFailure.tokenRequired => l10n.loginErrorInviteMissing,
        RegistrationFailure.tokenRejected => l10n.loginErrorInviteRejected,
      };
    }
    final text = e.toString();
    if (text.contains('M_USER_IN_USE') || text.contains('M_EXCLUSIVE')) {
      return l10n.loginErrorUsernameTaken;
    }
    if (text.contains('M_INVALID_USERNAME')) {
      return l10n.loginErrorUsernameInvalid;
    }
    if (text.contains('M_WEAK_PASSWORD') || text.contains('M_PASSWORD_')) {
      return l10n.loginErrorPasswordWeak;
    }
    return _humanize(e);
  }

  /// Turns SDK and network errors into something a person can act on.
  String _humanize(Exception e) {
    final l10n = context.l10n;
    final text = e.toString();
    if (e is FormatException) return l10n.loginErrorServerAddress;
    if (text.contains('M_FORBIDDEN')) return l10n.loginErrorWrongCredentials;
    if (text.contains('M_USER_DEACTIVATED')) return l10n.loginErrorDeactivated;
    if (text.contains('M_LIMIT_EXCEEDED')) return l10n.loginErrorRateLimited;
    if (text.contains('SocketException') ||
        text.contains('Failed host lookup')) {
      return l10n.loginErrorUnreachable;
    }
    return l10n.loginErrorUnknown(text);
  }

  String get _primaryLabel => !_serverResolved
      ? context.l10n.commonContinue
      : _creating
      ? context.l10n.loginCreateAccount
      : _supportsPassword || _unsupported
      ? context.l10n.loginSignIn
      : _oauth != null
      ? context.l10n.loginContinueWith(_serverName)
      : context.l10n.loginSso;

  VoidCallback? get _primaryAction => !_serverResolved
      ? _resolveServer
      : _creating
      ? (_canCreate ? _createAccount : null)
      : _supportsPassword
      ? _signIn
      : _oauth != null ||
            (_supportsSso && (_methods?.ssoProviders.isEmpty ?? true))
      ? _signInInBrowser
      : null;

  /// The server's named SSO buttons are the only way in; a main button would
  /// have nothing of its own to do.
  bool get _ssoButtonsOnly =>
      _serverResolved &&
      !_creating &&
      !_supportsPassword &&
      _oauth == null &&
      _supportsSso &&
      _methods!.ssoProviders.isNotEmpty;

  /// Whether the browser sign-in has a button of its own under the form, as
  /// the way in besides the password.
  bool get _browserAlongside =>
      _serverResolved && !_creating && _supportsPassword && _oauth != null;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(WeftSpace.xl),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                const _Wordmark(),
                const SizedBox(height: WeftSpace.huge),

                Text(
                  context.l10n.loginServerHeading,
                  style: context.text.labelLarge,
                ),
                const SizedBox(height: WeftSpace.sm),
                // The hint is the field's whole name, and a hint is gone at the
                // first keystroke — so on a form of three fields, a reader who
                // typed into all three had three fields left called nothing.
                WeftLabelledField(
                  label: context.l10n.loginServerField,
                  child: TextField(
                    controller: _homeserver,
                    inputFormatters: const [TabMovesFocusFormatter()],
                    enabled: !_busy && !_serverResolved,
                    autocorrect: false,
                    keyboardType: TextInputType.url,
                    textInputAction: TextInputAction.go,
                    onSubmitted: (_) => _resolveServer(),
                    // Rebuilds the community-server note as the address
                    // changes.
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                      hintText: 'example.org',
                      prefixIcon: const Icon(Icons.dns_outlined, size: 20),
                      suffixIcon: _serverResolved
                          ? IconButton(
                              tooltip: context.l10n.loginChangeServer,
                              icon: const Icon(Icons.edit_outlined, size: 18),
                              onPressed: () => setState(() {
                                _discovery = null;
                                _methods = null;
                                _offer = null;
                              }),
                            )
                          : null,
                    ),
                  ),
                ),

                if (_discovery case final d?) ...[
                  const SizedBox(height: WeftSpace.sm),
                  _ServerSummary(discovery: d),
                ],
                if (_onCommunityServer) ...[
                  const SizedBox(height: WeftSpace.xs),
                  const CommunityServerNote(),
                  const SizedBox(height: WeftSpace.xs),
                  const BridgePrivacyNote(community: true),
                ],
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: MatrixServerInfoButton(
                    onUseDefault: _busy ? null : _useDefaultServer,
                  ),
                ),

                if (_serverResolved && !_creating && _supportsPassword) ...[
                  const SizedBox(height: WeftSpace.lg),
                  // One autofill group over both fields, with the standard
                  // hints: this is the entire contract a password manager
                  // needs to offer credentials here and to prompt to save
                  // them. Without it the fields were invisible to autofill
                  // and every login was typed by hand.
                  AutofillGroup(
                    // Saved on a successful sign-in only. The default commits
                    // whenever the form goes away, which offered to save — or
                    // to overwrite a good saved password with — whatever was
                    // in the fields, before the server had said a word.
                    onDisposeAction: AutofillContextAction.cancel,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        WeftLabelledField(
                          label: context.l10n.loginUsernameField,
                          child: TextField(
                            controller: _username,
                            inputFormatters: const [TabMovesFocusFormatter()],
                            enabled: !_busy,
                            autocorrect: false,
                            autofocus: true,
                            autofillHints: const [AutofillHints.username],
                            keyboardType: TextInputType.name,
                            textInputAction: TextInputAction.next,
                            decoration: InputDecoration(
                              hintText: context.l10n.loginUsernameField,
                              prefixIcon: const Icon(
                                Icons.person_outline,
                                size: 20,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: WeftSpace.sm),
                        WeftLabelledField(
                          label: context.l10n.loginPasswordField,
                          child: TextField(
                            controller: _password,
                            inputFormatters: const [TabMovesFocusFormatter()],
                            enabled: !_busy,
                            obscureText: true,
                            autofillHints: const [AutofillHints.password],
                            textInputAction: TextInputAction.done,
                            onSubmitted: (_) => _busy ? null : _signIn(),
                            decoration: InputDecoration(
                              hintText: context.l10n.loginPasswordField,
                              prefixIcon: const Icon(
                                Icons.lock_outline,
                                size: 20,
                              ),
                            ),
                          ),
                        ),
                        Align(
                          alignment: AlignmentDirectional.centerEnd,
                          child: TextButton(
                            onPressed: _busy ? null : _forgotPassword,
                            child: Text(context.l10n.loginForgotPassword),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],

                if (_serverResolved && !_creating && _unsupported) ...[
                  const SizedBox(height: WeftSpace.lg),
                  Text(
                    context.l10n.loginNoSupportedMethod(_serverName),
                    style: context.text.bodyMedium?.copyWith(
                      color: context.colors.onSurfaceVariant,
                      height: 1.4,
                    ),
                  ),
                ],

                if (_serverResolved &&
                    !_supportsPassword &&
                    (_oauth != null || _supportsSso) &&
                    (!_creating || _createsInBrowser)) ...[
                  const SizedBox(height: WeftSpace.lg),
                  Text(
                    _creating
                        ? context.l10n.loginCreateInBrowser(_serverName)
                        : context.l10n.loginBrowserHint(_serverName),
                    style: context.text.bodyMedium?.copyWith(
                      color: context.colors.onSurfaceVariant,
                      height: 1.4,
                    ),
                  ),
                ],

                if (_serverResolved && _creating && !_canCreate) ...[
                  const SizedBox(height: WeftSpace.lg),
                  Text(
                    _offer == RegistrationOffer.closed || _oauth != null
                        ? context.l10n.loginCreateClosed(_serverName)
                        : context.l10n.loginCreateUnsupported(_serverName),
                    style: context.text.bodyMedium?.copyWith(
                      color: context.colors.onSurfaceVariant,
                      height: 1.4,
                    ),
                  ),
                ],

                if (_serverResolved &&
                    _creating &&
                    _canCreate &&
                    !_createsInBrowser) ...[
                  const SizedBox(height: WeftSpace.lg),
                  // The `new…` hints are what tell a password manager this is
                  // a sign-up: it offers to generate a password instead of
                  // offering the ones it has for other accounts.
                  AutofillGroup(
                    // Saved on a successful sign-in only. The default commits
                    // whenever the form goes away, which offered to save — or
                    // to overwrite a good saved password with — whatever was
                    // in the fields, before the server had said a word.
                    onDisposeAction: AutofillContextAction.cancel,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        WeftLabelledField(
                          label: context.l10n.loginUsernameField,
                          child: TextField(
                            controller: _username,
                            inputFormatters: const [TabMovesFocusFormatter()],
                            enabled: !_busy,
                            autocorrect: false,
                            autofocus: true,
                            autofillHints: const [AutofillHints.newUsername],
                            keyboardType: TextInputType.name,
                            textInputAction: TextInputAction.next,
                            onChanged: (_) => setState(() {}),
                            decoration: InputDecoration(
                              hintText: context.l10n.loginUsernameField,
                              prefixIcon: const Icon(
                                Icons.person_outline,
                                size: 20,
                              ),
                            ),
                          ),
                        ),
                        if (_newLocalpart.isNotEmpty) ...[
                          const SizedBox(height: WeftSpace.xs),
                          // The address is what other people will type to
                          // reach this account, and the form is the last
                          // moment it can still be changed.
                          Text(
                            context.l10n.loginCreateHandle(
                              '@$_newLocalpart:$_serverName',
                            ),
                            style: context.text.bodySmall?.copyWith(
                              color: context.colors.onSurfaceVariant,
                            ),
                          ),
                        ],
                        const SizedBox(height: WeftSpace.sm),
                        WeftLabelledField(
                          label: context.l10n.loginPasswordField,
                          child: TextField(
                            controller: _password,
                            inputFormatters: const [TabMovesFocusFormatter()],
                            enabled: !_busy,
                            obscureText: true,
                            autofillHints: const [AutofillHints.newPassword],
                            textInputAction: TextInputAction.next,
                            decoration: InputDecoration(
                              hintText: context.l10n.loginPasswordField,
                              prefixIcon: const Icon(
                                Icons.lock_outline,
                                size: 20,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: WeftSpace.sm),
                        WeftLabelledField(
                          label: context.l10n.loginConfirmPasswordField,
                          child: TextField(
                            controller: _confirm,
                            inputFormatters: const [TabMovesFocusFormatter()],
                            enabled: !_busy,
                            obscureText: true,
                            autofillHints: const [AutofillHints.newPassword],
                            textInputAction:
                                _offer == RegistrationOffer.needsToken
                                ? TextInputAction.next
                                : TextInputAction.done,
                            onSubmitted: _offer == RegistrationOffer.needsToken
                                ? null
                                : (_) => _createAccount(),
                            decoration: InputDecoration(
                              hintText: context.l10n.loginConfirmPasswordField,
                              prefixIcon: const Icon(
                                Icons.lock_outline,
                                size: 20,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (_offer == RegistrationOffer.needsToken) ...[
                    const SizedBox(height: WeftSpace.sm),
                    WeftLabelledField(
                      label: context.l10n.loginInviteCodeField,
                      child: TextField(
                        controller: _inviteCode,
                        inputFormatters: const [TabMovesFocusFormatter()],
                        enabled: !_busy,
                        autocorrect: false,
                        enableSuggestions: false,
                        textInputAction: TextInputAction.done,
                        onSubmitted: (_) => _createAccount(),
                        decoration: InputDecoration(
                          hintText: context.l10n.loginInviteCodeField,
                          prefixIcon: const Icon(
                            Icons.confirmation_number_outlined,
                            size: 20,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: WeftSpace.xs),
                    Text(
                      context.l10n.loginInviteCodeHelp,
                      style: context.text.bodySmall?.copyWith(
                        color: context.colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],

                if (_error case final message?) ...[
                  const SizedBox(height: WeftSpace.lg),
                  _ErrorBanner(
                    message: message,
                    label: _creating
                        ? context.l10n.loginCreateFailed(message)
                        : context.l10n.loginFailed(message),
                  ),
                  if (_suggestedUsername case final username?
                      when !_creating) ...[
                    const SizedBox(height: WeftSpace.sm),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _useSuggestedUsername,
                      icon: const Icon(Icons.person_outline, size: 18),
                      label: Text(context.l10n.loginUseUsername(username)),
                    ),
                  ],
                ],

                const SizedBox(height: WeftSpace.xl),
                // The spinner *replaces* the label while the request is in
                // flight, so for the seconds that matter most the button had no
                // name at all — a reader who came back to it was told only
                // "button". The label outlives the text it is made of.
                if (!_ssoButtonsOnly)
                  Semantics(
                    label: _busy ? context.l10n.loginWorking : _primaryLabel,
                    excludeSemantics: true,
                    button: true,
                    child: FilledButton(
                      onPressed: _busy ? null : _primaryAction,
                      child: _busy
                          ? const SizedBox(
                              height: 18,
                              width: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Text(_primaryLabel),
                    ),
                  ),

                // The way between the two forms sits under the button of the
                // one that is showing: someone who arrived to sign up and
                // found a sign-in form looks there next.
                if (_serverResolved) ...[
                  const SizedBox(height: WeftSpace.sm),
                  TextButton(
                    onPressed: _busy ? null : () => _setCreating(!_creating),
                    child: Text(
                      _creating
                          ? context.l10n.loginSignInSwitch
                          : context.l10n.loginCreateSwitch,
                    ),
                  ),
                ],

                if (_inBrowser) ...[
                  const SizedBox(height: WeftSpace.sm),
                  Text(
                    context.l10n.loginBrowserWaiting,
                    textAlign: TextAlign.center,
                    style: context.text.bodySmall?.copyWith(
                      color: context.colors.onSurfaceVariant,
                    ),
                  ),
                  TextButton(
                    onPressed: ref.read(browserLoginProvider).cancel,
                    child: Text(context.l10n.commonCancel),
                  ),
                ],

                if (_browserAlongside) ...[
                  const SizedBox(height: WeftSpace.sm),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _signInInBrowser,
                    icon: const Icon(Icons.open_in_new_rounded, size: 18),
                    label: Text(context.l10n.loginContinueWith(_serverName)),
                  ),
                ],

                // One button per identity provider the server names, or — on a
                // server with a password form beside it — one generic one.
                if (_serverResolved && !_creating && _supportsSso)
                  for (final provider in _methods!.ssoProviders) ...[
                    const SizedBox(height: WeftSpace.sm),
                    OutlinedButton.icon(
                      onPressed: _busy
                          ? null
                          : () => _signInInBrowser(ssoProvider: provider.id),
                      icon: const Icon(Icons.open_in_new_rounded, size: 18),
                      label: Text(
                        context.l10n.loginContinueWith(provider.name),
                      ),
                    ),
                  ],
                if (_serverResolved &&
                    !_creating &&
                    _supportsSso &&
                    _supportsPassword &&
                    _methods!.ssoProviders.isEmpty) ...[
                  const SizedBox(height: WeftSpace.sm),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _signInInBrowser,
                    icon: const Icon(Icons.open_in_new_rounded, size: 18),
                    label: Text(context.l10n.loginSso),
                  ),
                ],

                const SizedBox(height: WeftSpace.xl),
                Text(
                  context.l10n.loginFooter,
                  textAlign: TextAlign.center,
                  style: context.text.bodySmall?.copyWith(
                    color: context.colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Wordmark extends StatelessWidget {
  const _Wordmark();

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        const BrandMark(size: 76),
        const SizedBox(height: WeftSpace.lg),
        Text(
          // l10n-ignore: the app's own name, never translated.
          'Sennit',
          style: context.text.headlineMedium?.copyWith(
            fontWeight: FontWeight.w700,
            letterSpacing: -1,
          ),
        ),
        const SizedBox(height: WeftSpace.xs),
        Text(
          context.l10n.brandTagline,
          style: context.text.bodyMedium?.copyWith(
            color: context.colors.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

/// Shows where login will actually go — delegation surprises people, and
/// `example.org` resolving to `matrix.example.org` should be visible.
class _ServerSummary extends StatelessWidget {
  const _ServerSummary({required this.discovery});

  final HomeserverDiscovery discovery;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(WeftSpace.md),
      decoration: BoxDecoration(
        color: context.colors.surfaceContainerHigh,
        borderRadius: WeftRadius.allMd,
      ),
      child: Row(
        children: [
          Icon(
            Icons.check_circle_outline_rounded,
            size: 18,
            color: context.palette.online,
          ),
          const SizedBox(width: WeftSpace.sm),
          Expanded(
            child: Text(
              discovery.viaWellKnown
                  ? context.l10n.loginDelegatedTo(discovery.baseUrl.host)
                  : context.l10n.loginConnectedTo(discovery.baseUrl.host),
              style: context.text.bodySmall,
            ),
          ),
        ],
      ),
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message, required this.label});

  final String message;

  /// What a screen reader is told: the message, named as the failure it is.
  final String label;

  @override
  Widget build(BuildContext context) {
    // Live, and named as a failure. A sign-in that did not work leaves the user
    // on the same form with the same fields; this banner appearing above the
    // button is the entire difference, and it appears while the focus is still
    // on the button that has apparently just done nothing.
    return Semantics(
      liveRegion: true,
      container: true,
      label: label,
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.all(WeftSpace.md),
        decoration: BoxDecoration(
          color: context.colors.errorContainer,
          borderRadius: WeftRadius.allMd,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              Icons.error_outline_rounded,
              size: 18,
              color: context.colors.onErrorContainer,
            ),
            const SizedBox(width: WeftSpace.sm),
            Expanded(
              child: Text(
                message,
                style: context.text.bodySmall?.copyWith(
                  color: context.colors.onErrorContainer,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
