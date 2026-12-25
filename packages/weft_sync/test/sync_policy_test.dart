import 'package:test/test.dart';
import 'package:weft_sync/weft_sync.dart';

void main() {
  test('the on-device model stays on the device that downloaded it', () {
    // The laptop that receives this phone's AI settings has no copy of the
    // model and must keep asking its server.
    expect(SyncPolicy.syncsSetting('ai.on_device_model'), isFalse);
    expect(SyncPolicy.syncsSetting('ai.sennit_ai'), isFalse);
    expect(SyncPolicy.syncsSetting('ai.source'), isFalse);
    expect(SyncPolicy.syncsSetting('ai.source.search'), isFalse);
    expect(SyncPolicy.syncsSetting('ai.on_device_mobile_data'), isFalse);
    expect(SyncPolicy.syncsSetting('ai.llm_base_url'), isTrue);
    expect(SyncPolicy.syncsSetting('ai.llm_model'), isTrue);
  });

  test('the last inbox view stays on the device it was left on', () {
    expect(SyncPolicy.syncsSetting('inbox.last_rail'), isFalse);
    expect(SyncPolicy.syncsSetting('inbox.last_quick_filter'), isFalse);
    expect(SyncPolicy.syncsSetting('inbox.last_label'), isFalse);
    expect(SyncPolicy.syncsSetting('inbox.hidden_from_all'), isTrue);
    expect(SyncPolicy.syncsSetting('inbox.keep_archived'), isTrue);
    expect(SyncPolicy.syncsSetting('inbox.ai_chat_hidden'), isTrue);
    expect(SyncPolicy.syncsSetting('inbox.ai_chat_not_on_top'), isTrue);
    expect(SyncPolicy.syncsSetting('companion.conversation'), isFalse);
    expect(SyncPolicy.syncsSetting('rooms.archive_seen'), isFalse);
  });

  test('the to-do list travels one row per entry, the old blob does not', () {
    expect(SyncPolicy.syncsSetting('todo.item.abc'), isTrue);
    expect(SyncPolicy.syncsSetting('todo.ai_enabled'), isTrue);
    expect(SyncPolicy.syncsSetting('todo.ha_entity'), isTrue);
    expect(SyncPolicy.syncsSetting('todo.items'), isFalse);
    expect(SyncPolicy.syncsSetting('ai.todo_excluded.!room:x'), isTrue);
  });

  test(
    'the switch for advanced settings travels, its start value does not',
    () {
      expect(SyncPolicy.syncsSetting('appearance.show_advanced'), isTrue);
      expect(SyncPolicy.syncsSetting('onboarding.advanced_start'), isFalse);
      expect(SyncPolicy.syncsSetting('onboarding.advanced_note'), isFalse);
    },
  );

  test('labels, reactions and accepted requests travel', () {
    expect(SyncPolicy.syncsSetting('labels.by_chat'), isTrue);
    expect(SyncPolicy.syncsSetting('reactions.recent'), isTrue);
    expect(SyncPolicy.syncsSetting('reactions.skin_tone'), isTrue);
    expect(SyncPolicy.syncsSetting('requests.accepted'), isTrue);
  });

  test('snoozed chats travel, one row each', () {
    expect(SyncPolicy.syncsSetting('snooze.!room:example.org'), isTrue);
  });

  test('answers on the Now start tab travel, nothing else of it does', () {
    expect(SyncPolicy.syncsSetting('now.mark.!room:example.org'), isTrue);
    expect(SyncPolicy.syncsSetting('now.anything'), isFalse);
    // The offer to switch "Good to know" on, answered either way.
    expect(SyncPolicy.syncsSetting('ai.feature.good_to_know'), isTrue);
  });

  test('answers to tips travel, what they are chosen by does not', () {
    expect(SyncPolicy.syncsSetting('tips.enabled'), isTrue);
    expect(SyncPolicy.syncsSetting('tips.tip.quietHours'), isTrue);
    expect(SyncPolicy.syncsSetting('tips.star'), isTrue);
    expect(SyncPolicy.syncsSetting('tip_signs.archived'), isFalse);
    expect(SyncPolicy.syncsSetting('attention.last_ms'), isFalse);
    expect(SyncPolicy.syncsSetting('attention.card'), isFalse);
  });
}
