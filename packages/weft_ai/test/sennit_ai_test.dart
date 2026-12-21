/// Sennit AI's gateway: what it is told, and how its answers are read.
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:weft_ai/weft_ai.dart';

const _gateway = 'https://ai.example/v1';
const _proof = (accessToken: 'oid', serverName: 'example.org');

const _freeBody =
    '{"key": "sk-free", "free": {"limit": 30, "used": 4, "remaining": 26, '
    '"resets_at": "2027-01-01T00:00:00+00:00"}}';

void main() {
  group('the gateway', () {
    SennitAiGateway gateway(int status, String body, List<http.Request> seen) =>
        SennitAiGateway(
          baseUrl: Uri.parse('$_gateway/'),
          httpClient: MockClient((request) async {
            seen.add(request);
            return http.Response(body, status);
          }),
        );

    const proof = (accessToken: 'oid', serverName: 'example.org');

    test('a purchase token and the account proof are all it is sent', () async {
      final seen = <http.Request>[];
      final answer = await gateway(200, '{"key": "sk-1"}', seen).activate(
        platform: 'ios',
        proof: proof,
        productId: 'sennit_ai_yearly',
        token: 'jws',
      );
      expect(answer.result, SennitAiActivation.activated);
      expect(answer.key, 'sk-1');
      expect(seen.single.url.toString(), '$_gateway/account/activate');
      expect(jsonDecode(seen.single.body), {
        'platform': 'ios',
        'product': 'sennit_ai_yearly',
        'token': 'jws',
        'openid': {'access_token': 'oid', 'matrix_server_name': 'example.org'},
      });
    });

    test('a second device asks with the account alone', () async {
      final seen = <http.Request>[];
      await gateway(
        200,
        '{"key": "sk-1"}',
        seen,
      ).activate(platform: 'android', proof: proof);
      expect(jsonDecode(seen.single.body), {
        'platform': 'android',
        'openid': {'access_token': 'oid', 'matrix_server_name': 'example.org'},
      });
    });

    test('usage is read with the key', () async {
      final seen = <http.Request>[];
      final usage = await gateway(
        200,
        '{"used_percent": 40.4, "resets_at": "2026-12-01T00:00:00+00:00"}',
        seen,
      ).usage('sk-1');
      expect(seen.single.url.toString(), '$_gateway/account/usage');
      expect(seen.single.headers['authorization'], 'Bearer sk-1');
      expect(usage?.usedPercent, 40);
      expect(usage?.resetsAt?.toUtc(), DateTime.utc(2026, 12));
      expect(await gateway(401, '', []).usage('sk-1'), isNull);
      expect(
        await gateway(200, '{"used_percent": 250}', []).usage('k'),
        isA<SennitAiUsage>().having((u) => u.usedPercent, 'clamped', 100),
      );
    });

    test('the gateway’s limits are told apart from other errors', () {
      expect(sennitAiLimitOf(429, ''), SennitAiLimit.busy);
      expect(
        sennitAiLimitOf(422, '{"error":{"type":"budget_exceeded"}}'),
        SennitAiLimit.monthly,
      );
      expect(sennitAiLimitOf(422, '{"error":{"type":"other"}}'), isNull);
      expect(sennitAiLimitOf(401, 'Key is blocked'), isNull);
    });

    test('only the gateway’s own answers count as its limits', () {
      sennitAiLimitHit.value = null;
      noteSennitAiAnswer(
        Uri.parse('http://nas.local:11434/v1/chat/completions'),
        429,
        '',
        gateway: _gateway,
      );
      expect(sennitAiLimitHit.value, isNull);
      noteSennitAiAnswer(
        Uri.parse('$_gateway/chat/completions'),
        422,
        '{"error":{"type":"budget_exceeded"}}',
        gateway: _gateway,
      );
      expect(sennitAiLimitHit.value?.limit, SennitAiLimit.monthly);
      sennitAiLimitHit.value = null;
    });

    test(
      'a lapsed purchase is rejected; anything else is unreachable',
      () async {
        Future<SennitAiActivation> ask(int status, String body) async =>
            (await gateway(status, body, []).activate(
              platform: 'android',
              proof: proof,
              productId: 'x',
              token: 't',
            )).result;
        expect(await ask(402, ''), SennitAiActivation.rejected);
        expect(await ask(403, ''), SennitAiActivation.rejected);
        expect(await ask(401, ''), SennitAiActivation.unreachable);
        expect(await ask(502, ''), SennitAiActivation.unreachable);
        expect(await ask(200, '{}'), SennitAiActivation.unreachable);
        expect(await ask(200, 'not json'), SennitAiActivation.unreachable);
      },
    );
  });

  group('the gateway: free requests', () {
    test('the free key is asked for with the account alone', () async {
      final seen = <http.Request>[];
      final gateway = SennitAiGateway(
        baseUrl: Uri.parse(_gateway),
        httpClient: MockClient((request) async {
          seen.add(request);
          return http.Response(_freeBody, 200);
        }),
      );
      final answer = await gateway.freeKey(_proof);
      expect(answer?.key, 'sk-free');
      expect(answer?.free.remaining, 26);
      expect(answer?.free.limit, 30);
      expect(seen.single.url.toString(), '$_gateway/account/free');
      expect(jsonDecode(seen.single.body), {
        'openid': {'access_token': 'oid', 'matrix_server_name': 'example.org'},
      });
    });

    test('no free requests offered, or no answer, is null', () async {
      for (final status in [404, 503]) {
        final gateway = SennitAiGateway(
          baseUrl: Uri.parse(_gateway),
          httpClient: MockClient((_) async => http.Response('', status)),
        );
        expect(await gateway.freeKey(_proof), isNull);
      }
    });

    test('usage on the free key says what is left', () async {
      final gateway = SennitAiGateway(
        baseUrl: Uri.parse(_gateway),
        httpClient: MockClient(
          (_) async => http.Response(
            '{"used_percent": 100, "resets_at": "2027-01-01T00:00:00+00:00", '
            '"free": {"limit": 30, "used": 30, "remaining": 0, '
            '"resets_at": "2027-01-01T00:00:00+00:00"}}',
            200,
          ),
        ),
      );
      final usage = await gateway.usage('sk-free');
      expect(usage?.free?.remaining, 0);
      expect(usage?.free?.resetsAt?.toUtc(), DateTime.utc(2027));
    });

    test('a used-up month of free requests is its own limit', () {
      expect(
        sennitAiLimitOf(
          402,
          '{"error": {"type": "free_quota_exhausted", "message": "…"}}',
        ),
        SennitAiLimit.free,
      );
      expect(sennitAiLimitOf(402, ''), isNull);
      expect(sennitAiLimitOf(429, ''), SennitAiLimit.busy);
    });
  });
}
