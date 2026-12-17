import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:path/path.dart' as p;
import 'package:weft_matrix/weft_matrix.dart';

/// Next-gen (OAuth 2.0) sign-in end to end, against Synapse behind the
/// Matrix Authentication Service from `tooling/docker/mas`.
///
///   docker compose -f tooling/docker/mas/compose.yaml up -d --wait
///   ./tooling/docker/mas/seed.sh
///   cd apps/weft && flutter test integration_test/oauth_mas_test.dart \
///       -d macos --dart-define=WEFT_MAS_HOMESERVER=localhost:8018
///
/// Skipped without the define: the rest of the suite runs against a plain
/// Synapse, which has no OAuth server.
///
/// The browser's part — MAS's sign-in form, its consent page, the account
/// page's cross-signing reset — is played by [_MasBrowser] over HTTP, so
/// what runs is Sennit's own code from the registration to the revocation.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const homeserver = String.fromEnvironment('WEFT_MAS_HOMESERVER');
  const username = String.fromEnvironment(
    'WEFT_MAS_USER',
    defaultValue: 'tester',
  );
  const password = String.fromEnvironment(
    'WEFT_MAS_PASSWORD',
    defaultValue: 'weft-test-password',
  );
  const skip = homeserver == '' ? 'WEFT_MAS_HOMESERVER is not set' : null;

  final tempRoot = Directory.systemTemp.createTempSync('weft-mas-');
  tearDownAll(() {
    if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
  });

  var sessionCounter = 0;
  WeftMatrixSession newSession(String label) {
    final path = p.join(tempRoot.path, '$label-${sessionCounter++}.sqlite');
    return WeftMatrixSession(
      clientName: 'weft-mas-$label',
      deviceDisplayName: 'Weft MAS test',
      databaseOverride: () async => sdk.MatrixSdkDatabase.init(
        'weft-mas-$label',
        database: await openWeftSqfliteDatabase(path),
      ),
    );
  }

  /// A desktop sign-in's redirect: a loopback port, as
  /// `LoopbackBrowserLogin` sends.
  final redirect = Uri.parse('http://127.0.0.1:53682/');

  Future<(WeftMatrixSession, _MasBrowser)> signIn(String label) async {
    final session = newSession(label);
    addTearDown(session.dispose);
    await session.initialize();
    await session.checkHomeserver(homeserver);
    final browser = _MasBrowser(redirect);
    addTearDown(browser.close);
    final attempt = await session.beginOAuthLogin(redirect);
    final callback = await browser.signIn(
      attempt.authenticationUri,
      username: username,
      password: password,
    );
    await session.completeOAuthLogin(attempt, callback);
    return (session, browser);
  }

  Future<int> whoamiStatus(Uri base, String token) async {
    final response = await http.get(
      base.resolve('_matrix/client/v3/account/whoami'),
      headers: {'authorization': 'Bearer $token'},
    );
    return response.statusCode;
  }

  test('offers only the OAuth sign-in', skip: skip, () async {
    final session = newSession('methods');
    addTearDown(session.dispose);
    await session.initialize();
    await session.checkHomeserver(homeserver);

    final methods = await session.loginMethods();

    expect(methods.oauth, isNotNull);
    expect(methods.password, isFalse);
    expect(methods.sso, isFalse);
    expect(methods.oauth!.canRegister, isTrue);
  });

  test('signs in, names the device and refreshes', skip: skip, () async {
    final (session, _) = await signIn('login');
    final client = session.client;

    expect(client.userID, '@$username:localhost');
    expect(
      session.state,
      anyOf(WeftSessionState.ready, WeftSessionState.unverified),
    );
    expect(client.accessTokenExpiresAt, isNotNull);
    final stored = await client.database.getClient(client.clientName);
    expect(stored?['oidc_client_id'], isNotNull);
    expect(stored?['refresh_token'], isNotNull);

    // The device MAS made is the one the scope asked for, and carries the
    // name Sennit gave it once it existed.
    final device = await _eventually(() async {
      final d = await client.getDevice(client.deviceID!);
      return d.displayName == 'Weft MAS test' ? d : null;
    });
    expect(device.deviceId, client.deviceID);

    final before = client.accessToken!;
    await client.refreshAccessToken();
    final after = client.accessToken!;
    expect(after, isNot(before));
    expect(await whoamiStatus(client.homeserver!, after), 200);
    final refreshed = await client.database.getClient(client.clientName);
    expect(refreshed?['refresh_token'], isNot(stored?['refresh_token']));
    expect(session.state, isNot(WeftSessionState.loggedOut));
  });

  test(
    'a token about to expire is renewed without signing out',
    skip: skip,
    timeout: const Timeout(Duration(minutes: 3)),
    () async {
      final (session, _) = await signIn('expiry');
      final client = session.client;
      final before = client.accessToken!;
      final states = <WeftSessionState>[];
      final sub = session.states.listen(states.add);
      addTearDown(sub.cancel);

      // The test stack's tokens live 90 seconds, and the SDK renews one
      // with a minute left.
      final wait = client.accessTokenExpiresAt!.difference(DateTime.now());
      await Future<void>.delayed(wait - const Duration(seconds: 50));
      await _eventually(() async => client.accessToken != before ? true : null);

      expect(client.accessToken, isNot(before));
      expect(await whoamiStatus(client.homeserver!, client.accessToken!), 200);
      expect(states, isNot(contains(WeftSessionState.loggedOut)));
      expect(states, isNot(contains(WeftSessionState.softLoggedOut)));
    },
  );

  test(
    'links the account page and its actions for this device',
    skip: skip,
    () async {
      final (session, browser) = await signIn('account');
      final server = await session.signedInOAuthServer();

      expect(server, isNotNull);
      final url = server!.accountManagementUrl(
        AccountManagementAction.deviceDelete,
        deviceId: session.client.deviceID,
      );
      expect(url!.queryParameters, {
        'action': 'org.matrix.device_delete',
        'device_id': session.client.deviceID,
      });
      expect(await browser.status(url), 200);
    },
  );

  test(
    'resets cross-signing through the account page',
    skip: skip,
    timeout: const Timeout(Duration(minutes: 2)),
    () async {
      final (session, browser) = await signIn('uia');
      final opened = <Uri>[];
      session.onBrowserStage = (url) async {
        opened.add(url);
        await browser.approveCrossSigningReset(url);
        return true;
      };
      final backup = MatrixKeyBackup(session.client);

      // The first makes sure the account has keys to replace — on a fresh
      // account it needs no approval, on a used one it does.
      await backup.createRecovery(replaceExisting: true);
      opened.clear();
      await backup.createRecovery(replaceExisting: true);

      expect(opened, hasLength(1));
      expect(
        opened.single.queryParameters['action'],
        'org.matrix.cross_signing_reset',
      );
      expect((await backup.status()).crossSigningEnabled, isTrue);
    },
  );

  test('signing out revokes the session', skip: skip, () async {
    final (session, _) = await signIn('logout');
    final client = session.client;
    final base = client.homeserver!;
    final token = client.accessToken!;
    final stored = await client.database.getClient(client.clientName);
    final refreshToken = stored!['refresh_token']! as String;
    final clientId = stored['oidc_client_id']! as String;
    final metadata = await client.getAuthMetadata();

    await session.logout();

    expect(session.state, WeftSessionState.loggedOut);
    // Synapse keeps a token's introspection for a few seconds.
    await _eventually(
      () async => await whoamiStatus(base, token) == 401 ? true : null,
    );
    // Revoking the access token ends the whole session at MAS: its refresh
    // token is no good either.
    final refresh = await http.post(
      metadata.tokenEndpoint,
      body: {
        'grant_type': 'refresh_token',
        'refresh_token': refreshToken,
        'client_id': clientId,
      },
    );
    expect(refresh.statusCode, 400);
  });
}

