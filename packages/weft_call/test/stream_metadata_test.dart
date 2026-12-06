import 'package:test/test.dart';
import 'package:weft_call/weft_call.dart';

import 'support/fixtures.dart';

/// `sdp_stream_metadata` (MSC3077) in both directions.
///
/// Mute and camera-off are invisible in the media — silence and black frames
/// look exactly like a broken connection — so both sides say them in words.
/// Element draws a muted microphone and the avatar from what we send, and
/// ignores a stream whose id has no entry once any metadata has arrived, which
/// is why the ids must be the ones in our SDP and nothing else.
void main() {
  const offerWithStream = SessionDescription.offer(
    'v=0\r\n'
    'a=msid-semantic: WMS local-1\r\n'
    'm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n'
    'a=msid:local-1 audio-track\r\n'
    'm=video 9 UDP/TLS/RTP/SAVPF 96\r\n'
    'a=msid:local-1 video-track\r\n',
  );
  const answerWithStream = SessionDescription.answer(
    'v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=msid:local-2 a\r\n',
  );

  SdpStreamMetadata usermedia(
    String id, {
    bool audioMuted = false,
    bool videoMuted = false,
  }) => {
    id: StreamMetadata(
      purpose: StreamPurpose.usermedia,
      audioMuted: audioMuted,
      videoMuted: videoMuted,
    ),
  };

  group('sdpStreamIds', () {
    test('reads stream ids from a=msid lines, once each, in order', () {
      expect(sdpStreamIds(offerWithStream.sdp), ['local-1']);
      expect(sdpStreamIds('a=msid:b t1\na=msid:a t2\na=msid:b t3\n'), [
        'b',
        'a',
      ]);
    });

    test('skips the semantic line, the no-stream id and SDP without msid', () {
      expect(sdpStreamIds('a=msid-semantic: WMS x\r\na=msid:- t\r\n'), isEmpty);
      expect(sdpStreamIds('v=0 offer'), isEmpty);
    });
  });

  group('outbound', () {
    test('the invite names our stream, unmuted, with video as offered', () {
      final call = CallHarness();
      call.handle(
        const PlaceCall(
          callId: 'out-1',
          roomId: roomId,
          peer: peer,
          video: true,
        ),
      );
      final sent = call.handle(const LocalDescriptionReady(offerWithStream));
      final invite = sent.signalling.single as SendInvite;
      expect(invite.streamMetadata, usermedia('local-1'));
    });

    test('a voice call says its video is muted', () {
      final call = CallHarness();
      call.handle(const PlaceCall(callId: 'out-1', roomId: roomId, peer: peer));
      final sent = call.handle(const LocalDescriptionReady(offerWithStream));
      expect(
        (sent.signalling.single as SendInvite).streamMetadata,
        usermedia('local-1', videoMuted: true),
      );
    });

    test('no msid in the SDP: no metadata rather than a made-up key', () {
      final sent = CallHarness().placeCall();
      expect((sent.signalling.single as SendInvite).streamMetadata, isEmpty);
    });

    test('the answer carries a mute set while it was ringing', () {
      final call = CallHarness()..ring();
      call.handle(const AcceptCall());
      expect(
        call.handle(const SetMuted(true)).signalling,
        isEmpty,
        reason: 'the far end hears it in the answer',
      );
      final sent = call.handle(const LocalDescriptionReady(answerWithStream));
      expect(
        (sent.signalling.single as SendAnswer).streamMetadata,
        usermedia('local-2', audioMuted: true, videoMuted: true),
      );
    });

    test(
      'muting mid-call sends sdp_stream_metadata_changed after the mute',
      () {
        final call = CallHarness();
        call.handle(
          const PlaceCall(
            callId: 'out-1',
            roomId: roomId,
            peer: peer,
            video: true,
          ),
        );
        call
          ..handle(const LocalDescriptionReady(offerWithStream))
          ..handle(answerFrom(video: true))
          ..handle(const MediaConnected());

        final muted = call.handle(const SetMuted(true));
        expect(typesOf(muted.intents), [ApplyMute, SendStreamMetadataChanged]);
        final changed = muted.signalling.single as SendStreamMetadataChanged;
        expect(changed.callId, 'out-1');
        expect(changed.partyId, localParty);
        expect(changed.streamMetadata, usermedia('local-1', audioMuted: true));

        final cameraOff = call.handle(const SetCameraEnabled(false));
        expect(typesOf(cameraOff.intents), [
          ApplyVideo,
          SendStreamMetadataChanged,
        ]);
        expect(
          (cameraOff.signalling.single as SendStreamMetadataChanged)
              .streamMetadata,
          usermedia('local-1', audioMuted: true, videoMuted: true),
        );
      },
    );

    test('a renegotiation to video carries the new state', () {
      final call = CallHarness();
      call.handle(const PlaceCall(callId: 'out-1', roomId: roomId, peer: peer));
      call
        ..handle(const LocalDescriptionReady(offerWithStream))
        ..handle(answerFrom())
        ..handle(const MediaConnected())
        ..handle(const RequestVideoUpgrade());
      final sent = call.handle(
        const LocalDescriptionReady(
          SessionDescription.offer('v=0\r\na=msid:local-1 v\r\n'),
        ),
      );
      expect(
        (sent.signalling.single as SendNegotiate).streamMetadata,
        usermedia('local-1'),
      );
    });

    test('a new call starts with no stream ids from the last one', () {
      final call = CallHarness();
      call.handle(const PlaceCall(callId: 'out-1', roomId: roomId, peer: peer));
      call
        ..handle(const LocalDescriptionReady(offerWithStream))
        ..handle(const HangUp())
        ..handle(const MediaDisposed());
      final sent = call.placeCall(callId: 'out-2');
      expect((sent.signalling.single as SendInvite).streamMetadata, isEmpty);
    });
  });

  group('inbound', () {
    test('the invite\'s metadata is on the ringing session', () {
      final call = CallHarness();
      call.handle(
        CallInviteSignal(
          callId: 'in-1',
          partyId: peerParty,
          senderId: peerUserId,
          roomId: roomId,
          offer: offerSdp,
          sentAt: call.now,
          streamMetadata: usermedia('theirs', audioMuted: true),
        ),
      );
      expect(call.session!.remoteAudioMuted, isTrue);
      expect(call.session!.remoteVideoMuted, isFalse);
    });

    test('the answer\'s metadata is taken', () {
      final call = CallHarness()..placeCall();
      call.handle(
        CallAnswerSignal(
          callId: 'out-1',
          partyId: peerParty,
          senderId: peerUserId,
          answer: answerSdp,
          streamMetadata: usermedia('theirs', videoMuted: true),
        ),
      );
      expect(call.session!.remoteVideoMuted, isTrue);
    });

    test('sdp_stream_metadata_changed moves the far end\'s mute', () {
      final call = CallHarness()..outgoingConnected();
      final changed = call.handle(
        CallStreamMetadataSignal(
          callId: 'out-1',
          partyId: peerParty,
          senderId: peerUserId,
          streamMetadata: usermedia('theirs', audioMuted: true),
        ),
      );
      expect(changed.intents, isEmpty);
      expect(call.session!.remoteAudioMuted, isTrue);

      call.handle(
        CallStreamMetadataSignal(
          callId: 'out-1',
          partyId: peerParty,
          senderId: peerUserId,
          streamMetadata: usermedia('theirs'),
        ),
      );
      expect(call.session!.remoteAudioMuted, isFalse);
    });

    test('a screen share arrives and leaves with a renegotiation', () {
      final call = CallHarness()..outgoingConnected(video: true);
      final sharing = {
        ...usermedia('cam'),
        'screen': const StreamMetadata(purpose: StreamPurpose.screenshare),
      };
      call.handle(
        CallNegotiateSignal(
          callId: 'out-1',
          partyId: peerParty,
          senderId: peerUserId,
          description: reofferSdp,
          video: true,
          streamMetadata: sharing,
        ),
      );
      expect(call.session!.remoteScreensharing, isTrue);
      expect(call.session!.remoteScreenshareStreamIds, {'screen'});

      call
        ..handle(const LocalDescriptionReady(reanswerSdp))
        ..handle(
          CallNegotiateSignal(
            callId: 'out-1',
            partyId: peerParty,
            senderId: peerUserId,
            description: reofferSdp,
            video: true,
            streamMetadata: usermedia('cam'),
          ),
        );
      expect(call.session!.remoteScreensharing, isFalse);
    });

    test('an event without metadata leaves what we knew', () {
      final call = CallHarness()..outgoingConnected();
      call.handle(
        CallStreamMetadataSignal(
          callId: 'out-1',
          partyId: peerParty,
          senderId: peerUserId,
          streamMetadata: usermedia('theirs', audioMuted: true),
        ),
      );
      call.handle(negotiateFrom(reofferSdp));
      expect(call.session!.remoteAudioMuted, isTrue);
    });

    test('metadata for another call, or another party, is ignored', () {
      final call = CallHarness()..outgoingConnected();
      call.handle(
        CallStreamMetadataSignal(
          callId: 'other',
          partyId: peerParty,
          senderId: peerUserId,
          streamMetadata: usermedia('theirs', audioMuted: true),
        ),
      );
      call.handle(
        CallStreamMetadataSignal(
          callId: 'out-1',
          partyId: otherPeerParty,
          senderId: peerUserId,
          streamMetadata: usermedia('theirs', audioMuted: true),
        ),
      );
      expect(call.session!.remoteAudioMuted, isFalse);
    });
  });
}
