import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:weft/services/call/webrtc_media_engine.dart';
import 'package:weft_call/weft_call.dart';

/// Remote ICE candidates, before they reach `flutter_webrtc`.
///
/// On Android a null `sdpMid` or candidate line in `addIceCandidate` is not an
/// exception but a native abort that takes the whole app down mid-call. The
/// end-of-candidates marker every Sennit sends when gathering finishes has
/// neither a mid nor an index, so this is the ordinary case, not an edge.
void main() {
  const host = 'candidate:1 1 udp 2122260223 192.0.2.10 54400 typ host';
  const remoteSdp =
      'v=0\r\n'
      'm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n'
      'a=mid:audio0\r\n'
      'm=video 9 UDP/TLS/RTP/SAVPF 96\r\n'
      'a=mid:video1\r\n';

  group('usableRemoteCandidate', () {
    test('the end-of-candidates marker is not added', () {
      expect(usableRemoteCandidate(const IceCandidate(candidate: '')), isNull);
      expect(
        usableRemoteCandidate(
          const IceCandidate(candidate: '  ', sdpMid: '0', sdpMLineIndex: 0),
        ),
        isNull,
      );
    });

    test('a complete candidate passes unchanged', () {
      const complete = IceCandidate(
        candidate: host,
        sdpMid: '0',
        sdpMLineIndex: 0,
      );
      expect(usableRemoteCandidate(complete), complete);
    });

    test('a missing mid comes from the m-line the index names', () {
      expect(
        usableRemoteCandidate(
          const IceCandidate(candidate: host, sdpMLineIndex: 1),
          remoteSdp: remoteSdp,
        ),
        const IceCandidate(candidate: host, sdpMid: 'video1', sdpMLineIndex: 1),
      );
    });

    test('without a description the index stands in for the mid', () {
      expect(
        usableRemoteCandidate(
          const IceCandidate(candidate: host, sdpMid: '', sdpMLineIndex: 0),
        ),
        const IceCandidate(candidate: host, sdpMid: '0', sdpMLineIndex: 0),
      );
    });

    test('a missing index comes from the mid', () {
      expect(
        usableRemoteCandidate(
          const IceCandidate(candidate: host, sdpMid: 'video1'),
          remoteSdp: remoteSdp,
        ),
        const IceCandidate(candidate: host, sdpMid: 'video1', sdpMLineIndex: 1),
      );
    });

    test('neither a mid nor an index: dropped', () {
      expect(
        usableRemoteCandidate(
          const IceCandidate(candidate: host),
          remoteSdp: remoteSdp,
        ),
        isNull,
      );
    });
  });

  group('the media engine', () {
    late List<rtc.RTCIceCandidate> added;
    late _FakePeerConnection connection;
    late WebRTCMediaEngine engine;

    setUp(() async {
      added = [];
      connection = _FakePeerConnection(added);
      engine = WebRTCMediaEngine(
        peerConnections: (_) async => connection,
        userMedia: (_) async => _FakeStream(),
        pinAudio: () async {},
      );
      await engine.createOffer(video: false);
      await engine.applyRemoteDescription(
        const SessionDescription(type: SdpType.answer, sdp: remoteSdp),
      );
    });

    test('never hands WebRTC a null mid or an empty line', () async {
      await engine.addCandidate(const IceCandidate(candidate: ''));
      await engine.addCandidate(
        const IceCandidate(candidate: host, sdpMLineIndex: 0),
      );
      await engine.addCandidate(const IceCandidate(candidate: host));

      expect(added, hasLength(1));
      expect(added.single.candidate, host);
      expect(added.single.sdpMid, 'audio0');
      expect(added.single.sdpMLineIndex, 0);
    });

    test('its own end-of-candidates marker names a mid', () async {
      // Older Sennit builds abort on a candidate without one.
      final sent = engine.localCandidates.first;
      connection.onIceGatheringState!(
        rtc.RTCIceGatheringState.RTCIceGatheringStateComplete,
      );

      expect(
        await sent,
        const IceCandidate(candidate: '', sdpMid: '0', sdpMLineIndex: 0),
      );
    });
  });
}

class _FakePeerConnection implements rtc.RTCPeerConnection {
  _FakePeerConnection(this.added);

  final List<rtc.RTCIceCandidate> added;

  @override
  void Function(rtc.RTCIceGatheringState state)? onIceGatheringState;

  @override
  Future<rtc.RTCSessionDescription> createOffer([
    Map<String, dynamic>? constraints,
  ]) async => rtc.RTCSessionDescription(
    'v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=mid:0\r\n',
    'offer',
  );

  @override
  Future<void> setLocalDescription(
    rtc.RTCSessionDescription description,
  ) async {}

  @override
  Future<void> setRemoteDescription(
    rtc.RTCSessionDescription description,
  ) async {}

  @override
  Future<void> addCandidate(rtc.RTCIceCandidate candidate) async =>
      added.add(candidate);

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeStream implements rtc.MediaStream {
  @override
  List<rtc.MediaStreamTrack> getTracks() => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
