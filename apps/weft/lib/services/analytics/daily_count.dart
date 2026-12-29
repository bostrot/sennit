import 'package:flutter/foundation.dart';
import 'package:weft_store/weft_store.dart' show SettingsStore, WeftSettings;

import 'usage_stats.dart';

/// Counts this device as one that used Sennit today: "App opened", at most
/// once per calendar day (UTC), with the app version and the system.
///
/// The day is written down before anything is sent, so neither a crash nor an
/// answer that got lost can count a device twice. A day on which the one
/// attempt found no connection is not counted at all.
class DailyCount {
  DailyCount({
    required this.settings,
    required this.stats,
    required this.now,
    required this.systemVersion,
  });

  final SettingsStore settings;
  final UsageStats stats;
  final DateTime Function() now;

  /// The system's main version number, null where it cannot be told.
  final Future<int?> Function() systemVersion;

  /// Sennit is in front.
  Future<void> opened() async {
    if (!stats.allowed()) return;
    final today = now().toUtc().toIso8601String().substring(0, 10);
    final last = settings.getString(WeftSettings.usageCountedDay);
    if (last == today) return;
    settings.setString(WeftSettings.usageCountedDay, today);
    // The clock went back: that day may have been counted already.
    if (last != null && last.compareTo(today) > 0) return;
    stats.appOpened(
      systemVersion: coversSystemVersion(settings)
          ? await systemVersion()
          : null,
    );
  }
}

/// What the question says today. Raise it when a yes is to cover more; an
/// earlier yes keeps covering only what it was given for.
const int kUsageStatsTerms = 2;

/// Whether the yes was given to a text that names the system's version. The
/// first one named the app version and the platform only.
bool coversSystemVersion(SettingsStore settings) =>
    (settings.getInt(WeftSettings.usageStatsTerms) ?? 1) >= 2;

/// Writes an answer down, from the question or from the switch.
void answerUsageStats(SettingsStore settings, {required bool allowed}) {
  settings
    ..setBool(WeftSettings.usageStatsAsked, value: true)
    ..setBool(WeftSettings.usageStats, value: allowed);
  if (allowed) {
    settings.setInt(WeftSettings.usageStatsTerms, kUsageStatsTerms);
  } else {
    settings.remove(WeftSettings.usageStatsTerms);
  }
}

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
