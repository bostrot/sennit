import 'package:test/test.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_notify/weft_notify.dart';

import 'support/fixtures.dart';

/// The reaction ledger — grouping by message, withdrawal, and folding a
/// reaction into a message sent with it — and how a group renders.
void main() {
  ReactionNotice notice({
    String eventId = r'$r1',
    String target = r'$mine',
    String senderId = '@whatsapp_grace:example.org',
    String senderName = 'Grace',
    String key = '❤️',
    String chatId = '!room:example.org',
    DateTime? at,
  }) => ReactionNotice(
    eventId: eventId,
    roomId: '!room:example.org',
    chatId: chatId,
    targetEventId: target,
    senderId: senderId,
    senderName: senderName,
    key: key,
    timestamp: at ?? now,
    network: ChatNetwork.whatsapp,
    preview: 'See you at eight',
  );

  group('ReactionNotice.fromMessage', () {
    test('reads the target, the key and the preview off a notice', () {
      final message = WeftMessage(
        eventId: r'$r1',
        roomId: '!room:example.org',
        network: ChatNetwork.whatsapp,
        senderId: '@whatsapp_grace:example.org',
        senderName: 'Grace',
        timestamp: now,
        kind: MessageKind.image,
        isOwn: false,
        body: 'beach.jpg',
        reactionKey: '🔥',
        replyToEventId: r'$photo',
      );
      final result = ReactionNotice.fromMessage(message, chat())!;
      expect(result.targetEventId, r'$photo');
      expect(result.key, '🔥');
      expect(result.preview, 'Photo · beach.jpg');
      expect(result.chatId, '!room:example.org');
    });

    test('is null for an ordinary message', () {
      expect(ReactionNotice.fromMessage(msg(), chat()), isNull);
    });

    test('keys a merged contact on the merged chat', () {
      final message = msg(
        roomId: '!sg:example.org',
        reactionKey: '👍',
        replyToEventId: r'$mine',
      );
      expect(
        ReactionNotice.fromMessage(message, mergedChat())!.chatId,
        'merged:contact_1',
      );
    });
  });

  group('grouping', () {
    test('several reactions on one message are one group', () {
      final ledger = ReactionLedger()
        ..add(notice())
        ..add(
          notice(
            eventId: r'$r2',
            senderId: '@signal_anna:example.org',
            senderName: 'Anna',
            key: '👍',
            at: now.add(const Duration(seconds: 5)),
          ),
        );
      final group = ledger.add(
        notice(
          eventId: r'$r3',
          senderId: '@tg_ben:example.org',
          senderName: 'Ben',
          at: now.add(const Duration(seconds: 9)),
        ),
      );
      expect(group.reactions, hasLength(3));
      expect(group.senderNames, ['Ben', 'Anna', 'Grace']);
      expect(group.keys(), '❤️👍');
    });

    test('reactions on different messages are different groups', () {
      final ledger = ReactionLedger()
        ..add(notice())
        ..add(notice(eventId: r'$r2', target: r'$other'));
      expect(ledger.groupFor(r'$mine')!.reactions, hasLength(1));
      expect(ledger.groupFor(r'$other')!.reactions, hasLength(1));
      expect(ledger.groupsIn('!room:example.org'), hasLength(2));
    });

    test('the same reaction twice is recorded once', () {
      final ledger = ReactionLedger()..add(notice());
      expect(ledger.add(notice()).reactions, hasLength(1));
    });

    test('one person with two emoji is one name', () {
      final ledger = ReactionLedger()..add(notice());
      final group = ledger.add(notice(eventId: r'$r2', key: '😂'));
      expect(group.senderNames, ['Grace']);
      expect(group.keys(), '❤️😂');
    });

    test('reading the chat clears its groups and nothing else', () {
      final ledger = ReactionLedger()
        ..add(notice())
        ..add(notice(eventId: r'$r2', target: r'$x', chatId: '!other:x'));
      final cleared = ledger.clearChat('!room:example.org');
      expect(cleared.single.targetEventId, r'$mine');
      expect(ledger.groupFor(r'$mine'), isNull);
      expect(ledger.groupFor(r'$x'), isNotNull);
    });
  });

  group('withdrawal', () {
    test('the only reaction taken back leaves nothing', () {
      final ledger = ReactionLedger()..add(notice());
      final result = ledger.withdraw(r'$r1')!;
      expect(result.targetEventId, r'$mine');
      expect(result.remaining, isNull);
      expect(ledger.groupFor(r'$mine'), isNull);
    });

    test('one of several taken back leaves the rest', () {
      final ledger = ReactionLedger()
        ..add(notice())
        ..add(
          notice(
            eventId: r'$r2',
            senderId: '@signal_anna:example.org',
            senderName: 'Anna',
          ),
        );
      final result = ledger.withdraw(r'$r1')!;
      expect(result.remaining!.senderNames, ['Anna']);
    });

    test('a redaction of anything else is not a withdrawal', () {
      final ledger = ReactionLedger()..add(notice());
      expect(ledger.withdraw(r'$some_message'), isNull);
      expect(ledger.groupFor(r'$mine'), isNotNull);
    });
  });

  group('a reaction and a message together', () {
    test('a reaction just after a message joins it', () {
      final ledger = ReactionLedger()
        ..noteMessage(
          chatId: '!room:example.org',
          senderId: '@whatsapp_grace:example.org',
          at: now,
        );
      expect(
        ledger.joinsMessage(notice(at: now.add(const Duration(seconds: 20)))),
        isTrue,
      );
    });

    test('another sender, another chat or a long gap stands alone', () {
      final ledger = ReactionLedger()
        ..noteMessage(
          chatId: '!room:example.org',
          senderId: '@whatsapp_grace:example.org',
          at: now,
        );
      expect(
        ledger.joinsMessage(notice(senderId: '@signal_anna:example.org')),
        isFalse,
      );
      expect(ledger.joinsMessage(notice(chatId: '!other:x')), isFalse);
      expect(
        ledger.joinsMessage(
          notice(
            at: now.add(kReactionMergeWindow + const Duration(seconds: 1)),
          ),
        ),
        isFalse,
      );
    });

    test('a message just after a reaction takes it out of its row', () {
      final ledger = ReactionLedger()
        ..add(notice())
        ..add(
          notice(
            eventId: r'$r2',
            senderId: '@signal_anna:example.org',
            senderName: 'Anna',
          ),
        );
      final taken = ledger.takeFor(
        chatId: '!room:example.org',
        senderId: '@whatsapp_grace:example.org',
        at: now.add(const Duration(seconds: 30)),
      );
      expect(taken.single.eventId, r'$r1');
      expect(ledger.groupFor(r'$mine')!.senderNames, ['Anna']);
    });

    test('taking the last reaction removes the group', () {
      final ledger = ReactionLedger()..add(notice());
      ledger.takeFor(
        chatId: '!room:example.org',
        senderId: '@whatsapp_grace:example.org',
        at: now,
      );
      expect(ledger.groupFor(r'$mine'), isNull);
    });
  });

  group('rendering', () {
    test('one reaction names its sender, emoji and message', () {
      final content = reactionNotificationContent(
        group: ReactionGroup([notice()]),
        chat: chat(),
        policy: NotificationPolicy(),
      );
      expect(content.body, 'Grace reacted ❤️ to “See you at eight”');
      expect(content.title, 'Grace');
      expect(content.groupKey, '!room:example.org');
      expect(content.deepLink, 'weft://chat/!room%3Aexample.org?event=%24mine');
    });

    test('several people read as one name and a count', () {
      final group = ReactionGroup([
        notice(),
        notice(eventId: r'$r2', senderId: '@a:x', senderName: 'Anna'),
        notice(eventId: r'$r3', senderId: '@b:x', senderName: 'Ben'),
      ]);
      final content = reactionNotificationContent(
        group: group,
        chat: chat(isGroup: true, title: 'Family'),
        policy: NotificationPolicy(),
      );
      expect(content.body, 'Ben and 2 others reacted ❤️ to “See you at eight”');
      expect(content.title, 'Family');
    });

    test('previews off hide the emoji and the message', () {
      final group = ReactionGroup([
        notice(),
        notice(eventId: r'$r2', senderId: '@a:x', senderName: 'Anna'),
      ]);
      final content = reactionNotificationContent(
        group: group,
        chat: chat(),
        policy: NotificationPolicy(showPreviews: false),
      );
      expect(content.body, 'Anna and 1 other reacted to your message');
      expect(content.body, isNot(contains('See you')));
      expect(content.body, isNot(contains('❤️')));
    });

    test('a long message is cut short in the preview', () {
      final message = msg(
        body: 'word ' * 60,
        reactionKey: '👍',
        replyToEventId: r'$mine',
      );
      final preview = ReactionNotice.fromMessage(message, chat())!.preview;
      expect(preview.length, lessThanOrEqualTo(kMaxReactionPreviewLength + 1));
      expect(preview, endsWith('…'));
    });

    test('the link parses back to the chat and the message', () {
      final link = Uri.parse(reactionNotificationLink('merged:c 1', r'$e:x'));
      expect(link.pathSegments.single, 'merged:c 1');
      expect(link.queryParameters['event'], r'$e:x');
    });
  });
}
