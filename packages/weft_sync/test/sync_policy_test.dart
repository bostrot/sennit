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
  });
}
