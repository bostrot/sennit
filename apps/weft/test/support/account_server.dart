import 'dart:async';
import 'dart:convert';
import 'dart:io';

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
    rooms[roomId]!.write(eventId);
    _changed(_Change(room: roomId, limited: limited));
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
  }) => {
    'summary': {
      'm.heroes': [room.peer],
      'm.joined_member_count': 2,
      'm.invited_member_count': 0,
    },
    'state': {'events': room.state},
    'timeline': {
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
        join[id] = _joined(room, limited: change.whole, gap: change.limited);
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
      return ok({'start': 'before', 'chunk': <Object?>[]});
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
  });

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
  FakeDevice._(this._server, this.name, this.client, this.stores);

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
  }) async {
    final db = '$name-${_count++}';
    final client = sdk.Client(
      db,
      database: await sdk.MatrixSdkDatabase.init(
        db,
        database: await openWeftSqfliteDatabase(
          '${Directory.systemTemp.createTempSync('account').path}/sdk.sqlite',
        ),
      ),
      httpClient: MockClient(server.answer),
    );
    final device = FakeDevice._(server, name, client, WeftStores.inMemory())
      ..verified = verified;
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

  /// Waits until this device has everything the server has now, and redraws
  /// its inbox.
  Future<void> catchUp() async {
    await client.firstSyncReceived;
    final target = _server._log.length;
    while (int.parse(client.prevBatch!.substring(1)) < target) {
      await client.onSyncStatus.stream
          .firstWhere((s) => s.status == sdk.SyncStatus.finished)
          .timeout(const Duration(seconds: 5));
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