/// Retries [probe] until it returns a value, for state the server settles
/// a moment after the call that caused it.
Future<T> _eventually<T extends Object>(Future<T?> Function() probe) async {
  for (var i = 0; i < 60; i++) {
    final value = await probe();
    if (value != null) return value;
    await Future<void>.delayed(const Duration(milliseconds: 500));
  }
  throw StateError('never settled');
}

/// MAS's pages as a browser sees them: a cookie jar, redirects followed by
/// hand, and the forms filled in as a person would.
class _MasBrowser {
  _MasBrowser(this.redirect);

  final Uri redirect;
  final _client = HttpClient();
  final _cookies = <String, String>{};

  void close() => _client.close(force: true);

  /// Signs in on the page at [authorize] and agrees to the consent screen;
  /// returns the address MAS sent the browser back to.
  Future<Uri> signIn(
    Uri authorize, {
    required String username,
    required String password,
  }) async {
    var page = await _go(authorize);
    if (page.callback != null) return page.callback!;
    if (page.url.path == '/login') {
      page = await _submit(page, {'username': username, 'password': password});
    }
    if (page.callback != null) return page.callback!;
    if (!page.url.path.startsWith('/consent')) {
      throw StateError('expected the consent page, got ${page.url}');
    }
    page = await _submit(page, {'action': 'consent'});
    return page.callback ??
        (throw StateError('MAS did not send the browser back: ${page.url}'));
  }

