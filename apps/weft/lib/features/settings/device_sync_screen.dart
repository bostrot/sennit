import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_design/weft_design.dart';
import 'package:weft_store/weft_store.dart';
import 'package:weft_sync/weft_sync.dart';

import '../../app/advanced_settings.dart';
import '../../app/device_unlock_providers.dart';
import '../../app/localisation.dart';
import '../../app/settings_paths.dart';
import '../../app/stores.dart';
import '../../app/sync_providers.dart';
import '../../app/usage_stats_providers.dart';
import 'settings_section.dart';

/// Device sync: the switch for this device, the shared switch for secrets,
/// how the last round went, and in plain words what travels and what stays.
class DeviceSyncScreen extends ConsumerWidget {
  const DeviceSyncScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final enabled = ref.watch(deviceSyncEnabledProvider);
    ref.watch(settingsRevisionProvider);
    final settings = ref.watch(storesProvider).settings;
    final secrets = settings.getBool(WeftSettings.syncSecrets);
    final status = ref.watch(deviceSyncStatusProvider);
    final runner = ref.watch(deviceSyncRunnerProvider);

    void write(String key, {required bool value}) {
      settings.setBool(key, value: value);
      ref.read(settingsRevisionProvider.notifier).bump();
    }

    return Scaffold(
      appBar: WeftAppBar(title: Text(l10n.settingsDeviceSyncTitle)),
      body: WeftReadingPane(
        child: SettingsList(
          padding: const EdgeInsets.all(WeftSpace.lg),
          children: [
            PrivacyNotice(message: l10n.deviceSyncNotice),
            const SizedBox(height: WeftSpace.lg),
            SwitchListTile(
              title: Text(l10n.deviceSyncEnableTitle),
              subtitle: Text(l10n.deviceSyncEnableSubtitle),
              value: enabled,
              onChanged: (v) {
                write(WeftSettings.syncEnabled, value: v);
                if (v) ref.read(usageStatsProvider).deviceSyncOn();
              },
              contentPadding: EdgeInsets.zero,
            ),
            if (enabled) ...[
              const SizedBox(height: WeftSpace.md),
              const _StatusLine(),
              const SizedBox(height: WeftSpace.sm),
              Wrap(
                spacing: WeftSpace.sm,
                runSpacing: WeftSpace.sm,
                children: [
                  OutlinedButton.icon(
                    icon: const Icon(Icons.sync_rounded, size: 18),
                    label: Text(l10n.deviceSyncNow),
                    onPressed: runner == null
                        ? null
                        : () => unawaited(runner.now(repair: true)),
                  ),
                  if (status?.outcome == SyncOutcome.otherKey ||
                      status?.outcome == SyncOutcome.corrupt)
                    OutlinedButton.icon(
                      icon: const Icon(Icons.restore_page_outlined, size: 18),
                      label: Text(l10n.deviceSyncReplace),
                      onPressed: runner == null
                          ? null
                          : () => unawaited(runner.now(replace: true)),
                    ),
                ],
              ),
            ],
            const Divider(height: WeftSpace.xl),
            SettingsSectionHeader(
              title: l10n.deviceSyncSharedTitle,
              subtitle: l10n.deviceSyncSharedBody,
            ),
            const SizedBox(height: WeftSpace.sm),
            Text(
              l10n.deviceSyncLocalBody,
              style: context.text.bodySmall?.copyWith(
                color: context.colors.onSurfaceVariant,
              ),
            ),
            if (enabled)
              SettingsAdvanced(
                area: AdvancedArea.sync,
                summary: l10n.settingsAdvancedSyncSummary,
                inset: true,
                children: [
                  SwitchListTile(
                    title: PrivacyGatedTitle(
                      title: l10n.deviceSyncSecretsTitle,
                      warning: l10n.deviceSyncSecretsWarning,
                    ),
                    subtitle: Text(l10n.deviceSyncSecretsSubtitle),
                    value: secrets,
                    onChanged: (v) => write(WeftSettings.syncSecrets, value: v),
                    contentPadding: EdgeInsets.zero,
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

/// How sync between devices stands, and whether that needs the user.
typedef DeviceSyncReport = ({String text, bool failing});

/// What every place that mentions sync says about it: the settings' start
/// page, its row under Account and its own screen. Null while sync is off or
/// has not run yet.
DeviceSyncReport? watchDeviceSyncReport(BuildContext context, WidgetRef ref) {
  final status = ref.watch(deviceSyncStatusProvider);
  if (!ref.watch(deviceSyncEnabledProvider) || status == null) return null;
  final l10n = context.l10n;
  DeviceSyncReport fine(String text) => (text: text, failing: false);
  DeviceSyncReport failing(String text) => (text: text, failing: true);
  return switch (status.outcome) {
    SyncOutcome.synced => fine(
      l10n.deviceSyncStatusSynced(
        MaterialLocalizations.of(context).formatTimeOfDay(
          TimeOfDay.fromDateTime(status.at),
          alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
        ),
      ),
    ),
    SyncOutcome.waiting => fine(l10n.deviceSyncStatusWaiting),
    // Another device of this person is about to hand the key over.
    SyncOutcome.noKey when ref.watch(unlockWaitingProvider) => fine(
      l10n.unlockWaitingTitle,
    ),
    SyncOutcome.noKey => failing(
      l10n.deviceSyncStatusNoKey(SettingsPaths.recoveryKey(l10n)),
    ),
    SyncOutcome.otherKey => failing(l10n.deviceSyncStatusOtherKey),
    SyncOutcome.corrupt => failing(l10n.deviceSyncStatusCorrupt),
    SyncOutcome.failed => failing(l10n.deviceSyncStatusFailed),
  };
}

class _StatusLine extends ConsumerWidget {
  const _StatusLine();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final report = watchDeviceSyncReport(context, ref);
    final failing = report?.failing ?? false;
    return Row(
      children: [
        Icon(
          failing ? Icons.error_outline_rounded : Icons.cloud_done_outlined,
          size: 18,
          color: failing ? context.colors.error : context.colors.primary,
        ),
        const SizedBox(width: WeftSpace.sm),
        Expanded(
          child: Text(
            report?.text ?? context.l10n.deviceSyncStatusNever,
            style: context.text.bodyMedium,
          ),
        ),
      ],
    );
  }
}
