import 'dart:async';

import 'package:matrix/matrix.dart' as sdk;

import 'database_native.dart' if (dart.library.js_interop) 'database_web.dart';

/// One page of older messages on its way, from the question to the store.
///
/// The SDK checks nothing between the two, and its calls have no place to
/// carry this along, so it travels in the zone.
class HistoryPage {
  /// Where the page begins, once a server was asked for it.
  String? from;

  /// How many events it brought, new or not.
  int received = 0;

  /// Whether it was thrown away: the place it begins at was no longer the
  /// oldest when its turn came.
  bool moved = false;

  static HistoryPage? get current => Zone.current[HistoryPage] as HistoryPage?;

  Future<void> run(Future<void> Function() load) =>
      runZoned(load, zoneValues: {HistoryPage: this});
}

/// The SDK's database, keeping the place each room's history was read back to.
///
/// Two things in the SDK's own lose it:
///
/// * Every sync carries a `prev_batch`, limited or not, and the SDK stores
///   each one over the token history is read back from. In memory it does not,
///   so this shows only after a restart: the next page of older messages then
///   starts at the last few syncs, and the server hands out what the device
///   has long had, page after page, before anything new.
/// * A timeline asks for its next stored page by how many events it holds.
///   Messages still waiting to be sent count, but are stored apart, so for
///   each of them one stored message was skipped and never shown.
///
/// It also keeps a page of older messages from being stored behind a gap it
/// knows nothing of, see [setRoomPrevBatch].
class WeftMatrixStore extends sdk.MatrixSdkDatabase {
  WeftMatrixStore._(
    super.name, {
    super.database,
    super.maxFileSize,
    super.fileStorageLocation,
    super.deleteFilesAfterDuration,
  }) : super.buildWithoutOpen();

  static Future<WeftMatrixStore> create(
    String name, {
    required dynamic database,
    int maxFileSize = 0,
    Uri? fileStorageLocation,
    Duration? deleteFilesAfterDuration,
  }) async {
    final store = WeftMatrixStore._(
      name,
      database: database,
      maxFileSize: maxFileSize,
      fileStorageLocation: fileStorageLocation,
      deleteFilesAfterDuration: deleteFilesAfterDuration,
    );
    await store.open();
    return store;
  }

  /// The SDK does this when the store cannot be emptied, on a full disk for
  /// one. Its own way asks for a database factory the app does not set up, and
  /// the factory's takes a file that stays for deleted.
  @override
  Future<void> delete() async {
    final path = database?.path;
    await close();
    if (path != null) await deleteMatrixDatabaseFiles(path);
  }

  /// Tells of each gap at the moment the store has it. An open timeline hears
  /// of it from the SDK only when the whole sync is stored, and until then
  /// shows the new messages right on top of the old.
  ///
  /// Carries the room's id. The SDK takes the room's messages out of reach
  /// itself, here as without this class: they load again behind the gap.
  Stream<String> get gaps => _gapped.stream;
  final _gapped = StreamController<String>.broadcast(sync: true);
  final Map<String, int> _gaps = {};

  /// How many gaps a room had since the start.
  int gapsOf(String roomId) => _gaps[roomId] ?? 0;

  @override
  Future<void> deleteTimelineForRoom(String roomId) async {
    _gaps[roomId] = gapsOf(roomId) + 1;
    _gapped.add(roomId);
    await super.deleteTimelineForRoom(roomId);
  }

  /// Called with a page's end inside the transaction that stores the page.
  ///
  /// The page may have waited there for a sync that brought a gap. It belongs
  /// behind the gap then: stored now, it would stand right under the newest
  /// messages with its own end as the place to go on from, and what lies
  /// between would never be asked for.
  @override
  Future<void> setRoomPrevBatch(
    String? prevBatch,
    String roomId,
    sdk.Client client,
  ) async {
    final page = HistoryPage.current;
    if (page?.from case final from?) {
      final stored = await getSingleRoom(
        client,
        roomId,
        loadImportantStates: false,
      );
      if (stored != null && stored.prev_batch != from) {
        page!.moved = true;
        // The SDK has put the page's end there already.
        client.getRoomById(roomId)?.prev_batch = stored.prev_batch;
        return;
      }
    }
    return super.setRoomPrevBatch(prevBatch, roomId, client);
  }

