import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/app/stores.dart';
import 'package:weft/data/matrix_chat_repository.dart';
import 'package:weft/services/sync/matrix_sync_channel.dart';
import 'package:weft/services/sync/store_sync_local.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_sync/weft_sync.dart';

/// The account every device here is signed in to. All invented, all offline.
const accountUser = '@robin:example.org';

/// A homeserver with one account and its bridged chats, answering the real
/// sync loop of any number of devices.
class AccountServer {
  final Map<String, FakeRoom> rooms = {};
  final Map<String, Map<String, Object?>> accountData = {};

  /// Changes since the start, in order; a sync token is a position in it.
  final List<_Change> _log = [];
  var _news = Completer<void>();

  /// While set, a first sync leaves these rooms out, as if they had not
  /// arrived yet.
  final Set<String> heldBack = {};

  /// Holds every first sync until it completes.
  Completer<void>? firstSync;

  void _changed(_Change change) {
    _log.add(change);
    final waiting = _news;
    _news = Completer<void>();
    waiting.complete();
  }

  FakeRoom addRoom(FakeRoom room) {
    rooms[room.id] = room;
    _changed(_Change(room: room.id, whole: true));
    return room;
  }

  /// Lets a room that was [heldBack] arrive.
  void release(String roomId) {
    heldBack.remove(roomId);
    _changed(_Change(room: roomId, whole: true));
  }

  void write(String roomId, String eventId, {bool limited = false}) {
    final from = rooms[roomId]!.timeline.length;
    rooms[roomId]!.write(eventId);
    _changed(_Change(room: roomId, limited: limited, from: from));
  }

  /// Rooms whose older messages the server refuses to hand out.
  final Set<String> refusing = {};

  /// How many requests for a room's older messages fail with a passing error.
  final Map<String, int> failing = {};

  /// Requests for older messages, and for the place of an event.
  int historyAsked = 0;
  int contextAsked = 0;

  /// Whether the server knows no event's place any more.
  bool forgetsPlaces = false;

  /// Whether a proxy answers those questions, its server being away.
  bool contextTrouble = false;

  /// Whether no request arrives, and no answer.
  bool offline = false;

  /// Holds every answer about older messages until it completes.
  Completer<void>? historyHeld;

  /// How many events of each room went out as older messages.
  final Map<String, int> historySent = {};

  /// How long an answer about older messages takes.
  Duration historyDelay = Duration.zero;

  /// Leaves the token out of a room's last page, as the spec allows, rather
  /// than answering once more with an empty one.
  bool endsWithoutToken = false;

  /// A page of older messages, the way Synapse answers: tokens are positions,
  /// and past the first event comes an empty page without a token.
  Future<(Map<String, Object?>, int)> _messages(
    FakeRoom room,
    Map<String, String> query,
  ) async {
    await historyHeld?.future;
    if (historyDelay > Duration.zero) await Future<void>.delayed(historyDelay);
    if (refusing.contains(room.id)) {
      return ({'errcode': 'M_FORBIDDEN', 'error': 'no'}, 403);
    }
    if (failing[room.id] case final times? when times > 0) {
      failing[room.id] = times - 1;
      return ({'errcode': 'M_UNKNOWN', 'error': 'busy'}, 500);
    }
    final from = query['from'];
    final end = from == null
        ? room.timeline.length
        : int.parse(from.substring(1));
    final kept = min(room.forgotten, end);
    final start = max(kept, end - int.parse(query['limit'] ?? '10'));
    historySent[room.id] = (historySent[room.id] ?? 0) + end - start;
    return (
      {
        'start': 't$end',
        'chunk': room.timeline.sublist(start, end).reversed.toList(),
        if (start < end && !(start == kept && endsWithoutToken))
          'end': 't$start',
      },
      200,
    );
  }

  /// The account leaves the room, as when a bridge moves the chat to another.
  void leave(String roomId) {
    rooms.remove(roomId);
    _changed(_Change(room: roomId, left: true));
  }

