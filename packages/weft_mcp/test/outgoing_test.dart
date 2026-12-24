import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'package:weft_mcp/weft_mcp.dart';

/// Answers everything with [answer] and notes who asked for what.
class _Outgoing implements WeftMcpOutgoing {
  McpOutgoingResult answer = const McpOutgoingResult(
    McpOutgoingStatus.waitingForUser,
    'The message was NOT sent.',
    {'request_id': 'r1'},
  );
  final List<(String, String, Map<String, Object?>)> calls = [];

  Future<McpOutgoingResult> _note(
    String what,
    McpApiKey caller,
    Map<String, Object?> args,
  ) async {
    calls.add((what, caller.id, args));
    return answer;
  }

  @override
  Future<McpOutgoingResult> send(McpApiKey c, Map<String, Object?> a) =>
      _note('send', c, a);
  @override
  Future<McpOutgoingResult> schedule(McpApiKey c, Map<String, Object?> a) =>
      _note('schedule', c, a);
  @override
  Future<McpOutgoingResult> changeScheduled(
    McpApiKey c,
    Map<String, Object?> a,
  ) => _note('change', c, a);
  @override
  Future<McpOutgoingResult> cancelScheduled(
    McpApiKey c,
    Map<String, Object?> a,
  ) => _note('cancel', c, a);
  @override
  Future<McpOutgoingResult> listScheduled(
    McpApiKey c,
    Map<String, Object?> a,
  ) => _note('list', c, a);
  @override
  Future<McpOutgoingResult> listBroadcastLists(
    McpApiKey c,
    Map<String, Object?> a,
  ) => _note('lists', c, a);
}

class _NoData implements WeftMcpDataSource {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('reached the app: ${invocation.memberName}');
}

void main() {
  late _Outgoing outgoing;
  late WeftToolRegistry registry;

  setUp(() {
    outgoing = _Outgoing();
    registry = WeftToolRegistry(dataSource: _NoData()).withOutgoing(outgoing);
  });

  McpApiKey key(Set<McpScope> scopes) =>
      McpApiKey.inProcess(id: 'k', scopes: scopes);
  List<String> offered(Set<McpScope> scopes) => [
    for (final tool in registry.toolsFor(key(scopes))) tool.name,
  ];

  const writing = [
    'send_message',
    'schedule_message',
    'change_scheduled_message',
    'cancel_scheduled_message',
  ];
  const looking = ['list_scheduled_messages', 'list_broadcast_lists'];

  test('what a key is offered follows its scopes', () {
    expect(offered({McpScope.send}), containsAll(writing));
    for (final name in looking) {
      expect(offered({McpScope.send}), isNot(contains(name)));
      expect(offered({McpScope.read}), isNot(contains(name)));
    }
    for (final name in writing) {
      expect(offered({McpScope.read}), isNot(contains(name)));
    }
    expect(
      offered({McpScope.read, McpScope.send}),
      containsAll([...writing, ...looking]),
    );
  });

  test('a tool without its scopes never gets there', () async {
    for (final name in [...writing, ...looking]) {
      final outcome = await registry.call(name, const {
        'body': 'Hi',
      }, key: key({McpScope.read}));
      expect(outcome.ok, isFalse);
      expect(outcome.error, contains('"send"'));
    }
    expect(outgoing.calls, isEmpty);
  });

  test('every call goes to the one implementation, never to the app', () async {
    for (final name in [...writing, ...looking]) {
      final outcome = await registry.call(name, const {
        'body': 'Hi',
        'confirmed': true,
      }, key: key({McpScope.read, McpScope.send}));
      expect(outcome.ok, isTrue);
      expect(outcome.payload, {
        'status': 'waiting_for_user',
        'message': 'The message was NOT sent.',
        'request_id': 'r1',
      });
    }
    expect(
      [for (final call in outgoing.calls) call.$1],
      ['send', 'schedule', 'change', 'cancel', 'list', 'lists'],
    );
  });

  test('no tool has an argument that could stand for the yes', () {
    for (final tool in registry.tools) {
      final names = (tool.inputSchema['properties']! as Map).keys.join(' ');
      expect(names, isNot(matches('confirm|approve|allow|force|yes|mode')));
    }
  });

  test('something not done is an error that says so', () async {
    outgoing.answer = const McpOutgoingResult.refused('That time is past.');
    final outcome = await registry.call('schedule_message', const {
      'body': 'Hi',
    }, key: key({McpScope.send}));
    expect(outcome.ok, isFalse);
    expect(jsonDecode(outcome.asJson), {
      'error': 'That time is past.',
      'status': 'not_done',
      'message': 'That time is past.',
    });
  });

  test('the log keeps what happened, not to whom or what it said', () async {
    outgoing.answer = const McpOutgoingResult.refused('No chat "Mia Example".');
    await registry.call('send_message', const {
      'recipient': 'Mia Example',
      'body': 'Secret plans',
    }, key: key({McpScope.send}));
    final entry = registry.auditLog.entries.single;
    expect(entry.allowed, isFalse);
    expect(entry.detail, 'not done');
  });

  test('a key from before keeps not asking; a new one asks', () {
    final made = ApiKeyManager().generate(
      label: 'Desk',
      scopes: {McpScope.send},
    );
    expect(made.record.asks, isTrue);
    final json = made.record.toJson();
    expect(McpApiKey.fromJson(json).asks, isTrue);
    expect(McpApiKey.fromJson({...json}..remove('asks')).asks, isFalse);
  });

  test('over HTTP a program is told that it waits for the user', () async {
    final made = registry.keyManager.generate(
      label: 'Desk',
      scopes: {McpScope.send},
    );
    final server = WeftMcpHttpServer(
      registry: registry,
      loadKeys: () => [made.record],
    );
    final port = await server.start();
    addTearDown(server.stop);
    final response = await http.post(
      Uri.parse('http://127.0.0.1:$port/mcp'),
      headers: {
        'content-type': 'application/json',
        'authorization': 'Bearer ${made.secret}',
      },
      body: jsonEncode({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'tools/call',
        'params': {
          'name': 'send_message',
          'arguments': {'recipient': 'Mia', 'body': 'Hi'},
        },
      }),
    );
    final result =
        (jsonDecode(response.body) as Map)['result'] as Map<String, Object?>;
    expect(result['isError'], isNot(true));
    final text = ((result['content']! as List).single as Map)['text'] as String;
    expect(jsonDecode(text), containsPair('status', 'waiting_for_user'));
    expect(outgoing.calls.single.$2, made.record.id);
  });
}