  @override
  Future<void> storeRoomUpdate(
    String roomId,
    sdk.SyncRoomUpdate roomUpdate,
    sdk.Event? lastEvent,
    sdk.Client client,
  ) {
    final timeline = roomUpdate is sdk.JoinedRoomUpdate
        ? roomUpdate.timeline
        : null;
    // The room in memory has taken the update by now, and its token is right.
    final room = client.getRoomById(roomId);
    if (roomUpdate is sdk.JoinedRoomUpdate &&
        timeline != null &&
        room != null) {
      roomUpdate = sdk.JoinedRoomUpdate(
        summary: roomUpdate.summary,
        state: roomUpdate.state,
        timeline: sdk.TimelineUpdate(
          events: timeline.events,
          limited: timeline.limited,
          prevBatch: room.prev_batch,
        ),
        ephemeral: roomUpdate.ephemeral,
        accountData: roomUpdate.accountData,
        unreadNotifications: roomUpdate.unreadNotifications,
      );
    }
    return super.storeRoomUpdate(roomId, roomUpdate, lastEvent, client);
  }

  @override
  Future<List<sdk.Event>> getEventList(
    sdk.Room room, {
    int start = 0,
    bool onlySending = false,
    int? limit,
  }) async {
    if (start <= 0) {
      return super.getEventList(room, onlySending: onlySending, limit: limit);
    }
    final gaps = gapsOf(room.id);
    final waiting = await super.getEventList(room, onlySending: true);
    final events = await super.getEventList(
      room,
      // An overlap is harmless, a gap is not: see [MatrixTimelineSource].
      start: (start - waiting.length).clamp(0, start),
      onlySending: onlySending,
      limit: limit,
    );
    // Read before a gap and handed out after it, they would close it for the
    // eye. Without any, the timeline asks the server from the new place.
    return gapsOf(room.id) == gaps ? events : [];
  }
}

/// Older messages were asked for from a place that is not the oldest any more:
/// a gap in the sync moved it while the answer was on its way.
class HistoryMoved implements Exception {
  const HistoryMoved();

  @override
  String toString() => 'HistoryMoved';
}

/// Reading a room back without losing a page.
mixin HistoryPaging on sdk.Client {
  /// Stands for the beginning of a room whose server said so along with its
  /// last messages.
  static const String _beginning = 'weft.beginning';

  @override
  Future<sdk.GetRoomEventsResponse> getRoomEvents(
    String roomId,
    sdk.Direction dir, {
    String? from,
    String? to,
    int? limit,
    String? filter,
  }) async {
    if (from == _beginning) {
      return sdk.GetRoomEventsResponse(chunk: [], start: _beginning);
    }
    final room = getRoomById(roomId);
    final reading =
        dir == sdk.Direction.b && from != null && room?.prev_batch == from;
    final current = reading ? HistoryPage.current : null;
    current?.from = from;
    final page = await super.getRoomEvents(
      roomId,
      dir,
      from: from,
      to: to,
      limit: limit,
      filter: filter,
    );
    if (!reading) return page;
    current?.received = page.chunk.length;
    // The page belongs behind a gap by now. Kept, it would be taken for what
    // comes right after the newest messages, and the gap would stay for good.
    if (room!.prev_batch != from) throw const HistoryMoved();
    // The token may be missing on the last page already, and the SDK throws a
    // page without one away.
    if (page.end == null && page.chunk.isNotEmpty) page.end = _beginning;
    return page;
  }

  @override
  Future<void> handleSync(
    sdk.SyncUpdate sync, {
    sdk.Direction? direction,
  }) async {
    // A page that was not to be stored, see [WeftMatrixStore.setRoomPrevBatch].
    if (direction == sdk.Direction.b && (HistoryPage.current?.moved ?? false)) {
      return;
    }
    return super.handleSync(sync, direction: direction);
  }
}
