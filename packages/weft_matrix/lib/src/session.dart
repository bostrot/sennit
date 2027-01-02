import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart';
import 'package:flutter_vodozemac/flutter_vodozemac.dart' as vodozemac;
import 'package:matrix/encryption.dart' as enc;
import 'package:matrix/matrix.dart' as sdk;
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'account_keys.dart';
import 'database.dart';
import 'device_unlock.dart';
import 'expiring_sends.dart';
import 'held_sends.dart';
import 'history.dart';
import 'homeserver.dart';
import 'login_identifier.dart';
import 'login_methods.dart';
import 'polls.dart';
import 'registration.dart';
import 'sticker_packs.dart' show kRoomEmotesType;
import 'verification.dart';

/// Something only the sign-in stored as [account] has, without telling whose
/// it is; null for none. The token is part of it: the same account signed in
/// again on the same device is another sign-in.
String? _signInOf(Map<String, dynamic>? account) {
  final token = account?['token'];
  if (account == null || token is! String) return null;
  final all = [account['user_id'], account['device_id'], token].join('\n');
  return sha256.convert(utf8.encode(all)).toString().substring(0, 32);
}

/// Where the session is in its lifecycle, flattened for the UI.
enum WeftSessionState {
  /// No stored session; the user must log in.
  loggedOut,

  /// Restoring a stored session or performing first sync.
  connecting,

  /// Signed in to an account whose keys this device does not hold, and which
  /// another device or a recovery key can unlock: until then it cannot read
  /// history from before it joined, and other devices see it as untrusted.
  ///
  /// Only after the server said so. While that is not known the session is
  /// [connecting], and [ready] if it cannot be found out.
  unverified,

  /// Signed in, with nothing to ask the user about.
  ready,

  /// The server ended this session, or the device waits for a new token.
  ///
  /// Not [loggedOut]: everything the account has on this device — its chats
  /// and its encryption keys — is still here, and signing in to the same
  /// account again goes on with it.
  softLoggedOut,
}

/// The account whose session the server ended.
class EndedSession {
  const EndedSession({required this.userId, required this.homeserver});

  /// `@name:server`.
  final String userId;

  /// The address the account was signed in at.
  final String homeserver;
}

/// Somebody signed in to another account than the one whose data is still on
/// this device. Nothing was changed; [EndedSession] names the kept one.
class OtherAccountException implements Exception {
  const OtherAccountException(this.kept);

  final EndedSession kept;

  @override
  String toString() => 'OtherAccountException';
}

/// Owns the Matrix client for the whole app.
///
/// One instance per process. The Famedly SDK persists sessions in its own
/// database, so restoring a login is `init()` with no arguments — Weft stores
/// no access tokens of its own.
class WeftMatrixSession {
  WeftMatrixSession({
    this.clientName = 'Weft',
    this.deviceDisplayName = 'Weft',
    this.canScanQr = false,
    Future<sdk.DatabaseApi> Function()? databaseOverride,
    MatrixDatabaseKeyStore? databaseKeys,
    this.mayStartOver = true,
    this.recoveryKeys,
    this.accountCheckTimeout = const Duration(seconds: 10),
    @visibleForTesting this.withEncryption = true,
  }) : _databaseOverride = databaseOverride,
       _databaseKeys = databaseKeys;

  /// Keeps the recovery key Sennit makes by itself. Without one a new account
  /// is not given encryption keys unasked.
  final RecoveryKeyStore? recoveryKeys;

  /// Off in tests that run without the native encryption library.
  final bool withEncryption;

  /// How long a sign-in waits to hear what keys the account has before it goes
  /// on without knowing.
  final Duration accountCheckTimeout;

  final String clientName;
  final String deviceDisplayName;

  /// Whether this device can read a verification QR code with a camera, and
  /// so may advertise `m.qr_code.scan.v1`. See [verificationMethodsFor].
  final bool canScanQr;

  /// Supplies an alternative database, so tests can run against a throwaway
  /// one instead of the user's real session store. Async because opening a
  /// database is.
  final Future<sdk.DatabaseApi> Function()? _databaseOverride;

  /// Whether a database that does not open with its key is replaced by an empty
  /// one, which signs the device out. Off for a background start: see
  /// [openWeftMatrixDatabase].
  final bool mayStartOver;

  /// Holds the database's key. Without one the database is a plain file, as
  /// it was before it was encrypted — see [openWeftMatrixDatabase].
  final MatrixDatabaseKeyStore? _databaseKeys;

  sdk.Client? _client;
  final _stateController = StreamController<WeftSessionState>.broadcast();
  WeftSessionState _state = WeftSessionState.loggedOut;

  /// The live client. Throws before [initialize] — every call site runs behind
  /// the auth gate, so a null check there would be noise.
  sdk.Client get client {
    final c = _client;
    if (c == null) {
      throw StateError('WeftMatrixSession.initialize() has not been called');
    }
    return c;
  }

  bool get isInitialized => _client != null;

  /// The account's encryption keys: what there is, and setting them up.
  /// Available once [initialize] has run.
  late AccountEncryption accountEncryption;

  /// Whether the database is open without encryption, although it was given
  /// somewhere to keep a key.
  bool get databaseUnencrypted => _databaseUnencrypted;
  bool _databaseUnencrypted = false;

  /// Whether this start picked up a session that had synced in an earlier
  /// one, as opposed to a sign-in whose rooms are all new to this device.
  bool get resumed => _resumed;
  bool _resumed = false;

  /// What every sync tells the homeserver about this user's own presence.
  ///
  /// Null is the SDK's default, which marks the user online on every sync —
  /// a background sync included. Set before [initialize] so the first sync
  /// already carries it; see [announcePresence] for a change later on.
  sdk.PresenceType? get syncPresence => _syncPresence;
  sdk.PresenceType? _syncPresence;
  set syncPresence(sdk.PresenceType? value) {
    _syncPresence = value;
    _client?.syncPresence = value;
  }

  /// Sets this user's own presence now and on every sync after.
  ///
  /// The sync parameter alone would wait for the long-poll in flight to end,
  /// and `offline` there only means "do not mark me online" — so the status is
  /// also set outright. A server with presence switched off refuses that; the
  /// sync parameter still applies.
  Future<void> announcePresence(sdk.PresenceType presence) async {
    syncPresence = presence;
    final client = _client;
    final userId = client?.userID;
    if (client == null || userId == null || !client.isLogged()) return;
    try {
      await client.setPresence(userId, presence);
    } on Object catch (error) {
      debugPrint('weft: set presence: $error');
    }
  }

  WeftSessionState get state => _state;

  /// The account to sign in to again, after the server ended its session.
  EndedSession? get endedSession => (_client as _WeftClient?)?.ended;

  /// Where a sign-in that failed goes back to.
  WeftSessionState get _signedOut => endedSession == null
      ? WeftSessionState.loggedOut
      : WeftSessionState.softLoggedOut;

  Stream<WeftSessionState> get states => _stateController.stream;

