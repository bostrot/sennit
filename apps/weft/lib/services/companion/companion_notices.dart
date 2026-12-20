import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import '../../app/localisation.dart';

/// The companion's notification channel: its own, so it can be turned down
/// without touching messages.
const String kCompanionChannelId = 'weft.companion';

/// The one notification id the companion uses: it never has more than one
/// message waiting.
const int kCompanionNoticeId = 0x3c0de001;

/// Opens the companion's chat, from its notification or a link.
const String kCompanionLink = 'weft://companion';

/// One companion notification. With [at] it is queued for later.
@immutable
class CompanionNotice {
  const CompanionNotice({required this.title, required this.body, this.at});

  final String title;
  final String body;
  final DateTime? at;
}

/// Where the companion's notifications go. A fake of it tests the service.
abstract interface class CompanionNotices {
  Future<void> show(CompanionNotice notice);
  Future<void> schedule(CompanionNotice notice);
  Future<void> cancel();
}

/// [CompanionNotices] over `flutter_local_notifications`: queued with the
/// OS, so a message prepared while Sennit ran arrives at its time with
/// Sennit closed; on Linux, with a timer while Sennit runs.
class LocalCompanionNotices implements CompanionNotices {
  LocalCompanionNotices({FlutterLocalNotificationsPlugin? plugin})
    : _plugin = plugin ?? FlutterLocalNotificationsPlugin();

  final FlutterLocalNotificationsPlugin _plugin;
  Timer? _timer;
  static var _tzReady = false;

  static bool get _osSchedules =>
      !kIsWeb && defaultTargetPlatform != TargetPlatform.linux;

  @override
  Future<void> show(CompanionNotice notice) async {
    _timer?.cancel();
    await _plugin.show(
      id: kCompanionNoticeId,
      title: notice.title,
      body: notice.body,
      notificationDetails: _details(),
      payload: kCompanionLink,
    );
  }

  @override
  Future<void> schedule(CompanionNotice notice) async {
    final at = notice.at;
    if (at == null) return show(notice);
    if (!_osSchedules) {
      _timer?.cancel();
      final delay = at.difference(clock.now());
      _timer = Timer(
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
      id: kCompanionNoticeId,
      title: notice.title,
      body: notice.body,
      scheduledDate: tz.TZDateTime.from(at.toUtc(), tz.UTC),
      notificationDetails: _details(),
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      payload: kCompanionLink,
    );
  }

  @override
  Future<void> cancel() async {
    _timer?.cancel();
    _timer = null;
    await _plugin.cancel(id: kCompanionNoticeId);
  }

  static NotificationDetails _details() {
    final l10n = weftPlatformL10n();
    return NotificationDetails(
      android: AndroidNotificationDetails(
        kCompanionChannelId,
        l10n.notificationChannelCompanion,
        channelDescription: l10n.notificationChannelCompanionDescription,
        category: AndroidNotificationCategory.message,
        groupKey: kCompanionChannelId,
      ),
      iOS: const DarwinNotificationDetails(
        threadIdentifier: kCompanionChannelId,
      ),
      macOS: const DarwinNotificationDetails(
        threadIdentifier: kCompanionChannelId,
      ),
    );
  }
}
