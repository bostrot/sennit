import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:weft/services/call/call_audio.dart';
import 'package:weft/services/call/webrtc_media_engine.dart';
import 'package:weft_call/weft_call.dart';

/// The call's audio session stays with the engine running the call.
///
/// On Android every Flutter engine that attaches `flutter_webrtc` replaces its
/// one static audio manager, so the call engine asks for its own back before
/// each step that starts, routes or stops audio. These pin the order: the ask
/// comes first, every time.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('the media engine pins before audio moves', () {
    late List<String> log;
    late WebRTCMediaEngine engine;

    setUp(() {
      log = [];
      engine = WebRTCMediaEngine(
        peerConnections: (_) async {
          log.add('createPeerConnection');
          return _FakePeerConnection(log);
        },
        userMedia: (constraints) async {
          log.add('getUserMedia');
          return _FakeStream(log, 'local');
        },
        pinAudio: () async => log.add('pin'),
      );
    });

    test('opening the microphone', () async {
      await engine.createOffer(video: false);

      expect(log, contains('pin'));
      expect(log.indexOf('pin'), lessThan(log.indexOf('getUserMedia')));
    });

    test('a description arriving with the far end\'s audio', () async {
      await engine.createOffer(video: false);
      log.clear();

      await engine.applyRemoteDescription(
        const SessionDescription(type: SdpType.answer, sdp: 'v=0'),
      );

      expect(log, ['pin', 'setRemoteDescription']);
    });

    test('answering', () async {
      await engine.createAnswer(
        const SessionDescription(type: SdpType.offer, sdp: 'v=0'),
        video: false,
      );

      final remote = log.indexOf('setRemoteDescription');
      expect(log.sublist(0, remote).last, 'pin');
    });

    test('the last connection going away', () async {
      await engine.createOffer(video: false);
      log.clear();

      await engine.dispose();

      expect(log, contains('pin'));
      expect(log.indexOf('pin'), lessThan(log.indexOf('close')));
      expect(log.indexOf('close'), lessThan(log.indexOf('dispose:pc')));
    });
  });

  group('pinCallAudio', () {
    const channel = MethodChannel('test/call');
    late List<String> calls;

    setUp(() {
      calls = [];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call.method);
            return null;
          });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('asks the call bridge on Android', () async {
      await pinCallAudio(channel: channel, platform: TargetPlatform.android);

      expect(calls, ['pinCallAudio']);
    });

    test('has nothing to pin anywhere else', () async {
      await pinCallAudio(channel: channel, platform: TargetPlatform.iOS);
      await pinCallAudio(channel: channel, platform: TargetPlatform.macOS);

      expect(calls, isEmpty);
    });

    test('a build without the bridge is not an error', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);

      await pinCallAudio(channel: channel, platform: TargetPlatform.android);
    });
  });
}

class _FakePeerConnection implements rtc.RTCPeerConnection {
  _FakePeerConnection(this.log);

  final List<String> log;

  @override
  Future<rtc.RTCSessionDescription> createOffer([
    Map<String, dynamic>? constraints,
  ]) async => rtc.RTCSessionDescription('v=0', 'offer');

  @override
  Future<rtc.RTCSessionDescription> createAnswer([
    Map<String, dynamic>? constraints,
  ]) async => rtc.RTCSessionDescription('v=0', 'answer');

  @override
  Future<void> setLocalDescription(
    rtc.RTCSessionDescription description,
  ) async {}

  @override
  Future<void> setRemoteDescription(
    rtc.RTCSessionDescription description,
  ) async => log.add('setRemoteDescription');

  @override
  Future<rtc.RTCRtpSender> addTrack(
    rtc.MediaStreamTrack track, [
    rtc.MediaStream? stream,
  ]) async => _FakeSender();

  @override
  Future<void> close() async => log.add('close');

  @override
  Future<void> dispose() async => log.add('dispose:pc');

  // The callbacks the engine assigns; nothing here fires them.
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeStream implements rtc.MediaStream {
  _FakeStream(this.log, this._id);

  final List<String> log;
  final String _id;

  @override
  String get id => _id;

  @override
  List<rtc.MediaStreamTrack> getTracks() => const [];

  @override
  List<rtc.MediaStreamTrack> getAudioTracks() => const [];

  @override
  List<rtc.MediaStreamTrack> getVideoTracks() => const [];

  @override
  Future<void> dispose() async => log.add('dispose:$_id');

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeSender implements rtc.RTCRtpSender {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
