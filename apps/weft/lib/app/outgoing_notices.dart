import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'localisation.dart';

/// The channel of notifications about messages that wait for the user.
const String kOutgoingChannelId = 'weft.outgoing';

/// Opens the list of scheduled messages, from a notification or a link.
const String kScheduledLink = 'weft://scheduled';

const int _askId = 0x3c0de002;
const int _notSentId = 0x3c0de003;

/// Tells the user that something waits for them. Neither says to whom or
/// what: a notification is read by whoever picks up the phone.
abstract interface class OutgoingNotices {
  /// The program called [client] wants to write to somebody.
  Future<void> asks(String client);

  /// Nothing waits any more.
  Future<void> answered();

  /// A scheduled message did not go out.
  Future<void> notSent();
}

/// [OutgoingNotices] over `flutter_local_notifications`.
class LocalOutgoingNotices implements OutgoingNotices {
  LocalOutgoingNotices({FlutterLocalNotificationsPlugin? plugin})
    : _plugin = plugin ?? FlutterLocalNotificationsPlugin();

  final FlutterLocalNotificationsPlugin _plugin;

  @override
  Future<void> asks(String client) {
    final l10n = weftPlatformL10n();
    return _show(
      _askId,
      l10n.outgoingAskNoticeTitle(client),
      l10n.outgoingAskNoticeBody,
    );
  }

  @override
  Future<void> answered() => _quietly(() => _plugin.cancel(id: _askId));

  @override
  Future<void> notSent() {
    final l10n = weftPlatformL10n();
    return _show(
      _notSentId,
      l10n.scheduledNotSentNoticeTitle,
      l10n.scheduledNotSentNoticeBody,
    );
  }

  Future<void> _show(int id, String title, String body) => _quietly(
    () => _plugin.show(
      id: id,
      title: title,
      body: body,
      notificationDetails: _details(),
      payload: kScheduledLink,
    ),
  );

  /// Without permission, or without a plugin, the list in the app still says
  /// it.
  static Future<void> _quietly(Future<void> Function() act) async {
    try {
      await act();
    } on Object catch (error) {
      debugPrint('weft: a notice was not shown (${error.runtimeType})');
    }
  }

  static NotificationDetails _details() {
    final l10n = weftPlatformL10n();
    return NotificationDetails(
      android: AndroidNotificationDetails(
        kOutgoingChannelId,
        l10n.notificationChannelOutgoing,
        channelDescription: l10n.notificationChannelOutgoingDescription,
        importance: Importance.high,
        priority: Priority.high,
        category: AndroidNotificationCategory.reminder,
      ),
      iOS: const DarwinNotificationDetails(
        threadIdentifier: kOutgoingChannelId,
      ),
      macOS: const DarwinNotificationDetails(
        threadIdentifier: kOutgoingChannelId,
      ),
    );
  }
}

/// A seam for tests, which have no notifications.
final outgoingNoticesProvider = Provider<OutgoingNotices>(
  (ref) => LocalOutgoingNotices(),
);
