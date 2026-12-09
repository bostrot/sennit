import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft_call/weft_call.dart';
import 'package:weft_store/weft_store.dart';

/// A call that rang while no UI engine was alive to hold a `CallService`.
///
/// On Android, a push that arrives with Sennit swiped away — or the built-in
/// connection's daemon, which runs with no UI at all — boots the headless
/// stack in `background_push.dart`. That stack posts messages and nothing
/// else, and its sync moves the stored `since` token past the invite: the app
/// that opens a moment later resumes from there and never sees the call in
/// `onCallEvents`. So the headless stack rings itself ([HeadlessCallRinger])
/// and leaves this record behind, and the app's call service reads the invite
/// back out of the room when it starts ([pendingCallSignals]).
@immutable
class PendingCallInvite {
  const PendingCallInvite({
    required this.callId,
    required this.roomId,
    required this.callerId,
    required this.expiresAt,
    this.eventId,
    this.video = false,
  });

  final String callId;
  final String roomId;
  final String callerId;

  /// The invite's own event, when it arrived in a room timeline.
  final String? eventId;
  final bool video;

  /// When the caller stops waiting, on this device's clock: the invite's
  /// origin (from `unsigned.age`, so a phone whose clock is off still agrees)
  /// plus its `lifetime`.
  final DateTime expiresAt;

  bool isLiveAt(DateTime now) => now.isBefore(expiresAt);

  Map<String, Object?> toJson() => {
    'callId': callId,
    'roomId': roomId,
    'callerId': callerId,
    if (eventId != null) 'eventId': eventId,
    'video': video,
    'expiresAt': expiresAt.millisecondsSinceEpoch,
  };

  static PendingCallInvite? fromJson(Map<String, Object?>? json) {
    if (json == null) return null;
    final callId = json['callId'];
    final roomId = json['roomId'];
    final callerId = json['callerId'];
    final expiresAt = json['expiresAt'];
    if (callId is! String || roomId is! String || callerId is! String) {
      return null;
    }
    if (expiresAt is! int) return null;
    final eventId = json['eventId'];
    return PendingCallInvite(
      callId: callId,
      roomId: roomId,
      callerId: callerId,
      eventId: eventId is String ? eventId : null,
      video: json['video'] == true,
      expiresAt: DateTime.fromMillisecondsSinceEpoch(expiresAt),
    );
  }

  static PendingCallInvite? read(SettingsStore settings) =>
      fromJson(settings.getJson(WeftSettings.callPendingInvite));

  void write(SettingsStore settings) =>
      settings.setJson(WeftSettings.callPendingInvite, toJson());

  static void clear(SettingsStore settings) =>
      settings.remove(WeftSettings.callPendingInvite);
}

/// What the headless stack does about one call event.
sealed class HeadlessCallStep {
  const HeadlessCallStep();
}

/// A live invite for us: ring, and remember it for the app.
final class RingCall extends HeadlessCallStep {
  const RingCall(this.invite);

  final PendingCallInvite invite;
}

/// The call that is ringing is over, or was answered on another device.
final class StopRinging extends HeadlessCallStep {
  const StopRinging(this.callId);

  final String callId;
}

/// Decides [HeadlessCallStep] for [signal], or null when it changes nothing.
///
/// The same checks the state machine makes before it rings — not our own
/// invite, addressed to us or to nobody, a version it speaks, not expired —
/// because a ring the app then refuses to show is a phone that rings for
/// nothing.
HeadlessCallStep? headlessCallStep(
  CallSignal signal, {
  required String localUserId,
  required PendingCallInvite? ringing,
  required DateTime now,
  String? eventId,
  Set<String> supportedVersions = const {'0', '1'},
}) {
  if (signal is CallInviteSignal) {
    if (signal.senderId == localUserId) return null;
    final invitee = signal.invitee;
    if (invitee != null && invitee != localUserId) return null;
    if (!supportedVersions.contains(signal.version)) return null;
    if (ringing?.callId == signal.callId) return null;
    final expiresAt = signal.sentAt.add(signal.lifetime);
    if (!now.isBefore(expiresAt)) return null;
    return RingCall(
      PendingCallInvite(
        callId: signal.callId,
        roomId: signal.roomId,
        callerId: signal.senderId,
        eventId: eventId,
        video: signal.video,
        expiresAt: expiresAt,
      ),
    );
  }

  if (ringing == null || signal.callId != ringing.callId) return null;
  return switch (signal) {
    CallHangupSignal() || CallRejectSignal() => StopRinging(signal.callId),
    // Our own answer from another device: the call is taken.
    CallAnswerSignal() when signal.senderId == localUserId => StopRinging(
      signal.callId,
    ),
    // The caller picked whoever answered first, and it was not this phone.
    CallSelectAnswerSignal() => StopRinging(signal.callId),
    _ => null,
  };
}

/// Where a headless ring is shown: a full-screen call notification on Android.
abstract interface class CallRingSurface {
  Future<void> ring(PendingCallInvite invite);

  Future<void> stop();
}