  /// The status [url] answers with after redirects, signed in.
  Future<int> status(Uri url) async => (await _go(url)).status;

  /// Opens the account page's cross-signing reset at [url] and allows it,
  /// as someone who already signed in to the page would.
  ///
  /// The page is a single-page app over MAS's GraphQL API, so the button's
  /// request is made directly.
  Future<void> approveCrossSigningReset(Uri url) async {
    final page = await _go(url);
    if (page.status != 200) throw StateError('account page: ${page.status}');
    final graphql = url.resolve('/graphql');
    const query = 'query { viewer { __typename ... on User { id } } }';
    final viewer = await _postJson(graphql, {'query': query});
    final id =
        ((viewer['data'] as Map)['viewer'] as Map)['id'] as String? ??
        (throw StateError('not signed in to the account page'));
    final allowed = await _postJson(graphql, {
      'query':
          r'mutation($id: ID!) { allowUserCrossSigningReset(input: { userId: $id }) { user { id } } }',
      'variables': {'id': id},
    });
    if (allowed['errors'] != null) {
      throw StateError('reset refused: ${allowed['errors']}');
    }
  }

  Future<Map<String, Object?>> _postJson(Uri url, Object body) async {
    final request = await _client.postUrl(url);
    request.followRedirects = false;
    request.headers.contentType = ContentType.json;
    // What the account page's own fetch sends; MAS 1.31 turns away a
    // GraphQL request without it as cross-site.
    request.headers.set('sec-fetch-site', 'same-origin');
    _sendCookies(request);
    request.write(jsonEncode(body));
    final response = await request.close();
    _keepCookies(response);
    final text = await response.transform(utf8.decoder).join();
    if (response.statusCode != 200) {
      throw StateError('$url: ${response.statusCode} $text');
    }
    return jsonDecode(text) as Map<String, Object?>;
  }

  Future<_Page> _go(Uri url, {Map<String, String>? form}) async {
    var next = url;
    var body = form;
    for (var hops = 0; hops < 10; hops++) {
      if (_isCallback(next)) return _Page(next, 200, '', callback: next);
      final request = body == null
          ? await _client.getUrl(next)
          : await _client.postUrl(next);
      request.followRedirects = false;
      _sendCookies(request);
      if (body != null) {
        request.headers.contentType = ContentType(
          'application',
          'x-www-form-urlencoded',
        );
        request.write(Uri(queryParameters: body).query);
      }
      final response = await request.close();
      _keepCookies(response);
      final text = await response.transform(utf8.decoder).join();
      final location = response.headers.value(HttpHeaders.locationHeader);
      if (response.isRedirect && location != null) {
        next = next.resolve(location);
        body = null;
        continue;
      }
      return _Page(next, response.statusCode, text);
    }
    throw StateError('too many redirects from $url');
  }

  Future<_Page> _submit(_Page page, Map<String, String> fields) {
    final csrf = RegExp(
      r'name="csrf" value="([^"]+)"',
    ).firstMatch(page.html)?.group(1);
    if (csrf == null) throw StateError('no form on ${page.url}');
    return _go(page.url, form: {'csrf': csrf, ...fields});
  }

  bool _isCallback(Uri url) =>
      url.scheme == redirect.scheme && url.host == redirect.host;

  void _sendCookies(HttpClientRequest request) {
    if (_cookies.isEmpty) return;
    request.headers.set(
      HttpHeaders.cookieHeader,
      _cookies.entries.map((e) => '${e.key}=${e.value}').join('; '),
    );
  }

  void _keepCookies(HttpClientResponse response) {
    for (final cookie in response.cookies) {
      _cookies[cookie.name] = cookie.value;
    }
  }
}

class _Page {
  _Page(this.url, this.status, this.html, {this.callback});

  final Uri url;
  final int status;
  final String html;
  final Uri? callback;
}
