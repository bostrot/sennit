import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/features/chat/attachment_bubble.dart';
import 'package:weft/features/chat/voice_playback_problem.dart';
import 'package:weft/services/audio/voice_player.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import 'support/attachment_fixtures.dart';

/// A play button that cannot play says why, in the reader's language (#268).
void main() {
  WeftMessage audio() => WeftMessage(
    eventId: '\$audio',
    roomId: '!design_room:example.org',
    network: ChatNetwork.matrix,
    senderId: '@anna:example.org',
    senderName: 'Anna',
    timestamp: DateTime(2026, 3, 4, 9, 30),
    kind: MessageKind.audio,
    isOwn: false,
    body: 'voicemail.m4a',
    attachmentUrl: '\$audio',
    durationMs: 125000,
  );

  group('voicePlaybackSupported', () {
    test('everywhere but Fuchsia, Windows and Linux included', () {
      for (final platform in [
        TargetPlatform.android,
        TargetPlatform.iOS,
        TargetPlatform.macOS,
        TargetPlatform.windows,
        TargetPlatform.linux,
      ]) {
        expect(
          voicePlaybackSupported(platform: platform, isWeb: false),
          isTrue,
          reason: platform.name,
        );
      }
      expect(
        voicePlaybackSupported(platform: TargetPlatform.fuchsia, isWeb: false),
        isFalse,
      );
      // The web has just_audio_web, whatever the browser's host system.
      expect(
        voicePlaybackSupported(platform: TargetPlatform.windows, isWeb: true),
        isTrue,
      );
    });
  });

  group('usesDesktopAudioBackend', () {
    test('only Windows and Linux, and never the web', () {
      for (final platform in TargetPlatform.values) {
        expect(
          usesDesktopAudioBackend(platform: platform, isWeb: false),
          platform == TargetPlatform.windows ||
              platform == TargetPlatform.linux,
          reason: platform.name,
        );
      }
      for (final platform in [TargetPlatform.windows, TargetPlatform.linux]) {
        expect(
          usesDesktopAudioBackend(platform: platform, isWeb: true),
          isFalse,
        );
      }
    });
  });

  group('VoicePlayer', () {
    tearDown(() => debugDefaultTargetPlatformOverride = null);

    ProviderContainer containerWith(
      StubChatRepository repository,
      _FakeBackend backend,
    ) {
      final container = ProviderContainer(
        overrides: [
          chatRepositoryProvider.overrideWithValue(repository),
          desktopAudioBackendProvider.overrideWithValue(backend),
        ],
      );
      addTearDown(container.dispose);
      return container;
    }

    for (final platform in [TargetPlatform.windows, TargetPlatform.linux]) {
      test('on ${platform.name} starts the desktop backend and fetches the '
          'note', () async {
        debugDefaultTargetPlatformOverride = platform;
        final repository = StubChatRepository();
        final backend = _FakeBackend(ready: true);
        final container = containerWith(repository, backend);

        // The stub has no bytes, so getting as far as "not downloaded" means
        // the platform was let through to the download.
        await expectLater(
          container.read(voicePlayerProvider.notifier).toggle(audio()),
          throwsA(
            isA<VoicePlaybackException>().having(
              (e) => e.problem,
              'problem',
              VoicePlaybackProblem.notDownloaded,
            ),
          ),
        );
        expect(backend.calls, 1);
        expect(repository.byteCalls, 1);
      });

      test('on ${platform.name} without a backend refuses before '
          'downloading anything', () async {
        debugDefaultTargetPlatformOverride = platform;
        final repository = StubChatRepository();
        final backend = _FakeBackend(ready: false);
        final container = containerWith(repository, backend);

        await expectLater(
          container.read(voicePlayerProvider.notifier).toggle(audio()),
          throwsA(
            isA<VoicePlaybackException>().having(
              (e) => e.problem,
              'problem',
              VoicePlaybackProblem.backendUnavailable,
            ),
          ),
        );
        expect(backend.calls, 1);
        expect(repository.byteCalls, 0);
        expect(container.read(voicePlayerProvider).eventId, isNull);
      });
    }

    for (final platform in [
      TargetPlatform.android,
      TargetPlatform.iOS,
      TargetPlatform.macOS,
    ]) {
      test('on ${platform.name} leaves the desktop backend alone', () async {
        debugDefaultTargetPlatformOverride = platform;
        final backend = _FakeBackend(ready: false);
        final container = containerWith(StubChatRepository(), backend);

        await expectLater(
          container.read(voicePlayerProvider.notifier).toggle(audio()),
          throwsA(
            isA<VoicePlaybackException>().having(
              (e) => e.problem,
              'problem',
              VoicePlaybackProblem.notDownloaded,
            ),
          ),
        );
        expect(backend.calls, 0);
      });
    }

    test('on Fuchsia refuses before downloading anything', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.fuchsia;
      final repository = StubChatRepository();
      final container = containerWith(repository, _FakeBackend(ready: true));

      await expectLater(
        container.read(voicePlayerProvider.notifier).toggle(audio()),
        throwsA(
          isA<VoicePlaybackException>().having(
            (e) => e.problem,
            'problem',
            VoicePlaybackProblem.unsupportedPlatform,
          ),
        ),
      );
      expect(repository.byteCalls, 0);
    });

    test('a note that did not download says so', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final container = ProviderContainer(
        overrides: [
          chatRepositoryProvider.overrideWithValue(StubChatRepository()),
        ],
      );
      addTearDown(container.dispose);

      await expectLater(
        container.read(voicePlayerProvider.notifier).toggle(audio()),
        throwsA(
          isA<VoicePlaybackException>().having(
            (e) => e.problem,
            'problem',
            VoicePlaybackProblem.notDownloaded,
          ),
        ),
      );
      expect(container.read(voicePlayerProvider).loading, isFalse);
    });
  });

  group('voicePlaybackFailureText', () {
    test(
      'words every problem, and anything else as "could not play"',
      () async {
        final l10n = await AppL10n.delegate.load(const Locale('de'));
        expect(
          voicePlaybackFailureText(
            l10n,
            const VoicePlaybackException(
              VoicePlaybackProblem.unsupportedPlatform,
            ),
            platform: TargetPlatform.linux,
          ),
          'Sennit kann unter Linux noch keine Audiodateien abspielen.',
        );
        // Linux without libmpv: what to install, not "cannot".
        expect(
          voicePlaybackFailureText(
            l10n,
            const VoicePlaybackException(
              VoicePlaybackProblem.backendUnavailable,
            ),
            platform: TargetPlatform.linux,
          ),
          l10n.audioPlaybackNeedsLibmpv,
        );
        // Windows ships libmpv, so there is nothing to install.
        expect(
          voicePlaybackFailureText(
            l10n,
            const VoicePlaybackException(
              VoicePlaybackProblem.backendUnavailable,
            ),
            platform: TargetPlatform.windows,
          ),
          'Sennit kann unter Windows noch keine Audiodateien abspielen.',
        );
        expect(
          voicePlaybackFailureText(
            l10n,
            const VoicePlaybackException(VoicePlaybackProblem.notDownloaded),
          ),
          l10n.audioPlaybackNotDownloaded,
        );
        expect(
          voicePlaybackFailureText(
            l10n,
            const VoicePlaybackException(VoicePlaybackProblem.cannotDecode),
          ),
          l10n.audioPlaybackFailed,
        );
        expect(
          voicePlaybackFailureText(l10n, Exception('PlatformException(...)')),
          l10n.audioPlaybackFailed,
        );
      },
    );
  });

  group('the play button', () {
    Future<void> pump(
      WidgetTester tester, {
      required Locale locale,
      Size size = const Size(1280, 800),
      double textScale = 1,
      bool backendReady = true,
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            chatRepositoryProvider.overrideWithValue(StubChatRepository()),
            desktopAudioBackendProvider.overrideWithValue(
              _FakeBackend(ready: backendReady),
            ),
          ],
          child: MaterialApp(
            locale: locale,
            supportedLocales: AppL10n.supportedLocales,
            localizationsDelegates: weftLocalizationsDelegates,
            theme: WeftTheme.build(brightness: Brightness.dark),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(textScale)),
              child: child!,
            ),
            home: Scaffold(
              body: Center(
                child: AttachmentBubble(message: audio(), own: false),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets('on Windows without libmpv says audio cannot play there, '
        'in German', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      await pump(tester, locale: const Locale('de'), backendReady: false);
      await tester.tap(find.byIcon(Icons.play_arrow_rounded));
      await tester.pump();
      expect(
        find.text(
          'Sennit kann unter Windows noch keine Audiodateien abspielen.',
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('on Linux without libmpv says what to install, in Hindi, '
        'on a narrow window at 2×', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      await pump(
        tester,
        locale: const Locale('hi'),
        size: const Size(360, 740),
        textScale: 2,
        backendReady: false,
      );
      await tester.tap(find.byIcon(Icons.play_arrow_rounded));
      await tester.pump();
      expect(
        find.text(
          'ऑडियो चलाने के लिए अपने डिस्ट्रीब्यूशन का libmpv पैकेज इंस्टॉल करें।',
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('on Linux with libmpv gets as far as the download', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      await pump(tester, locale: const Locale('en'));
      await tester.tap(find.byIcon(Icons.play_arrow_rounded));
      await tester.pump();
      expect(
        find.text(
          'Could not download the audio. Check the connection '
          'and try again.',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('libmpv'), findsNothing);
      expect(find.textContaining('can’t play audio'), findsNothing);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets(
      'a failed download is not English in Arabic, on a phone at 2×',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        await pump(
          tester,
          locale: const Locale('ar'),
          size: const Size(360, 740),
          textScale: 2,
        );
        await tester.tap(find.byIcon(Icons.play_arrow_rounded));
        await tester.pump();
        expect(
          find.text('تعذر تنزيل الصوت. تحقق من الاتصال وحاول مجددًا.'),
          findsOneWidget,
        );
        expect(find.textContaining('could not'), findsNothing);
        expect(tester.takeException(), isNull);
        debugDefaultTargetPlatformOverride = null;
      },
    );
  });
}

/// Stands in for libmpv: ready or not, and how often it was asked.
class _FakeBackend implements DesktopAudioBackend {
  _FakeBackend({required this.ready});

  final bool ready;
  int calls = 0;

  @override
  bool ensureReady() {
    calls++;
    return ready;
  }
}
