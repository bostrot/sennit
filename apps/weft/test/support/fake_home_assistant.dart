import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:weft/services/integrations/home_assistant.dart';
import 'package:weft/services/todo/home_assistant/home_assistant_list.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// `supported_features` of the lists Home Assistant brings along.
const int kLocalTodo = 127;
const int kShoppingList = 15;

class FakeList {
  FakeList(this.name, {this.features = kLocalTodo, this.withIds = true});

  final String name;
  int features;

  /// Some lists have no ids for their items.
  final bool withIds;
  final List<Map<String, Object?>> items = [];

  /// Its integration is not working: Home Assistant then answers with an
  /// empty list.
  bool unavailable = false;

  /// Leaves out half of the items while still counting them, once.
  bool partial = false;

  /// Accepts changes, and shows them only when [catchUp] is called.
  bool slow = false;
  List<Map<String, Object?>>? _shown;

  /// Accepts only this many characters in a name and drops the rest.
  int? shortens;

  /// Refuses these names.
  final Set<String> refuses = {};

  void catchUp() => _shown = null;

  List<Map<String, Object?>> get shown => _shown ?? items;
  List<Object?> get names => [for (final item in items) item['summary']];
}

/// One Home Assistant, as every device connected to it sees it. Speaks as
/// much of the REST and websocket APIs as `RemoteHomeAssistantLists` uses,
/// the way version 2026.12 does.
class FakeHomeAssistant {
  static int _servers = 0;

  /// Ids are never the same on two servers.
  final int _server = _servers++;

  final Map<String, FakeList> lists = {
    'todo.household': FakeList('Household'),
    'todo.private': FakeList('Private'),
  };

  FakeList get household => lists['todo.household']!;

  String token = 'fake-token';

  /// Nobody can reach it.
  bool offline = false;

  /// A version from before lists could be watched.
  bool old = false;
  int signIns = 0;

  /// How often anybody asked for anything.
  int requests = 0;

  /// Every list whose items anybody read or changed.
  final Set<String> touched = {};

  /// Every action, as `add_item {...}`.
  final List<(String, Map<String, Object?>)> calls = [];
  final List<_Connection> _connections = [];
  int _nextId = 1;

  int get connections => _connections.length;

  HomeAssistantLists forDevice({
    String url = 'http://ha.invalid:8123',
    String token = 'fake-token',
    DateTime Function() now = DateTime.now,
  }) => RemoteHomeAssistantLists(
    client: HomeAssistantClient(
      baseUrl: Uri.parse(url),
      token: token,
      httpClient: MockClient(_rest),
    ),
    connect: (address) => _connect(),
    now: now,
  );

  Future<http.Response> _rest(http.Request request) async {
    requests++;
    if (offline) throw http.ClientException('offline', request.url);
    if (request.headers['authorization'] != 'Bearer $token') {
      return http.Response('401: Unauthorized', 401);
    }
    Map<String, Object?> state(String id, FakeList list) => {
      'entity_id': id,
      'state': list.unavailable
          ? 'unavailable'
          : '${list.shown.where((i) => i['status'] == 'needs_action').length}',
      'attributes': {
        'friendly_name': list.name,
        'supported_features': list.features,
      },
    };
    http.Response json(Object? body, [int status = 200]) => http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      status,
      headers: {'content-type': 'application/json'},
    );
    final path = request.url.path.replaceFirst(RegExp('^/house'), '');
    if (path == '/api/states') {
      return json([
        {
          'entity_id': 'light.porch',
          'state': 'on',
          'attributes': <String, Object?>{},
        },
        for (final MapEntry(:key, :value) in lists.entries) state(key, value),
      ]);
    }
    if (path.startsWith('/api/states/')) {
      final id = path.substring('/api/states/'.length);
      final list = lists[id];
      return list == null
          ? json({'message': 'Entity not found.'}, 404)
          : json(state(id, list));
    }
    return http.Response('404: Not Found', 404);
  }

  WebSocketChannel _connect() {
    if (offline) throw WebSocketChannelException('offline');
    final connection = _Connection(this);
    _connections.add(connection);
    return connection.channel;
  }

  /// Ends every connection, as a restart or a lost network does.
  void drop() {
    for (final connection in [..._connections]) {
      connection.end();
    }
  }

  // What people do in Home Assistant itself.

  Map<String, Object?> add(
    String title, {
    String? due,
    String? note,
    bool done = false,
    String entity = 'todo.household',
  }) {
    final list = lists[entity]!;
    final item = <String, Object?>{
      'summary': title,
      if (list.withIds) 'uid': 'uid-$_server-${_nextId++}',
      'status': done ? 'completed' : 'needs_action',
      'due': ?due,
      'description': ?note,
    };
    list.items.add(item);
    changed(entity);
    return item;
  }

  void edit(Map<String, Object?> item, Map<String, Object?> to) {
    item.addAll(to);
    lists.keys.forEach(changed);
  }

  void remove(Map<String, Object?> item) {
    for (final list in lists.values) {
      list.items.remove(item);
    }
    lists.keys.forEach(changed);
  }

  void changed(String entity) {
    for (final connection in [..._connections]) {
      connection.tell(entity);
    }
  }

  String? _service(String action, Map<String, Object?> data) {
    final entity = data['entity_id']! as String;
    final list = lists[entity];
    if (list == null || list.unavailable) return 'not_found';
    touched.add(entity);
    calls.add((action, {...data}..remove('entity_id')));
    if (data.containsKey('due_date') && list.features & 16 == 0 ||
        data.containsKey('due_datetime') && list.features & 32 == 0) {
      return 'service_validation_error';
    }
    final needs = {'add_item': 1, 'remove_item': 2, 'update_item': 4}[action]!;
    if (list.features & needs == 0) return 'not_supported';
    Map<String, Object?>? find(Object? wanted) => list.items
        .where((i) => i['uid'] == wanted || i['summary'] == wanted)
        .firstOrNull;
    String name(Object? text) {
      final given = '$text'.trim();
      final most = list.shortens;
      return most == null || given.length <= most
          ? given
          : given.substring(0, most).trim();
    }

    if (list.slow) {
      list._shown ??= [
        for (final item in list.items) {...item},
      ];
    }
    // A time of day comes back with Home Assistant's own time zone.
    Object? due() => switch (data['due_datetime']) {
      final String at => '${at.replaceFirst(' ', 'T')}+01:00',
      _ => data['due_date'],
    };
    switch (action) {
      case 'add_item':
        if (list.refuses.contains(data['item'])) return 'home_assistant_error';
        list.items.add({
          'summary': name(data['item']),
          if (list.withIds) 'uid': 'uid-$_server-${_nextId++}',
          'status': 'needs_action',
          'due': ?due(),
        });
      case 'update_item':
        final item = find(data['item']);
        if (item == null) return 'service_validation_error';
        if (data['rename'] != null) item['summary'] = name(data['rename']);
        if (data['status'] != null) item['status'] = data['status'];
        if (data.containsKey('due_date') || data.containsKey('due_datetime')) {
          item['due'] = due();
        }
      case 'remove_item':
        for (final wanted in data['item']! as List) {
          final item = find(wanted);
          if (item == null || item['uid'] == null) {
            return 'service_validation_error';
          }
          list.items.remove(item);
        }
    }
    changed(entity);
    return null;
  }
}

