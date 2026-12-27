import 'package:matrix/matrix.dart' as sdk;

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
    if (start > 0) {
      final waiting = await super.getEventList(room, onlySending: true);
      // An overlap is harmless, a gap is not: see [MatrixTimelineSource].
      start = (start - waiting.length).clamp(0, start);
    }
    return super.getEventList(
      room,
      start: start,
      onlySending: onlySending,
      limit: limit,
    );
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
    final page = await super.getRoomEvents(
      roomId,
      dir,
      from: from,
      to: to,
      limit: limit,
      filter: filter,
    );
    if (!reading) return page;
    // The page belongs behind a gap by now. Kept, it would be taken for what
    // comes right after the newest messages, and the gap would stay for good.
    if (room!.prev_batch != from) throw const HistoryMoved();
    // The token may be missing on the last page already, and the SDK throws a
    // page without one away.
    if (page.end == null && page.chunk.isNotEmpty) page.end = _beginning;
    return page;
  }
}
