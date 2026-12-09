import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as sdk;
import 'package:weft/services/call/headless_call_ringer.dart';
import 'package:weft_call/weft_call.dart';
import 'package:weft_store/weft_store.dart';

import 'support/call_fixtures.dart' show offerSdp;

const me = '@me:hs';
const anna = '@anna:hs';
const room = '!dm:hs';

final t0 = DateTime(2026, 12, 9, 20);

CallInviteSignal invite({
  String callId = 'call-1',
  String sender = anna,
  String? invitee,
  DateTime? sentAt,
  Duration lifetime = const Duration(seconds: 60),
  String version = '1',
  bool video = false,
}) => CallInviteSignal(
  callId: callId,
  partyId: 'ANNADEVICE',
  senderId: sender,
  roomId: room,
  offer: const SessionDescription.offer(offerSdp),
  sentAt: sentAt ?? t0,
  lifetime: lifetime,
  invitee: invitee,
  version: version,
  video: video,
);

CallHangupSignal hangup({String callId = 'call-1'}) => CallHangupSignal(
  callId: callId,
  partyId: 'ANNADEVICE',
  senderId: anna,
  reason: 'user_hangup',
);

CallCandidatesSignal candidates({String callId = 'call-1'}) =>
    CallCandidatesSignal(
      callId: callId,
      partyId: 'ANNADEVICE',
      senderId: anna,
      candidates: const [
        IceCandidate(
          candidate: 'candidate:1 1 udp 1 203.0.113.1 50000 typ relay',
          sdpMid: '0',
          sdpMLineIndex: 0,
        ),
      ],
    );

class _Surface implements CallRingSurface {
  final rings = <PendingCallInvite>[];
  var stops = 0;

  @override
  Future<void> ring(PendingCallInvite invite) async => rings.add(invite);

  @override
  Future<void> stop() async => stops++;
}

/// Events stand in for SDK events; [read] maps them to the signal they carry.
class _Events {
  final _signals = <sdk.BasicEventWithSender, CallSignal>{};

  sdk.BasicEventWithSender of(CallSignal signal) {
    final event = sdk.BasicEventWithSender(
      type: 'm.call.test',
      content: {'n': _signals.length},
      senderId: signal.senderId,
    );
    _signals[event] = signal;
    return event;
  }

  CallSignal? read(sdk.BasicEventWithSender event) => _signals[event];
}