  /// The access token, each time the SDK replaces it.
  ///
  /// A refresh keeps [states] where it was on purpose (see
  /// [sessionStateAfterLogin]), so anything that copied the token — the media
  /// headers — has to listen here, or it goes on sending the old one, and
  /// every picture fetched after the refresh is a 401.
  Stream<String?> get accessTokens => _tokenController.stream;
  final _tokenController = StreamController<String?>.broadcast();

  /// Whether vodozemac is up and this client can do E2EE at all.
  bool get encryptionEnabled => _client?.encryptionEnabled ?? false;

  /// Creates the client and restores any stored session.
  ///
  /// Safe to call once at startup. Returns the resulting state so the router
  /// can decide between the auth flow and the inbox without a second round.
  ///
  /// Asked again while it is still starting, it is the same start: two would
  /// be two clients on one database.
  Future<WeftSessionState> initialize() =>
      _starting ??= _initialize().whenComplete(() => _starting = null);

  Future<WeftSessionState>? _starting;
  bool _disposed = false;

  Future<WeftSessionState> _initialize() async {
    if (_client != null) return _state;

    // Must precede client construction: the SDK checks for a working
    // vodozemac implementation when it decides whether E2EE is available.
    if (withEncryption) await _ensureVodozemac();

    final database = await (_databaseOverride?.call() ?? _openDatabase());
    if (_disposed) {
      // Nobody is left to close it later.
      await database.close();
      return _state;
    }

    final client = _WeftClient(
      clientName,
      database: database,
      verificationMethods: verificationMethodsFor(canScanQr: canScanQr),
      // Weft needs bridge state to know which network a room belongs to, so it
      // must survive lazy-loading rather than being fetched per room later.
      // The room features too: they say whether the bridge carries polls,
      // which the composer needs to know before the room is ever opened.
      // Sticker packs a room offers, so the picker has them offline and
      // without opening every pack room first.
      importantStateEvents: {
        'm.bridge',
        'uk.half-shot.bridge',
        roomFeaturesStateType,
        kRoomEmotesType,
      },
      // A poll a Matrix user started is a chat's latest message as much as a
      // text is; without this the inbox kept showing whatever came before.
      roomPreviewLastEvents: {kPollStartUnstable, kPollStartStable},
      logLevel: kDebugMode ? sdk.Level.warning : sdk.Level.error,
      // The most common cause of a soft logout is an expired token, and the
      // SDK can recover from that by itself.
      onSoftLogout: (client) => (client as _WeftClient).refreshOrEnd(),
      // The SDK otherwise refuses, in checkHomeserver, any server without a
      // password login — an SSO-only Synapse among them.
      supportedLoginTypes: {
        sdk.AuthenticationTypes.password,
        sdk.AuthenticationTypes.sso,
        sdk.AuthenticationTypes.token,
      },
    );
    _client = client;
    accountEncryption = AccountEncryption(client, keptKeys: recoveryKeys);
    client.beforeCrossSigningUpload = accountEncryption.noteMasterKey;
    _followTrust(client);
    client.syncPresence = _syncPresence;

    client.onLoginStateChanged.stream.listen(_onLoginStateChanged);
    client.onUiaRequest.stream.listen(_onUiaRequest);

    if (await client.restoreEnded()) {
      _emit(WeftSessionState.softLoggedOut);
      return _state;
    }

    _emit(WeftSessionState.connecting);
    // Not `waitForFirstSync`: with it, init() holds until the homeserver
    // answers a full /sync round-trip and the client has processed it — on an
    // account with hundreds of bridged rooms that is tens of seconds, all of
    // them spent behind the splash. Everything the inbox needs to draw is
    // already in the local database from the last run; the sync keeps running
    // in the background and its news streams in through `onSync` exactly as it
    // would have a minute later.
    await client.init(waitForFirstSync: false);
    _resumed = client.isLogged() && client.prevBatch != null;

    // The one start with nothing cached to show: a device that has never
    // completed a sync (`prevBatch` is only ever written by one). Declaring
    // the session ready there renders an empty inbox that reads as an empty
    // *account*, so this start — and only this one — keeps the splash until
    // the first sync lands.
    if (client.isLogged() && client.prevBatch == null) {
      try {
        await client.firstSyncReceived;
      } on Object {
        // Offline, or a server mid-restart. The SDK's sync loop retries on
        // its own; an inbox that fills in when the network returns beats a
        // spinner that never ends.
      }
    }

    _emit(_deriveState());
    return _state;
  }

  /// Initialises vodozemac exactly once per process.
  ///
  /// It is backed by flutter_rust_bridge, which throws
  /// `Should not initialize flutter_rust_bridge twice` on a second call. That
  /// makes this a process-wide concern rather than a per-session one: a
  /// logout-then-login cycle, a second account, or a test file that builds
  /// several sessions would all otherwise crash here.
  static Future<void>? _vodozemacInit;

  static Future<void> _ensureVodozemac() {
    // Cached as a Future, not a bool, so concurrent callers await the same
    // initialisation instead of racing into a second one.
    return _vodozemacInit ??= vodozemac.init();
  }

  Future<sdk.DatabaseApi> _openDatabase() async {
    final support = await getApplicationSupportDirectory();
    final directory = Directory(p.join(support.path, 'matrix'));
    if (!directory.existsSync()) directory.createSync(recursive: true);

    // The attachment cache gets a directory of its own, and must not be given
    // the one the database lives in. `deleteFilesAfterDuration` makes the SDK
    // periodically `list()` this directory and `delete()` every plain file
    // older than the retention window (`database_file_storage_io.dart:63-80`),
    // and it excludes nothing — so pointing it at the database directory aims
    // a garbage collector at `weft.sqlite`.
    //
    // Two consequences, one seen and one waiting. The seen one is a race: the
    // listing picks up sqlite's transient `weft.sqlite-journal`, sqlite removes
    // it, and the `delete()` throws `PathNotFoundException` out of an unawaited
    // future. It surfaced on the emulator as three unrelated Patrol scenarios
    // failing on "Cannot delete file … weft.sqlite-journal" — an error with
    // nothing to do with what any of them was testing.
    //
    // The unseen one is worse: nothing stops the same sweep deleting
    // `weft.sqlite` itself. The file is only safe while it keeps being written,
    // so the account at risk is the dormant one — open Weft after a month away
    // and the sweep is entitled to delete the database, the device keys in it,
    // and with them every encrypted message this device could still read.
    final files = Directory(p.join(directory.path, 'files'));
    if (!files.existsSync()) files.createSync(recursive: true);

    Future<Database> connect() {
      _databaseUnencrypted = false;
      return openWeftMatrixDatabase(
        p.join(directory.path, 'weft.sqlite'),
        keys: _databaseKeys,
        log: (line) => debugPrint(line),
        onPlain: () => _databaseUnencrypted = true,
        mayStartOver: mayStartOver,
      );
    }

    return WeftMatrixStore.create(
      'weft',
      database: await connect(),
      connect: connect,
      // Attachments are cached on disk with a cap, so a chat full of video
      // doesn't grow the database without bound.
      maxFileSize: 32 * 1024 * 1024,
      fileStorageLocation: files.uri,
      deleteFilesAfterDuration: const Duration(days: 30),
    );
  }