/// Rings for call invites the headless stack receives, and stops again.
///
/// Fed with the booted client's `onCallEvents` (the daemon, and a push whose
/// boot sync carried the invite) and with the event a push names
/// ([onEvents] is idempotent per call, so both arriving is one ring).
class HeadlessCallRinger {
  HeadlessCallRinger({
    required CallSignal? Function(sdk.BasicEventWithSender event) read,
    required String localUserId,
    required SettingsStore settings,
    required CallRingSurface surface,
    DateTime Function()? clock,
  }) : _read = read,
       _localUserId = localUserId,
       _settings = settings,
       _surface = surface,
       _clock = clock ?? DateTime.now;

  final CallSignal? Function(sdk.BasicEventWithSender event) _read;
  final String _localUserId;
  final SettingsStore _settings;
  final CallRingSurface _surface;
  final DateTime Function() _clock;

  Future<void> _queue = Future<void>.value();

  /// Handles one batch, in order: an invite and its hangup in the same sync
  /// ring and stop, which leaves nothing ringing.
  Future<void> onEvents(List<sdk.BasicEventWithSender> events) =>
      _queue = _queue
          .then((_) async {
            for (final event in events) {
              final signal = _read(event);
              if (signal == null) continue;
              await _apply(
                signal,
                eventId: event is sdk.Event ? event.eventId : null,
              );
            }
          })
          .catchError((Object error) {
            debugPrint('weft: headless call ring failed: $error');
          });

  Future<void> _apply(CallSignal signal, {String? eventId}) async {
    final now = _clock();
    var ringing = PendingCallInvite.read(_settings);
    if (ringing != null && !ringing.isLiveAt(now)) {
      PendingCallInvite.clear(_settings);
      ringing = null;
    }
    final step = headlessCallStep(
      signal,
      localUserId: _localUserId,
      ringing: ringing,
      now: now,
      eventId: eventId,
    );
    switch (step) {
      case RingCall(:final invite):
        invite.write(_settings);
        await _surface.ring(invite);
      case StopRinging():
        PendingCallInvite.clear(_settings);
        await _surface.stop();
      case null:
        break;
    }
  }
}

/// The call events the app's call service missed, read back out of the room.
///
/// Consumes the record [HeadlessCallRinger] left. The events come from the
/// local database, where the headless client stored them as it synced: the
/// invite, and everything after it for the same call — the caller's ICE
/// candidates, which a call cannot connect through a relay without, and a
/// hangup if the caller gave up meanwhile, so a call that is already over
/// rings nowhere.
///
/// The invite's [CallInviteSignal.sentAt] is taken from the record rather
/// than from the stored event: its `unsigned.age` was measured when the
/// headless client synced, not now.
Future<List<CallSignal>> pendingCallSignals({
  required SettingsStore settings,
  required Future<List<sdk.BasicEventWithSender>> Function(
    PendingCallInvite invite,
  )
  loadEvents,
  required CallSignal? Function(sdk.BasicEventWithSender event) read,
  DateTime Function()? clock,
}) async {
  final invite = PendingCallInvite.read(settings);
  if (invite == null) return const [];
  PendingCallInvite.clear(settings);
  if (!invite.isLiveAt((clock ?? DateTime.now)())) return const [];

  final List<sdk.BasicEventWithSender> events;
  try {
    events = await loadEvents(invite);
  } on Object catch (error) {
    debugPrint('weft: could not read back a missed call: $error');
    return const [];
  }

  final signals = <CallSignal>[];
  for (final event in events) {
    final signal = read(event);
    if (signal == null || signal.callId != invite.callId) continue;
    if (signal is CallInviteSignal) {
      signals.add(
        CallInviteSignal(
          callId: signal.callId,
          partyId: signal.partyId,
          senderId: signal.senderId,
          roomId: signal.roomId,
          offer: signal.offer,
          sentAt: invite.expiresAt.subtract(signal.lifetime),
          lifetime: signal.lifetime,
          video: signal.video,
          invitee: signal.invitee,
          version: signal.version,
          streamMetadata: signal.streamMetadata,
        ),
      );
    } else {
      signals.add(signal);
    }
  }
  // Nothing to act on without the invite itself.
  if (signals.whereType<CallInviteSignal>().isEmpty) return const [];
  return signals;
}

/// The stored `m.call.*` events of [invite]'s call, oldest first, with the
/// invite fetched from the server when the database does not hold it.
Future<List<sdk.BasicEventWithSender>> storedCallEvents(
  sdk.Client client,
  PendingCallInvite invite,
) async {
  final room = client.getRoomById(invite.roomId);
  if (room == null) return const [];
  final stored = await client.database.getEventList(room, limit: 200);
  final events = [
    for (final event in stored)
      if (event.type.startsWith('m.call.') &&
          event.content['call_id'] == invite.callId)
        event,
  ]..sort((a, b) => a.originServerTs.compareTo(b.originServerTs));

  final eventId = invite.eventId;
  if (eventId != null &&
      !events.any((event) => event.type == sdk.EventTypes.CallInvite)) {
    final fetched = await room.getEventById(eventId);
    if (fetched != null) events.insert(0, fetched);
  }
  return events;
}
