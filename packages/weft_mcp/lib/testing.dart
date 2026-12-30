/// Test support for the MCP client: a server that lives in memory.
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

/// An MCP server behind an [http.Client]: hand it to `McpHttpClient` as its
/// transport. Records every request and every tool call.
class FakeMcpServer extends http.BaseClient {
  FakeMcpServer({List<Map<String, Object?>>? tools, this.token})
    : tools = tools ?? [tool('lookup')];

  /// A tool definition.
  static Map<String, Object?> tool(
    String name, {
    String description = 'Looks something up.',
    bool readOnly = false,
  }) => {
    'name': name,
    'description': description,
    'inputSchema': {
      'type': 'object',
      'properties': {
        'q': {'type': 'string'},
      },
    },
    if (readOnly) 'annotations': {'readOnlyHint': true},
  };

  List<Map<String, Object?>> tools;

  /// The token a request has to carry, when the server wants one.
  String? token;

  /// Answers as an event stream rather than as JSON.
  bool streams = false;

  /// Answers every request with this status instead.
  int? status;

  /// Never answers a tool call.
  bool hangs = false;

  /// What a tool answers.
  String Function(String tool, Map<String, Object?> arguments) answer =
      (tool, arguments) => 'nothing found';

  final List<http.BaseRequest> requests = [];
  final List<({String tool, Map<String, Object?> arguments})> calls = [];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request);
    http.StreamedResponse reply(
      int status, [
      String body = '',
      Map<String, String> headers = const {},
    ]) => http.StreamedResponse(
      Stream.value(utf8.encode(body)),
      status,
      headers: headers,
    );

    if (status case final status?) {
      return reply(status, '', {'location': 'https://elsewhere.example/'});
    }
    if (token != null && request.headers['authorization'] != 'Bearer $token') {
      return reply(401);
    }
    if (request.method == 'DELETE') return reply(200);
    final message =
        jsonDecode((request as http.Request).body) as Map<String, Object?>;
    final id = message['id'];
    if (id == null) return reply(202);
    final params = (message['params'] as Map?)?.cast<String, Object?>() ?? {};
    final Map<String, Object?> result;
    switch (message['method']) {
      case 'initialize':
        result = {
          'protocolVersion': '2025-06-18',
          'capabilities': {'tools': <String, Object?>{}},
          'serverInfo': {'name': 'fake', 'version': '1'},
        };
      case 'tools/list':
        result = {'tools': tools};
      case 'tools/call':
        final name = params['name']! as String;
        final arguments =
            (params['arguments'] as Map?)?.cast<String, Object?>() ?? {};
        calls.add((tool: name, arguments: arguments));
        if (hangs) await Completer<void>().future;
        result = {
          'content': [
            {'type': 'text', 'text': answer(name, arguments)},
          ],
        };
      default:
        return reply(404);
    }
    final body = jsonEncode({'jsonrpc': '2.0', 'id': id, 'result': result});
    return streams
        ? reply(
            200,
            'event: message\n'
            'data: {"jsonrpc":"2.0","method":"notifications/progress"}\n\n'
            'event: message\ndata: $body\n\n',
            {'content-type': 'text/event-stream', 'mcp-session-id': 's1'},
          )
        : reply(200, body, {
            'content-type': 'application/json',
            'mcp-session-id': 's1',
          });
  }
}
