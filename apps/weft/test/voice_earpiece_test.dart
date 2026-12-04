import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/services/audio/voice_earpiece.dart';

/// Raise-to-listen: a playing voice message moves to the earpiece when the
/// phone is held to the ear, and back to the speaker (paused) when it is not.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('decideVoiceEarStep', () {
    VoiceEarStep decide({
      bool playing = true,
      bool near = false,
      bool headset = false,
      bool atEar = false,
    }) => decideVoiceEarStep(
      playing: playing,
      near: near,
      headset: headset,
      atEar: atEar,
    );

    test('raising the phone while playing moves to the earpiece', () {
      expect(decide(near: true), VoiceEarStep.toEarpiece);
    });

    test('nothing switches while paused or with a headset', () {
      expect(decide(playing: false, near: true), VoiceEarStep.stay);
      expect(decide(near: true, headset: true), VoiceEarStep.stay);
      expect(decide(), VoiceEarStep.stay);
    });

    test('lowering the phone pauses and goes back to the speaker', () {
      expect(decide(atEar: true), VoiceEarStep.toSpeakerAndPause);
      expect(decide(atEar: true, near: true), VoiceEarStep.stay);
    });

    test('the note ending or a headset arriving restores the speaker', () {
      expect(
        decide(playing: false, near: true, atEar: true),
        VoiceEarStep.toSpeaker,
      );
      expect(
        decide(near: true, headset: true, atEar: true),
        VoiceEarStep.toSpeaker,
      );
    });
  });

  group('VoiceEarpiece', () {
    late _FakeBridge bridge;
    late List<String> log;
    var inCall = false;

    VoiceEarpiece build() => VoiceEarpiece(
      bridge: bridge,
      inCall: () => inCall,
      pause: () async => log.add('pause'),
      routePlayer: ({required earpiece}) async =>
          log.add('player:${earpiece ? 'earpiece' : 'speaker'}'),
    );

    setUp(() {
      bridge = _FakeBridge();
      log = [];
      inCall = false;
    });
    tearDown(() => bridge.close());

    Future<void> settle() => Future<void>.delayed(Duration.zero);

    test('watches the sensor only while playing', () async {
      final earpiece = build();
      await earpiece.setPlaying(true);
      expect(bridge.monitoring, isTrue);
      await earpiece.setPlaying(false);
      expect(bridge.monitoring, isFalse);
    });

    test('raise, then lower: earpiece, then pause and speaker', () async {
      final earpiece = build();
      await earpiece.setPlaying(true);

      bridge.near(true);
      await settle();
      await earpiece.setPlaying(true);
      expect(earpiece.atEar, isTrue);
      expect(bridge.routes, [true]);
      expect(log, ['player:earpiece']);

      bridge.near(false);
      await settle();
      await earpiece.setPlaying(true);
      expect(earpiece.atEar, isFalse);
      expect(bridge.routes, [true, false]);
      expect(log, ['player:earpiece', 'pause', 'player:speaker']);
    });

    test('the note ending at the ear restores the speaker', () async {
      final earpiece = build();
      await earpiece.setPlaying(true);
      bridge.near(true);
      await settle();
      await earpiece.setPlaying(false);
      expect(earpiece.atEar, isFalse);
      expect(bridge.routes, [true, false]);
      expect(log, isNot(contains('pause')));
      expect(bridge.monitoring, isFalse);
    });

    test('a headset keeps the audio where it is', () async {
      bridge.headset = true;
      final earpiece = build();
      await earpiece.setPlaying(true);
      bridge.near(true);
      await settle();
      await earpiece.setPlaying(true);
      expect(earpiece.atEar, isFalse);
      expect(bridge.routes, isEmpty);
    });

    test('nothing is touched during a call', () async {
      inCall = true;
      final earpiece = build();
      await earpiece.setPlaying(true);
      expect(bridge.monitoring, isFalse);
      bridge.near(true);
      await settle();
      await earpiece.setPlaying(true);
      expect(bridge.routes, isEmpty);
    });

    test('a device without a sensor never switches', () async {
      bridge.hasSensor = false;
      final earpiece = build();
      await earpiece.setPlaying(true);
      bridge.near(true);
      await settle();
      await earpiece.setPlaying(true);
      expect(earpiece.monitoring, isFalse);
      expect(bridge.routes, isEmpty);
    });
  });

  group('PlatformVoiceEarpieceBridge', () {
    const channel = MethodChannel(kVoiceEarpieceChannelName);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    test('forwards proximity changes and route requests', () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return call.method == 'startMonitoring' ? true : null;
      });
      final bridge = PlatformVoiceEarpieceBridge(
        platform: TargetPlatform.android,
      );
      final near = <bool>[];
      final sub = bridge.proximity.listen(near.add);
      addTearDown(sub.cancel);

      expect(await bridge.startMonitoring(), isTrue);
      await messenger.handlePlatformMessage(
        kVoiceEarpieceChannelName,
        const StandardMethodCodec().encodeMethodCall(
          const MethodCall('onProximity', {'near': true}),
        ),
        (_) {},
      );
      await bridge.route(earpiece: true);
      expect(near, [true]);
      expect(calls.last.method, 'route');
      expect(calls.last.arguments, {'earpiece': true});
    });

    test('is off on desktop and without the native half', () async {
      final desktop = PlatformVoiceEarpieceBridge(
        platform: TargetPlatform.macOS,
      );
      expect(await desktop.startMonitoring(), isFalse);

      final missing = PlatformVoiceEarpieceBridge(platform: TargetPlatform.iOS);
      expect(await missing.startMonitoring(), isFalse);
      expect(await missing.hasHeadset(), isFalse);
    });
  });
}

class _FakeBridge implements VoiceEarpieceBridge {
  final _proximity = StreamController<bool>.broadcast();
  final routes = <bool>[];
  bool monitoring = false;
  bool headset = false;
  bool hasSensor = true;

  void near(bool value) => _proximity.add(value);

  Future<void> close() => _proximity.close();

  @override
  Stream<bool> get proximity => _proximity.stream;

  @override
  Future<bool> startMonitoring() async => monitoring = hasSensor;

  @override
  Future<void> stopMonitoring() async => monitoring = false;

  @override
  Future<bool> hasHeadset() async => headset;

  @override
  Future<void> route({required bool earpiece}) async => routes.add(earpiece);
}
