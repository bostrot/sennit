import 'package:test/test.dart';
import 'package:weft_domain/weft_domain.dart';

void main() {
  test('the bridge wire types share one namespace', () {
    final ns = bridgeSendStatusType.substring(
      0,
      bridgeSendStatusType.lastIndexOf('.'),
    );
    expect(ns, matches(RegExp(r'^com\.[a-z]+$')));
    expect(bridgeSendStatusType, '$ns.message_send_status');
    expect(bridgeRoomFeaturesType, '$ns.room_features');
    expect(bridgeBlockUserType, '$ns.block_user');
    expect(bridgeUserBlockedKey, '$ns.user_blocked');
    expect(bridgeLinkPreviewsKey, '$ns.linkpreviews');
    expect(bridgeThreadNameKey, '$ns.thread.name');
    expect(bridgeReactionShortcodeKey, '$ns.reaction.shortcode');

    final vendor = ns.substring('com.'.length);
    expect(bridgeImageEncryptionKey, '$vendor:image:encryption');
    expect(bridgeProvisioningTypeKey, '${vendor}_bridge_type');
  });
}
