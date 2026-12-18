import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:weft_domain/weft_domain.dart';

import 'notification_channels.dart';
import 'notification_presentation.dart';
import 'notification_sounds.dart';
import 'push_registration.dart';

/// Whether this platform also keeps a sound per conversation in its own
/// settings, which Sennit can open.
///
/// Android only. A sound *file* the user picks is Sennit's own and works on
/// every platform; see `notification_sounds.dart`.
bool get canChooseChatSound => NotificationPlatform.isAndroid;

/// Opens Android's notification settings for [chat], where its sound is
/// picked. False when there is no such screen to open.
///
/// The conversation hangs off the channel of the network it is sent on, and
/// the launcher shortcut its notifications are posted with — the same two ids
/// `notification_presentation.dart` posts with, or Android opens a page for a
/// conversation that never notifies.
Future<bool> openChatSoundSettings(
  Chat chat, {
  @visibleForTesting
  MethodChannel channel = const MethodChannel('com.bostrot.weft/intents'),
}) async {
  if (!canChooseChatSound) return false;
  final network = chat.sendNetwork ?? chat.networks.firstOrNull;
  if (network == null) return false;
  try {
    final opened = await channel
        .invokeMethod<bool>('openConversationNotificationSettings', {
          'channelId': messageChannelFor(network).id,
          'shortcutId': chatShortcutId(chat.id),
        });
    return opened ?? false;
  } on PlatformException catch (error) {
    debugPrint('weft: sound settings for ${chat.id} did not open: $error');
    return false;
  } on MissingPluginException {
    return false;
  }
}

/// Opens Android's settings for the reactions channel, where a user who wants
/// reactions to make a sound — or to stop showing at all — says so. False when
/// there is no such screen.
Future<bool> openReactionChannelSettings({
  @visibleForTesting
  MethodChannel channel = const MethodChannel('com.bostrot.weft/intents'),
}) async {
  if (!canChooseChatSound) return false;
  try {
    final opened = await channel.invokeMethod<bool>(
      'openConversationNotificationSettings',
      {'channelId': kReactionsChannelId, 'shortcutId': null},
    );
    return opened ?? false;
  } on PlatformException catch (error) {
    debugPrint('weft: reaction channel settings did not open: $error');
    return false;
  } on MissingPluginException {
    return false;
  }
}

/// Makes the Android channels for the sounds in [keep] and deletes the ones
/// for sounds no chat plays any more. Nothing on other platforms.
///
/// A message also makes its channel when it is posted on it, so this is the
/// tidying half: a deleted channel is a sound that is no longer listed in
/// Android's settings.
Future<void> syncSoundChannels({
  required Set<NotificationSoundFile> keep,
  @visibleForTesting AndroidFlutterLocalNotificationsPlugin? android,
}) async {
  if (customSoundSupport != CustomSoundSupport.channel) return;
  try {
    final plugin =
        android ??
        FlutterLocalNotificationsPlugin()
            .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin
            >();
    if (plugin == null) return;
    for (final sound in keep) {
      await plugin.createNotificationChannel(soundChannelFor(sound));
    }
    final ids = {for (final sound in keep) sound.androidChannelId};
    for (final channel in await plugin.getNotificationChannels() ?? const []) {
      if (channel.id.startsWith(kSoundChannelPrefix) &&
          !ids.contains(channel.id)) {
        await plugin.deleteNotificationChannel(channelId: channel.id);
      }
    }
  } on Object catch (error) {
    debugPrint('weft: sound channels not updated: $error');
  }
}