  Map<String, Object?> _joined(
    FakeRoom room, {
    bool limited = false,
    bool gap = false,
    int? from,
  }) => {
    'summary': {
      'm.heroes': [room.peer],
      'm.joined_member_count': 2,
      'm.invited_member_count': 0,
    },
    'state': {'events': room.state},
    'timeline': room.window != null
        ? room.latest(from: gap ? null : from, few: gap ? room.gapWindow : null)
        : {
            // What a server sends for a gap: the newest few, not what came between.
            'events': gap && room.timeline.length > 2
                ? room.timeline.sublist(room.timeline.length - 2)
                : room.timeline,
            'limited': limited || gap,
            'prev_batch': 'before',
          },
  };

  Future<Map<String, Object?>> _sync(http.Request request) async {
    final since = request.url.queryParameters['since'];
    if (since == null) {
      await firstSync?.future;
      return {
        'next_batch': 's${_log.length}',
        'account_data': {
          'events': [
            for (final e in accountData.entries)
              {'type': e.key, 'content': e.value},
          ],
        },
        'rooms': {
          'join': {
            for (final room in rooms.values)
              if (!heldBack.contains(room.id))
                room.id: _joined(room, limited: true),
          },
        },
      };
    }
    final from = int.parse(since.substring(1));
    if (from >= _log.length) {
      final wait = Duration(
        milliseconds: int.parse(request.url.queryParameters['timeout'] ?? '0'),
      );
      await _news.future.timeout(wait, onTimeout: () {});
    }
    final changes = _log.sublist(from);
    final to = _log.length;
    final join = <String, Object?>{};
    final leave = <String, Object?>{};
    for (final change in changes) {
      final id = change.room;
      if (id == null || heldBack.contains(id)) continue;
      if (change.left) {
        leave[id] = {
          'timeline': {'events': <Object?>[]},
        };
      } else if (rooms[id] case final room?) {
        // The first of several is where the news starts.
        final earlier = join.containsKey(id);
        if (earlier && room.window != null && !change.limited) continue;
        join[id] = _joined(
          room,
          limited: change.whole,
          gap: change.limited,
          from: change.from,
        );
      }
    }
    return {
      'next_batch': 's$to',
      'account_data': {
        'events': [
          for (final type in {for (final c in changes) ?c.accountData})
            {'type': type, 'content': accountData[type]},
        ],
      },
      'rooms': {'join': join, 'leave': leave},
    };
  }

  Future<http.Response> answer(http.Request request) async {
    if (offline) throw const SocketException('offline');
    final response = await _answer(request);
    if (offline) throw const SocketException('offline');
    return response;
  }

  Future<http.Response> _answer(http.Request request) async {
    http.Response ok(Object body, [int status = 200]) => http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );
    final path = [
      for (final s in request.url.pathSegments) Uri.decodeComponent(s),
    ];
    if (path.last == 'sync') return ok(await _sync(request));
    if (path.last == 'versions') {
      return ok({
        'versions': ['v1.11'],
      });
    }
    if (path.last == 'filter') return ok({'filter_id': 'f'});
    if (path.contains('account_data') && !path.contains('rooms')) {
      final type = path.last;
      if (request.method == 'PUT') {
        accountData[type] = (jsonDecode(request.body) as Map).cast();
        _changed(_Change(accountData: type));
        return ok({});
      }
      final held = accountData[type];
      return held == null
          ? ok({'errcode': 'M_NOT_FOUND', 'error': 'none'}, 404)
          : ok(held);
    }
    if (path.last == 'messages') {
      historyAsked++;
      if (rooms[path[path.length - 2]] case final room?
          when room.window != null) {
        final (body, status) = await _messages(
          room,
          request.url.queryParameters,
        );
        return ok(body, status);
      }
      return ok({'start': 'before', 'chunk': <Object?>[]});
    }
    if (path.contains('context')) {
      final room = rooms[path[path.length - 3]]!;
      contextAsked++;
      if (contextTrouble) return http.Response('<html>', 502);
      final at = room.timeline.indexWhere((e) => e['event_id'] == path.last);
      if (at < room.forgotten || forgetsPlaces) {
        return ok({'errcode': 'M_NOT_FOUND', 'error': 'none'}, 404);
      }
      return ok({
        'start': 't$at',
        'end': 't${at + 1}',
        'event': room.timeline[at],
        'events_before': <Object?>[],
        'events_after': <Object?>[],
        'state': <Object?>[],
      });
    }
    if (path.last == 'upload' && path.contains('keys')) {
      final keys = (jsonDecode(request.body) as Map)['one_time_keys'];
      return ok({
        'one_time_key_counts': {
          'signed_curve25519': keys is Map ? keys.length : 0,
        },
      });
    }
    if (path.last == 'query' && path.contains('keys')) {
      return ok({'device_keys': <String, Object?>{}});
    }
    if (path.contains('profile')) {
      final room = rooms.values.where((r) => path.contains(r.peer)).firstOrNull;
      return ok({'displayname': room?.name ?? 'Robin'});
    }
    if (path.contains('room_keys')) {
      return ok({'errcode': 'M_NOT_FOUND', 'error': 'none'}, 404);
    }
    return ok({});
  }
}

