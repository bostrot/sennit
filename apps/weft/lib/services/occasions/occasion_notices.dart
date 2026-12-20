import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;
import 'package:weft_domain/weft_domain.dart';

import '../../app/localisation.dart';
import '../notifications/notification_presentation.dart';

/// Channel for birthday and holiday greetings: "Birthday: Anna, greeting
/// ready". Its own, so they can be turned down without touching messages.
const String kGreetingsChannelId = 'weft.greetings';

/// One occasion notification. With [at] it is queued for later; without, it
/// shows now.
@immutable
class OccasionNotice {
  const OccasionNotice({
    required this.id,
    required this.chatId,
    required this.title,
    required this.body,
    this.at,
  });

  final int id;
  final String chatId;
  final String title;
  final String body;
  final DateTime? at;

  /// A tap opens the chat, where the greeting waits in the composer.
  NotificationPayload get payload => NotificationPayload(
    link: 'weft://chat/${Uri.encodeComponent(chatId)}',
    chatId: chatId,
    roomId: '',
    eventId: '',
    network: ChatNetwork.unknown,
  );
}

/// Where occasion notifications go. A fake of it tests the service.
abstract interface class OccasionNotices {
  Future<void> show(OccasionNotice notice);
  Future<void> schedule(OccasionNotice notice);
  Future<void> cancel(int id);
}

/// [OccasionNotices] over `flutter_local_notifications`, scheduling the way
/// reply reminders do: with the OS where it can, and on Linux with a timer
/// while Sennit runs.
class LocalOccasionNotices implements OccasionNotices {
  LocalOccasionNotices({FlutterLocalNotificationsPlugin? plugin})
    : _plugin = plugin ?? FlutterLocalNotificationsPlugin();

  final FlutterLocalNotificationsPlugin _plugin;
  final Map<int, Timer> _timers = {};
  static var _tzReady = false;

  static bool get _osSchedules =>
      !kIsWeb && defaultTargetPlatform != TargetPlatform.linux;

  @override
  Future<void> show(OccasionNotice notice) async {
    _timers.remove(notice.id)?.cancel();
    await _plugin.show(
      id: notice.id,
      title: notice.title,
      body: notice.body,
      notificationDetails: _details(),
      payload: notice.payload.encode(),
    );
  }

  @override
  Future<void> schedule(OccasionNotice notice) async {
    final at = notice.at;
    if (at == null) return show(notice);
    if (!_osSchedules) {
      _timers.remove(notice.id)?.cancel();
      final delay = at.difference(clock.now());
      _timers[notice.id] = Timer(
        delay.isNegative ? Duration.zero : delay,
        () => unawaited(show(notice)),
      );
      return;
    }
    if (!_tzReady) {
      tzdata.initializeTimeZones();
      _tzReady = true;
    }
    await _plugin.zonedSchedule(
      id: notice.id,
      title: notice.title,
      body: notice.body,
      scheduledDate: tz.TZDateTime.from(at.toUtc(), tz.UTC),
      notificationDetails: _details(),
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      payload: notice.payload.encode(),
    );
  }

  @override
  Future<void> cancel(int id) async {
    _timers.remove(id)?.cancel();
    await _plugin.cancel(id: id);
  }

  static NotificationDetails _details() {
    final l10n = weftPlatformL10n();
    return NotificationDetails(
      android: AndroidNotificationDetails(
        kGreetingsChannelId,
        l10n.notificationChannelGreetings,
        channelDescription: l10n.notificationChannelGreetingsDescription,
        category: AndroidNotificationCategory.reminder,
        groupKey: kGreetingsChannelId,
      ),
      iOS: const DarwinNotificationDetails(
        threadIdentifier: kGreetingsChannelId,
      ),
      macOS: const DarwinNotificationDetails(
        threadIdentifier: kGreetingsChannelId,
      ),
    );
  }
}
