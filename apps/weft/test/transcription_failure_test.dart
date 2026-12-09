/// A voice message whose transcription failed says so on its bubble, with a
/// retry — an automatic transcription that went wrong used to leave the
/// bubble looking as if nothing had been tried.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/localisation.dart';
import 'package:weft/features/chat/attachment_bubble.dart';
import 'package:weft_domain/weft_domain.dart';

import 'support/golden_harness.dart';

void main() {
  final en = lookupAppL10n(const Locale('en'));
  final voice = WeftMessage(
    eventId: r'$v1',
    roomId: '!room:example.org',
    network: ChatNetwork.telegram,
    senderId: '@ana:example.org',
    senderName: 'Ana',
    timestamp: DateTime.utc(2026, 12, 9, 12),
    kind: MessageKind.voice,
    isOwn: false,
    body: 'Voice message',
  );

  Future<void> pump(
    WidgetTester tester, {
    String? error,
    bool transcribing = false,
    VoidCallback? onTranscribe,
  }) => pumpWeft(
    tester,
    Material(
      child: Center(
        child: AttachmentTranscript(
          message: voice,
          own: false,
          transcribing: transcribing,
          onTranscribe: onTranscribe,
          transcriptionError: error,
        ),
      ),
    ),
    size: const Size(400, 200),
    // A spinner never settles.
    settle: !transcribing,
  );

  testWidgets('a failure shows a short line and a retry', (tester) async {
    var retried = 0;
    await pump(
      tester,
      error: 'The transcription endpoint refused the request',
      onTranscribe: () => retried++,
    );

    expect(find.text(en.attachmentTranscriptionFailed), findsOneWidget);
    expect(find.text(en.attachmentTranscribe), findsNothing);
    // The server's words are there for whoever wants them.
    expect(
      find.byTooltip('The transcription endpoint refused the request'),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('transcription-retry')));
    expect(retried, 1);
  });

  testWidgets('without a failure the Transcribe action is offered', (
    tester,
  ) async {
    await pump(tester, onTranscribe: () {});
    expect(find.text(en.attachmentTranscribe), findsOneWidget);
    expect(find.text(en.attachmentTranscriptionFailed), findsNothing);
  });

  testWidgets('a running transcription shows progress, not the failure', (
    tester,
  ) async {
    await pump(
      tester,
      error: 'offline',
      transcribing: true,
      onTranscribe: () {},
    );
    expect(find.text(en.attachmentTranscribing), findsOneWidget);
    expect(find.text(en.attachmentTranscriptionFailed), findsNothing);
  });
}