class _Change {
  _Change({
    this.room,
    this.accountData,
    this.whole = false,
    this.limited = false,
    this.left = false,
    this.from,
  });

  /// How many events the room had before.
  final int? from;

  final String? room;
  final String? accountData;
  final bool whole;
  final bool limited;
  final bool left;
}

/// A bridged chat with one person: the account, and [peer] as the bridge
/// names them.
class FakeRoom {
  FakeRoom(
    this.id, {
    required this.peer,
    required this.name,
    this.encrypted = true,
    this.window,
    this.gapWindow = 2,
    this.network,
    int messages = 3,
  }) {
    for (var i = 0; i < messages; i++) {
      write('\$${id.hashCode}_$i');
    }
  }

  final String id;
  final String peer;
  final String name;
  final bool encrypted;
  final List<Map<String, Object?>> timeline = [];

  /// How many of its newest events the first sync brings; the rest is history
  /// to be asked for. Null for a room without any.
  final int? window;

  /// How many of its newest events come with a gap.
  final int gapWindow;

  /// How many of its oldest events the server has thrown away.
  int forgotten = 0;

  /// The network the bridge stamps on the room; null for a native one.
  final String? network;

  /// The newest events with the token of where they start: those since [from],
  /// or as many as fit. Any answer has the token, limited or not.
  Map<String, Object?> latest({int? from, int? few}) {
    final start = from ?? max(0, timeline.length - (few ?? window!));
    return {
      'events': timeline.sublist(start),
      'limited': from == null && start > 0,
      'prev_batch': 't$start',
    };
  }

  List<Map<String, Object?>> get state => [
    for (final (user, called) in [(accountUser, 'Robin'), (peer, name)])
      {
        'type': 'm.room.member',
        'state_key': user,
        'sender': user,
        'event_id': '\$member_${user.hashCode}_${id.hashCode}',
        'origin_server_ts': DateTime(2026, 12).millisecondsSinceEpoch,
        'content': {'membership': 'join', 'displayname': called},
      },
    if (encrypted)
      {
        'type': 'm.room.encryption',
        'state_key': '',
        'sender': peer,
        'event_id': '\$encryption_${id.hashCode}',
        'origin_server_ts': DateTime(2026, 12).millisecondsSinceEpoch,
        'content': {'algorithm': 'm.megolm.v1.aes-sha2'},
      },
    if (network != null)
      {
        'type': 'm.bridge',
        'state_key': 'org.example.$network',
        'sender': peer,
        'event_id': '\$bridge_${id.hashCode}',
        'origin_server_ts': DateTime(2026, 12).millisecondsSinceEpoch,
        'content': {
          'protocol': {'id': network},
        },
      },
  ];

  /// A message, by either side in turn. In an encrypted room no device here
  /// holds the key for it — how a fresh sign-in sees everything older.
  void write(String eventId) => timeline.add({
    'type': encrypted ? 'm.room.encrypted' : 'm.room.message',
    'sender': timeline.length.isEven ? peer : accountUser,
    'event_id': eventId,
    'origin_server_ts': DateTime(
      2026,
      12,
      1,
      12,
      timeline.length,
    ).millisecondsSinceEpoch,
    'content': encrypted
        ? {
            'algorithm': 'm.megolm.v1.aes-sha2',
            'sender_key': 'c2VuZGVy',
            'device_id': 'BRIDGE',
            'session_id': 'session_${id.hashCode}_${timeline.length}',
            'ciphertext': 'AwgAEpAB',
          }
        : {'msgtype': 'm.text', 'body': eventId},
  });
}

