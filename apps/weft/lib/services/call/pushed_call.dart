import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft_matrix/weft_matrix.dart' show MatrixPushPayload;

/// Reads one event out of a room: the local store first, the homeserver
/// after. Null when it cannot be found.
typedef LoadPushedEvent =
    Future<sdk.BasicEventWithSender?> Function(String roomId, String eventId);

/// Handles a push, then rings for the call it names.
///
/// Every engine that takes a push on Android goes through this: the app's
/// own while it sits in the background, and the headless one a push boots
/// with Sennit closed. Neither can count on its sync loop alone to deliver the
/// invite. In the background the loop is paused and the catch-up sync that
/// [handle] runs can time out with the network cut for a cached app; a fresh
/// boot's first sync can land before the ringer listens. The push names the
/// event either way, so the event is read by its id and handed to [ring].
///
/// [handle] runs first because its catch-up sync is what brings the room key
/// an encrypted invite needs. A [handle] that fails still rings: a missing
/// notification is no reason to miss the call. Ringing twice for one call —
/// once from here and once from the sync — is one ring; the call layer drops
/// an invite it already holds.
Future<void> handlePushAndRing(
  Map<String, Object?> data, {
  required Future<void> Function(Map<String, Object?> data) handle,
  required LoadPushedEvent? load,
  required FutureOr<void> Function(List<sdk.BasicEventWithSender> events) ring,
}) async {
  try {
    await handle(data);
  } on Object catch (error) {
    // The error only: a push names rooms and events.
    debugPrint('weft: a push failed before ringing: ${error.runtimeType}');
  }
  if (load == null) return;
  final event = await pushedCallEvent(data, load: load);
  if (event == null) return;
  await ring([event]);
}

/// The call event a push names, or null when it names anything else.
///
/// Only `event_id_only` pushes for a room event qualify; a clearing push, or
/// one for a message, is not a call.
Future<sdk.BasicEventWithSender?> pushedCallEvent(
  Map<String, Object?> data, {
  required LoadPushedEvent load,
}) async {
  final payload = MatrixPushPayload.fromJson(data);
  if (payload == null || payload.isClearing) return null;
  final roomId = payload.roomId;
  final eventId = payload.eventId;
  if (roomId == null || eventId == null) return null;
  try {
    final event = await load(roomId, eventId);
    if (event == null || !event.type.startsWith('m.call.')) return null;
    return event;
  } on Object catch (error) {
    debugPrint(
      'weft: could not read a pushed call event: ${error.runtimeType}',
    );
    return null;
  }
}
