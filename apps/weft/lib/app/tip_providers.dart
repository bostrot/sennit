import 'package:clock/clock.dart' show clock;
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_notify/weft_notify.dart';
import 'package:weft_store/weft_store.dart';

import '../services/billing/entitlements.dart';
import '../services/sync/matrix_sync_channel.dart';
import '../services/tips/tip.dart';
import '../services/tips/tip_log.dart';
import '../services/tips/tip_signs.dart';
import 'ai_features.dart';
import 'archive_settings.dart';
import 'billing_providers.dart';
import 'merge_actions.dart';
import 'notification_providers.dart';
import 'providers.dart';
import 'reply_reminder_providers.dart';
import 'search_providers.dart';
import 'sennit_ai_search.dart' show searchByMeaningOffProvider;
import 'session_providers.dart';
import 'snapshot_providers.dart';
import 'snooze.dart';
import 'stores.dart';
import 'sync_providers.dart';
import 'usage_stats_providers.dart';

/// 22:00 to 07:00: the window people mean by "quiet hours", and what a night
/// is to Sennit while none are set.
QuietHours defaultQuietHours() => QuietHours(
  startMinute: 22 * 60,
  endMinute: 7 * 60,
  offsetMinutes: clock.now().timeZoneOffset.inMinutes,
);

/// The settings key of the app lock, which `features/lock` owns.
const String kAppLockEnabledKey = 'lock.enabled';

/// Whether this computer opens the app lock with a finger or a face; bound in
/// `main.dart`.
final tipBiometricsProvider = FutureProvider<bool>((ref) => false);

/// Whether this build points features out at all. Not in a browser, whose
/// settings are the phone's, and not in the demo.
final tipsSupportedProvider = Provider<bool>(
  (ref) => !kDemoMode && !kRemoteClient,
);

final tipLogProvider = Provider<TipLog?>((ref) {
  final settings = storesOrNull(ref)?.settings;
  return settings == null
      ? null
      : TipLog(settings, () => ref.read(clockProvider)());
});

final starLogProvider = Provider<StarLog?>((ref) {
  final settings = storesOrNull(ref)?.settings;
  return settings == null
      ? null
      : StarLog(settings, () => ref.read(clockProvider)());
});

/// Null where nothing is pointed out, so nothing is counted there either.
final tipSignsProvider = Provider<TipSigns?>((ref) {
  if (!ref.watch(tipsSupportedProvider)) return null;
  final settings = storesOrNull(ref)?.settings;
  return settings == null
      ? null
      : TipSigns(settings, () => ref.read(clockProvider)());
});

/// How long another device may have been away and still count as one in use.
const Duration _deviceInUse = Duration(days: 30);

/// Whether sync between devices could be turned on and would do something:
/// this device can read the key backup, and another Sennit is in use.
final syncWorthwhileProvider = FutureProvider<bool>((ref) async {
  if (kNoMatrix || !ref.watch(sessionSignedInProvider)) return false;
  final client = ref.watch(matrixSessionProvider).client;
  if (await MatrixSyncChannel(client).backupSecret() == null) return false;
  final now = ref.read(clockProvider)();
  final devices = await ref.watch(deviceManagerProvider).devices();
  return devices
          .where(
            (device) =>
                device.isCurrent ||
                ((device.displayName ?? '').startsWith('Sennit') &&
                    device.lastSeenAt != null &&
                    now.difference(device.lastSeenAt!) < _deviceInUse),
          )
          .length >=
      2;
});