/// One signed-in device of the account, with its own database and settings.
class FakeDevice {
  FakeDevice._(this._server, this.name, this.client, this.stores, this._path);

  /// Where its Matrix database is, for [restart].
  final String _path;

  final AccountServer _server;

  final String name;
  final sdk.Client client;
  final WeftStores stores;
  late final MatrixChatRepository repository = MatrixChatRepository(
    _Session(client),
    store: stores.identity,
    settings: stores.settings,
  );

  /// Device sync, reading the shared document like the app does. The key it
  /// is sealed with comes from the key backup, which a device only gets once
  /// it is verified; [verified] stands for that.
  late final DeviceSync deviceSync = DeviceSync(
    channel: _Channel(this),
    local: StoreSyncLocal(
      stores,
      onSettingsChanged: () {},
      onMergesChanged: repository.reloadSyncedPreferences,
    ),
    deviceId: name,
  );
  bool verified = false;

  static var _count = 0;

  static Future<FakeDevice> signIn(
    AccountServer server,
    String name, {
    bool verified = false,
    bool oldStore = false,
  }) async {
    final path =
        '${Directory.systemTemp.createTempSync('account').path}/sdk.sqlite';
    final client = await _client(
      server,
      '$name-${_count++}',
      path,
      oldStore: oldStore,
    );
    final device = FakeDevice._(
      server,
      name,
      client,
      WeftStores.inMemory(),
      path,
    )..verified = verified;
    await client.init(
      newToken: 'token',
      newHomeserver: Uri.parse('https://example.org'),
      newUserID: accountUser,
      newDeviceName: name,
      newDeviceID: name.toUpperCase(),
      waitForFirstSync: false,
    );
    device.repository;
    return device;
  }

  /// The client as the app has it. With [oldStore] it keeps its data the way
  /// Sennit did up to 1.0.51.
  static Future<sdk.Client> _client(
    AccountServer server,
    String name,
    String path, {
    bool oldStore = false,
  }) async {
    final database = await openWeftSqfliteDatabase(path);
    return _Client(
      name,
      database: oldStore
          ? await sdk.MatrixSdkDatabase.init(name, database: database)
          : await WeftMatrixStore.create(name, database: database),
      httpClient: MockClient(server.answer),
    );
  }

  /// Ends the app and starts it again on what it had stored.
  Future<FakeDevice> restart() async {
    await repository.dispose();
    await client.dispose();
    final next = await _client(_server, client.clientName, _path);
    final device = FakeDevice._(_server, name, next, stores, _path)
      ..verified = verified;
    await next.init(waitForFirstSync: false);
    device.repository;
    return device;
  }

  /// Waits until this device has everything the server has now, and redraws
  /// its inbox.
  Future<void> catchUp() async {
    await client.firstSyncReceived;
    final target = _server._log.length;
    while (int.parse(client.prevBatch!.substring(1)) < target) {
      await client.onSyncStatus.stream
          .firstWhere((s) => s.status == sdk.SyncStatus.finished)
          // Only for one that hangs: a busy machine may need several seconds.
          .timeout(const Duration(seconds: 20));
    }
    repository.debugRebuild();
  }

  Future<List<Chat>> get chats => repository.watchChats().first;

  Future<void> close() async {
    await repository.dispose();
    await client.dispose();
    stores.dispose();
  }
}

class _Client extends sdk.Client with HistoryPaging {
  // The room's network has to survive a restart, as it does in the app.
  _Client(super.clientName, {required super.database, super.httpClient})
    : super(importantStateEvents: {'m.bridge'});
}

class _Channel extends MatrixSyncChannel {
  _Channel(this._device) : super(_device.client);
  final FakeDevice _device;

  @override
  Future<String?> backupSecret() async =>
      _device.verified ? base64.encode(List<int>.generate(32, (i) => i)) : null;
}

class _Session extends WeftMatrixSession {
  _Session(this._client);

  final sdk.Client _client;

  @override
  sdk.Client get client => _client;

  @override
  bool get isInitialized => true;
}
