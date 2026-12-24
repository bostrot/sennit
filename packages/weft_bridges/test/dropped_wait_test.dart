import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:weft_bridges/weft_bridges.dart';

/// How a bridge treats a login whose request was cut, by mautrix version.
enum _Kind {
  /// 0.34: the login runs on, and a finished one is remembered.
  remembers,

  /// 0.33: the login runs on, but a finished one answers "Login not found".
  forgets,

  /// 0.26 and older: no transaction ids, and a cut request ends the login.
  cancels,
}

/// A bridge holding one login at a time, with the connection in the test's
/// hands: [drop] cuts every open request the way Android does.
class _Bridge {
  _Bridge(this.kind, {this.accounts = const {}});

  final _Kind kind;

  /// Accounts by id, with their state.
  Map<String, String> accounts;

  final List<String> requests = [];
  final List<Completer<http.Response>> _open = [];
  bool online = true;
  int started = 0;
  int submitted = 0;
  int _txn = 0;

  Map<String, Object?>? _step;
  String? _previousTxn;
  Map<String, Object?>? _finished;
  String? _error;

  late final client = BridgeProvisioningClient(
    baseUrl: Uri.parse('https://bridge.example.org/_matrix/provision'),
    accessToken: 't',
    userId: '@someone:example.org',
    httpClient: MockClient(_handle),
  );

  int count(String part) => requests.where((r) => r.contains(part)).length;

  Map<String, Object?> _qr(String data) => {
    'login_id': 'p$started',
    'type': 'display_and_wait',
    'step_id': 'login.qr',
    if (kind != _Kind.cancels) 'txn_id': 'txn${++_txn}',
    'display_and_wait': {'type': 'qr', 'data': data},
  };

  http.Response _json(Map<String, Object?> body, [int status = 200]) =>
      http.Response(jsonEncode(body), status);

  http.Response get _gone =>
      _json({'errcode': 'M_NOT_FOUND', 'error': 'Login not found'}, 404);

  Never _cut(Uri url) =>
      throw http.ClientException('Software caused connection abort', url);

  Future<http.Response> _handle(http.Request request) async {
    final path = request.url.path;
    requests.add(path);
    if (!online) _cut(request.url);
    if (path.endsWith('/whoami')) {
      return _json({
        'logins': [
          for (final MapEntry(:key, :value) in accounts.entries)
            {'id': key, 'state_event': value},
        ],
      });
    }
    if (path.contains('/login/start/')) {
      started++;
      _finished = null;
      _error = null;
      _previousTxn = null;
      return _json(_step = _qr('code-$started'));
    }
    if (path.contains('/login/cancel/')) return _json({});
    if (path.contains('/login/step/')) {
      final finished = _finished;
      if (finished != null) {
        return kind == _Kind.remembers ? _json(finished) : _gone;
      }
      final error = _error;
      if (error != null && kind == _Kind.remembers) {
        return _json({'errcode': error, 'error': 'Timed out'}, 400);
      }
      final step = _step;
      if (step == null) return _gone;
      final txn = request.url.queryParameters['txn_id'];
      if (txn != null && txn == _previousTxn) return _json(step);
      final open = Completer<http.Response>();
      _open.add(open);
      try {
        return await open.future;
      } on http.ClientException {
        _cut(request.url);
      }
    }
    return _json({}, 404);
  }

  void _answer(http.Response response) {
    final open = [..._open];
    _open.clear();
    for (final request in open) {
      request.complete(response);
    }
  }

  /// Cuts every open request.
  void drop() {
    final open = [..._open];
    _open.clear();
    for (final request in open) {
      request.completeError(http.ClientException('cut'));
    }
    if (kind == _Kind.cancels) _step = null;
  }

  /// A fresh code from the network.
  void refresh(String data) {
    _previousTxn = _step?['txn_id'] as String?;
    _answer(_json(_step = _qr(data)));
  }

  /// The person confirmed on their phone.
  void confirm(String account) {
    accounts = {...accounts, account: 'CONNECTED'};
    _step = null;
    _answer(
      _json(
        _finished = {
          'login_id': 'p$started',
          'type': 'complete',
          'step_id': 'done',
          'complete': {'user_login_id': account},
        },
      ),
    );
  }

  /// The network gave up on the code.
  void expire() {
    _error = 'FI.MAU.WHATSAPP.LOGIN_TIMEOUT';
    _step = null;
    _answer(_json({'errcode': _error, 'error': 'Timed out'}, 400));
  }
}

Future<void> _pause([int ms = 15]) =>
    Future<void>.delayed(Duration(milliseconds: ms));

