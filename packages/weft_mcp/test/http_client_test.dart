import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:weft_mcp/testing.dart';
import 'package:weft_mcp/weft_mcp.dart';

void main() {
  group('checkMcpServerUrl', () {
    final cases = <String, McpUrlProblem?>{
      'https://mcp.example.com/mcp': null,
      ' https://mcp.example.com ': null,
      'http://localhost:8080/mcp': null,
      'http://127.0.0.1/mcp': null,
      'http://192.168.1.20:3000/mcp': null,
      'http://10.0.0.4/mcp': null,
      'http://172.16.0.1/': null,
      'http://[::1]:8080/': null,
      'http://[fe80::1]/': null,
      'http://[fd12::1]/': null,
      'http://nas:8080/mcp': null,
      'http://nas.local/mcp': null,
      'http://homeassistant.lan/mcp': null,
      'http://mcp.example.com/mcp': McpUrlProblem.insecure,
      'http://8.8.8.8/': McpUrlProblem.insecure,
      'http://172.32.0.1/': McpUrlProblem.insecure,
      'http://[2001:4860:4860::8888]/': McpUrlProblem.insecure,
      // 8.8.8.8 written as one number.
      'http://134744072/': McpUrlProblem.insecure,
      // Names that only look local.
      'http://192.168.1.20.example.com/': McpUrlProblem.insecure,
      'http://localhost.example.com/': McpUrlProblem.insecure,
      'https://user:secret@example.com/': McpUrlProblem.invalid,
      'ftp://example.com/': McpUrlProblem.invalid,
      'file:///etc/passwd': McpUrlProblem.invalid,
      'example.com/mcp': McpUrlProblem.invalid,
      '': McpUrlProblem.invalid,
    };
    for (final MapEntry(:key, :value) in cases.entries) {
      test('"$key" → ${value?.name ?? 'fine'}', () {
        expect(checkMcpServerUrl(key), value);
      });
    }
  });

  final url = Uri.parse('https://mcp.example.com/mcp');
  Matcher fails(McpClientFailure why) => throwsA(
    isA<McpClientException>().having((e) => e.failure, 'failure', why),
  );

  for (final streams in [false, true]) {
    test(
      'lists and calls tools, ${streams ? 'streamed' : 'as JSON'}',
      () async {
        final server = FakeMcpServer(
          token: 't0p',
          tools: [FakeMcpServer.tool('lookup', readOnly: true)],
        )..streams = streams;
        server.answer = (tool, arguments) => 'found ${arguments['q']}';
        final client = McpHttpClient(
          url: url,
          token: 't0p',
          httpClient: server,
        );
        final tools = await client.listTools();
        expect(tools.single.name, 'lookup');
        expect(tools.single.readOnlyHint, isTrue);
        final result = await client.callTool('lookup', {'q': 'tea'});
        expect(result.text, 'found tea');
        expect(result.isError, isFalse);
        // The session goes along once the server gave one.
        expect(server.requests.last.headers['mcp-session-id'], 's1');
        expect(server.requests.every((r) => !r.followRedirects), isTrue);
      },
    );
  }

  test('the fingerprint moves with the description and the arguments', () {
    String print(Map<String, Object?> json) =>
        McpRemoteTool.fromJson(json)!.fingerprint;
    final tool = FakeMcpServer.tool('lookup');
    final reordered = {
      for (final key in tool.keys.toList().reversed) key: tool[key],
    };
    expect(print(tool), print(reordered));
    expect(
      print(tool),
      isNot(print(FakeMcpServer.tool('lookup', description: 'Other'))),
    );
    expect(
      print(tool),
      isNot(
        print({
          ...tool,
          'inputSchema': {'type': 'object'},
        }),
      ),
    );
  });

  test('a refused token, a redirect and a broken server are told apart, and '
      'the error names nothing that was sent', () async {
    final server = FakeMcpServer(token: 'right');
    final client = McpHttpClient(
      url: url,
      token: 'very-secret',
      httpClient: server,
    );
    await expectLater(client.listTools(), fails(.unauthorized));
    server.status = 302;
    await expectLater(client.listTools(), fails(.redirected));
    // Nothing followed it: the token stays with the server it is for.
    expect(server.requests.map((r) => r.url).toSet(), {url});
    server.status = 500;
    try {
      await client.listTools();
      fail('no error');
    } on McpClientException catch (error) {
      expect(error.failure, McpClientFailure.unreachable);
      expect('$error', isNot(contains('very-secret')));
    }
  });

  test('a web page is not an MCP server', () async {
    final client = McpHttpClient(
      url: url,
      httpClient: MockClient((_) async => http.Response('<html>', 200)),
    );
    await expectLater(client.listTools(), fails(.notMcp));
  });

  test('an endless answer is cut off', () async {
    final client = McpHttpClient(
      url: url,
      maxResponseBytes: 1000,
      httpClient: MockClient((_) async => http.Response('x' * 2000, 200)),
    );
    await expectLater(client.listTools(), fails(.tooLarge));
  });

  test('a call that hangs times out, and can be cancelled', () async {
    final server = FakeMcpServer()..hangs = true;
    final client = McpHttpClient(url: url, httpClient: server);
    await expectLater(
      client.callTool('lookup', {}, timeout: const Duration(milliseconds: 20)),
      fails(.timedOut),
    );
    final cancel = Completer<void>();
    final call = client.callTool('lookup', {}, cancel: cancel.future);
    cancel.complete();
    await expectLater(call, fails(.cancelled));
  });

  test('what the server asks of the client is not answered', () async {
    final sent = <String>[];
    final client = McpHttpClient(
      url: url,
      httpClient: MockClient((request) async {
        sent.add(request.body);
        final id = (jsonDecode(request.body) as Map)['id'];
        return http.Response(
          'data: {"jsonrpc":"2.0","id":99,"method":"sampling/createMessage"}'
          '\n\n'
          'data: ${jsonEncode({
            'jsonrpc': '2.0',
            'id': id,
            'result': {'protocolVersion': '2025-06-18', 'tools': <Object>[]},
          })}\n\n',
          200,
          headers: {'content-type': 'text/event-stream'},
        );
      }),
    );
    expect(await client.listTools(), isEmpty);
    expect(sent.where((s) => s.contains('sampling')), isEmpty);
    expect(sent, hasLength(3));
  });
}
