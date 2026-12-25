import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../../integrations/home_assistant.dart';
import '../../integrations/home_assistant_socket.dart';
import '../todo_item.dart';

/// What a to-do list in Home Assistant lets others do with it, from the
/// `supported_features` of its entity.
@immutable
class ListFeatures {
  const ListFeatures(this.bits);

  final int bits;

  bool get create => bits & 1 != 0;
  bool get delete => bits & 2 != 0;
  bool get update => bits & 4 != 0;
  bool get dates => bits & 16 != 0;

  /// Whether an item may be due at a time of day.
  bool get times => bits & 32 != 0;

  /// Whether every kind of change can be passed on.
  bool get complete => create && delete && update;
}

/// One item of a Home Assistant to-do list.
@immutable
class HomeAssistantItem {
  const HomeAssistantItem({
    required this.title,
    this.uid,
    this.due,
    this.done = false,
    this.completedAt,
  });

  final String? uid;
  final String title;

  /// As Home Assistant writes it: `2026-12-30`, or with a time and its own
  /// time zone, `2026-12-30T18:00:00+01:00`.
  final String? due;
  final bool done;

  /// When it was ticked, from versions that say so.
  final DateTime? completedAt;

  /// The day it is due where Home Assistant is.
  DateTime? get day => switch (due) {
    final due? when due.length >= 10 => parseTodoDate(due.substring(0, 10)),
    _ => null,
  };

  /// The time of day it is due, `18:00:00`, or null for the whole day.
  String? get time => switch (due) {
    final due? => RegExp(
      r'^[\d-]{10}[T ](\d\d:\d\d(:\d\d)?)',
    ).firstMatch(due)?[1],
    _ => null,
  };

  static HomeAssistantItem? fromJson(Object? json) {
    if (json is! Map) return null;
    String? text(String key) => switch (json[key]) {
      final String value when value.isNotEmpty => value,
      _ => null,
    };
    return HomeAssistantItem(
      uid: text('uid'),
      title: text('summary') ?? '',
      due: text('due'),
      done: json['status'] == 'completed',
      completedAt: DateTime.tryParse(text('completed') ?? '')?.toLocal(),
    );
  }
}

/// Why a list could not be read. None of these says anything about its items.
enum ListTrouble {
  /// There is no such list.
  gone,

  /// It is there, but its integration has nothing to say at the moment. Home
  /// Assistant then calls it unavailable, and its items an empty list.
  notReady,
}

class ListUnreadable implements Exception {
  const ListUnreadable(this.trouble);

  final ListTrouble trouble;

  @override
  String toString() => 'ListUnreadable(${trouble.name})';
}

/// A list as read: what it can do, and everything in it.
typedef HomeAssistantAnswer = ({
  ListFeatures features,
  List<HomeAssistantItem> items,
});

/// Home Assistant's to-do lists, as far as Sennit uses them: one at a time.
/// A fake stands in for it in tests.
///
/// Every call throws [HomeAssistantFailure] or [ListUnreadable] rather than
/// give an answer that only looks like one.
abstract interface class HomeAssistantLists {
  /// The server, to tell another one from this.
  String get address;

  /// The lists to choose from: their names, not what is in them.
  Future<List<HomeAssistantTodoList>> lists();

  /// Connects and calls [onChange] whenever something in [entity] changes,
  /// and [onClosed] when the connection ends, with when it last worked.
  /// False when this Home Assistant is too old to tell.
  Future<bool> watch(
    String entity, {
    required VoidCallback onChange,
    required void Function(DateTime lastHeard) onClosed,
  });

  /// Everything in [entity].
  Future<HomeAssistantAnswer> read(String entity);

  /// Runs `todo.[action]` on [entity].
  Future<void> call(String action, String entity, Map<String, Object?> data);

  /// Ends the connection; the next call opens it again.
  void close();
}

/// [HomeAssistantLists] over Home Assistant's REST and websocket APIs.
class RemoteHomeAssistantLists implements HomeAssistantLists {
  RemoteHomeAssistantLists({
    required this.client,
    this.connect = WebSocketChannel.connect,
    this.now = DateTime.now,
  });