  /// Resolves a homeserver from user input and points the client at it.
  ///
  /// Separate from [loginWithPassword] because the UI validates the server
  /// before asking for credentials — telling someone their password is wrong
  /// when the server name was the problem is a bad experience.
  Future<HomeserverDiscovery> checkHomeserver(String input) async {
    final parsed = parseHomeserverInput(input);
    if (parsed == null) {
      throw const FormatException('That does not look like a server address');
    }

    final discovery = await discoverHomeserver(parsed);
    try {
      await client.checkHomeserver(discovery.baseUrl);
    } on sdk.BadServerLoginTypesException {
      // A server whose only ways in are ones Sennit cannot do is still a
      // server: [loginMethods] says which, rather than this failing on a
      // name that looks like a typo.
      client.homeserver = discovery.baseUrl;
    }
    return discovery;
  }

  /// Which login flows the current homeserver offers, so the UI can show an
  /// SSO button only when SSO actually exists.
  Future<List<sdk.LoginFlow>> supportedLoginFlows() async {
    final flows = await client.getLoginFlows();
    return flows ?? const [];
  }

  /// Every way the current homeserver lets someone sign in.
  ///
  /// `GET /login` and the OAuth metadata are asked separately, and a refusal
  /// of either is an answer rather than a failure: a server that hands
  /// sign-in to its OAuth server refuses `GET /login` with `M_UNRECOGNIZED`
  /// — Continuwuity with an identity provider says "User-interactive
  /// authentication is not available on this server" — and that refusal,
  /// shown as it was, was the whole login screen.
  Future<LoginMethods> loginMethods() async {
    List<sdk.LoginFlow>? flows;
    try {
      flows = await client.getLoginFlows();
    } on sdk.MatrixException {
      flows = null;
    }
    Map<String, Object?>? metadata;
    try {
      metadata = await (client as _WeftClient).authMetadataJson();
    } on Object {
      metadata = null;
    }
    // Neither answered: the server is not refusing a method, it is not
    // answering. Asking again for the flows surfaces why.
    if (flows == null && metadata == null) {
      await client.getLoginFlows();
    }
    return loginMethodsFrom(flows: flows, authMetadata: metadata);
  }

  /// Signs in with [username] — a bare name or a full Matrix ID — and
  /// [password].
  ///
  /// Like [register], this never passes through
  /// [WeftSessionState.connecting]: that state replaces the sign-in screen
  /// with the splash, so a refused password used to throw away the form, what
  /// was typed in it and the error, and drop the person back on an empty
  /// first screen — which, to them, is the app crashing.
  ///
  /// A refusal is told apart where the server allows it: "wrong username or
  /// password" is one answer for two different mistakes, and the next step
  /// differs.
  Future<void> loginWithPassword({
    required String username,
    required String password,
  }) async {
    try {
      await client.login(
        sdk.LoginType.mLoginPassword,
        identifier: sdk.AuthenticationUserIdentifier(user: username),
        password: password,
        deviceId: await _keptDeviceId(),
        initialDeviceDisplayName: deviceDisplayName,
      );
      _rememberPassword(password);
      await _finishSignIn();
    } on sdk.MatrixException catch (e) {
      throw await _passwordLoginFailure(e, username: username);
    }
  }

  /// Signs in with an e-mail address kept on the account.
  ///
  /// Few servers can: Synapse with e-mail set up does, Conduit and its forks
  /// do not, and say so with `M_UNKNOWN` for the identifier type.
  Future<void> loginWithEmail({
    required String email,
    required String password,
  }) async {
    try {
      await client.login(
        sdk.LoginType.mLoginPassword,
        identifier: sdk.AuthenticationThirdPartyIdentifier(
          medium: 'email',
          address: email,
        ),
        password: password,
        deviceId: await _keptDeviceId(),
        initialDeviceDisplayName: deviceDisplayName,
      );
      _rememberPassword(password);
      await _finishSignIn();
    } on sdk.MatrixException catch (e) {
      throw switch (e.errcode) {
        'M_FORBIDDEN' => const PasswordLoginException(
          PasswordLoginFailure.wrongCredentials,
        ),
        'M_USER_DEACTIVATED' => const PasswordLoginException(
          PasswordLoginFailure.deactivated,
        ),
        'M_LIMIT_EXCEEDED' => const PasswordLoginException(
          PasswordLoginFailure.rateLimited,
        ),
        _ => const PasswordLoginException(
          PasswordLoginFailure.emailUnsupported,
        ),
      };
    }
  }

  Future<Exception> _passwordLoginFailure(
    sdk.MatrixException e, {
    required String username,
  }) async {
    switch (e.errcode) {
      case 'M_USER_DEACTIVATED':
        return const PasswordLoginException(PasswordLoginFailure.deactivated);
      case 'M_LIMIT_EXCEEDED':
        return const PasswordLoginException(PasswordLoginFailure.rateLimited);
      case 'M_FORBIDDEN':
        final localpart = username.startsWith('@')
            ? username.substring(1).split(':').first
            : username;
        return PasswordLoginException(switch (await accountExists(localpart)) {
          true => PasswordLoginFailure.wrongPassword,
          false => PasswordLoginFailure.noSuchUser,
          null => PasswordLoginFailure.wrongCredentials,
        });
      default:
        return e;
    }
  }

  /// Whether [localpart] names an account on the current homeserver, or null
  /// when the server would not say.
  ///
  /// Asked through the sign-up form's availability check, which every server
  /// with registration answers and which tells "taken" from "free".
  Future<bool?> accountExists(String localpart) async {
    try {
      final available = await client.checkUsernameAvailability(localpart);
      return available == true ? false : null;
    } on sdk.MatrixException catch (e) {
      return switch (e.errcode) {
        'M_USER_IN_USE' || 'M_EXCLUSIVE' => true,
        // No account can have a name the server would not give out.
        'M_INVALID_USERNAME' => false,
        _ => null,
      };
    } on Object {
      return null;
    }
  }

  /// What the current homeserver asks of someone creating an account.
  ///
  /// An empty registration request is the question: the server answers it
  /// with the stages it would want, or with a refusal, and creates nothing
  /// either way. Asked before the form is shown, so the invite-code field is
  /// there when the server wants one and absent when it does not.
  Future<RegistrationOffer> registrationOffer() async {
    try {
      await client.register();
    } on sdk.MatrixException catch (e) {
      final flows = e.authenticationFlows;
      if (flows != null) {
        return registrationOfferFor(flows.map((f) => f.stages));
      }
      if (_registrationClosed(e)) return RegistrationOffer.closed;
      rethrow;
    }
    // No server registers an account from an empty request; one that claims
    // to has not told us anything a form could be built on.
    return RegistrationOffer.unsupported;
  }

