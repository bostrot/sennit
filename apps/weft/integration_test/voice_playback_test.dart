import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/services/audio/voice_player.dart';
import 'package:weft_domain/weft_domain.dart';

import '../test/support/attachment_fixtures.dart';

/// A real Ogg/Opus voice note, played through libmpv on the Linux desktop
/// (#268): decoded, timed, and run to its end.
///
///   cd apps/weft
///   flutter test integration_test/voice_playback_test.dart -d linux
///
/// The widget tests fake the backend, because `flutter test` has no native
/// libraries; this is the one place the bytes meet the decoder. It needs
/// libmpv (`apt install libmpv-dev`) and an audio server, both of which CI's
/// integration job has. On every other desktop it is skipped: macOS plays
/// through just_audio's own backend, and Windows has no runner here.
///
/// The limits here end a wait that never finishes. They cannot end a freeze
/// of the whole app, which stops their timers too: libmpv did that when it
/// looked for a PipeWire server that was not there (see
/// `linux/runner/pipewire_guard.h`). CI's own limit per file ends that. The
/// hang itself is rare, so the last check asks for what makes it possible.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'an Ogg/Opus voice note plays to the end',
    (tester) async {
      final container = ProviderContainer(
        overrides: [
          chatRepositoryProvider.overrideWithValue(
            StubChatRepository(bytes: base64Decode(_voiceNote)),
          ),
        ],
      );
      addTearDown(container.dispose);

      // Would show the "install libmpv" toast to a user; here it fails loudly.
      expect(container.read(desktopAudioBackendProvider).ensureReady(), isTrue);

      final played = Completer<void>();
      var furthest = Duration.zero;
      var reachedEnd = false;
      container.listen<VoicePlayback>(voicePlayerProvider, (_, now) {
        if (now.position > furthest) furthest = now.position;
        // Stopped after most of the clip went by: the end, not the moment
        // before play() took effect, which also reads "not playing".
        if (!now.playing &&
            !now.loading &&
            furthest > const Duration(milliseconds: 1000)) {
          reachedEnd = true;
          if (!played.isCompleted) played.complete();
        }
      });

      await tester.runAsync(() async {
        await container
            .read(voicePlayerProvider.notifier)
            .toggle(
              WeftMessage(
                eventId: '\$voice',
                roomId: '!room:example.org',
                network: ChatNetwork.instagram,
                senderId: '@anna:example.org',
                senderName: 'Anna',
                timestamp: DateTime(2026, 12, 18),
                kind: MessageKind.audio,
                isOwn: false,
                body: 'voice.ogg',
                attachmentUrl: '\$voice',
              ),
            )
            .timeout(
              const Duration(seconds: 60),
              onTimeout: () => fail('the voice note never loaded'),
            );
        // The decoder read the duration from the file itself.
        final duration = container.read(voicePlayerProvider).duration;
        expect(duration, isNotNull);
        expect(duration!.inMilliseconds, inInclusiveRange(1400, 1600));
        await played.future.timeout(
          const Duration(seconds: 20),
          onTimeout: () {
            final now = container.read(voicePlayerProvider);
            fail(
              'the voice note never ended: got to $furthest, '
              'playing ${now.playing}, loading ${now.loading}',
            );
          },
        );
      });

      expect(reachedEnd, isTrue);
      expect(furthest, greaterThan(const Duration(milliseconds: 1000)));

      // libmpv hangs when it stops a PipeWire thread it has just started. A
      // thread needs a loop, so without a server there must not be one.
      if (!_pipeWireRuns) {
        expect(_canMakePipeWireLoop(), isFalse);
      }
    },
    skip: kIsWeb || defaultTargetPlatform != TargetPlatform.linux,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}

/// Whether this session has a PipeWire server, by its usual sockets.
bool get _pipeWireRuns =>
    [
      '${Platform.environment['XDG_RUNTIME_DIR']}/pipewire-0',
      '/run/pipewire/pipewire-0',
    ].any(
      (path) =>
          FileSystemEntity.typeSync(path) != FileSystemEntityType.notFound,
    );