  final HomeAssistantClient client;
  final WebSocketChannel Function(Uri address) connect;
  final DateTime Function() now;

  HomeAssistantSocket? _socket;
  String? _watched;
  bool _pushes = false;

  @override
  String get address => client.baseUrl
      .replace(path: client.baseUrl.path.replaceFirst(RegExp(r'/+$'), ''))
      .toString();

  @override
  Future<List<HomeAssistantTodoList>> lists() => client.todoLists();

  Future<HomeAssistantSocket> _open() async {
    if (_socket case final socket? when socket.isOpen) return socket;
    _watched = null;
    return _socket = await HomeAssistantSocket.open(
      client.baseUrl,
      client.token,
      connect: connect,
      now: now,
    );
  }

  @override
  Future<bool> watch(
    String entity, {
    required VoidCallback onChange,
    required void Function(DateTime lastHeard) onClosed,
  }) async {
    final socket = await _open();
    if (_watched == entity) return _pushes;
    if (_watched != null) {
      // Another list: a connection of its own, without the old subscription.
      close();
      return watch(entity, onChange: onChange, onClosed: onClosed);
    }
    var first = true;
    try {
      await socket.subscribe(
        {'type': 'todo/item/subscribe', 'entity_id': entity},
        (_) {
          // The first is how things are, which the caller reads next.
          if (first) {
            first = false;
          } else {
            onChange();
          }
        },
      );
      _pushes = true;
    } on HomeAssistantFailure catch (error) {
      switch (error.fault) {
        case HomeAssistantFault.unknownCommand:
          _pushes = false;
        case HomeAssistantFault.rejected:
          // Not there, or not there yet: [read] says which.
          return false;
        case HomeAssistantFault.unreachable || HomeAssistantFault.refused:
          rethrow;
      }
    }
    _watched = entity;
    unawaited(
      socket.closed.then((_) {
        // Not after [close], which the caller asked for.
        if (identical(_socket, socket)) onClosed(socket.lastHeard);
      }),
    );
    return _pushes;
  }

  @override
  Future<HomeAssistantAnswer> read(String entity) async {
    // A list that has gone quiet still answers with no items at all, so its
    // state is read along with them. The state is the number of open items:
    // when the two do not fit, something changed in between, or half of the
    // answer is missing.
    for (var attempt = 0; attempt < 3; attempt++) {
      final state = await _state(entity);
      final socket = await _open();
      final Object? result;
      try {
        result = await socket.send({
          'type': 'todo/item/list',
          'entity_id': entity,
        });
      } on HomeAssistantFailure catch (error) {
        if (error.fault != HomeAssistantFault.rejected) rethrow;
        throw const ListUnreadable(ListTrouble.notReady);
      }
      final items = result is Map ? result['items'] : null;
      if (items is! List) throw const ListUnreadable(ListTrouble.notReady);
      final read = [
        for (final item in items) ?HomeAssistantItem.fromJson(item),
      ];
      final open = items
          .where((item) => item is Map && item['status'] == 'needs_action')
          .length;
      if (read.length == items.length && open == state.open) {
        return (features: ListFeatures(state.features), items: read);
      }
    }
    throw const ListUnreadable(ListTrouble.notReady);
  }

  Future<({int open, int features})> _state(String entity) async {
    final ({String state, int features})? found;
    try {
      found = await client.todoListState(entity);
    } on HomeAssistantFailure {
      rethrow;
    } on Object {
      throw const HomeAssistantFailure(HomeAssistantFault.unreachable);
    }
    if (found == null) throw const ListUnreadable(ListTrouble.gone);
    // `unavailable` or `unknown`: neither is a number.
    final open = int.tryParse(found.state);
    if (open == null) throw const ListUnreadable(ListTrouble.notReady);
    return (open: open, features: found.features);
  }

  @override
  Future<void> call(
    String action,
    String entity,
    Map<String, Object?> data,
  ) async {
    final socket = await _open();
    await socket.send({
      'type': 'call_service',
      'domain': 'todo',
      'service': action,
      'service_data': {'entity_id': entity, ...data},
    });
  }

  @override
  void close() {
    final socket = _socket;
    _socket = null;
    _watched = null;
    socket?.close();
  }
}