class _Connection {
  _Connection(this.server) {
    _controller.local.stream.listen(_receive, onDone: end);
    _send({'type': 'auth_required', 'ha_version': '2026.12.3'});
  }

  final FakeHomeAssistant server;
  final StreamChannelController<Object?> _controller =
      StreamChannelController();
  final Map<String, int> _watching = {};
  bool _signedIn = false;
  bool _ended = false;

  late final WebSocketChannel channel = _Channel(_controller.foreign);

  void _send(Map<String, Object?> message) {
    if (!_ended) _controller.local.sink.add(jsonEncode(message));
  }

  void end() {
    if (_ended) return;
    _ended = true;
    server._connections.remove(this);
    unawaited(_controller.local.sink.close());
  }

  void tell(String entity) {
    final id = _watching[entity];
    if (id == null) return;
    _send({
      'id': id,
      'type': 'event',
      'event': {'items': _itemsOf(entity)},
    });
  }

  List<Object?> _itemsOf(String entity) {
    final list = server.lists[entity];
    if (list == null || list.unavailable) return const [];
    if (list.partial) {
      list.partial = false;
      return list.shown.take(list.shown.length ~/ 2).toList();
    }
    return list.shown;
  }

  void _receive(Object? raw) {
    if (_ended || server.offline) return;
    final message = jsonDecode(raw! as String) as Map<String, Object?>;
    final id = message['id'];
    void result(Object? value) =>
        _send({'id': id, 'type': 'result', 'success': true, 'result': value});
    void error(String code) => _send({
      'id': id,
      'type': 'result',
      'success': false,
      'error': {'code': code, 'message': 'no'},
    });
    if (message['type'] == 'auth') {
      server.signIns++;
      _signedIn = message['access_token'] == server.token;
      _send({'type': _signedIn ? 'auth_ok' : 'auth_invalid'});
      if (!_signedIn) end();
      return;
    }
    if (!_signedIn) return;
    final entity = message['entity_id'];
    switch (message['type']) {
      case 'ping':
        _send({'id': id, 'type': 'pong'});
      case 'todo/item/subscribe':
        if (server.old) return error('unknown_command');
        if (!server.lists.containsKey(entity)) {
          return error('invalid_entity_id');
        }
        _watching[entity! as String] = id! as int;
        result(null);
        tell(entity as String);
      case 'todo/item/list':
        if (!server.lists.containsKey(entity)) return error('not_found');
        server.touched.add(entity! as String);
        result({'items': _itemsOf(entity as String)});
      case 'call_service':
        final failure = server._service(
          message['service']! as String,
          message['service_data']! as Map<String, Object?>,
        );
        failure == null
            ? result({'context': <String, Object?>{}})
            : error(failure);
      default:
        error('unknown_command');
    }
  }
}

class _Channel extends StreamChannelMixin<dynamic> implements WebSocketChannel {
  _Channel(this._inner);

  final StreamChannel<dynamic> _inner;

  @override
  Stream<dynamic> get stream => _inner.stream;

  @override
  // Closed by the client, like the real one.
  // ignore: close_sinks
  late final WebSocketSink sink = _Sink(_inner.sink);

  @override
  Future<void> get ready async {}

  @override
  int? get closeCode => null;

  @override
  String? get closeReason => null;

  @override
  String? get protocol => null;
}

class _Sink implements WebSocketSink {
  _Sink(this._inner);

  final StreamSink<dynamic> _inner;

  @override
  void add(Object? data) => _inner.add(data);

  @override
  void addError(Object error, [StackTrace? stackTrace]) =>
      _inner.addError(error, stackTrace);

  @override
  Future<void> addStream(Stream<dynamic> stream) => _inner.addStream(stream);

  @override
  Future<void> close([int? closeCode, String? closeReason]) => _inner.close();

  @override
  Future<void> get done => _inner.done;
}
