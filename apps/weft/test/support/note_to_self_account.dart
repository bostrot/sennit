import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/data/matrix_chat_repository.dart';
import 'package:weft/data/note_to_self.dart';
import 'package:weft_matrix/weft_matrix.dart';

const me = '@robin:example.org';

/// A homeserver with one account, holding what a note to self needs: account
/// data, rooms and what is in them. All invented, all offline.
class NoteServer {
  Map<String, Object?>? note;
  final Map<String, ServerRoom> rooms = {};
  final List<NoteDevice> devices = [];

  /// Bodies of the requests that made a room.
  final List<Map<String, Object?>> created = [];

  /// While set, every request fails as it does without a connection.
  bool offline = false;

  /// Runs before a write of the account data lands.
  Future<void> Function()? beforeNoteWrite;

  Iterable<String> get joined =>
      rooms.values.where((r) => r.joined).map((r) => r.id);

  ServerRoom addRoom(
    String id, {
    bool asNote = true,
    Duration age = const Duration(hours: 1),
  }) => rooms[id] = ServerRoom(
    id,
    asNote: asNote,
    at: DateTime.now().subtract(age),
  );

  Future<http.Response> _answer(http.Request request) async {
    if (offline) throw const SocketException('offline');
    final path = [
      for (final s in request.url.pathSegments) Uri.decodeComponent(s),
    ];
    http.Response ok(Object body) => http.Response(
      jsonEncode(body),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );
    if (path.contains('account_data') && path.last == kNoteToSelfType) {
      if (request.method == 'PUT') {
        await beforeNoteWrite?.call();
        note = (jsonDecode(request.body) as Map).cast();
        return ok({});
      }
      return note == null
          ? http.Response(
              jsonEncode({'errcode': 'M_NOT_FOUND', 'error': 'none'}),
              404,
            )
          : ok(note!);
    }
    if (path.last == 'joined_rooms') {
      return ok({
        'joined_rooms': [...joined],
      });
    }
    if (path.last == 'createRoom') {
      created.add((jsonDecode(request.body) as Map).cast());
      final room = addRoom(
        '!made${created.length}:example.org',
        age: Duration.zero,
      );
      Timer(const Duration(milliseconds: 5), () {
        for (final device in devices) {
          unawaited(device.sync());
        }
      });
      return ok({'room_id': room.id});
    }
    if (path.last == 'leave') {
      rooms[path[path.length - 2]]!.joined = false;
      return ok({});
    }
    if (path.last == 'messages') {
      return ok({'start': 's', 'chunk': rooms[path[path.length - 2]]!.events});
    }
    if (path.last == 'versions') {
      return ok({
        'versions': ['v1.11'],
      });
    }
    if (path.contains('profile')) {
      return ok({'displayname': 'Robin Sample'});
    }
    return ok({});
  }
}

class ServerRoom {
  ServerRoom(this.id, {required bool asNote, required DateTime at})
    : events = [
        {
          'type': 'm.room.create',
          'state_key': '',
          'sender': me,
          'event_id': '\$create$id',
          'origin_server_ts': at.millisecondsSinceEpoch,
          'content': {
            'room_version': '11',
            if (asNote) kNoteToSelfCreateKey: true,
          },
        },
      ];

  final String id;
  final List<Map<String, Object?>> events;
  bool joined = true;
  int members = 1;

  void write(String eventId) => events.add({
    'type': 'm.room.encrypted',
    'sender': me,
    'event_id': eventId,
    'origin_server_ts': DateTime(2026, 12, 1).millisecondsSinceEpoch,
    'content': <String, Object?>{},
  });
}

/// One signed-in device of the account.
class NoteDevice {
  NoteDevice._(this.server, this.client, this.repository);

  final NoteServer server;
  final sdk.Client client;
  final MatrixChatRepository repository;

  static var _count = 0;

  static Future<NoteDevice> open(NoteServer server) async {
    final name = 'note-${_count++}-${DateTime.now().microsecondsSinceEpoch}';
    final client =
        _SignedInClient(
            name,
            database: await sdk.MatrixSdkDatabase.init(
              name,
              database: await openWeftSqfliteDatabase(
                '${Directory.systemTemp.createTempSync('note').path}/sdk.sqlite',
              ),
            ),
            httpClient: MockClient(server._answer),
          )
          ..homeserver = Uri.parse('https://example.org')
          ..accessToken = 'token';
    final device = NoteDevice._(
      server,
      client,
      MatrixChatRepository(
        _OfflineSession(client),
        notesToSelf: NoteToSelfRooms(
          client,
          settle: const Duration(milliseconds: 60),
          syncWait: const Duration(milliseconds: 300),
        ),
      ),
    );
    server.devices.add(device);
    return device;
  }

  /// Everything the server has, as a sync brings it.
  Future<void> sync({bool accountData = true}) async {
    if (accountData && server.note != null) {
      client.accountData[kNoteToSelfType] = sdk.BasicEvent(
        type: kNoteToSelfType,
        content: server.note!,
      );
    }
    for (final room in server.rooms.values) {
      final here = client.getRoomById(room.id);
      if (!room.joined) {
        if (here != null) client.rooms.remove(here);
        continue;
      }
      final synced = here ?? sdk.Room(id: room.id, client: client);
      synced.summary = sdk.RoomSummary.fromJson({
        'm.joined_member_count': room.members,
        'm.invited_member_count': 0,
        'm.heroes': <String>[if (room.members > 1) '@guest:example.org'],
      });
      if (here == null) {
        for (final event in room.events.where(
          (e) => e.containsKey('state_key'),
        )) {
          synced.setState(sdk.Event.fromJson(event, synced));
        }
        client.rooms.add(synced);
      }
      client.onSync.add(
        sdk.SyncUpdate(
          nextBatch: 'n',
          rooms: sdk.RoomsUpdate(join: {room.id: sdk.JoinedRoomUpdate()}),
        ),
      );
    }
    await Future<void>.delayed(Duration.zero);
    client.onSyncStatus.add(
      const sdk.SyncStatusUpdate(sdk.SyncStatus.finished),
    );
    await Future<void>.delayed(const Duration(milliseconds: 5));
    repository.debugRebuild();
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }

  Future<String> openNote() => repository.openNoteToSelf(name: 'Note to self');
}

class _OfflineSession extends WeftMatrixSession {
  _OfflineSession(this._client);

  final sdk.Client _client;

  @override
  sdk.Client get client => _client;

  @override
  bool get isInitialized => true;
}

class _SignedInClient extends sdk.Client {
  _SignedInClient(
    super.clientName, {
    required super.database,
    super.httpClient,
  });

  @override
  String? get userID => me;
}
