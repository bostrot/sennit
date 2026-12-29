import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:plausible_analytics/plausible_analytics.dart';
import 'package:weft_store/weft_store.dart' show WeftSettings;

import '../services/analytics/browser_stats_off.dart';
import '../services/analytics/daily_count.dart';
import '../services/analytics/do_not_track.dart';
import '../services/analytics/usage_stats.dart';
import '../services/backup/backup_service.dart' show kSennitVersion;
import '../services/diagnostics/debug_report.dart' show readDeviceFacts;
import 'providers.dart' show clockProvider;
import 'session_providers.dart';
import 'stores.dart';

/// Whether the user said yes to anonymous usage statistics. Off until they
/// do, and off in the demo build, which is what store reviewers and
/// screenshots run.
///
/// In Sennit Web the answer is the phone's, and the browser can only say no
/// on top of it.
final usageStatsEnabledProvider = Provider<bool>((ref) {
  ref.watch(settingsRevisionProvider);
  if (kDemoMode || (kRemoteClient && browserStatsOff)) return false;
  return storesOrNull(ref)?.settings.getBool(WeftSettings.usageStats) ?? false;
});

/// Where events go. Only a release build reaches Plausible: `flutter run` and
/// tests would otherwise count as users. Overridden in tests.
final usageSenderProvider = Provider<UsageSender>(
  (ref) => kReleaseMode ? plausibleSender(kUsageStatsServer) : _drop,
);

/// Sends to the Plausible at [server].
@visibleForTesting
UsageSender plausibleSender(String server) {
  // Left to itself the package names the exact build of the system, which
  // nobody was told about.
  final userAgent =
      'Mozilla/5.0 (${defaultTargetPlatform.name}; rv:53.0) '
      'Gecko/20100101 Chrome/53.0';
  final plausible = Plausible(
    server,
    kUsageStatsDomain,
    userAgent: userAgent,
    // Logical pixels, from which Plausible tells phone, tablet and desktop.
    screenWidth: _screenWidth,
  );
  final bare = Plausible(server, kUsageStatsDomain, userAgent: userAgent);
  // An event that leaves out the platform leaves out the screen's width too,
  // and the daily count is the versions and nothing else.
  return ({required name, required page, required props}) =>
      (props.containsKey('platform') && name != kAppOpenedEvent
              ? plausible
              : bare)
          .event(name: name, page: page, props: props);
}

Future<void> _drop({
  required String name,
  required String page,
  required Map<String, String> props,
}) async {}

final usageStatsProvider = Provider<UsageStats>((ref) {
  return UsageStats(
    allowed: () =>
        ref.read(usageStatsEnabledProvider) && !platformAsksNotToTrack(),
    send: ref.watch(usageSenderProvider),
    props: {'app_version': kSennitVersion, 'platform': _platform},
  );
});

/// Null without stores, and in Sennit Web: there the phone is the device that
/// is counted, and a browser cannot send anything without the address of the
/// page, which is the phone's.
final dailyCountProvider = Provider<DailyCount?>((ref) {
  final settings = storesOrNull(ref)?.settings;
  if (settings == null || kIsWeb) return null;
  return DailyCount(
    settings: settings,
    stats: ref.watch(usageStatsProvider),
    now: () => ref.read(clockProvider)(),
    systemVersion: () async =>
        systemMainVersion(defaultTargetPlatform, (await readDeviceFacts()).os),
  );
});

String get _screenWidth {
  final view = PlatformDispatcher.instance.implicitView;
  if (view == null) return '';
  return (view.physicalSize.width / view.devicePixelRatio).round().toString();
}

String get _platform => kIsWeb ? 'web' : defaultTargetPlatform.name;