BridgeLoginSession _session(
  _Bridge bridge, {
  String? reloginId,
  Duration reconnectFor = const Duration(seconds: 5),
}) {
  final session = BridgeLoginSession(
    client: bridge.client,
    flowId: 'qr',
    reloginId: reloginId,
    pollInterval: const Duration(milliseconds: 1),
    reconnectFor: reconnectFor,
  );
  addTearDown(session.dispose);
  return session;
}

void main() {
  for (final kind in _Kind.values) {
    group('a bridge that ${kind.name} a cut login', () {
      test('confirmed while the connection was gone is a success', () async {
        final bridge = _Bridge(kind);
        final session = _session(bridge);
        unawaited(session.start());
        await _pause();
        expect(session.status, BridgeLoginStatus.waitingForRemote);

        // The account is there although the request that waited for it died.
        bridge.online = false;
        bridge.drop();
        bridge.confirm('4915100000000');
        await _pause();
        expect(session.status, BridgeLoginStatus.waitingForRemote);
        bridge.online = true;
        await _pause(60);

        expect(session.status, BridgeLoginStatus.complete);
        expect(session.userLoginId, '4915100000000');
        expect(bridge.started, 1);
      });

      test('an account that was there before is no success', () async {
        final bridge = _Bridge(kind, accounts: {'old': 'CONNECTED'});
        final session = _session(bridge);
        unawaited(session.start());
        await _pause();
        bridge.drop();
        await _pause(40);

        expect(session.isComplete, isFalse);
      });
    });
  }

  test('still waiting goes on with the same sign-in', () async {
    final bridge = _Bridge(_Kind.remembers);
    final session = _session(bridge);
    unawaited(session.start());
    await _pause();
    bridge.drop();
    await _pause(40);

    expect(session.status, BridgeLoginStatus.waitingForRemote);
    expect(session.currentStep!.displayData, 'code-1');
    expect(bridge.count('/display_and_wait'), 2);

    bridge.confirm('acct');
    await _pause();
    expect(session.isComplete, isTrue);
    expect(bridge.started, 1);
  });

  test('a code replaced meanwhile is on screen at once', () async {
    final bridge = _Bridge(_Kind.remembers);
    final session = _session(bridge);
    unawaited(session.start());
    await _pause();
    bridge.drop();
    bridge.refresh('fresh');
    await _pause(40);

    expect(session.currentStep!.displayData, 'fresh');
    expect(session.status, BridgeLoginStatus.waitingForRemote);
  });

  test('expired meanwhile says expired', () async {
    final bridge = _Bridge(_Kind.remembers);
    final session = _session(bridge);
    unawaited(session.start());
    await _pause();
    bridge.drop();
    bridge.expire();
    await _pause(40);

    expect(session.status, BridgeLoginStatus.failed);
    expect(session.errorCode, 'FI.MAU.WHATSAPP.LOGIN_TIMEOUT');
    expect(session.canResume, isFalse);
  });

  test('a login the bridge dropped ended, the server is not down', () async {
    final bridge = _Bridge(_Kind.cancels);
    final session = _session(bridge);
    unawaited(session.start());
    await _pause();
    bridge.drop();
    await _pause(40);

    expect(session.status, BridgeLoginStatus.failed);
    expect(session.problem, BridgeLoginProblem.ended);
    expect(session.failure, isNull);
  });

  test('no connection for long can be resumed, not started again', () async {
    final bridge = _Bridge(_Kind.remembers);
    final session = _session(
      bridge,
      reconnectFor: const Duration(milliseconds: 20),
    );
    unawaited(session.start());
    await _pause();
    bridge
      ..online = false
      ..drop();
    await _pause(80);
    expect(session.problem, BridgeLoginProblem.connectionLost);
    expect(session.failure, BridgeFailure.unreachable);
    expect(session.canResume, isTrue);

    bridge.online = true;
    unawaited(session.resume());
    await _pause();
    expect(session.status, BridgeLoginStatus.waitingForRemote);
    bridge.confirm('acct');
    await _pause();
    expect(session.isComplete, isTrue);
    expect(bridge.started, 1);
  });

  test('says it is reconnecting only while it is', () async {
    final bridge = _Bridge(_Kind.remembers);
    final session = _session(bridge);
    unawaited(session.start());
    await _pause();
    bridge
      ..online = false
      ..drop();
    await _pause();
    expect(session.reconnecting, isTrue);
    bridge.online = true;
    await _pause(60);
    expect(session.reconnecting, isFalse);
  });

  test('back in the app, a request that hangs is not waited for', () async {
    // The network changed under the open request and nobody told the socket.
    final bridge = _Bridge(_Kind.forgets);
    final session = _session(bridge);
    unawaited(session.start());
    await _pause();
    bridge._open.clear();
    bridge.confirm('acct');
    await _pause();
    expect(session.isComplete, isFalse);

    session.recheck();
    await _pause();
    expect(session.isComplete, isTrue);
  });

  test('back in the app twice does not lose the next code', () async {
    final bridge = _Bridge(_Kind.remembers);
    final session = _session(bridge);
    unawaited(session.start());
    await _pause();
    session.recheck();
    await _pause();
    session.recheck();
    await _pause();
    bridge.refresh('two');
    await _pause();
    expect(session.currentStep!.displayData, 'two');
    bridge.confirm('acct');
    await _pause();
    expect(session.isComplete, isTrue);
  });

  test('a second drop is noticed while the first request hangs', () async {
    final bridge = _Bridge(_Kind.remembers);
    final session = _session(bridge);
    unawaited(session.start());
    await _pause();
    bridge._open.clear();
    session.recheck();
    await _pause();
    expect(bridge.count('/display_and_wait'), 2);

    bridge.drop();
    bridge.confirm('acct');
    await _pause(40);
    expect(session.isComplete, isTrue);
  });

  test('giving up on a lost connection tells the bridge', () async {
    final bridge = _Bridge(_Kind.remembers);
    final session = _session(bridge, reconnectFor: Duration.zero);
    unawaited(session.start());
    await _pause();
    bridge
      ..online = false
      ..drop();
    await _pause();
    expect(session.canResume, isTrue);
    session.cancel();
    await session.settled;
    expect(bridge.count('/login/cancel/'), 1);
  });

  test('signing in again counts once the lost account is back', () async {
    final bridge = _Bridge(
      _Kind.forgets,
      accounts: {'mine': 'BAD_CREDENTIALS', 'other': 'CONNECTED'},
    );
    final session = _session(bridge, reloginId: 'mine');
    unawaited(session.start());
    await _pause();
    bridge.drop();
    bridge.confirm('mine');
    await _pause(40);
    expect(session.isComplete, isTrue);
    expect(session.userLoginId, 'mine');
  });

  group('a submitted form whose answer was lost', () {
    /// Drops the first submit, then answers with [then].
    Future<({BridgeLoginSession session, List<Uri> submits})> run({
      required bool withTxn,
      required Map<String, Object?> then,
    }) async {
      final submits = <Uri>[];
      final session = BridgeLoginSession(
        client: BridgeProvisioningClient(
          baseUrl: Uri.parse('https://bridge.example.org/_matrix/provision'),
          accessToken: 't',
          httpClient: MockClient((r) async {
            if (r.url.path.endsWith('/whoami')) {
              return http.Response('{"logins":[]}', 200);
            }
            if (r.url.path.contains('/login/start/')) {
              return http.Response(
                jsonEncode({
                  'login_id': 'p',
                  'type': 'user_input',
                  'step_id': 'password',
                  if (withTxn) 'txn_id': 'txn1',
                  'user_input': {
                    'fields': [
                      {'id': 'password', 'type': 'password', 'name': 'P'},
                    ],
                  },
                }),
                200,
              );
            }
            submits.add(r.url);
            if (submits.length == 1) {
              throw http.ClientException('Connection reset', r.url);
            }
            return http.Response(jsonEncode(then), 200);
          }),
        ),
        flowId: 'password',
        pollInterval: const Duration(milliseconds: 1),
      );
      addTearDown(session.dispose);
      await session.start();
      await session.submitInput({'password': 'x'});
      return (session: session, submits: submits);
    }

    const done = {
      'login_id': 'p',
      'type': 'complete',
      'step_id': 'done',
      'complete': {'user_login_id': 'acct'},
    };

    test('is repeated under its transaction id', () async {
      final result = await run(withTxn: true, then: done);
      expect(result.session.isComplete, isTrue);
      expect(result.submits, hasLength(2));
      expect(result.submits.map((u) => u.queryParameters['txn_id']).toSet(), {
        'txn1',
      });
    });

    test('is never repeated without one', () async {
      final result = await run(withTxn: false, then: done);
      expect(result.submits, hasLength(1));
      expect(result.session.status, BridgeLoginStatus.failed);
      expect(result.session.problem, BridgeLoginProblem.ended);
    });
  });

  test('an error names neither the account nor the address', () async {
    final bridge = _Bridge(_Kind.remembers)..online = false;
    Object? caught;
    try {
      await bridge.client.loginFlows();
    } on BridgeException catch (e) {
      caught = e.message;
    }
    expect(caught, contains('Software caused connection abort'));
    expect(caught, isNot(contains('someone')));
    expect(caught, isNot(contains('example.org')));
  });

  test('details lose user ids and queries, and keep the rest', () {
    expect(
      withoutUserIds(
        'abort, uri=https://a.example/v3/x?user_id=%40me%3Aa.example for '
        '@me:a.example (%40me%3Aa.example)',
      ),
      'abort, uri=https://a.example/v3/x for … (…)',
    );
    expect(withoutUserIds('mail me@a.example: no'), 'mail me@a.example: no');
  });
}
