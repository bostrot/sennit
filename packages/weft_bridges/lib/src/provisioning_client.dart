import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:weft_domain/weft_domain.dart';

import 'backend.dart';
import 'media_recovery.dart';
import 'models.dart';
import 'profile_picture.dart';

/// Client for the mautrix **bridgev2 provisioning API v3**.
///
/// Any bridge built on mautrix-go's bridgev2 framework serves it, and GUI
/// logins elsewhere drive the same API. Weft prefers it over automating
/// the admin room because the flows are declarative: the bridge describes its
/// steps and fields, so a new login method works without a Weft release.
///
/// Authentication is the user's Matrix access token — bridges validate it
/// against the homeserver they are attached to. They also need to be told
/// *whose* token it is: bridgev2 reads the Matrix id from a `user_id` query
/// parameter and rejects a token without one as "Invalid auth token", which is
/// how this client failed against every real bridge before it sent [userId].
class BridgeProvisioningClient
    implements BridgeLoginBackend, RemoteProfileEditor {
  BridgeProvisioningClient({
    required this.baseUrl,
    required this.accessToken,
    this.userId,
    http.Client? httpClient,
    this.timeout = const Duration(seconds: 30),
    this.waitTimeout = const Duration(minutes: 6),
  }) : _http = httpClient ?? http.Client(),
       _ownsClient = httpClient == null;

  /// Provisioning root, e.g. `https://bridge.example.org/_matrix/provision`.
  final Uri baseUrl;

  /// Matrix access token for the logged-in user.
  final String accessToken;

  /// The Matrix id [accessToken] belongs to.
  final String? userId;

  final Duration timeout;

  /// How long one `display_and_wait` request may stay open.
  ///
  /// It is a long poll: the bridge answers when the other side does something
  /// or the code refreshes, which for WhatsApp is about every twenty seconds
  /// and for Signal can be minutes. Cutting it at [timeout] dropped the
  /// request, and an older bridge reads a dropped request as the client giving
  /// up — it cancelled the login under the QR code still on screen.
  final Duration waitTimeout;

  final http.Client _http;
  final bool _ownsClient;

  Map<String, String> get _headers => {
    'authorization': 'Bearer $accessToken',
    'content-type': 'application/json',
  };

  Uri _v3(String path, [Map<String, String> query = const {}]) =>
      baseUrl.replace(
        path: '${baseUrl.path.replaceAll(RegExp(r'/$'), '')}/v3$path',
        queryParameters: {
          ...baseUrl.queryParameters,
          'user_id': ?userId,
          ...query,
        }.nullIfEmpty,
      );

  /// Identifies the bridge and lists the user's logins.
  ///
  /// Also the reachability probe: a bridge that cannot answer this is offline,
  /// and the UI says so rather than implying the user is signed out.
  @override
  Future<BridgeWhoami> whoami() async {
    final json = await _get(_v3('/whoami'));

    final network = json['network'];
    final logins = <BridgeLogin>[
      if (json['logins'] is List)
        for (final entry in (json['logins'] as List).whereType<Map>())
          BridgeLogin.fromJson(entry),
    ];

    return BridgeWhoami(
      networkId: network is Map
          ? network[bridgeProvisioningTypeKey] as String? ??
                network['network_id'] as String? ??
                network['id'] as String? ??
                network['displayname'] as String?
          : null,
      networkName: network is Map ? network['displayname'] as String? : null,
      botUserId: json['bridge_bot'] as String?,
      logins: logins,
      flows: _flows(json['login_flows']),
      commandPrefix: switch (json['command_prefix']) {
        final String prefix => prefix,
        _ => null,
      },
    );
  }

  /// Login methods this bridge offers.
  @override
  Future<List<BridgeLoginFlow>> loginFlows() async {
    final json = await _get(_v3('/login/flows'));
    return _flows(json['flows']);
  }

  static List<BridgeLoginFlow> _flows(Object? flows) {
    if (flows is! List) return const [];
    return flows
        .whereType<Map>()
        .map(
          (flow) => BridgeLoginFlow(
            id: flow['id'] as String? ?? '',
            name: flow['name'] as String? ?? flow['id'] as String? ?? 'Sign in',
            description: flow['description'] as String?,
          ),
        )
        .where((flow) => flow.id.isNotEmpty)
        .toList(growable: false);
  }

  /// Begins [flowId], returning its first step.
  @override
  Future<LoginStep> startLogin(String flowId, {String? reloginId}) async {
    final json = await _post(
      _v3('/login/start/$flowId', {'login_id': ?reloginId}),
      null,
    );
    return LoginStep.fromJson(json);
  }

  /// Submits a step and returns the next one.
  ///
  /// [stepType] is echoed back in the path exactly as the bridge reported it —
  /// the server uses it to confirm the client rendered the step it meant.
  @override
  Future<LoginStep> submitStep({
    required String loginId,
    required String stepId,
    required String stepType,
    String? txnId,
    Map<String, Object?>? body,
  }) async {
    final json = await _post(
      _v3('/login/step/$loginId/$stepId/$stepType', {'txn_id': ?txnId}),
      body ?? const {},
    );
    return LoginStep.fromJson(json);
  }

  /// Long-polls a `display_and_wait` step until the remote side responds.
  @override
  Future<LoginStep> waitForStep({
    required String loginId,
    required String stepId,
    String? txnId,
  }) async {
    final json = await _post(
      _v3('/login/step/$loginId/$stepId/display_and_wait', {'txn_id': ?txnId}),
      const {},
      timeout: waitTimeout,
    );
    return LoginStep.fromJson(json);
  }

  @override
  Future<void> cancelLogin(String loginId) async {
    try {
      await _post(_v3('/login/cancel/$loginId'), const {});
    } on BridgeException {
      // Older bridges have no cancel endpoint and drop the attempt on their
      // own timeout. Nothing the user can do about either.
    }
  }

  /// Signs a remote account out of the bridge.
  @override
  Future<void> logout(String loginId) async {
    await _post(_v3('/logout/$loginId'), const {});
  }

  /// Whether this bridge can change the remote account's own profile.
  ///
  /// `profile_update` in `/v3/capabilities`, which mautrix-go added in 0.33
  /// (November 2026). A bridge older than that has no such route: its 404
  /// means "no", not "unreachable".
  @override
  Future<bool> supportsProfileUpdate() async {
    try {
      final json = await _get(_v3('/capabilities'));
      return json['profile_update'] == true;
    } on BridgeException catch (e) {
      if (e.statusCode == 404 || e.statusCode == 501) return false;
      rethrow;
    }
  }

  /// Sets the remote account's own picture to [avatar], an `mxc://` uri, or
  /// removes it when [avatar] is empty. The Matrix profile is left alone.
  @override
  Future<void> updateProfile({
    required String loginId,
    String? avatar,
    String? name,
  }) async {
    await _post(_v3('/profile', {'login_id': loginId}), {
      'avatar': ?avatar,
      'name': ?name,
    });
  }

  /// Asks for a new address for the media of the message [eventId], which the
  /// homeserver no longer has. Nothing is sent to the chat.
  ///
  /// [failedUrl] is the address from the last answer when it did not work.
  /// Throws a [BridgeException] with [mediaRecoveryUnsupported] when the
  /// bridge has no such route or cannot ask for this message.
  Future<MediaRecoveryAnswer> recoverMedia(
    String eventId, {
    String? failedUrl,
  }) async => MediaRecoveryAnswer.fromJson(
    await _post(_v3('/recover_media/${Uri.encodeComponent(eventId)}'), {
      'failed_url': ?failedUrl,
    }),
  );

  /// Whether this bridge has [recoverMedia].
  ///
  /// Asked with an event that cannot exist: a bridge with the route says it
  /// does not know the message, one without says it does not know the route.
  Future<bool> supportsMediaRecovery() async {
    try {
      await recoverMedia(r'$none');
      return true;
    } on BridgeException catch (e) {
      if (e.errorCode == 'M_NOT_FOUND') return true;
      if (e.mediaRecoveryUnsupported) return false;
      rethrow;
    }
  }

  @override
  bool get acceptsUnlistedFlows => true;

  @override
  bool get supportsCookies => true;

  @override
  bool get waitsOverRequest => true;

  Future<Map<String, Object?>> _get(Uri uri) async {
    final http.Response response;
    try {
      response = await _http.get(uri, headers: _headers).timeout(timeout);
    } on TimeoutException {
      throw const BridgeException(
        'The bridge did not answer in time.',
        failure: BridgeFailure.timeout,
      );
    } on Exception catch (e) {
      throw _unreachable(e);
    }
    return _decode(response);
  }

  Future<Map<String, Object?>> _post(
    Uri uri,
    Object? body, {
    Duration? timeout,
  }) async {
    final http.Response response;
    try {
      response = await _http
          .post(
            uri,
            headers: _headers,
            body: body == null ? null : jsonEncode(body),
          )
          .timeout(timeout ?? this.timeout);
    } on TimeoutException {
      throw const BridgeException(
        'The bridge did not answer in time.',
        failure: BridgeFailure.timeout,
      );
    } on Exception catch (e) {
      throw _unreachable(e);
    }
    return _decode(response);
  }

  /// What stopped a request, without its address: that holds the person's
  /// Matrix id and server, and this text ends up under "Details".
  BridgeException _unreachable(Exception e) {
    final reason = switch (e) {
      final http.ClientException e => e.message,
      _ => '$e',
    };
    return BridgeException(
      'Could not reach the bridge: '
      '${withoutUserIds(reason).replaceAll(baseUrl.host, '…')}',
      failure: BridgeFailure.unreachable,
    );
  }

  static Map<String, Object?> _decode(http.Response response) {
    Map<String, Object?>? json;
    try {
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is Map<String, Object?>) json = decoded;
    } on FormatException {
      json = null;
    }

    if (response.statusCode >= 200 && response.statusCode < 300) {
      if (json == null) {
        // A 200 that is not JSON is almost always a web server answering for
        // a path it does not route — an SPA's index.html, typically — which
        // is "nothing here", not "the bridge is broken".
        throw const BridgeException(
          'The bridge returned an unreadable response',
          failure: BridgeFailure.notFound,
        );
      }
      return json;
    }

    // Matrix-style errors carry errcode/error; surface those rather than a
    // bare status code, since bridges write genuinely useful messages.
    final errcode = json?['errcode'] as String?;
    final error = json?['error'] as String?;
    // A bridgev2 login step that failed answers "Internal error in login
    // step" and keeps the network's actual reason here; without it nobody,
    // the app included, can tell a wrong password from a missing code.
    final internal = json?['fi.mau.internal_error'];
    final reason = internal is String && internal.trim().isNotEmpty
        ? internal.trim()
        : null;

    final failure = error == null ? _failureFor(response.statusCode) : null;
    throw BridgeException(
      switch ((error, reason)) {
        (final String e, final String r) => '$e: $r',
        (final String e, null) => e,
        (null, final String r) => r,
        (null, null) => _describeStatus(response.statusCode),
      },
      statusCode: response.statusCode,
      errorCode: errcode,
      failure: failure,
    );
  }

  static BridgeFailure _failureFor(int status) => switch (status) {
    401 || 403 => BridgeFailure.rejected,
    404 => BridgeFailure.notFound,
    502 || 503 || 504 => BridgeFailure.unavailable,
    // A proxy's own codes for a server behind it that is down or too slow.
    >= 520 && <= 524 => BridgeFailure.unavailable,
    _ => BridgeFailure.other,
  };

  /// The English fallback, kept for logs and for a caller with no translations
  /// of its own. The app words [BridgeFailure] itself.
  static String _describeStatus(int status) => switch (_failureFor(status)) {
    BridgeFailure.rejected =>
      'The bridge rejected your Matrix account. Check that it is configured '
          'to serve your homeserver and that your user is permitted.',
    BridgeFailure.notFound =>
      'No provisioning API at that URL. It usually ends in /_matrix/provision.',
    BridgeFailure.unavailable =>
      'The bridge is not responding. It may be starting up or offline.',
    _ => 'The bridge returned an error ($status).',
  };

  @override
  void dispose() {
    if (_ownsClient) _http.close();
  }
}

extension on Map<String, String> {
  Map<String, String>? get nullIfEmpty => isEmpty ? null : this;
}