  /// Creates an account on the current homeserver and signs this device in.
  ///
  /// Unlike [loginWithPassword] this never passes through
  /// [WeftSessionState.connecting]: a taken username or a refused invite code
  /// is the ordinary case here, and the form has to still be on screen, with
  /// what was typed in it, when the refusal arrives.
  Future<void> register({
    required String username,
    required String password,
    String? registrationToken,
  }) async {
    final token = registrationToken?.trim() ?? '';
    sdk.AuthenticationData? auth;
    // One round trip per stage, and a bound on them: a server that keeps
    // answering a completed stage with another challenge must not be followed
    // forever.
    for (var round = 0; round < 5; round++) {
      try {
        await client.register(
          username: username,
          password: password,
          initialDeviceDisplayName: deviceDisplayName,
          auth: auth,
        );
        _rememberPassword(password);
        // Made a moment ago, so there is nothing to look for.
        _emit(WeftSessionState.ready);
        return;
      } on sdk.MatrixException catch (e) {
        final flows = e.authenticationFlows;
        if (flows == null) {
          if (_registrationClosed(e)) {
            throw const RegistrationException(RegistrationFailure.closed);
          }
          rethrow;
        }
        final stage = nextRegistrationStage(
          flows.map((f) => f.stages),
          completed: e.completedAuthenticationFlows,
        );
        if (stage == null) {
          throw const RegistrationException(RegistrationFailure.unsupported);
        }
        if (stage == RegistrationStage.token) {
          if (token.isEmpty) {
            throw const RegistrationException(
              RegistrationFailure.tokenRequired,
            );
          }
          // Asked for the stage that was just submitted: it was refused.
          if (auth?.type == RegistrationStage.token) {
            throw const RegistrationException(
              RegistrationFailure.tokenRejected,
            );
          }
        }
        auth = sdk.AuthenticationData(
          type: stage,
          session: e.session,
          additionalFields: {
            if (stage == RegistrationStage.token) 'token': token,
          },
        );
      }
    }
    throw const RegistrationException(RegistrationFailure.unsupported);
  }

  /// Whether [e] is a server saying it does not register accounts here —
  /// switched off, or handed to a separate sign-up service.
  static bool _registrationClosed(sdk.MatrixException e) =>
      e.errcode == 'M_FORBIDDEN' ||
      e.errcode == 'M_UNRECOGNIZED' ||
      e.response?.statusCode == 404;

  /// The device the kept data belongs to: signing in as it again is what lets
  /// its encryption keys go on being used.
  Future<String?> _keptDeviceId() => (client as _WeftClient).keptDeviceId();

  /// Completes an SSO redirect using the token the browser handed back.
  Future<void> loginWithToken(String token) async {
    // An ended session stays on its form, which says why when it is refused.
    if (endedSession == null) _emit(WeftSessionState.connecting);
    try {
      await client.login(
        sdk.LoginType.mLoginToken,
        token: token,
        deviceId: await _keptDeviceId(),
        initialDeviceDisplayName: deviceDisplayName,
      );
      await _finishSignIn();
    } catch (_) {
      _emit(_signedOut);
      rethrow;
    }
  }

  /// The URL to open for SSO. [redirectUrl] must be a scheme the app handles.
  Uri ssoRedirectUrl(String redirectUrl, {String? providerId}) {
    final base = client.homeserver!;
    final prefix = base.path.endsWith('/')
        ? base.path.substring(0, base.path.length - 1)
        : base.path;
    final path = providerId == null
        ? '$prefix/_matrix/client/v3/login/sso/redirect'
        : '$prefix/_matrix/client/v3/login/sso/redirect/'
              '${Uri.encodeComponent(providerId)}';
    return base.replace(
      path: path,
      queryParameters: {'redirectUrl': redirectUrl},
    );
  }

  /// Finishes a legacy SSO sign-in from the address the browser came back
  /// to.
  Future<void> completeSsoLogin(Uri callback) =>
      loginWithToken(ssoLoginTokenFrom(callback));

  /// Starts a next-gen (OAuth 2.0) sign-in: registers Sennit with the
  /// server's OAuth server and builds the page to open.
  ///
  /// Registered afresh on every sign-in rather than once per server: a
  /// registration is cheap, and a stored one goes stale when the server is
  /// reset or forgets it, which would fail the sign-in with nothing the
  /// person could do about it. [create] asks the page to open on its sign-up
  /// form, for a server whose metadata says it has one.
  Future<sdk.OidcLoginSession> beginOAuthLogin(
    Uri redirectUri, {
    bool create = false,
  }) async {
    final loopback = redirectUri.scheme == 'http';
    final registration = await client.registerOidcClient(
      redirectUris: [redirectUri],
      applicationType: sdk.OidcApplicationType.native,
      clientInformation: sdk.OidcClientInformation(
        // l10n-ignore: the app's own name, never translated.
        clientName: 'Sennit',
        clientUri: kOAuthClientUri,
        logoUri: null,
        tosUri: null,
        policyUri: kOAuthPolicyUri,
      ),
    );
    return client.initOidcLoginSession(
      oidcClientData: registration,
      redirectUri: redirectUri,
      deviceId: await _keptDeviceId(),
      // The loopback server reads the query; a phone's redirect is handed
      // back whole, so either works there, and the query is what every
      // server supports.
      responseMode: loopback ? sdk.OidcResponseMode.query : null,
      prompt: create ? 'create' : null,
    );
  }

  /// Finishes an OAuth sign-in from the address the browser came back to.
  Future<void> completeOAuthLogin(
    sdk.OidcLoginSession attempt,
    Uri callback,
  ) async {
    final code = oauthCodeFrom(callback, state: attempt.state);
    if (endedSession == null) _emit(WeftSessionState.connecting);
    try {
      await client.oidcLogin(
        session: attempt,
        code: code,
        state: attempt.state,
      );
      // OAuth has no initial device name; without this the device list on
      // every other client shows a bare device id.
      final deviceId = client.deviceID;
      if (deviceId != null) {
        unawaited(
          client
              .updateDevice(deviceId, displayName: deviceDisplayName)
              .catchError((Object _) {}),
        );
      }
      await _finishSignIn();
    } catch (_) {
      _emit(_signedOut);
      rethrow;
    }
  }

  /// The OAuth server this session signed in through, or null for a session
  /// signed in with a password or a token.
  ///
  /// Such a session cannot answer a UIA challenge with a password — it never
  /// had one here — so device sign-outs and deactivation go to the server's
  /// account page instead.
  Future<OAuthServer?> signedInOAuthServer() async {
    final c = _client;
    return c == null ? null : oauthServerOf(c);
  }

  /// Tells whether the account already has keys only another device or a
  /// recovery key can unlock, before the app goes on.
  ///
  /// The SDK cannot say it at this point: right after a sign-in it knows
  /// neither this device's keys nor the account's, and "not known yet" used to
  /// be reported as [WeftSessionState.unverified] — so everybody was asked for
  /// another device or a key, on a brand-new account too.
  Future<void> _finishSignIn() async {
    _emit(WeftSessionState.connecting);
    var keys = AccountKeys.unknown;
    try {
      keys = await accountEncryption.check().timeout(accountCheckTimeout);
      if (keys.state == AccountKeysState.locked &&
          await accountEncryption.kept() != null) {
        // This device still holds the key to them.
        final settled = await accountEncryption.settle().timeout(
          accountCheckTimeout,
        );
        if (settled != AccountKeysState.locked) keys = AccountKeys(settled);
      }
    } on Object catch (error) {
      debugPrint('weft: sign-in goes on, keys unknown: ${error.runtimeType}');
    }
    if (_client?.userID == null || endedSession != null) return;
    _emit(
      keys.needsAnswer ? WeftSessionState.unverified : WeftSessionState.ready,
    );
  }