/// Whether PipeWire's client library, which libmpv links to, gives this process
/// a thread loop. It is what libmpv asks for first.
bool _canMakePipeWireLoop() {
  final pipeWire = DynamicLibrary.open('libpipewire-0.3.so.0');
  pipeWire.lookupFunction<
    Void Function(Pointer<Void>, Pointer<Void>),
    void Function(Pointer<Void>, Pointer<Void>)
  >('pw_init')(nullptr, nullptr);
  final loop = pipeWire
      .lookupFunction<
        Pointer<Void> Function(Pointer<Void>, Pointer<Void>),
        Pointer<Void> Function(Pointer<Void>, Pointer<Void>)
      >('pw_thread_loop_new')(nullptr, nullptr);
  return loop != nullptr;
}

/// 1.5 seconds of a 440 Hz tone, mono Opus at 12 kbit/s in an Ogg container:
/// what a voice note from a bridged chat is.
const _voiceNote =
    'T2dnUwACAAAAAAAAAACpNo2DAAAAALwiY5cBE09wdXNIZWFkAQE4AYC7AAAAAABPZ2dTAAAA'
    'AAAAAAAAAKk2jYMBAAAAZrZgRAE+T3B1c1RhZ3MNAAAATGF2ZjYzLjE2LjEwMAEAAAAdAAAA'
    'ZW5jb2Rlcj1MYXZjNjMuMjQuMTAwIGxpYm9wdXNPZ2dTAACAuwAAAAAAAKk2jYMCAAAAijx6'
    'zTIeHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHktB'
    'AoIvsDXHV4dTmuX021Blfx0+FbImxCHIw2QAAEisMUQvJGugvQHk9dE08VKzbbkhszzTs197'
    '19BhlEtBAJ5m13BZ91URjkEi59JBOidS6reaAJfqxllTMUtBAp1o+XhciFc1pv4Nib/8/6Em'
    'eVbLNF3KRXAAAEifDDX6VxsJW1RyaQskRvPr4qQN6G0pli2J1t886EtBA5ujF1FfGxw7Q9g2'
    'LYqoG0mT3KMp9awFcAAAAEtBA50naJAZYtyrdRZQ8/1Ahlhg0yNuNIdjjAAAAEib1yO18iHx'
    '21gYD1CvV1YxaZXOK+B/x2AGM+X+QEtBAZ0ngPP3aGy9KxZj0qgd1MIHcL9fRtMkVVegAEtB'
    'BJxNVBbUFGSDYkUEjBwLFwnFaWV/GhaKAAAAAEtBAqCwgP/3Pagi6PvQCJeWIzeJgCID39HE'
    '8GAAAEtBBpxL7XXXUYwuDwfYe2usIbtwIgIKoAAAAAAAAEid7aKM2rUF2GKJBG+3BMCE3PU8'
    '01CFxe+j0RAa4EtBAJ0nPovpsoB+4gt0q+CVvfff5bc/PaS1WFc4yEtBAJztZvyssW4mT+uh'
    'QD3Mt1Esy1IlAwtwWFfEMEtBBZ1pBwHNRiE33Ne6DFe4SnZi0Hwj0YAAAAAAAEsBnO/N0Xkj'
    'uoTYhT7nZo+yw8wxcQIx3SpoM8tegEtBAJ+APmS9aof1AOmeIUcJviImiHt7fhelo5YQoEtB'
    'AZxGgaNsTuRsLCucAYtYY+HqdwMCRuMwW9JEAEtBApxzhsWkOr+KZASeDlRuBU/ktaOi5jlf'
    'GCkAAEiboxJWziIak0XwBoSO4E/hF+HnJKl392Y2ppLCEEsBmxcAp0yMR8JqXqBmyfJanuIG'
    'JXgTmuO5ktftXEiohIFlPwLlbtdci4KCxRloJPGMGYUfh71qTiteoEigudh1ZRxzxyEqzI5B'
    'uyLu/oLdmt7mMqDNQGJEgEidzqIG6nQvAo85FhArr7jm3wvYybij3f/B+el2bkikSE/vdQKH'
    'uGjz90ROHUMWfdAscH6VDJZPasZTwEihAk0aUfJt0e+sTRMYrMQUvTMZSh1c2EyxASqMgEik'
    'SMf/wY2BVAh34miqDLZm3aemZvI5t1J0EIAIQEieTVhQXaBPOUZ9UuMjz2z0PXmEtgRFn6KF'
    'R3dugEsBootMCadOR5SnWUY5ckeczMbW75zaC4fCWmoaDEg47bHccn8sc+VrtFx3AIJt07tr'
    'Ueuwbgo8N6TmyEsBO0LTGLW3xRx/CWcAnlslkm0jT67Yt6FX4NDlEEg5DL5iujmjUsMTemng'
    '3bkAfWhsRdMinCiVyB5agEsBOX2xltVyiWL9tR0u4T2+jzK3KgWm7tSGY7cu+Eg6ynuPdNBp'
    '6XE7wIcAOa+LpTyNO0BN/MpNoal8QEsBOQy+Yro2YIROFPi746z7G/7WHU7MHPjHYeplmEtB'
    'ADma8d6FcJmeIl63NklFMVqe7o6teJb8yvsP6kg5DL5iujduxAlm9oVqtGHfSJyAeEAJ7v8f'
    'iUxYgEtBATm+IdxydnfO72iCm7kzjKvEEoQ8+o3/KUnrAEtBATm+IdxyhLmrDuE/pFWvPOaR'
    'sgxLfEpFsM6AAEg5fbGW1W26j5iLWmn+Q4K6OHFJ59o2r9kZPKcR+Eg4abT0M4HUk8f2N7b+'
    'HukVh8GIbuGoihve2st9CEtBATndLmK6NzRYVowx/zwOSKd7almHRFjtgktiAEg5viHccoWB'
    'x+J5gSJPG6ZS36uvs2W0GN+Pgo2ptEg5viHccoXGHYgGdv9sMDdRW3oVB358XQaEW4jm2Eg5'
    'viHccn7d7TG4mH+dByc21rE4zzh39g3FNYzpn0sBOO2x3HJw73Xu8kU685txiPl5DVTYb3Vg'
    '+SMzwEg53S5iujdkgCpA63NaIPLLnfkYF5rKsPwmsHTFUEtBADm+Idxyfb/QQUSPICqwie82'
    'xYM004yeeaCxOEsBOb4h3HJ/No74z9nAkBLldeYc9ziT4Ts90VW1qk9nZ1MABHgaAQAAAAAA'
    'qTaNgwMAAAAMZRHpGh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eSDl9sZbVcOUfXUgsd1oR'
    'aOQmkFZpcZPYZz60dpc8SDjtsdxycO95iLbPnS2gOtBldkQPVvPXvEmw4s2ASwE5DL5iujdk'
    'rqkhrhfTnEtRJxybdcYGu+u2IxvsS0EAOb4h3HJvo6EQo+4D9Z1iHRTCV02+fTB10tc4SwE5'
    'viHccnGXdj9DOLW1G8+g/JOrLdrxQQuYX0/kSDl9sZbVbbqPmItaaf5Dgro4cUnn2jav2Rk8'
    'pxH4SwEGB2hp1vfHDS4YwpjM0Q33yIYnOMXJbZeemr9/SDjtsdxyeDraYLq4KLQOv4k685xl'
    'cYfKD0zgnYLwSDjtsdxyhY+Balic0UnPPSplEFiRHTRtop01atA4S0EAOb4h3HJwLIugXLB8'
    'rxji7pCdPSMKIQjgH+9QSDm+IdxycSAnyVVDilnk7iQeIx0HFGWeEyQRJM1ES0EAOZrx3oVw'
    'mWhxHuae6eoNRUnsYkXXnLm2rPmQSwE3oydlB3xpVE4J34HIWVsSI0JHDHFuysG2C1BSSDjt'
    'sdxyd6+klpxU4llu6G2l5IKQpSgPrHgEuSWISDm+IdxycZq00oWy8bHp3AlfCvRYIQIYE97u'
    '4fXQSDm+IdxycSxnRrft4o1LZkVfubL5Epo7HowoorxYSDjKgd6FcOL4KeZKehAzE1rXVEoN'
    'Q68gxA6BsyyQSDm+Idxyd8M9Xry49m8VgPLUuN2p0+5g6bBpMwfgSwE5viHccneshVo/cPUe'
    'HJqSjIWYSc8siWZ6pX9HSwE5/odd6jiHIrXErwsEH2Tz2nSZKab1mQwZbNxQS0ECOb4h3HJv'
    'mhhyfXz9+vXrh0qQOekg2ectiAAASDnL/IBrsRGSbAE1kYSJPRD2mT/LqflUiZdiTVuASwE5'
    'qgcENW84GmqLnWdMTS8qwBrbHp8NNOZy0qfGS0EAOO2x3HKET1n6y4Qy0+9xBVkJ9et/QSw7'
    '3yrMSDjtsdxyhieBK874ivsTkgJjiNnNM97CSPefM9zgSwEFipc6Lv/kaTnCJ4biCR+9HUCq'
    'BcLDF8oeRalA';
