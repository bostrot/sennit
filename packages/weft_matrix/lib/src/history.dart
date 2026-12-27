import 'dart:async';
import 'dart:convert';

import 'package:matrix/matrix.dart' as sdk;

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

/// A room's stored messages ended at a gap: all but [keep] are out of reach
/// until the ones between have been loaded.
typedef HistoryCut = ({String roomId, Set<String> keep});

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
    final dynamic db = database;
    await db.execute(
      'CREATE TABLE IF NOT EXISTS $_wholeTable (room TEXT PRIMARY KEY)',
    );
    final rows = await db.query(_wholeTable) as List;
    store
      .._db = db
      .._whole.addAll([for (final row in rows) (row as Map)['room'] as String]);
    return store;
  }

  dynamic _db;

  /// The rooms whose stored messages are known to be without a hole: up to
  /// 1.0.51 a page could be stored on the wrong side of a gap. See
  /// [HistoryPaging.checkStored].
  static const String _wholeTable = 'weft_history_whole';
  final Set<String> _whole = {};

  bool isWhole(String roomId) => _whole.contains(roomId);

  Future<void> markWhole(String roomId) async {
    if (!_whole.add(roomId)) return;
    await _db.execute('INSERT OR IGNORE INTO $_wholeTable VALUES (?)', [
      roomId,
    ]);
  }

  @override
  Future<void> clear() async {
    _whole.clear();
    await _db.execute('DELETE FROM $_wholeTable');
    return super.clear();
  }

  /// Tells of each gap at the moment the store has it. An open timeline hears
  /// of it from the SDK only when the whole sync is stored, and until then
  /// shows the new messages right on top of the old.
  Stream<HistoryCut> get cuts => _cuts.stream;
  final _cuts = StreamController<HistoryCut>.broadcast(sync: true);
  final Map<String, int> _gaps = {};

  /// How many gaps a room had since the start.
  int gapsOf(String roomId) => _gaps[roomId] ?? 0;

  @override
  Future<void> deleteTimelineForRoom(String roomId) async {
    _gaps[roomId] = gapsOf(roomId) + 1;
    _cuts.add((roomId: roomId, keep: const {}));
    // What is stored from here on is stored right.
    unawaited(markWhole(roomId));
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

  /// Leaves of a room's stored messages those down to [eventId], and [token]
  /// as the place to go on from. False when the room has changed too much.
  Future<bool> cutBelow(
    sdk.Room room,
    String eventId, {
    required String token,
    required int gaps,
  }) async {
    var done = false;
    await transaction(() async {
      if (gapsOf(room.id) != gaps) return;
      final ids = await getEventIdList(room);
      final last = ids.indexOf(eventId);
      if (last < 0) return;
      final keep = ids.sublist(0, last + 1).toSet();
      // Those waiting to be sent come first and count.
      final waiting = await super.getEventList(room, onlySending: true);
      final events = await super.getEventList(
        room,
        limit: keep.length + waiting.length,
      );
      _gaps[room.id] = gaps + 1;
      await super.deleteTimelineForRoom(room.id);
      for (final event in events) {
        if (!event.status.isSynced || !keep.contains(event.eventId)) continue;
        await storeEventUpdate(
          room.id,
          event,
          sdk.EventUpdateType.history,
          room.client,
        );
      }
      room.prev_batch = token;
      await super.setRoomPrevBatch(token, room.id, room.client);
      _cuts.add((roomId: room.id, keep: keep));
      done = true;
    });
    return done;
  }

  @override
  Future<void> storeRoomUpdate(
    String roomId,
    sdk.SyncRoomUpdate roomUpdate,
    sdk.Event? lastEvent,
    sdk.Client client,
  ) async {
    if (!isWhole(roomId) &&
        await getSingleRoom(client, roomId, loadImportantStates: false) ==
            null) {
      unawaited(markWhole(roomId));
    }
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
    if (current != null) {
      // It may find that there is something to load before this.
      await _checks[roomId];
      if (room!.prev_batch != from) throw const HistoryMoved();
      current.from = from;
    }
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

  final Map<String, Future<void>> _checks = {};

  /// How many pages of [_checkPage] a check compares. A hole is where the
  /// device last came back from being offline for long, so it is near the top.
  static const int _checkPages = 10;
  static const int _checkPage = 100;

  /// Looks once per room whether messages are missing in the middle of what
  /// an earlier version stored, by comparing it with what the server has.
  ///
  /// Where it finds a hole, everything below it is taken out of the room's
  /// timeline, and reading back goes on from there. [gone] are messages this
  /// device deleted on purpose.
  Future<void> checkStored(sdk.Room room, {Set<String> gone = const {}}) {
    final store = database;
    if (store is! WeftMatrixStore ||
        store.isWhole(room.id) ||
        room.membership != sdk.Membership.join) {
      return Future.value();
    }
    return _checks[room.id] ??=
        () async {
          try {
            await _compare(store, room, gone);
          } on Object catch (error) {
            // Another time: nothing here is worse than before.
            sdk.Logs().w('Stored messages not checked: ${error.runtimeType}');
          }
        }().whenComplete(() {
          // Not an arrow: it would hand back the future being completed, which
          // then waits for itself.
          _checks.remove(room.id);
        });
  }

  Future<void> _compare(
    WeftMatrixStore store,
    sdk.Room room,
    Set<String> gone,
  ) async {
    final gaps = store.gapsOf(room.id);
    final stored = await store.getEventIdList(room);
    final at = {for (final (i, id) in stored.indexed) id: i};

    /// The last one down to which both agree, and where the server goes on.
    var last = -1;
    ({int last, String token})? jump;
    String? from;
    for (var page = 0; page < _checkPages && stored.length > 1; page++) {
      final answer = await super.getRoomEvents(
        room.id,
        sdk.Direction.b,
        from: from,
        limit: _checkPage,
        filter: jsonEncode(sdk.StateFilter(lazyLoadMembers: true).toJson()),
      );
      for (final event in answer.chunk) {
        final here = at[event.eventId];
        // Newer than the store, deleted here, or never stored by the SDK.
        if (here == null &&
            (last < 0 ||
                gone.contains(event.eventId) ||
                event.type == sdk.EventTypes.Encryption)) {
          continue;
        }
        if (here == null && last == stored.length - 1) break;
        if (here == null || here < last) {
          // Missing; or further down than it belongs, which is where 1.0.51
          // put what it had missed.
          final hole = here == null ? null : jump;
          await store.cutBelow(
            room,
            stored[hole?.last ?? last],
            token: hole?.token ?? answer.start,
            gaps: gaps,
          );
          await store.markWhole(room.id);
          return;
        }
        // Left out by the server, so far.
        if (last >= 0 && here > last + 1) {
          jump ??= (last: last, token: answer.start);
        }
        last = here;
      }
      // Nothing in common: a sync will bring a gap first.
      if (last < 0) return;
      from = answer.end;
      if (from == null || last == stored.length - 1) break;
    }
    if (store.gapsOf(room.id) == gaps) await store.markWhole(room.id);
  }
}