  /// The password just signed in with, for the one request of setting up
  /// encryption that some servers guard with it. Kept in memory for a few
  /// minutes and never written down.
  String? _password;
  Timer? _passwordTimer;

  void _rememberPassword(String password) {
    _password = password;
    _passwordTimer?.cancel();
    _passwordTimer = Timer(const Duration(minutes: 5), forgetPassword);
  }

  /// Drops the password once encryption is set up.
  void forgetPassword() {
    _passwordTimer?.cancel();
    _passwordTimer = null;
    _password = null;
  }

  /// Asks for the account's password when the server wants it confirmed; null
  /// when the user backed out. Set by the screen that needs it.
  Future<String?> Function()? onPasswordStage;

  final _passwordTried = Expando<bool>();

  /// Opens a page a UIA challenge sent this session to and resolves once the
  /// person says they finished there; false when they backed out.
  ///
  /// Set by the app. Without it a challenge that needs the browser fails at
  /// once rather than waiting for an answer nothing is going to give.
  Future<bool> Function(Uri url)? onBrowserStage;

  final _uiaInFlight = <sdk.UiaRequest<dynamic>>{};

  /// Answers the UIA challenges the SDK raises in the background — today
  /// only the cross-signing upload while setting up recovery.
  ///
  /// Nothing listened before, and an unanswered challenge never completes:
  /// the setup spun forever. A server that signs in through OAuth sends the
  /// browser stage, done on its account page; anything else is refused here,
  /// and the setup reports the refusal.
  Future<void> _onUiaRequest(sdk.UiaRequest<dynamic> uia) async {
    if (uia.state != sdk.UiaRequestState.waitForUser) return;
    if (!_uiaInFlight.add(uia)) return;
    try {
      if (uia.nextStages.contains(sdk.AuthenticationTypes.password)) {
        // The remembered one first, then whoever is at the screen; a password
        // the server refused is not sent again.
        final remembered = _passwordTried[uia] == true ? null : _password;
        _passwordTried[uia] = true;
        final password = remembered ?? await onPasswordStage?.call();
        if (password != null) {
          await uia.completeStage(
            sdk.AuthenticationPassword(
              session: uia.session,
              password: password,
              identifier: sdk.AuthenticationUserIdentifier(
                user: client.userID!,
              ),
            ),
          );
          return;
        }
      }
      final url = oauthStageUrl(uia.nextStages, uia.params);
      final open = onBrowserStage;
      if (url == null || open == null) {
        uia.cancel();
        return;
      }
      final stage = uia.nextStages.contains(kOAuthStage)
          ? kOAuthStage
          : kCrossSigningResetStage;
      if (!await open(url)) {
        uia.cancel();
        return;
      }
      await uia.completeStage(
        sdk.AuthenticationData(type: stage, session: uia.session),
      );
    } finally {
      _uiaInFlight.remove(uia);
    }
  }

  /// Whether this device is not signed with the account's keys, as far as the
  /// SDK knows by now. It answers true before its first sync, so nothing may
  /// be asked of the user on its word alone; see [AccountEncryption.check].
  bool get needsVerification {
    final client = _client;
    return client != null &&
        client.userID != null &&
        client.encryptionEnabled &&
        client.isUnknownSession;
  }

  /// Whether cross-signing keys exist on the account, as far as the SDK knows
  /// by now.
  bool get crossSigningExists =>
      _client?.encryption?.crossSigning.enabled ?? false;

  /// Gets this device the account's secrets once it is confirmed. Null
  /// before [initialize].
  DeviceUnlock? get unlock => _unlock;
  DeviceUnlock? _unlock;

  /// Fires when the trust between the account's own devices has changed.
  Stream<void> get ownTrustChanges => _ownTrustController.stream;
  final _ownTrustController = StreamController<void>.broadcast();

  /// How the own devices stood when [ownTrustChanges] last fired.
  String? _ownTrust;

  void _followTrust(sdk.Client client) {
    final unlock = _unlock = DeviceUnlock(MatrixUnlockAccount(client));
    unlock.arrivals.listen((_) => _checkOwnTrust());
    client.onLoginStateChanged.stream
        .where((login) => login == sdk.LoginState.loggedIn)
        .listen((_) => _checkOwnTrust());
    client.onSync.stream
        .where(
          (sync) => sync.deviceLists?.changed?.contains(client.userID) ?? false,
        )
        .listen((_) => _checkOwnTrustSoon());
    // An answer that came too late to be taken still says that the other
    // device is there now.
    client.onToDeviceEvent.stream
        .where(
          (event) =>
              event.sender == client.userID &&
              event.type == sdk.EventTypes.SecretSend,
        )
        .listen((_) => _checkOwnTrustSoon());
  }

  List<Timer> _trustChecks = const [];

  /// The last verification of this run.
  VerificationKeeper? _keeper;

  /// The SDK fetches the new device list after the sync that announced it and
  /// does not say when it is through.
  void _checkOwnTrustSoon() {
    for (final timer in _trustChecks) {
      timer.cancel();
    }
    _trustChecks = [
      for (final ms in const [300, 1500, 5000])
        Timer(Duration(milliseconds: ms), () {
          unawaited(_settle());
          _checkOwnTrust();
        }),
    ];
  }

  Future<void> _settle() async {
    try {
      await _keeper?.settle();
    } on Object catch (error) {
      debugPrint('weft: verification not stored: ${error.runtimeType}');
    }
  }

  void _checkOwnTrust() {
    final client = _client;
    if (client == null || _ownTrustController.isClosed) return;
    _unlock?.check();
    final own = client.userDeviceKeys[client.userID];
    final trusted = own?.masterKey?.directVerified ?? false;
    final now = [
      '$trusted',
      for (final device in own?.deviceKeys.values ?? const <sdk.DeviceKeys>[])
        '${device.deviceId} ${device.verified}',
    ].join('|');
    if (now != _ownTrust) {
      _ownTrust = now;
      _ownTrustController.add(null);
    }
    if (_state == WeftSessionState.unverified &&
        trusted &&
        !client.isUnknownSession) {
      _emit(WeftSessionState.ready);
    }
  }

  /// Has [onUpdate] called on every step of [verification], and sees to it
  /// that what it proves is kept and used at once.
  void followVerification(
    enc.KeyVerification verification,
    void Function() onUpdate,
  ) {
    final client = _client;
    if (client == null) {
      verification.onUpdate = onUpdate;
      return;
    }
    final keeper = _keeper = VerificationKeeper(client, verification);
    Future<void> keep() async {
      try {
        await keeper.update();
      } on Object catch (error) {
        debugPrint('weft: verification not kept: ${error.runtimeType}');
      }
      _checkOwnTrustSoon();
    }

    verification.onUpdate = () {
      unawaited(keep());
      onUpdate();
    };
  }

