import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/services/notifications/notification_sounds.dart';
import 'package:weft/services/sms/sms_notification_rules.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_notify/weft_notify.dart';

/// What Android's SMS receiver is given to go by while Sennit is closed.
/// `SmsNotificationRulesTest.kt` holds the receiver to these keys.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final now = DateTime.utc(2026, 12, 23, 12);

  const sms = Chat(
    id: 'sms:thread:7',
    title: 'Anna',
    sources: [ChatSource(roomId: 'sms:thread:7', network: ChatNetwork.sms)],
  );
  const merged = Chat(
    id: 'merged-1',
    title: 'Ben',
    sources: [
      ChatSource(roomId: '!r:example.org', network: ChatNetwork.signal),
      ChatSource(roomId: 'sms:thread:8', network: ChatNetwork.sms),
    ],
  );
  const matrix = Chat(
    id: '!m:example.org',
    title: 'Not a text',
    sources: [
      ChatSource(roomId: '!m:example.org', network: ChatNetwork.matrix),
    ],
  );

  Map<String, Object?> rules({
    Iterable<Chat> chats = const [sms, merged, matrix],
    NotificationPolicy? policy,
    bool quietArchived = false,
    NotificationSoundFile? Function(String)? soundFor,
  }) => smsNotificationRules(
    chats: chats,
    policy: policy ?? NotificationPolicy(),
    now: now,
    quietArchived: quietArchived,
    soundFor: soundFor,
    ownNames: () => {'Alex'},
  );

  Map<String, Object?> thread(Map<String, Object?> rules, String id) =>
      (rules['threads']! as Map)[id] as Map<String, Object?>;

  test('lists the SMS legs only, under the chat they belong to', () {
    final written = rules();
    expect((written['threads']! as Map).keys, ['7', '8']);
    expect(thread(written, '7'), {'chat': 'sms:thread:7', 'title': 'Anna'});
    expect(thread(written, '8'), {'chat': 'merged-1', 'title': 'Ben'});
    // Nothing is muted, so nobody needs to know the user's name.
    expect(written, isNot(contains('names')));
    expect(written['showPreviews'], isTrue);
  });

  test('a network turned off holds for numbers not listed yet', () {
    final written = rules(
      policy: NotificationPolicy(disabledNetworks: {ChatNetwork.sms}),
    );
    expect((written['mute']! as Map)['off'], isTrue);
    expect((thread(written, '7')['mute']! as Map)['off'], isTrue);
  });

  test('mutes, hidden previews and the main switch go over', () {
    final until = now.add(const Duration(hours: 1));
    final written = rules(
      policy: NotificationPolicy(
        enabled: false,
        showPreviews: false,
        chats: {
          'sms:thread:7': ChatNotificationOverride(mutedUntil: until),
          'merged-1': const ChatNotificationOverride(silent: true),
        },
      ),
    );
    expect(written['off'], isTrue);
    expect(written['showPreviews'], isFalse);
    expect(
      (thread(written, '7')['mute']! as Map)['until'],
      until.millisecondsSinceEpoch,
    );
    expect(thread(written, '8')['silent'], isTrue);
    expect(written['names'], ['Alex']);
  });

  test('a chat muted on its server is quiet over SMS too', () {
    final written = rules(chats: [merged.copyWith(muted: true)]);
    expect((thread(written, '8')['mute']! as Map)['muted'], isTrue);
  });

  test('archived chats are quiet only while they stay archived', () {
    final chats = [sms.copyWith(archived: true)];
    expect(thread(rules(chats: chats), '7'), isNot(contains('quiet')));
    expect(
      thread(rules(chats: chats, quietArchived: true), '7')['quiet'],
      isTrue,
    );
  });

  test('an iPhone is told what to say instead of a hidden text', () {
    // Android has its own string and gets no such key.
    expect(rules(), isNot(contains('hiddenPreview')));
    final written = smsNotificationRules(
      chats: const [sms],
      policy: NotificationPolicy(showPreviews: false),
      now: now,
      hiddenPreview: 'New message',
    );
    expect(written['showPreviews'], isFalse);
    expect(written['hiddenPreview'], 'New message');
  });

  group('the writer', () {
    const channel = MethodChannel('weft-test/sms-rules');
    late List<MethodCall> calls;

    setUp(() {
      calls = [];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return true;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
    });

    test('writes what changed, once, and nothing after sign-out', () async {
      final writer = SmsNotificationRulesWriter(channel: channel);
      await writer.refresh(rules());
      await writer.refresh(rules());
      expect(calls, hasLength(1));
      final json = (calls.single.arguments as Map)['rules'] as String;
      expect(jsonDecode(json), rules());

      await writer.clear();
      expect((calls.last.arguments as Map)['rules'], isNull);
      await writer.refresh(rules());
      expect(calls, hasLength(3));
    });

    test('says which chats are on screen', () async {
      await SmsNotificationRulesWriter(
        channel: channel,
      ).setOpenChats({'sms:thread:7'});
      expect(calls.single.method, 'setOpenChats');
      expect((calls.single.arguments as Map)['chats'], ['sms:thread:7']);
    });

    test('a platform without the channel is not an error', () async {
      await SmsNotificationRulesWriter(
        channel: const MethodChannel('weft-test/none'),
      ).refresh(rules());
    });
  });
}
