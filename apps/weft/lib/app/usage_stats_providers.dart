import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:plausible_analytics/plausible_analytics.dart';

import '../services/analytics/browser_stats.dart';
import '../services/analytics/daily_count.dart';
import '../services/analytics/do_not_track.dart';
import '../services/analytics/usage_consent.dart';
import '../services/analytics/usage_stats.dart';
import '../services/backup/backup_service.dart' show kSennitVersion;
import '../services/diagnostics/debug_report.dart' show readDeviceFacts;
import 'providers.dart' show clockProvider;
import 'session_providers.dart';
import 'stores.dart';

/// What the user said yes to. Nothing until they do, and nothing in the demo
/// build, which is what store reviewers and screenshots run.
///
/// In Sennit Web there is only the phone's earlier yes, and the browser can
/// say no on top of it: with one of today the phone is counted, and a browser
/// is no more than a window to it.
final usageConsentProvider = Provider<UsageConsent>((ref) {
  ref.watch(settingsRevisionProvider);
  if (kDemoMode || (kRemoteClient && browserStatsOff)) return UsageConsent.none;
  final settings = storesOrNull(ref)?.settings;
  return settings == null ? UsageConsent.none : UsageConsent.of(settings);
});

/// Whether "What stopped you?" may be asked; see [UsageStats.asksWhatStopped].
final asksWhatStoppedProvider = Provider<bool>(
  (ref) => ref.watch(usageConsentProvider) == UsageConsent.earlier,
);

/// The main version number of the system this runs on. None in a browser.
final systemVersionProvider = FutureProvider<int?>(
  (ref) async => kIsWeb
      ? null
      : systemMainVersion(defaultTargetPlatform, (await readDeviceFacts()).os),
);

/// Where events go. Only a release build reaches Plausible: `flutter run` and
/// tests would otherwise count as users. Overridden in tests.
final usageSenderProvider = Provider<UsageSender>(
  (ref) => kReleaseMode
      ? plausibleSender(
          kUsageStatsServer,
          tellsScreenWidth: () =>
              ref.read(usageConsentProvider) == UsageConsent.earlier,
        )
      : _drop,
);

/// Sends to the Plausible at [server]. The question asked now does not name the
/// screen's width, so [tellsScreenWidth] is true for an earlier yes only.
@visibleForTesting
UsageSender plausibleSender(
  String server, {
  required bool Function() tellsScreenWidth,
}) {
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
  return ({required name, required page, required props}) {
    // An event that leaves out the platform leaves out the screen's width too,
    // and the daily count is the versions and nothing else.
    final wide =
        tellsScreenWidth() &&
        props.containsKey('platform') &&
        name != kAppOpenedEvent;
    return kIsWeb
        ? postFromBrowser(
            '$server/api/event',
            browserEvent(
              name: name,
              page: page,
              props: props,
              screenWidth: wide ? _screenWidth : '',
            ),
          )
        : (wide ? plausible : bare).event(name: name, page: page, props: props);
  };
}

/// What the package sends, for a browser: there it would add the address the
/// page was opened at.
@visibleForTesting
Map<String, Object?> browserEvent({
  required String name,
  required String page,
  required Map<String, String> props,
  required String screenWidth,
}) => {
  'domain': kUsageStatsDomain,
  'name': name,
  'url': '${Plausible.appOrigin}$page',
  'interactive': true,
  if (screenWidth.isNotEmpty) 'screen_width': screenWidth,
  if (props.isNotEmpty) 'props': props,
};

Future<void> _drop({
  required String name,
  required String page,
  required Map<String, String> props,
}) async {}

final usageStatsProvider = Provider<UsageStats>((ref) {
  return UsageStats(
    consent: () => platformAsksNotToTrack()
        ? UsageConsent.none
        : ref.read(usageConsentProvider),
    send: ref.watch(usageSenderProvider),
    props: {'app_version': kSennitVersion, 'platform': _platform},
  );
});

/// Null without stores. In Sennit Web the day is kept by the browser: what is
/// in the settings there is the phone's.
final dailyCountProvider = Provider<DailyCount?>((ref) {
  final settings = storesOrNull(ref)?.settings;
  if (settings == null) return null;
  return DailyCount(
    stats: ref.watch(usageStatsProvider),
    day: kIsWeb
        ? (
            read: () => browserCountedDay,
            write: (d) {
              browserCountedDay = d;
              return true;
            },
          )
        : countedDayIn(settings),
    now: () => ref.read(clockProvider)(),
    systemVersion: () async =>
        ref.read(usageConsentProvider) == UsageConsent.current
        ? await ref.read(systemVersionProvider.future)
        : null,
  );
});

String get _screenWidth {
  final view = PlatformDispatcher.instance.implicitView;
  if (view == null) return '';
  return (view.physicalSize.width / view.devicePixelRatio).round().toString();
}

String get _platform => kIsWeb ? 'web' : defaultTargetPlatform.name;
