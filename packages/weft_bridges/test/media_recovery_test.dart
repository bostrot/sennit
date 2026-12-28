import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:weft_bridges/weft_bridges.dart';

void main() {
  late http.Request last;

  BridgeProvisioningClient bridge(int status, Object? body) =>
      BridgeProvisioningClient(
        baseUrl: Uri.parse('https://bridge.example.org/_matrix/provision'),
        accessToken: 'token',
        userId: '@me:example.org',
        httpClient: MockClient((request) async {
          last = request;
          return http.Response(
            body is String ? body : jsonEncode(body),
            status,
          );
        }),
      );

  test('asks for one message and reads the address', () async {
    final answer = await bridge(200, {
      'status': 'ready',
      'url': 'mxc://media.example.org/new',
    }).recoverMedia(r'$old/event', failedUrl: 'mxc://media.example.org/old');
    expect(answer.status, MediaRecoveryStatus.ready);
    expect(answer.url, 'mxc://media.example.org/new');
    expect(last.method, 'POST');
    expect(
      last.url.toString(),
      'https://bridge.example.org/_matrix/provision/v3/recover_media/'
      '%24old%2Fevent?user_id=%40me%3Aexample.org',
    );
    expect(jsonDecode(last.body), {
      'failed_url': 'mxc://media.example.org/old',
    });
  });

  test('reads every other status', () async {
    for (final (name, status) in [
      ('waiting', MediaRecoveryStatus.waiting),
      ('later', MediaRecoveryStatus.later),
      ('no_answer', MediaRecoveryStatus.noAnswer),
    ]) {
      final answer = await bridge(200, {
        'status': name,
        'retry_after_ms': 1500,
      }).recoverMedia(r'$old');
      expect(answer.status, status);
      expect(answer.retryAfter, const Duration(milliseconds: 1500));
      expect(jsonDecode(last.body), isEmpty);
    }
    final gone = await bridge(200, {'status': 'gone'}).recoverMedia(r'$old');
    expect(gone.status, MediaRecoveryStatus.gone);
  });

  test('refuses an answer it cannot use', () async {
    for (final body in [
      {'status': 'ready'},
      {'status': 'ready', 'url': 'https://example.org/file'},
      {'status': 'something new'},
    ]) {
      await expectLater(
        bridge(200, body).recoverMedia(r'$old'),
        throwsA(isA<BridgeException>()),
      );
    }
  });

  test('tells a bridge without the route from one with it', () async {
    expect(
      await bridge(404, {
        'errcode': 'M_NOT_FOUND',
        'error': 'Message not found',
      }).supportsMediaRecovery(),
      isTrue,
    );
    for (final (status, body) in <(int, Object)>[
      (404, {'errcode': 'M_UNRECOGNIZED', 'error': 'Unrecognized endpoint'}),
      (404, 'page not found'),
      (405, ''),
      // A web server answering with its start page.
      (200, '<html></html>'),
    ]) {
      expect(
        await bridge(status, body).supportsMediaRecovery(),
        isFalse,
        reason: '$status $body',
      );
    }
    await expectLater(
      bridge(502, 'bad gateway').supportsMediaRecovery(),
      throwsA(isA<BridgeException>()),
    );
  });
}