void main() {
  late SettingsStore settings;

  setUp(() {
    final db = WeftDatabase.openAt(':memory:');
    addTearDown(db.dispose);
    settings = SettingsStore(db);
  });

  group('headlessCallStep', () {
    HeadlessCallStep? step(
      CallSignal signal, {
      PendingCallInvite? ringing,
      DateTime? now,
    }) => headlessCallStep(
      signal,
      localUserId: me,
      ringing: ringing,
      now: now ?? t0.add(const Duration(seconds: 2)),
      eventId: r'$invite',
    );

    test('a live invite for us rings until the caller stops waiting', () {
      final ring = step(invite(video: true)) as RingCall?;
      expect(ring, isNotNull);
      expect(ring!.invite.callId, 'call-1');
      expect(ring.invite.roomId, room);
      expect(ring.invite.callerId, anna);
      expect(ring.invite.eventId, r'$invite');
      expect(ring.invite.video, isTrue);
      expect(ring.invite.expiresAt, t0.add(const Duration(seconds: 60)));
    });

    test('an invite addressed to us rings, one for somebody else does not', () {
      expect(step(invite(invitee: me)), isA<RingCall>());
      expect(step(invite(invitee: '@bob:hs')), isNull);
    });

    test('our own invite from another device does not ring', () {
      expect(step(invite(sender: me)), isNull);
    });

    test('an expired invite does not ring', () {
      expect(step(invite(), now: t0.add(const Duration(seconds: 60))), isNull);
    });

    test('an unknown version does not ring', () {
      expect(step(invite(version: '2')), isNull);
    });

    test('the invite already ringing does not ring twice', () {
      final ringing = (step(invite())! as RingCall).invite;
      expect(step(invite(), ringing: ringing), isNull);
    });

    test('a hangup or reject for the ringing call stops it', () {
      final ringing = (step(invite())! as RingCall).invite;
      expect(step(hangup(), ringing: ringing), isA<StopRinging>());
      expect(
        step(
          const CallRejectSignal(
            callId: 'call-1',
            partyId: 'ANNADEVICE',
            senderId: anna,
          ),
          ringing: ringing,
        ),
        isA<StopRinging>(),
      );
      expect(step(hangup(callId: 'other'), ringing: ringing), isNull);
      expect(step(hangup()), isNull, reason: 'nothing is ringing');
    });

    test('answered on our other device stops it; candidates do not', () {
      final ringing = (step(invite())! as RingCall).invite;
      const answeredHere = CallAnswerSignal(
        callId: 'call-1',
        partyId: 'LAPTOP',
        senderId: me,
        answer: SessionDescription.answer('v=0'),
      );
      expect(step(answeredHere, ringing: ringing), isA<StopRinging>());
      expect(step(candidates(), ringing: ringing), isNull);
    });
  });

  group('HeadlessCallRinger', () {
    late _Surface surface;
    late _Events events;
    late DateTime now;
    late HeadlessCallRinger ringer;

    setUp(() {
      surface = _Surface();
      events = _Events();
      now = t0.add(const Duration(seconds: 1));
      ringer = HeadlessCallRinger(
        read: events.read,
        localUserId: me,
        settings: settings,
        surface: surface,
        clock: () => now,
      );
    });

    test('rings once and leaves the call for the app', () async {
      await ringer.onEvents([events.of(invite())]);
      // The push names the same event the sync carried.
      await ringer.onEvents([events.of(invite())]);
      expect(surface.rings, hasLength(1));
      expect(PendingCallInvite.read(settings)?.callId, 'call-1');
    });

    test('stops when the caller hangs up, and forgets the call', () async {
      await ringer.onEvents([events.of(invite())]);
      await ringer.onEvents([events.of(hangup())]);
      expect(surface.stops, 1);
      expect(PendingCallInvite.read(settings), isNull);
    });

    test(
      'an invite and its hangup in one sync leave nothing ringing',
      () async {
        await ringer.onEvents([events.of(invite()), events.of(hangup())]);
        expect(surface.rings, hasLength(1));
        expect(surface.stops, 1);
        expect(PendingCallInvite.read(settings), isNull);
      },
    );

    test('an expired record does not hold up the next call', () async {
      await ringer.onEvents([events.of(invite())]);
      now = t0.add(const Duration(minutes: 5));
      await ringer.onEvents([events.of(invite(callId: 'call-2', sentAt: now))]);
      expect(surface.rings.map((r) => r.callId), ['call-1', 'call-2']);
      expect(PendingCallInvite.read(settings)?.callId, 'call-2');
    });
  });

  group('pendingCallSignals', () {
    late _Events events;

    setUp(() => events = _Events());

    Future<List<CallSignal>> replay(List<CallSignal> stored, {DateTime? now}) =>
        pendingCallSignals(
          settings: settings,
          loadEvents: (_) async => [for (final s in stored) events.of(s)],
          read: events.read,
          clock: () => now ?? t0.add(const Duration(seconds: 20)),
        );

    void rang({DateTime? expiresAt}) => PendingCallInvite(
      callId: 'call-1',
      roomId: room,
      callerId: anna,
      eventId: r'$invite',
      expiresAt: expiresAt ?? t0.add(const Duration(seconds: 60)),
    ).write(settings);

    test('nothing rang, nothing to replay', () async {
      expect(await replay([invite()]), isEmpty);
    });

    test('hands over the invite and the caller\'s candidates', () async {
      rang();
      // The stored copy's age was measured when the headless client synced;
      // read now it would look fresher than it is.
      final stale = invite(sentAt: t0.add(const Duration(seconds: 15)));
      final signals = await replay([
        stale,
        candidates(),
        candidates(callId: 'someone-else'),
      ]);
      expect(signals, hasLength(2));
      final replayed = signals.first as CallInviteSignal;
      expect(replayed.sentAt, t0, reason: 'from the record, not the event');
      expect(replayed.offer.sdp, offerSdp);
      expect(signals.last, isA<CallCandidatesSignal>());
      expect(PendingCallInvite.read(settings), isNull, reason: 'consumed');
    });

    test('a hangup the caller sent meanwhile goes along', () async {
      rang();
      final signals = await replay([invite(), hangup()]);
      expect(signals.last, isA<CallHangupSignal>());
    });

    test('an expired call is dropped, and forgotten', () async {
      rang(expiresAt: t0.add(const Duration(seconds: 10)));
      expect(await replay([invite()]), isEmpty);
      expect(PendingCallInvite.read(settings), isNull);
    });

    test('without the invite itself there is nothing to answer', () async {
      rang();
      expect(await replay([candidates()]), isEmpty);
    });

    test('a replayed invite rings the state machine as a fresh one', () async {
      rang();
      final signals = await replay([invite(), candidates()]);
      final machine = CallStateMachine(
        localUserId: me,
        localPartyId: 'PHONE',
        clock: () => t0.add(const Duration(seconds: 20)),
      );
      for (final signal in signals) {
        machine.handle(signal);
      }
      expect(machine.state, CallState.ringing);
      expect(machine.bufferedRemoteCandidates.length, 1);
    });
  });
}
