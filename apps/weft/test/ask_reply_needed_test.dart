import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:weft/app/providers.dart';
import 'package:weft/app/reply_reminder_providers.dart';
import 'package:weft/app/stores.dart';
import 'package:weft/services/ai/reply_needed.dart';
import 'package:weft_ai/testing.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart';
import 'package:weft_store/weft_store.dart';

import 'support/now_fixtures.dart';

/// Which messages of a chat the reply check asks the model about.
void main() {
  WeftMessage message(int minutesAgo, String body, {bool encrypted = false}) =>
      WeftMessage(
        eventId: '\$m$minutesAgo',
        roomId: 'long',
        network: ChatNetwork.signal,
        senderId: '@sam:example.org',
        senderName: 'Sam',
        timestamp: nowClock.subtract(Duration(minutes: minutesAgo)),
        kind: MessageKind.text,
        isOwn: false,
        body: body,
        encrypted: encrypted,
      );

  Future<(ReplyVerdict?, List<String>)> ask(List<WeftMessage> history) async {
    final stores = WeftStores.inMemory();
    addTearDown(stores.dispose);
    stores.settings
      ..setString(WeftSettings.aiSource, 'server')
      ..setString(WeftSettings.llmBaseUrl, 'http://llm.test/v1')
      ..setString(WeftSettings.llmModel, 'small');
    final chat = Chat(
      id: 'long',
      title: 'Sam',
      sources: const [ChatSource(roomId: 'long', network: ChatNetwork.signal)],
      lastMessage: history.first,
      unreadCount: 1,
    );
    final repository = _OpenedRepository([chat])
      ..history[chat.id] = history.skip(1).toList();
    final model = FakeLlmClient(
      respond: (_) => FakeLlmReply.text('{"reply": true}'),
    );
    final container = ProviderContainer(
      overrides: [
        chatRepositoryProvider.overrideWithValue(repository),
        storesProvider.overrideWithValue(stores),
        replyReminderAiClientProvider.overrideWithValue(model),
      ],
    );
    addTearDown(container.dispose);
    final asked = Provider((ref) => askReplyNeeded(ref, chat));
    final verdict = await container.read(asked);
    return (
      verdict,
      [for (final r in model.requests) jsonEncode(r.body['messages'])],
    );
  }

  test('the newest messages, oldest of them first', () async {
    final (verdict, sent) = await ask([
      for (var i = 0; i < 40; i++) message(i, 'line-$i.'),
    ]);
    expect(verdict?.needsReply, isTrue);
    final prompt = sent.single;
    final order = [
      for (var i = kReplyCheckMessages - 1; i >= 0; i--)
        prompt.indexOf('line-$i.'),
    ];
    expect(order, everyElement(isNonNegative));
    expect(order, [...order]..sort());
    expect(prompt, isNot(contains('line-$kReplyCheckMessages.')));
    expect(prompt, isNot(contains('line-39.')));
  });

  test('nothing of a chat with an encrypted message among them', () async {
    final (verdict, sent) = await ask([
      for (var i = 0; i < 40; i++) message(i, 'line-$i.', encrypted: i == 2),
    ]);
    expect(verdict, isNull);
    expect(sent, isEmpty);
  });
}

/// Opens a chat with what the device has of it already loaded, as the real
/// one does.
class _OpenedRepository extends NowChatRepository {
  _OpenedRepository(super.chats);

  @override
  Future<MergedTimeline> timelineFor(String chatId) async {
    final timeline = await super.timelineFor(chatId);
    await timeline.loadMore(count: 100);
    return timeline;
  }
}