  /// Starts interactive verification against another of the user's devices.
  ///
  /// With no [deviceId] a device that is not confirmed yet asks *all* others,
  /// so whichever the user is holding can answer. A confirmed one asks the
  /// unconfirmed device heard from last: the SDK sends the question to all
  /// only to confirmed devices, where nobody waits for it.
  Future<enc.KeyVerification?> startVerification({String? deviceId}) async {
    final client = _client;
    final userId = client?.userID;
    if (client == null || userId == null) return null;

    final keys = client.userDeviceKeys[userId];
    if (keys == null) return null;

    if (deviceId != null) {
      return keys.deviceKeys[deviceId]?.startVerification();
    }
    if (!client.isUnknownSession) {
      final open = [
        for (final device in keys.deviceKeys.values)
          if (device.deviceId != client.deviceID &&
              !device.verified &&
              !device.blocked)
            device,
      ]..sort((a, b) => b.lastActive.compareTo(a.lastActive));
      if (open.isNotEmpty) return open.first.startVerification();
    }
    return keys.startVerification();
  }

  // Cross-signing and key-backup setup lives in `key_backup.dart`, behind the
  // `KeyBackup` interface. It was a method here once and could not be used: it
  // started the SDK's bootstrap machine without awaiting it and returned
  // nothing, so a caller had no key to show and no way to know it had finished.

  Future<void> logout() async {
    try {
      await _client?.logout();
    } finally {
      _emit(WeftSessionState.loggedOut);
    }
  }

  /// Forgets everything this device holds for the account: the SDK's
  /// database with its rooms, events and encryption keys, and the attachment
  /// cache beside it.
  ///
  /// [logout] asks the server first and is no use once the account is gone —
  /// after a deactivation every token is already dead, and the request would
  /// only fail on its way to the same local clear-out.
  ///
  /// With [onlyOf], which is what [prepareErase] gave for the erasing this
  /// finishes, only when it is still that sign-in that is on the device.
  /// Somebody who has signed in since keeps everything.
  Future<void> clearLocalData({Set<String>? onlyOf}) async {
    bool goes(String? signIn) => onlyOf == null || onlyOf.contains(signIn);
    var cached = true;
    try {
      if (_client case final _WeftClient client) {
        final signIn = await client.signIn();
        cached = signIn == null || goes(signIn);
        await (goes(signIn) ? client.wipe() : client.forget());
        return;
      }
      // Before [initialize].
      final database = await (_databaseOverride?.call() ?? _openDatabase());
      try {
        final signIn = _signInOf(await database.getClient(clientName));
        cached = signIn == null || goes(signIn);
        if (goes(signIn)) {
          if (database is WeftMatrixStore) database.mayDeleteFile = true;
          await database.clear();
        }
      } finally {
        await database.close();
      }
    } finally {
      if (cached && _databaseOverride == null) await _deleteAttachmentCache();
      _emit(WeftSessionState.loggedOut);
    }
  }

  /// Stops the client for good before [clearLocalData], and names the sign-in
  /// that is to go: not who it is, only something no other sign-in has, the
  /// same account's next one included. Null when nobody is signed in.
  ///
  /// It holds until the token is replaced, which the stopped client no longer
  /// does.
  Future<String?> prepareErase() async =>
      await (_client as _WeftClient?)?.stopForErase();

  /// Leaves the account here in memory, after another window of the app has
  /// removed it from the device.
  Future<void> forgetRemoved() async {
    await (_client as _WeftClient?)?.forget();
    _emit(WeftSessionState.loggedOut);
  }

  Future<void> _deleteAttachmentCache() async {
    try {
      final support = await getApplicationSupportDirectory();
      final files = Directory(p.join(support.path, 'matrix', 'files'));
      if (!files.existsSync()) return;
      await files.delete(recursive: true);
      // The client that goes on looks into it with every sync.
      await files.create();
    } on Object {
      // A file held open by the platform is not a reason to leave the app
      // signed in to an account that no longer exists.
    }
  }

  Future<void> dispose() async {
    _disposed = true;
    forgetPassword();
    for (final timer in _trustChecks) {
      timer.cancel();
    }
    _unlock?.dispose();
    await _ownTrustController.close();
    await _stateController.close();
    await _tokenController.close();
    await _client?.dispose();
    _client = null;
  }

  void _onLoginStateChanged(sdk.LoginState loginState) {
    if (loginState == sdk.LoginState.loggedIn && !_tokenController.isClosed) {
      _tokenController.add(_client?.accessToken);
    }
    if (loginState == sdk.LoginState.loggedOut) _resumed = false;
    _emit(
      sessionStateAfterLogin(
        loginState,
        current: _state,
        ended: endedSession != null,
        refreshable: _client?.accessTokenExpiresAt != null,
        // Who signed in here is worked out by [_finishSignIn]; a session
        // restored at the start by [initialize].
        derive: () => WeftSessionState.connecting,
      ),
    );
  }

  WeftSessionState _deriveState() {
    final client = _client;
    if (client == null || endedSession != null || client.userID == null) {
      return _signedOut;
    }
    return WeftSessionState.ready;
  }

  void _emit(WeftSessionState next) {
    if (_state == next) return;
    _state = next;
    if (!_stateController.isClosed) _stateController.add(next);
  }
}

/// What the session becomes when the SDK reports [login].
///
/// A token refresh reaches here as a soft logout followed by a login, and
/// neither half changes who is signed in or whether this device is verified.
/// Both are held at [current]: the soft logout so that the sign-in screen
/// does not flash up — taking a verification in progress down with it — while
/// the SDK fetches a new token by itself, and the login so that the state is
/// not worked out again halfway through setup. OAuth sessions refresh every few
/// minutes, which is where that showed up.
///
/// [refreshable] is whether the token expires, and so whether the SDK can
/// recover by itself; a soft logout it cannot recover from still signs out.
/// [ended] is whether the server ended the session and its data was kept.
@visibleForTesting
WeftSessionState sessionStateAfterLogin(
  sdk.LoginState login, {
  required WeftSessionState current,
  required bool refreshable,
  required WeftSessionState Function() derive,
  bool ended = false,
}) {
  final signedIn =
      current == WeftSessionState.unverified ||
      current == WeftSessionState.ready;
  return switch (login) {
    sdk.LoginState.loggedOut =>
      ended ? WeftSessionState.softLoggedOut : WeftSessionState.loggedOut,
    sdk.LoginState.softLoggedOut
        when refreshable && (signedIn || current == .connecting) =>
      current,
    sdk.LoginState.softLoggedOut => WeftSessionState.softLoggedOut,
    sdk.LoginState.loggedIn when signedIn => current,
    sdk.LoginState.loggedIn => derive(),
  };
}

