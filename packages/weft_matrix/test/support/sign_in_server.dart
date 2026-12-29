import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Waits for what happens by itself, and fails when it does not.
Future<void> waitUntil(bool Function() done, String what) async {
  final end = DateTime.now().add(const Duration(seconds: 15));
  while (!done()) {
    if (DateTime.now().isAfter(end)) fail('waited for $what');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

/// Just enough of a homeserver to sign in to, sync with and be thrown out of.
class SignInServer {
  SignInServer(this._http);

  static Future<SignInServer> start() async {
    final server = SignInServer(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    server._http.listen((request) => unawaited(server._answer(request)));
    return server;
  }

  final HttpServer _http;

  /// The valid tokens and whose they are.
  final tokens = <String, ({String user, String device})>{};
  final _expired = <String, ({String user, String device})>{};
  var _count = 0;
  int syncs = 0;
  int refreshes = 0;
  bool refuseLogin = false;
  bool ownDeviceIds = false;
  bool refreshable = false;
  (int, String)? refreshAnswer;

  String get address => 'http://127.0.0.1:${_http.port}';

  void endSessions() => tokens.clear();

  void expireTokens() {
    _expired.addAll(tokens);
    tokens.clear();
  }

  Future<void> _answer(HttpRequest request) async {
    try {
      final text = await utf8.decodeStream(request);
      final body = text.isEmpty
          ? const <String, Object?>{}
          : jsonDecode(text) as Map<String, Object?>;
      final (status, answer) = await _route(request, body);
      request.response
        ..statusCode = status
        ..headers.contentType = ContentType.json
        ..write(jsonEncode(answer));
      await request.response.close();
    } on Object {
      // The device went away.
    }
  }

  Map<String, Object?> _grant(String user, String device) {
    final token = 'token-${++_count}';
    tokens[token] = (user: user, device: device);
    return {
      'access_token': token,
      'user_id': user,
      'device_id': device,
      if (refreshable) ...{
        'refresh_token': 'refresh-$token',
        'expires_in_ms': 3600000,
      },
    };
  }

  Future<(int, Object)> _route(
    HttpRequest request,
    Map<String, Object?> body,
  ) async {
    final path = request.uri.path;
    if (path.endsWith('/versions')) {
      return (
        200,
        {
          'versions': ['v1.11'],
        },
      );
    }
    if (path.endsWith('/login')) {
      if (request.method == 'GET') {
        return (
          200,
          {
            'flows': [
              {'type': 'm.login.password'},
            ],
          },
        );
      }
      if (refuseLogin) return (403, {'errcode': 'M_FORBIDDEN', 'error': ''});
      final name = (body['identifier']! as Map)['user'] as String;
      return (
        200,
        _grant(
          '@$name:hs.example',
          ownDeviceIds
              ? 'SERVER1'
              : body['device_id'] as String? ?? 'DEVICE${++_count}',
        ),
      );
    }
    if (path.endsWith('/refresh')) {
      refreshes++;
      if (refreshAnswer case (final status, final code)?) {
        return (status, {'errcode': code, 'error': ''});
      }
      final old = (body['refresh_token']! as String).substring(8);
      final owner = _expired.remove(old) ?? tokens.remove(old)!;
      return (200, _grant(owner.user, owner.device));
    }
    final token = request.headers.value('authorization')?.substring(7);
    final owner = tokens[token];
    if (owner == null) {
      return (
        401,
        {
          'errcode': 'M_UNKNOWN_TOKEN',
          'error': '',
          if (refreshable) 'soft_logout': true,
        },
      );
    }
    if (path.endsWith('/logout')) {
      tokens.remove(token);
      return (200, <String, Object?>{});
    }
    if (path.endsWith('/keys/query')) {
      return (200, {'device_keys': <String, Object?>{}});
    }
    if (path.endsWith('/filter')) return (200, {'filter_id': '1'});
    if (path.endsWith('/sync')) {
      syncs++;
      final first = request.uri.queryParameters['since'] == null;
      if (!first) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      return (
        200,
        {
          'next_batch': 'batch-$syncs',
          if (first)
            'rooms': {
              'join': {
                '!room:hs.example': {
                  'timeline': {'events': <Object>[]},
                },
              },
            },
        },
      );
    }
    return (404, {'errcode': 'M_NOT_FOUND', 'error': ''});
  }

  Future<void> close() => _http.close(force: true);
}