/// Every tip with where its feature stands here, now.
final tipCasesProvider = Provider<Map<Tip, TipCase>>((ref) {
  ref.watch(settingsRevisionProvider);
  final settings = storesOrNull(ref)?.settings;
  final signs = ref.watch(tipSignsProvider);
  if (settings == null || signs == null) return const {};

  final chats = ref.watch(chatsProvider).value ?? const <Chat>[];
  final activeDays = settings.getInt(WeftSettings.reviewActiveDays) ?? 0;
  final pro = ref.watch(proControllerProvider);
  final phone =
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS;

  /// On, or a stored value: a switch somebody has touched is a decision.
  TipUse use({required bool on, required bool touched}) => on
      ? TipUse.used
      : touched
      ? TipUse.declined
      : TipUse.unused;
  bool stored(String key) => settings.getString(key) != null;

  TipCase quietHours() {
    final policy = ref.watch(notificationPolicyProvider);
    if (!policy.enabled) return const TipCase.unavailable();
    return TipCase(
      use: use(on: policy.quietHours != null, touched: false),
      fits: signs.wokenAtNight,
    );
  }

  TipCase sync() {
    final on = ref.watch(deviceSyncEnabledProvider);
    if (!on && !(ref.watch(syncWorthwhileProvider).value ?? false)) {
      return const TipCase.unavailable();
    }
    return TipCase(
      use: use(
        on: on,
        touched:
            stored(WeftSettings.syncEnabled) ||
            stored(WeftSettings.syncDeviceId) ||
            settings.getBool(WeftSettings.syncOfferClosed),
      ),
      fits: true,
    );
  }

  TipCase mergedChats() =>
      mergeSuggestions(ref.watch(chatRepositoryProvider), chats).isEmpty
      ? const TipCase.unavailable()
      : const TipCase(use: TipUse.unused, fits: true);

  TipCase pay(
    ProFeature feature,
    AiFeatureSwitch aiSwitch, {
    required bool on,
    required bool fits,
    bool declined = false,
  }) => TipCase(
    use: use(
      on: on,
      touched: declined || ref.watch(aiFeatureSwitchedOffProvider(aiSwitch)),
    ),
    fits: fits,
    costsPro: !pro.unlocks(feature),
  );

  TipCase voiceAsText() {
    final provider = ref.watch(transcriptionProviderProvider);
    // Not known yet whether there is a model: better none than a wrong one.
    if (!provider.hasValue) return const TipCase.unavailable();
    return pay(
      ProFeature.transcription,
      AiFeatureSwitch.transcription,
      on: provider.value != null,
      fits: signs.manyVoiceMessages,
    );
  }

  return {
    Tip.quietHours: quietHours(),
    Tip.replyReminders: TipCase(
      use: use(
        on: ref.watch(replyReminderSettingsProvider.select((s) => s.enabled)),
        touched: stored(WeftSettings.notifyReplyReminders),
      ),
      fits: signs.leftUnanswered(chats),
    ),
    Tip.mergedChats: mergedChats(),
    Tip.keepArchived: TipCase(
      use: use(
        on: ref.watch(keepArchivedProvider),
        touched: stored(WeftSettings.keepArchived),
      ),
      fits: signs.archivedAgain,
    ),
    Tip.sync: sync(),
    Tip.snooze: TipCase(
      use: use(on: ref.watch(chatSnoozesProvider).isNotEmpty, touched: false),
      fits: signs.marksUnread,
    ),
    Tip.voiceAsText: voiceAsText(),
    Tip.widgets: phone
        ? TipCase(
            use: use(
              on: ref.watch(snapshotSettingsProvider).widgets,
              touched: stored(WeftSettings.snapshotWidgets),
            ),
            fits:
                activeDays >= TipSigns.widgetDays &&
                {
                      for (final chat in chats)
                        for (final source in chat.sources) source.inboxNetwork,
                    }.length >=
                    2,
          )
        : const TipCase.unavailable(),
    Tip.appLock: TipCase(
      use: use(
        on: settings.getBool(kAppLockEnabledKey),
        touched: stored(kAppLockEnabledKey),
      ),
      fits: activeDays >= TipSigns.lockDays,
    ),
    Tip.searchByMeaning: pay(
      ProFeature.semanticSearch,
      AiFeatureSwitch.smartSearch,
      on: ref.watch(embeddingProviderProvider) != null,
      // "Not now" to Sennit AI's search.
      declined: ref.watch(searchByMeaningOffProvider),
      fits: signs.searchesInVain,
    ),
  };
});

/// What the Discover page has to offer, best first.
final discoverableTipsProvider = Provider<List<Tip>>((ref) {
  final cases = ref.watch(tipCasesProvider);
  final log = ref.watch(tipLogProvider);
  return [
    for (final MapEntry(key: tip, value: tipCase) in cases.entries)
      if ((tipCase.use == TipUse.unused || tipCase.use == TipUse.declined) &&
          // There is nothing to switch on for this one; read is done.
          !(tip == Tip.snooze && log?.of(tip)?.answer == TipAnswer.done))
        tip,
  ];
});

/// Whether [tip]'s switch is on, for the four that have one.
bool tipSwitchOn(WidgetRef ref, Tip tip) => switch (tip) {
  Tip.quietHours => ref.watch(notificationPolicyProvider).quietHours != null,
  Tip.replyReminders => ref.watch(replyReminderSettingsProvider).enabled,
  Tip.keepArchived => ref.watch(keepArchivedProvider),
  Tip.sync => ref.watch(deviceSyncEnabledProvider),
  _ => false,
};

/// Turns [tip]'s feature on or off, the way its own page does.
void switchTip(WidgetRef ref, Tip tip, {required bool on}) {
  void store(String key) {
    ref.read(storesProvider).settings.setBool(key, value: on);
    ref.read(settingsRevisionProvider.notifier).bump();
  }

  switch (tip) {
    case Tip.quietHours:
      ref
          .read(notificationPolicyProvider.notifier)
          .update(
            ref
                .read(notificationPolicyProvider)
                .copyWith(quietHours: on ? defaultQuietHours() : null),
          );
    case Tip.replyReminders:
      ref
          .read(replyReminderSettingsProvider.notifier)
          .edit((settings) => settings.copyWith(enabled: on));
      ref.read(settingsRevisionProvider.notifier).bump();
    case Tip.keepArchived:
      store(WeftSettings.keepArchived);
    case Tip.sync:
      store(WeftSettings.syncEnabled);
      if (on) ref.read(usageStatsProvider).deviceSyncOn();
    default:
      throw ArgumentError.value(tip, 'tip', 'has no switch');
  }
}