/// The OAuth server [client]'s session signed in through, or null for a
/// session signed in with a password or a token — or one whose server cannot
/// be asked right now.
Future<OAuthServer?> oauthServerOf(sdk.Client client) async {
  if (!client.isLogged()) return null;
  final stored = await client.database.getClient(client.clientName);
  if (stored?['oidc_client_id'] == null) return null;
  try {
    final json = client is _WeftClient
        ? await client.authMetadataJson()
        : (await client.getAuthMetadata()).toJson();
    return OAuthServer.fromJson(json);
  } on Object {
    return null;
  }
}

/// The SDK's client, with the OAuth metadata read leniently and local data
/// kept when the server ends the session.
///
/// On a token the server no longer knows, the SDK empties its database, and
/// with it every encryption key this device holds. A session can end without
/// anybody having asked for that — an expired token, a server that cleaned up
/// its sessions — so [clear] only stops the client unless the clear-out was
/// asked for with [logout] or [wipe]; [init] then goes on with what was kept.
///
/// The SDK parses the metadata strictly: an account-page action newer than
/// it throws a `TypeError`, and a server that only serves the metadata at
/// MSC2965's unstable path is not found at all. Every OAuth call it makes —
/// registration, sign-in, token refresh, sign-out — goes through
/// [getAuthMetadata], so it is overridden here once.
class _WeftClient extends sdk.Client
    with HistoryPaging, ExpiringSends, HeldSends {
  _WeftClient(
    super.clientName, {
    required super.database,
    super.verificationMethods,
    super.importantStateEvents,
    super.roomPreviewLastEvents,
    super.logLevel,
    super.onSoftLogout,
    super.supportedLoginTypes,
  });

  /// The account whose session ended, while its data waits for it.
  EndedSession? ended;

  /// The clear-out was asked for.
  bool _wiping = false;

  /// An [init] is under way, so a [clear] is it giving up and not the server
  /// ending anything.
  bool _starting = false;

  static const String _endedMark = 'weft.session_ended';

  /// Null in tests that go without it.
  WeftMatrixStore? get _store => switch (database) {
    final WeftMatrixStore store => store,
    _ => null,
  };

  Future<Map<String, dynamic>?> _stored() async {
    final account = await database.getClient(clientName);
    return account?['user_id'] is String && account?['token'] is String
        ? account
        : null;
  }

  EndedSession _endedOf(Map<String, dynamic> account) => EndedSession(
    userId: account['user_id'] as String,
    homeserver: account['homeserver_url'] as String? ?? '',
  );

  Future<void> _mark({required bool ended}) =>
      database.cacheCustomObject(_endedMark, {'ended': ended});

  Future<String?> keptDeviceId() async =>
      ended == null ? null : (await _stored())?['device_id'] as String?;

  /// Whether an earlier run left an ended session; the client then stays
  /// signed out, with its server set.
  Future<bool> restoreEnded() async {
    final mark = await database.getCustomCacheObject(_endedMark);
    if (mark?.content['ended'] != true) return false;
    final account = await _stored();
    if (account == null) return false;
    ended = _endedOf(account);
    homeserver = Uri.tryParse(ended!.homeserver);
    return true;
  }

  /// Gets a new token, or ends the session when the server will not give one.
  ///
  /// Never throws a [sdk.MatrixException]: the SDK reads that as the end of
  /// the session whatever it says, and "too many requests" is not the end.
  Future<void> refreshOrEnd() async {
    if ((await _stored())?['refresh_token'] == null) {
      await clear();
      throw Exception('The session ended');
    }
    try {
      await refreshAccessToken();
    } on sdk.MatrixException catch (e) {
      if (_refusedForGood(e)) await clear();
      throw Exception('No new token: ${e.errcode}');
    }
  }

  static bool _refusedForGood(sdk.MatrixException e) =>
      const {
        'M_UNKNOWN_TOKEN',
        'M_MISSING_TOKEN',
        'M_FORBIDDEN',
        'M_USER_DEACTIVATED',
      }.contains(e.errcode) ||
      // An OAuth server has its own names for it.
      const {
        'invalid_grant',
        'invalid_client',
        'unauthorized_client',
      }.contains(e.raw['error']);

  @override
  Future<void> logout() => _wipingWhile(super.logout);

  @override
  Future<void> logoutAll() => _wipingWhile(super.logoutAll);

  /// About to be erased; see [WeftMatrixSession.prepareErase].
  bool _leaving = false;

  Future<void>? _refreshing;

  Future<String?> stopForErase() async {
    _leaving = true;
    await abortSync();
    try {
      // One on its way still brings another token.
      await _refreshing?.timeout(const Duration(seconds: 5));
    } on Object {
      // None then.
    }
    return signIn();
  }

  Future<String?> signIn() async {
    await _store?.reconnect();
    return _signInOf(await _stored());
  }

  @override
  Future<void> refreshAccessToken({
    Duration? customRefreshTokenLifetime,
  }) async {
    if (_leaving) throw Exception('The account is being removed');
    return _refreshing = super.refreshAccessToken(
      customRefreshTokenLifetime: customRefreshTokenLifetime,
    );
  }

  /// Signs out in memory only.
  Future<void> forget() async {
    final store = _store;
    if (store == null) return;
    store.keepsAll = true;
    try {
      await _wipingWhile(clear);
    } finally {
      store.keepsAll = false;
    }
  }

  /// Empties everything this device holds for the account.
  Future<void> wipe() => _wipingWhile(clear);

  Future<void> _wipingWhile(Future<void> Function() action) async {
    final store = _store;
    _wiping = true;
    store?.mayDeleteFile = true;
    try {
      await action();
      _leaving = false;
    } finally {
      _wiping = false;
      store?.mayDeleteFile = false;
    }
  }

  @override
  Future<void> clear() async {
    final account = _wiping ? null : await _stored();
    if (account == null) {
      ended = null;
      return super.clear();
    }
    await abortSync();
    accessToken = null;
    if (!_starting) await _mark(ended: true);
    ended = _endedOf(account);
    onLoginStateChanged.add(sdk.LoginState.loggedOut);
  }

  @override
  Future<void> init({
    String? newToken,
    DateTime? newTokenExpiresAt,
    String? newRefreshToken,
    Uri? newHomeserver,
    String? newUserID,
    String? newDeviceName,
    String? newDeviceID,
    String? newOlmAccount,
    String? newOidcClientId,
    bool waitForFirstSync = true,
    bool waitUntilLoadCompletedLoaded = true,
    void Function()? onMigration,
    void Function(sdk.InitState)? onInitStateChanged,
  }) async {
    Future<void> start({String? userId, String? deviceId, String? olm}) =>
        super.init(
          newToken: newToken,
          newTokenExpiresAt: newTokenExpiresAt,
          newRefreshToken: newRefreshToken,
          newHomeserver: newHomeserver,
          newUserID: userId ?? newUserID,
          newDeviceName: newDeviceName,
          newDeviceID: deviceId ?? newDeviceID,
          newOlmAccount: olm ?? newOlmAccount,
          newOidcClientId: newOidcClientId,
          waitForFirstSync: waitForFirstSync,
          waitUntilLoadCompletedLoaded: waitUntilLoadCompletedLoaded,
          onInitStateChanged: onInitStateChanged,
        );

    _starting = true;
    try {
      final account = newToken == null || ended == null
          ? null
          : await _stored();
      if (account == null) return await start();

      // Whose token it is; an OAuth sign-in does not say.
      var userId = newUserID;
      var deviceId = newDeviceID;
      if (userId == null || deviceId == null) {
        homeserver = newHomeserver ?? homeserver;
        accessToken = newToken;
        try {
          final owner = await getTokenOwner();
          userId = owner.userId;
          deviceId = owner.deviceId;
        } finally {
          accessToken = null;
        }
      }
      if (userId != account['user_id']) {
        await _giveBack(newToken!, newHomeserver, newOidcClientId);
        throw OtherAccountException(ended!);
      }

      if (deviceId != null && deviceId == account['device_id']) {
        // Without the old tokens: [init] would pair them with the new one.
        await _putBack(account, tokens: false);
        // Set again by [clear] if the start fails.
        ended = null;
        await start(
          userId: userId,
          deviceId: deviceId,
          olm: account['olm_account'] as String?,
        );
        await _uploadKeysAgain();
      } else {
        await _startAsNewDevice(
          account,
          () => start(userId: userId, deviceId: deviceId),
        );
      }
      await _mark(ended: false);
      // [clear] stopped it.
      backgroundSync = true;
    } finally {
      _starting = false;
    }
  }

  /// Writes [account] as the stored one.
  Future<void> _putBack(Map<String, dynamic> account, {bool tokens = true}) {
    final expires = int.tryParse(account['token_expires_at'] as String? ?? '');
    return database.updateClient(
      account['homeserver_url'] as String,
      account['token'] as String,
      tokens && expires != null
          ? DateTime.fromMillisecondsSinceEpoch(expires)
          : null,
      tokens ? account['refresh_token'] as String? : null,
      account['user_id'] as String,
      account['device_id'] as String?,
      account['device_name'] as String?,
      account['prev_batch'] as String?,
      account['olm_account'] as String?,
      tokens ? account['oidc_client_id'] as String? : null,
    );
  }

  /// Signs in as another device of the same account, which a server may
  /// insist on. The keys to its encrypted messages come along; the rest was
  /// the old device's and is fetched again.
  Future<void> _startAsNewDevice(
    Map<String, dynamic> account,
    Future<void> Function() start,
  ) async {
    final sessions = await database.getAllInboundGroupSessions();
    Future<void> storeSessions() async {
      for (final session in sessions) {
        await database.storeInboundGroupSession(
          session.roomId,
          session.sessionId,
          session.pickle,
          session.content,
          session.indexes,
          session.allowedAtIndex,
          session.senderKey,
          session.senderClaimedKeys,
        );
      }
    }

    final server = homeserver;
    final store = _store;
    // They never leave the file, so that nothing can come in between.
    store?.keepsMessageKeys = true;
    try {
      // Nothing is changed when this fails.
      await super.clear();
      try {
        await storeSessions();
        homeserver = server;
        ended = null;
        await start();
      } on Object {
        ended = _endedOf(account);
        homeserver = server;
        try {
          // Back to what was there, for the next try. [clear] may have emptied
          // the database.
          await _putBack(account);
          await storeSessions();
        } on Object catch (error) {
          debugPrint('weft: ended session not put back: ${error.runtimeType}');
        }
        rethrow;
      }
    } finally {
      store?.keepsMessageKeys = false;
    }
  }

  /// Uploads this device's own keys, which the server forgets with a device
  /// it signed out.
  Future<void> _uploadKeysAgain() async {
    // Refused while the first sync uploads its one-time keys, so asked again.
    for (var attempt = 1; attempt <= 5; attempt++) {
      final olm = encryption?.olmManager;
      if (olm == null || !olm.enabled) return;
      try {
        final done = await olm.uploadKeys(
          uploadDeviceKeys: true,
          oldKeyCount: null,
          unusedFallbackKey: null,
        );
        if (done) return;
      } on Object catch (error) {
        debugPrint('weft: device keys not uploaded: ${error.runtimeType}');
      }
      await Future<void>.delayed(Duration(milliseconds: 200 * attempt));
    }
  }

  /// Ends the session just opened for an account that is not used here.
  Future<void> _giveBack(
    String token,
    Uri? homeserver,
    String? oidcClientId,
  ) async {
    try {
      if (oidcClientId != null) {
        await revokeOidcToken(oidcClientId, token, 'access_token');
      } else if (homeserver != null) {
        await httpClient.post(
          homeserver.resolve('_matrix/client/v3/logout'),
          headers: {'authorization': 'Bearer $token'},
        );
      }
    } on Object {
      // It stays in that account's list of devices, where it can be removed.
    }
  }

  /// Told the public account key right before it is uploaded.
  Future<void> Function(String? publicKey)? beforeCrossSigningUpload;

  @override
  Future<void> uploadCrossSigningKeys({
    sdk.AuthenticationData? auth,
    sdk.MatrixCrossSigningKey? masterKey,
    sdk.MatrixCrossSigningKey? selfSigningKey,
    sdk.MatrixCrossSigningKey? userSigningKey,
  }) async {
    await beforeCrossSigningUpload?.call(masterKey?.publicKey);
    await super.uploadCrossSigningKeys(
      auth: auth,
      masterKey: masterKey,
      selfSigningKey: selfSigningKey,
      userSigningKey: userSigningKey,
    );
  }

  Uri? _metadataFor;
  Map<String, Object?>? _metadata;

  /// The server's OAuth 2.0 metadata as it sent it, cached per server.
  Future<Map<String, Object?>> authMetadataJson() async {
    final base = homeserver;
    if (base == null) throw StateError('No homeserver');
    if (_metadataFor == base && _metadata != null) return _metadata!;
    Future<http.Response> get(String path) =>
        httpClient.get(base.resolveUri(Uri(path: path)));
    var response = await get('_matrix/client/v1/auth_metadata');
    if (response.statusCode == 404 ||
        (response.statusCode == 400 &&
            response.body.contains('M_UNRECOGNIZED'))) {
      final unstable = await get(
        '_matrix/client/unstable/org.matrix.msc2965/auth_metadata',
      );
      if (unstable.statusCode == 200) response = unstable;
    }
    if (response.statusCode != 200) {
      unexpectedResponse(response, response.bodyBytes);
    }
    final json = jsonDecode(utf8.decode(response.bodyBytes));
    if (json is! Map<String, Object?>) {
      throw const FormatException('OAuth metadata is not an object');
    }
    _metadataFor = base;
    return _metadata = json;
  }

  @override
  Future<sdk.GetAuthMetadataResponse> getAuthMetadata({
    Duration cacheLifetime = const Duration(days: 3),
    bool throwOnUpdateFailure = false,
  }) async => sdk.GetAuthMetadataResponse.fromJson(
    sanitizeAuthMetadata(await authMetadataJson()),
  );
}
