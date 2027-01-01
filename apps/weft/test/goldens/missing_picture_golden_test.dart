import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/bridge_endpoints.dart';
import 'package:weft/app/media_recovery.dart';
import 'package:weft/app/open_in_messenger.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/data/missing_media_source.dart';
import 'package:weft/features/chat/attachment_bubble.dart';
import 'package:weft/services/messenger_link/messenger_link.dart';
import 'package:weft/services/messenger_link/messenger_opener.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_domain/weft_domain.dart';

import '../support/attachment_fixtures.dart';
import '../support/golden_harness.dart';

/// Goldens for a picture the server no longer has, in the shapes pictures
/// come in: what can be loaded, and the button into its own messenger with
/// the line that says how close it gets.
class _Server extends StubChatRepository implements MissingMediaSource {
  @override
  Future<Uint8List?> attachmentBytes(
    String roomId,
    String eventId, {
    bool thumbnail = true,
  }) async => null;

  @override
  Future<MediaAvailability> probeMedia(String roomId, String eventId) async =>
      MediaAvailability.missing;

  @override
  Future<MediaAvailability> useRecoveredMedia(
    String roomId,
    String eventId,
    String mxc,
  ) async => MediaAvailability.missing;
}

MessengerReach _reach(ChatNetwork network) => switch (network) {
  ChatNetwork.telegram => MessengerReach.message,
  ChatNetwork.signal => MessengerReach.chat,
  _ => MessengerReach.app,
};

/// What the bridge would have said, without one.
class _Recovery extends MediaRecovery {
  @override
  Map<String, MediaRecoveryPhase> build() => const {
    r'!room:example.org/$signal': MediaRecoveryPhase.offered,
    r'!room:example.org/$telegram': MediaRecoveryPhase.gone,
    r'!room:example.org/$whatsapp': MediaRecoveryPhase.unavailable,
  };
}

void main() {
  setUpAll(loadGoldenFonts);

  WeftMessage photo(ChatNetwork network, int width, int height) => WeftMessage(
    eventId: '\$${network.name}',
    roomId: '!room:example.org',
    network: network,
    senderId: '@friend:example.org',
    senderName: 'Friend',
    timestamp: DateTime(2026, 6, 4, 12, 30),
    body: 'photo.jpg',
    kind: MessageKind.image,
    isOwn: false,
    mediaWidth: width,
    mediaHeight: height,
  );

  for (final (name, mode, variant) in const [
    ('light', WeftThemeMode.light, weftGoldenBaseline),
    ('dark', WeftThemeMode.dark, weftGoldenBaseline),
    (
      'ar',
      WeftThemeMode.light,
      WeftGoldenVariant(name: 'ar', locale: Locale('ar')),
    ),
  ]) {
    testWidgets('a missing picture, $name', (tester) async {
      await pumpWeft(
        tester,
        ProviderScope(
          overrides: [
            chatRepositoryProvider.overrideWithValue(_Server()),
            mediaRecoveryProvider.overrideWith(_Recovery.new),
            bridgeEndpointsProvider.overrideWith((ref) async => const {}),
            messengerRouteProvider.overrideWith(
              (ref, key) async => MessengerRoute(
                network: key.network,
                links: [MessengerLink(_reach(key.network), null)],
              ),
            ),
          ],
          child: Scaffold(
            body: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                spacing: 16,
                children: [
                  for (final (network, width, height) in const [
                    (ChatNetwork.signal, 4, 3),
                    (ChatNetwork.telegram, 1, 1),
                    (ChatNetwork.whatsapp, 5, 2),
                  ])
                    MediaAttachment(
                      message: photo(network, width, height),
                      own: false,
                    ),
                ],
              ),
            ),
          ),
        ),
        size: const Size(300, 560),
        mode: mode,
        variant: variant,
      );
      await tester.pumpAndSettle();
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('missing_picture_$name.png'),
      );
    });
  }
}
