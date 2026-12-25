import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

/// Channel for "WhatsApp is signed out". Its own, so it can be turned down
/// without touching messages.
const String kSignInChannelId = 'weft.sign_in';

/// What is said about sign-ins, in the app's language.
@immutable
class SignInWords {
  const SignInWords({
    required this.lost,
    required this.phoneAway,
    required this.sessionTitle,
    required this.sessionBody,
    required this.channel,
    required this.channelDescription,
  });

  /// That a network is signed out; with an account, which one of several.
  final ({String title, String body}) Function(String network, String? account)
  lost;

  /// That a network signs out soon, because its app on the phone has not been
  /// opened for long.
  final ({String title, String body}) Function(String network, String? account)
  phoneAway;

  /// That Sennit itself was signed out.
  final String sessionTitle;
  final String sessionBody;

  /// The Android channel, as the system's settings list it.
  final String channel;
  final String channelDescription;
}

/// One notification about a sign-in. With [at] it is queued for later;
/// without, it shows now.
@immutable
class SignInNotice {
  const SignInNotice({
    required this.id,
    required this.title,
    required this.body,
    this.link = '',
    this.silent = false,
    this.at,
  });

  final int id;
  final String title;
  final String body;

  /// Where a tap leads; empty just opens Sennit.
  final String link;
  final bool silent;
  final DateTime? at;
}

/// Where notifications about sign-ins go. A fake of it tests the service.
abstract interface class SignInNotices {
  Future<void> show(SignInNotice notice);
  Future<void> cancel(int id);
}

/// [SignInNotices] over `flutter_local_notifications`: queued with the OS
/// where it can, and on Linux with a timer while Sennit runs.
class LocalSignInNotices implements SignInNotices {
  LocalSignInNotices({
    required SignInWords Function() words,
    FlutterLocalNotificationsPlugin? plugin,
  }) : _words = words,
       _plugin = plugin ?? FlutterLocalNotificationsPlugin();

  final SignInWords Function() _words;
  final FlutterLocalNotificationsPlugin _plugin;
  final Map<int, Timer> _timers = {};
  static var _tzReady = false;

  @override
  Future<void> show(SignInNotice notice) async {
    _timers.remove(notice.id)?.cancel();
    final at = notice.at;
    if (at == null) return _post(notice);
    if (kIsWeb || defaultTargetPlatform == TargetPlatform.linux) {
      final delay = at.difference(clock.now());
      _timers[notice.id] = Timer(
        delay.isNegative ? Duration.zero : delay,
        () => unawaited(_post(notice)),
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
      notificationDetails: _details(notice),
      androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      payload: notice.link,
    );
  }

  Future<void> _post(SignInNotice notice) => _plugin.show(
    id: notice.id,
    title: notice.title,
    body: notice.body,
    notificationDetails: _details(notice),
    payload: notice.link,
  );

  @override
  Future<void> cancel(int id) async {
    _timers.remove(id)?.cancel();
    await _plugin.cancel(id: id);
  }

  NotificationDetails _details(SignInNotice notice) {
    final words = _words();
    final silent = notice.silent;
    final apple = DarwinNotificationDetails(
      threadIdentifier: kSignInChannelId,
      presentSound: !silent,
      interruptionLevel: silent ? InterruptionLevel.passive : null,
    );
    return NotificationDetails(
      android: AndroidNotificationDetails(
        kSignInChannelId,
        words.channel,
        channelDescription: words.channelDescription,
        category: AndroidNotificationCategory.status,
        silent: silent,
        // Opens to the whole text; one line of it shows otherwise.
        styleInformation: BigTextStyleInformation(notice.body),
        // Said once, however often it is posted again.
        onlyAlertOnce: true,
      ),
      iOS: apple,
      macOS: apple,
    );
  }
}
