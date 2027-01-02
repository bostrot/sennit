import 'package:flutter/foundation.dart';
import 'package:weft_store/weft_store.dart' show SettingsStore, WeftSettings;

import 'usage_consent.dart';
import 'usage_stats.dart';

/// Counts this device as one that used Sennit today: "App opened", at most
/// once per calendar day (UTC), with the app version and the system.
///
/// The day is written down before anything is sent, so neither a crash nor an
/// answer that got lost can count a device twice. A day on which the one
/// attempt found no connection is not counted at all.
class DailyCount {
  DailyCount({
    required this.stats,
    required this.day,
    required this.now,
    required this.systemVersion,
  });

  final UsageStats stats;
  final CountedDay day;
  final DateTime Function() now;

  /// The system's main version number; null where it cannot be told, or where
  /// the yes did not cover it.
  final Future<int?> Function() systemVersion;

  /// Sennit is in front.
  Future<void> opened() async {
    if (stats.consent() == UsageConsent.none) return;
    final today = now().toUtc().toIso8601String().substring(0, 10);
    final last = day.read();
    if (last == today) return;
    // Another copy of the app started at the same moment and was first.
    if (!day.write(today)) return;
    // The clock went back: that day may have been counted already.
    if (last != null && last.compareTo(today) > 0) return;
    stats.appOpened(systemVersion: await systemVersion());
  }
}

/// Where the day of the last count is kept. Writing says whether the day was
/// another one until then.
typedef CountedDay = ({String? Function() read, bool Function(String) write});

/// Kept by the app, wherever there is a database.
CountedDay countedDayIn(SettingsStore settings) => (
  read: () => settings.getString(WeftSettings.usageCountedDay),
  write: (day) => settings.change(WeftSettings.usageCountedDay, day),
);

/// The main version number in what [platform] calls itself: 16 out of
/// "Android 16 (API 36)", 26 out of "iOS 26.2". On Linux it is the kernel's;
/// the distribution stays out of it.
int? systemMainVersion(TargetPlatform platform, String os) {
  int? first(String pattern) =>
      int.tryParse(RegExp(pattern).firstMatch(os)?.group(1) ?? '');
  if (platform != TargetPlatform.windows) return first(r'(\d+)');
  // Windows 11 goes on calling itself 10.0, and in places "Windows 10".
  final build = first(r'Build (\d+)');
  if (build == null) return first(r'Windows (\d+)');
  return build >= 22000 ? 11 : 10;
}
