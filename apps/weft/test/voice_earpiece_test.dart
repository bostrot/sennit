import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/call_providers.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/features/settings/storage_screen.dart';
import 'package:weft/services/audio/voice_earpiece.dart';
import 'package:weft/services/audio/voice_player.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_store/weft_store.dart';

import 'support/attachment_fixtures.dart';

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

    VoiceEarpiece build({bool enabled = true}) => VoiceEarpiece(
      enabled: enabled,
      bridge: bridge,
      inCall: () => inCall,
      pause: () async => log.add('pause'),
      routePlayer: ({required earpiece}) async =>
          log.add('player:${earpiece ? 'earpiece' : 'speaker'}'),
      settle: const Duration(milliseconds: 20),
    );

    setUp(() {
      bridge = _FakeBridge();
      log = [];
      inCall = false;
    });
    tearDown(() => bridge.close());

    /// Long enough for a raise to count.
    Future<void> settle() =>
        Future<void>.delayed(const Duration(milliseconds: 60));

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
      bridge.hasProximity = false;
      final earpiece = build();
      await earpiece.setPlaying(true);
      bridge.near(true);
      await settle();
      await earpiece.setPlaying(true);
      expect(earpiece.monitoring, isFalse);
      expect(bridge.routes, isEmpty);
    });

    test(
      'a hand passing over the sensor neither switches nor pauses',
      () async {
        final earpiece = build();
        await earpiece.setPlaying(true);
        for (var i = 0; i < 3; i++) {
          bridge.near(true);
          await Future<void>.delayed(Duration.zero);
          bridge.near(false);
          await Future<void>.delayed(Duration.zero);
        }
        await settle();
        expect(earpiece.atEar, isFalse);
        expect(bridge.routes, isEmpty);
        expect(log, isEmpty);

        // The next real raise still counts.
        bridge.near(true);
        await settle();
        expect(earpiece.atEar, isTrue);
      },
    );

    test('a note ending while the phone is raised leaves no switch', () async {
      final earpiece = build();
      await earpiece.setPlaying(true);
      bridge.near(true);
      await Future<void>.delayed(Duration.zero);
      await earpiece.setPlaying(false);
      await settle();
      expect(bridge.routes, isEmpty);
    });

    test('switched off, the sensor is never watched', () async {
      final earpiece = build(enabled: false);
      await earpiece.setPlaying(true);
      bridge.near(true);
      await settle();
      expect(bridge.starts, 0);
      expect(bridge.routes, isEmpty);
    });

    test('switching off and on applies to the note playing', () async {
      final earpiece = build();
      await earpiece.setPlaying(true);
      await earpiece.setEnabled(false);
      expect(bridge.monitoring, isFalse);
      bridge.near(true);
      await settle();
      expect(bridge.routes, isEmpty);

      await earpiece.setEnabled(true);
      expect(bridge.monitoring, isTrue);
      bridge.near(true);
      await settle();
      expect(earpiece.atEar, isTrue);
    });

    test('switching off at the ear goes on from the loudspeaker', () async {
      final earpiece = build();
      await earpiece.setPlaying(true);
      bridge.near(true);
      await settle();
      await earpiece.setEnabled(false);
      expect(bridge.routes, [true, false]);
      expect(log, ['player:earpiece', 'player:speaker']);
      expect(bridge.monitoring, isFalse);
    });

    test('switching on with nothing playing watches nothing', () async {
      final earpiece = build(enabled: false);
      await earpiece.setEnabled(true);
      expect(bridge.starts, 0);
    });
  });

  test('the switch reaches the player, also in the middle of a note', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final temp = Directory.systemTemp.createTempSync('weft-voice');
    addTearDown(() => temp.deleteSync(recursive: true));
    void answer(String name, Object? Function(MethodCall call) reply) {
      final channel = MethodChannel(name);
      messenger.setMockMethodCallHandler(channel, (c) async => reply(c));
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    }

    // Just enough of the platform for the real player to play a file.
    const audio = 'com.ryanheise.just_audio';
    answer('plugins.flutter.io/path_provider', (_) => temp.path);
    answer('com.ryanheise.audio_session', (_) => null);
    answer('com.ryanheise.android_audio_manager', (_) => true);
    answer('$audio.methods', (call) {
      if (call.method == 'init') {
        final id = (call.arguments as Map)['id'];
        MockStreamHandlerEventSink? events;
        final eventChannel = EventChannel('$audio.events.$id');
        messenger.setMockStreamHandler(
          eventChannel,
          MockStreamHandler.inline(onListen: (_, sink) => events = sink),
        );
        addTearDown(() => messenger.setMockStreamHandler(eventChannel, null));
        answer('$audio.data.$id', (_) => null);
        answer('$audio.methods.$id', (call) {
          if (call.method != 'load') return <String, Object?>{};
          events?.success({
            'processingState': 3, // ready
            'updateTime': DateTime.now().millisecondsSinceEpoch,
            'updatePosition': 0,
            'bufferedPosition': 0,
            'duration': 60000000,
            'currentIndex': 0,
          });
          return {'duration': 60000000};
        });
      }
      return <String, Object?>{};
    });

    final stores = WeftStores.inMemory();
    addTearDown(stores.dispose);
    final bridge = _FakeBridge();
    final container = ProviderContainer(
      overrides: [
        storesProvider.overrideWithValue(stores),
        chatRepositoryProvider.overrideWithValue(
          StubChatRepository(bytes: Uint8List(8)),
        ),
        callServiceProvider.overrideWithValue(null),
        voiceEarpieceBridgeProvider.overrideWithValue(bridge),
      ],
    );
    addTearDown(container.dispose);
    Future<void> set({required bool on}) async {
      stores.settings.setBool(WeftSettings.raiseToListen, value: on);
      container.read(settingsRevisionProvider.notifier).bump();
      await container.pump();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }

    await set(on: false);
    container.listen(voicePlayerProvider, (_, _) {});
    await container
        .read(voicePlayerProvider.notifier)
        .toggle(
          WeftMessage(
            eventId: r'$voice',
            roomId: '!room:example.org',
            network: ChatNetwork.matrix,
            senderId: '@anna:example.org',
            senderName: 'Anna',
            timestamp: DateTime(2026, 3, 4, 9, 30),
            kind: MessageKind.audio,
            isOwn: false,
            body: 'voice.ogg',
            attachmentUrl: r'$voice',
          ),
        );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(container.read(voicePlayerProvider).playing, isTrue);
    expect(bridge.starts, 0);

    await set(on: true);
    expect(bridge.monitoring, isTrue);
    await set(on: false);
    expect(bridge.monitoring, isFalse);
    expect(container.read(voicePlayerProvider).playing, isTrue);
  });

  group('the switch', () {
    final en = lookupAppL10n(const Locale('en'));

    Future<WeftStores> pump(WidgetTester tester, {required bool sensor}) async {
      final stores = WeftStores.inMemory();
      addTearDown(stores.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storesProvider.overrideWithValue(stores),
            voiceEarpieceBridgeProvider.overrideWithValue(
              _FakeBridge()..hasProximity = sensor,
            ),
          ],
          child: MaterialApp(
            localizationsDelegates: weftLocalizationsDelegates,
            supportedLocales: weftSupportedLocales,
            theme: WeftTheme.build(brightness: Brightness.light),
            home: const StorageScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return stores;
    }

    testWidgets('is on by default and is kept', (tester) async {
      final stores = await pump(tester, sensor: true);
      final tile = find.widgetWithText(SwitchListTile, en.raiseToListenTitle);
      expect(tester.widget<SwitchListTile>(tile).value, isTrue);

      await tester.tap(tile);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(tile).value, isFalse);
      expect(
        stores.settings.getBool(WeftSettings.raiseToListen, fallback: true),
        isFalse,
      );
    });

    testWidgets('is not there without the sensor', (tester) async {
      await pump(tester, sensor: false);
      expect(find.text(en.storageAutoDownloadTitle), findsOneWidget);
      expect(find.text(en.raiseToListenTitle), findsNothing);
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
        return switch (call.method) {
          'startMonitoring' || 'hasSensor' => true,
          _ => null,
        };
      });
      final bridge = PlatformVoiceEarpieceBridge(
        platform: TargetPlatform.android,
      );
      final near = <bool>[];
      final sub = bridge.proximity.listen(near.add);
      addTearDown(sub.cancel);

      expect(await bridge.hasSensor(), isTrue);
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
      // Answers yes, so only the platform check can say no.
      messenger.setMockMethodCallHandler(channel, (call) async => true);
      final desktop = PlatformVoiceEarpieceBridge(
        platform: TargetPlatform.macOS,
      );
      expect(await desktop.hasSensor(), isFalse);
      expect(await desktop.startMonitoring(), isFalse);
      messenger.setMockMethodCallHandler(channel, null);

      final missing = PlatformVoiceEarpieceBridge(platform: TargetPlatform.iOS);
      expect(await missing.hasSensor(), isFalse);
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
  bool hasProximity = true;
  int starts = 0;

  void near(bool value) => _proximity.add(value);

  Future<void> close() => _proximity.close();

  @override
  Stream<bool> get proximity => _proximity.stream;

  @override
  Future<bool> hasSensor() async => hasProximity;

  @override
  Future<bool> startMonitoring() async {
    starts++;
    return monitoring = hasProximity;
  }

  @override
  Future<void> stopMonitoring() async => monitoring = false;

  @override
  Future<bool> hasHeadset() async => headset;

  @override
  Future<void> route({required bool earpiece}) async => routes.add(earpiece);
}
