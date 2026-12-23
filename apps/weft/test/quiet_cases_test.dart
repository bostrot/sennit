import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:weft/services/notifications/notification_share.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_notify/weft_notify.dart';

/// Quiet hours and the main switch, by the cases the iOS notification service
/// extension is tested with (`PushQuietTests.swift`): what the running app does
/// with a message, and that the extension is handed what it needs to do the
/// same while the app is closed.
void main() {
  final cases =
      (jsonDecode(
                File(
                  'ios/NotificationService/Tests/NotificationCoreTests/'
                  'quiet_cases.json',
                ).readAsStringSync(),
              )
              as List)
          .cast<Map<String, Object?>>();

  const chat = Chat(
    id: '!r:example.org',
    title: 'Forum',
    isGroup: true,
    sources: [
      ChatSource(roomId: '!r:example.org', network: ChatNetwork.matrix),
    ],
  );

  for (final item in cases) {
    final now = DateTime.parse(item['at']! as String);
    final offset = Duration(minutes: item['offset']! as int);
    final quiet = item['quiet'] as Map<String, Object?>?;
    final mentioned = item['mentioned']! as bool;
    final policy = NotificationPolicy(
      enabled: item['off'] != true,
      quietHours: quiet == null
          ? null
          : QuietHours(
              startMinute: quiet['start']! as int,
              endMinute: quiet['end']! as int,
              // Set in another season and another place.
              offsetMinutes: 600,
              allowMentions: quiet['mentions']! as bool,
              deliverSilently: quiet['silent']! as bool,
            ),
      chats: {
        chat.id: ChatNotificationOverride(
          muted: item['muted'] == true,
          bypassQuietHours: item['bypassQuiet'] == true,
        ),
      },
    );

    test('${item['name']}: ${item['result']}', () {
      final decision = evaluateNotification(
        message: WeftMessage(
          eventId: r'$e',
          roomId: chat.id,
          senderId: '@them:example.org',
          senderName: 'Sam',
          timestamp: now,
          network: ChatNetwork.matrix,
          kind: MessageKind.text,
          isOwn: false,
          body: mentioned ? 'Mia, can you look?' : 'done',
        ),
        chat: chat,
        policy: policy.onClock(offset),
        now: now,
        lastReadAt: null,
        ownUserIds: {'@me:example.org'},
        ownDisplayNames: {'Mia'},
      );
      expect(switch (decision) {
        _ when decision.suppression != null => 'nothing',
        _ when decision is SilentDecision => 'silent',
        _ => 'alert',
      }, item['result']);

      final share = notificationShareDirectory(
        chats: [chat],
        showPreviews: true,
        words: WeftNotifyStrings.english,
        quiet: DeviceQuiet.of(policy),
        bypassesQuiet: (id) => policy.overrideFor(id).bypassQuietHours,
        ownNames: () => {'Mia'},
      );
      expect(share['off'], item['off']);
      expect(share['quiet'], quiet);
      expect(
        ((share['rooms']! as Map)[chat.id] as Map)['bypassQuiet'],
        item['bypassQuiet'],
      );
      expect(
        share['names'],
        item['off'] != true && quiet?['mentions'] == true ? ['Mia'] : null,
      );
    });
  }
}
