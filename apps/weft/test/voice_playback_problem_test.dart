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
    test('only where just_audio has a backend', () {
      for (final platform in [
        TargetPlatform.android,
        TargetPlatform.iOS,
        TargetPlatform.macOS,
      ]) {
        expect(
          voicePlaybackSupported(platform: platform, isWeb: false),
          isTrue,
        );
      }
      for (final platform in [
        TargetPlatform.windows,
        TargetPlatform.linux,
        TargetPlatform.fuchsia,
      ]) {
        expect(
          voicePlaybackSupported(platform: platform, isWeb: false),
          isFalse,
        );
      }
      // The web has just_audio_web, whatever the browser's host system.
      expect(
        voicePlaybackSupported(platform: TargetPlatform.windows, isWeb: true),
        isTrue,
      );
    });
  });

  group('VoicePlayer', () {
    tearDown(() => debugDefaultTargetPlatformOverride = null);

    for (final platform in [TargetPlatform.windows, TargetPlatform.linux]) {
      test('on ${platform.name} refuses before downloading anything', () async {
        debugDefaultTargetPlatformOverride = platform;
        final repository = StubChatRepository();
        final container = ProviderContainer(
          overrides: [chatRepositoryProvider.overrideWithValue(repository)],
        );
        addTearDown(container.dispose);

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
        expect(container.read(voicePlayerProvider).eventId, isNull);
      });
    }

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
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            chatRepositoryProvider.overrideWithValue(StubChatRepository()),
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

    testWidgets('on Windows says audio cannot play there, in German', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      await pump(tester, locale: const Locale('de'));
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
