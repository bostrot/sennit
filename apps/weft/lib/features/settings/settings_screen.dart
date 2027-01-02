import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_core/weft_core.dart' show SettingsSection;
import 'package:weft_design/weft_design.dart';

import 'package:weft_attachments/weft_attachments.dart' show MediaQuality;
import 'package:weft_store/weft_store.dart';

import 'package:weft_domain/weft_domain.dart' show ChatNetwork;

import '../../app/contacts_access.dart';
import '../../app/account_keys_setup.dart';
import '../../app/archive_settings.dart';
import '../../app/billing_providers.dart';
import '../../app/build_info.dart';
import '../../app/l10n_labels.dart';
import '../../app/localisation.dart';
import '../contact/block_flow.dart';
import '../../app/praise.dart';
import '../../app/providers.dart';
import '../../app/shortcuts.dart' show composerHasSoftKeyboard;
import '../../app/reply_draft_providers.dart' show aiComposerButtonWanted;
import '../../app/session_providers.dart';
import '../../services/web/phone_connection.dart';
import '../../app/stores.dart';
import '../../app/update_providers.dart';
import '../../sennit_features.dart';
import '../bridges/bridges_screen.dart';
import '../../services/backup/backup_service.dart' show kSennitVersion;
import '../../services/account/account_deletion.dart';
import '../../services/analytics/browser_stats.dart';
import '../../services/analytics/usage_consent.dart';
import '../../services/audio/voice_earpiece.dart';
import '../../services/billing/entitlements.dart';
import '../../services/agenda/native_calendar.dart' show nativeCalendarPlatform;
import '../../services/contacts/device_contacts.dart';
import '../../services/review/review_prompt.dart' show ReviewStore;
import '../../services/status/status_feed.dart';
import '../../services/update/app_update.dart';
import '../lock/screen_shield.dart';
import '../broadcast/broadcast_lists_screen.dart';
import '../merge/merge_screen.dart';
import 'labels_screen.dart';
import '../schedule/scheduled_screen.dart';
import 'app_lock_screen.dart';
import 'appearance_sheet.dart';
import 'ai_screen.dart';
import 'backup_screen.dart';
import 'delete_account_screen.dart';
import 'device_calendar_screen.dart';
import 'device_sync_screen.dart';
import 'integrations_screen.dart';
import 'debug_log_screen.dart';
import 'devices_screen.dart';
import 'link_previews_screen.dart';
import 'main_screen_settings_screen.dart';
import 'mcp_screen.dart';
import 'notifications_screen.dart';
import 'pro_screen.dart';
import 'profile_picture_screen.dart';
import 'security_screen.dart';
import 'blocked_people_screen.dart';
import 'sennit_web_screen.dart';
import 'settings_section.dart';
import 'settings_search.dart';
import 'shortcuts_sheet.dart';
import 'sms_screen.dart';
import 'storage_screen.dart';
import '../stickers/stickers_screen.dart';
import 'surfaces_screen.dart';
import 'updates_screen.dart';

export 'main_screen_settings_screen.dart' show MainScreenSettingsScreen;

/// The one place every setting lives.
///
/// The inbox's overflow menu used to be this screen: eleven destinations in a
/// popup, where "Devices" sat between "Show archived" and "Keyboard
/// shortcuts". A menu is for things you do *to the inbox*; configuration
/// belongs on a screen with room for grouping and a sentence per entry.
class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  /// Desktops, and tablets: an iPad or Android tablet is often typed on with a
  /// keyboard case, and the composer's Return and ⌘/Ctrl+Return work there
  /// exactly as on a desktop. A phone is left out — its sheet would list keys
  /// almost nobody has.
  static bool _hasKeyboard(BuildContext context) =>
      switch (defaultTargetPlatform) {
        TargetPlatform.macOS ||
        TargetPlatform.windows ||
        TargetPlatform.linux => true,
        _ => MediaQuery.sizeOf(context).shortestSide >= 600,
      };

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();

  /// Flutter's About dialog, which carries the licence page with it.
  ///
  /// A test build adds its commit and build date under the version, so a bug
  /// report can name the exact build; see [BuildInfo.summary].
  static void _showAbout(BuildContext context) {
    final build = BuildInfo.current.summary;
    showAboutDialog(
      context: context,
      applicationName: 'Sennit',
      applicationVersion: kSennitVersion,
      children: [if (build != null) SelectableText(build)],
    );
  }
}

/// A heading on the settings screen and the rows under it.
///
/// Rows are [SettingsSearchEntry]s rather than bare widgets so the search
/// field reads the same titles and descriptions the screen shows: a row added
/// here is found by search without a second list to remember.
typedef _Section = ({String title, List<SettingsSearchEntry> rows});

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  final _search = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final pro = ref.watch(proControllerProvider);
    final userId = ref.watch(ownUserIdProvider);
    final update = ref.watch(updateControllerProvider);
    final installSource = ref.watch(installSourceProvider).value;
    final praiseStore = ref.watch(praiseStoreProvider);
    // The new version, when one was found: the row says so, as a banner.
    final newVersion = switch (update) {
      UpdateAvailable(:final release) ||
      UpdateDownloading(:final release) ||
      UpdateReady(:final release) => '${release.version}',
      UpdateInAppStore(:final version) => '$version',
      _ => null,
    };

    void push(Widget screen) {
      Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: (_) => screen));
    }

    // A row for a paid feature leads to the Pro screen until it is unlocked,
    // rather than into a screen whose settings would do nothing.
    SettingsSearchEntry tile({
      required IconData icon,
      required String title,
      required String subtitle,
      required VoidCallback onTap,
      ProFeature? feature,
    }) {
      final locked = feature != null && !pro.unlocks(feature);
      return SettingsSearchEntry(
        title: title,
        subtitle: subtitle,
        child: ListTile(
          leading: Icon(icon),
          title: Text(title),
          subtitle: Text(subtitle),
          trailing: locked
              ? const ProBadge()
              : const Icon(Icons.chevron_right_rounded),
          onTap: locked ? () => pushProScreen(context) : onTap,
        ),
      );
    }

    // A row with state of its own, found by its fixed title and description,
    // and by what the row itself folds behind "More".
    SettingsSearchEntry row(
      Widget child,
      String title, [
      String? subtitle,
      String? more,
    ]) => SettingsSearchEntry(
      title: title,
      subtitle: subtitle,
      more: more,
      child: child,
    );

    // Sennit Web only: forget the phone and start over at the connect screen.
    void unpairBrowser() => forgetPhone();

    final sections = <_Section>[
      (
        title: l10n.settingsSectionChats,
        rows: [
          tile(
            icon: Icons.call_merge_rounded,
            title: l10n.settingsMergedChatsTitle,
            subtitle: l10n.settingsMergedChatsSubtitle,
            onTap: () => push(const MergeScreen()),
          ),
          tile(
            icon: Icons.label_outline_rounded,
            title: l10n.labelsTitle,
            subtitle: l10n.labelsSettingsSubtitle,
            onTap: () => push(const LabelsScreen()),
          ),
          tile(
            icon: Icons.campaign_outlined,
            title: l10n.broadcastListsTitle,
            subtitle: l10n.broadcastListsSubtitle,
            onTap: () => push(const BroadcastListsScreen()),
          ),
          if (!kRemoteClient)
            tile(
              icon: Icons.schedule_send_outlined,
              title: l10n.settingsScheduledTitle,
              subtitle: l10n.settingsScheduledSubtitle,
              onTap: () => push(const ScheduledScreen()),
            ),
          if (!kRemoteClient)
            tile(
              icon: Icons.hub_outlined,
              title: l10n.settingsBridgesTitle,
              subtitle: l10n.settingsBridgesSubtitle,
              onTap: () => push(const BridgesScreen()),
            ),
          if (!kDemoMode && smsPlatformAvailable(defaultTargetPlatform))
            tile(
              icon: Icons.sms_outlined,
              title: l10n.settingsSmsTitle,
              subtitle: l10n.settingsSmsSubtitle,
              onTap: () => push(const SmsScreen()),
            ),
          if (!kRemoteClient)
            tile(
              icon: Icons.sticky_note_2_outlined,
              title: l10n.settingsStickersTitle,
              subtitle: l10n.settingsStickersSubtitle,
              onTap: () => push(const StickersScreen()),
            ),
          if (!kRemoteClient)
            tile(
              icon: Icons.sd_storage_outlined,
              title: l10n.settingsStorageTitle,
              subtitle: l10n.settingsStorageSubtitle,
              onTap: () => push(const StorageScreen()),
            ),
          if (!kRemoteClient)
            row(
              const _StatusRingsToggle(),
              l10n.settingsStatusesTitle,
              l10n.settingsStatusesSubtitleRings,
            ),
        ],
      ),
      (
        title: l10n.settingsSectionLookAndFeel,
        rows: [
          tile(
            icon: Icons.palette_outlined,
            title: l10n.settingsAppearanceTitle,
            subtitle: l10n.settingsAppearanceSubtitle,
            onTap: () => showAppearanceSheet(context),
          ),
          // The phone and tablet header's; the Mac layout has a toolbar of
          // its own and no such header.
          if (!context.isMac)
            tile(
              icon: Icons.space_dashboard_outlined,
              title: l10n.mainScreenSettingsTitle,
              subtitle: mainScreenSettingsSubtitle(context, ref),
              onTap: () => push(const MainScreenSettingsScreen()),
            ),
          row(
            const _KeepArchivedToggle(),
            l10n.settingsKeepArchivedTitle,
            l10n.settingsKeepArchivedSubtitle,
          ),
          if (!kRemoteClient)
            tile(
              icon: Icons.notifications_outlined,
              title: l10n.settingsNotificationsTitle,
              subtitle: l10n.settingsNotificationsSubtitle,
              onTap: () => push(const NotificationsScreen()),
            ),
          if (SettingsScreen._hasKeyboard(context))
            tile(
              icon: Icons.keyboard_outlined,
              title: l10n.settingsShortcutsTitle,
              subtitle: l10n.settingsShortcutsSubtitle,
              onTap: () => showShortcutsSheet(context),
            ),
        ],
      ),

      // Sennit Web shows what belongs to the browser; everything else is
      // the phone's, and set there.
      if (kRemoteClient)
        (
          title: l10n.settingsSectionThisBrowser,
          rows: [
            row(
              const _SendOnEnterToggle(),
              l10n.settingsSendOnEnterTitle,
              l10n.settingsSendOnEnterSubtitleOff,
            ),
            // With an answer of today a browser is not counted.
            if (UsageConsent.of(ref.read(storesProvider).settings) ==
                UsageConsent.earlier)
              row(
                const _UsageStatsToggle(),
                l10n.settingsUsageStatsTitle,
                l10n.settingsUsageStatsEarlierYes,
              ),
            tile(
              icon: Icons.link_off_rounded,
              title: l10n.sennitWebUnpairTitle,
              subtitle: l10n.sennitWebUnpairSubtitle,
              onTap: unpairBrowser,
            ),
            row(
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: WeftSpace.lg,
                  vertical: WeftSpace.sm,
                ),
                child: Text(
                  l10n.sennitWebSettingsOnPhone,
                  style: context.text.bodySmall?.copyWith(
                    color: context.colors.onSurfaceVariant,
                  ),
                ),
              ),
              l10n.sennitWebSettingsOnPhone,
            ),
          ],
        )
      else ...[
        (
          title: l10n.settingsSectionSearchAndIntelligence,
          rows: [
            tile(
              icon: Icons.auto_awesome_outlined,
              title: l10n.settingsAiTitle,
              subtitle: l10n.settingsAiSubtitle,
              feature: ProFeature.aiReplies,
              onTap: () => push(const AiSettingsScreen()),
            ),
            row(
              const _AiComposerButtonToggle(),
              l10n.aiComposerButtonTitle,
              l10n.aiComposerButtonSubtitle,
            ),
            row(
              const _AgendaToggle(),
              l10n.settingsAgendaTitle,
              l10n.settingsAgendaSubtitle,
            ),
            // A phone has two Returns: the on-screen keyboard's, which gets
            // its own plain switch, and a hardware keyboard's, which keeps
            // the desktop rules and says so.
            if (composerHasSoftKeyboard)
              row(
                const _SendWithReturnToggle(),
                l10n.settingsSendWithReturnTitle,
                l10n.settingsSendWithReturnSubtitleOff,
              ),
            row(
              const _SendOnEnterToggle(),
              composerHasSoftKeyboard
                  ? l10n.settingsSendOnEnterHardwareTitle
                  : l10n.settingsSendOnEnterTitle,
              l10n.settingsSendOnEnterSubtitleOff,
            ),
            row(
              const _MediaQualityTile(),
              l10n.settingsMediaQualityTitle,
              null,
            ),
            row(
              const _HiddenNetworksSection(),
              l10n.settingsHiddenNetworksTitle,
              l10n.settingsHiddenNetworksNone,
            ),
          ],
        ),
        (
          title: l10n.settingsSectionPrivacyAndSecurity,
          rows: [
            if (ref.watch(personBlockerProvider) != null)
              tile(
                icon: Icons.block_rounded,
                title: l10n.blockedPeopleTitle,
                subtitle: l10n.blockedPeopleSubtitle,
                onTap: () => push(const BlockedPeopleScreen()),
              ),
            row(
              const _ReadReceiptsToggle(),
              l10n.settingsReadReceiptsTitle,
              l10n.settingsReadReceiptsSubtitle,
              l10n.settingsReadReceiptsMore,
            ),
            if (!kNoMatrix)
              row(
                const _SharePresenceToggle(),
                l10n.settingsSharePresenceTitle,
                l10n.settingsSharePresenceSubtitle,
              ),
            row(
              const _ContactNamesToggle(),
              l10n.settingsContactNamesTitle,
              l10n.settingsContactNamesSubtitle,
            ),
            if (!kDemoMode)
              row(
                const _UsageStatsToggle(),
                l10n.settingsUsageStatsTitle,
                l10n.usageStatsConsentBody,
              ),
            tile(
              icon: Icons.link_rounded,
              title: l10n.settingsLinkPreviewsTitle,
              subtitle: l10n.settingsLinkPreviewsSubtitle,
              onTap: () => push(const LinkPreviewsScreen()),
            ),
            if (!kDemoMode)
              tile(
                icon: Icons.sync_rounded,
                title: l10n.settingsDeviceSyncTitle,
                subtitle: l10n.settingsDeviceSyncSubtitle,
                onTap: () => push(const DeviceSyncScreen()),
              ),
            tile(
              icon: Icons.devices_rounded,
              title: l10n.settingsDevicesTitle,
              subtitle: l10n.settingsDevicesSubtitle,
              onTap: () => push(const DevicesScreen()),
            ),
            if (!kDemoMode)
              tile(
                icon: Icons.pin_outlined,
                title: l10n.settingsAppLockTitle,
                subtitle: l10n.settingsAppLockSubtitle,
                onTap: () => push(const AppLockSettingsScreen()),
              ),
            if (screenShieldSupported) ...[
              row(
                const _ScreenShieldToggle(),
                l10n.settingsScreenShieldTitle,
                _screenShieldSubtitle(l10n),
              ),
              // System AI reads notifications as well as the screen; the
              // switch for that lives with the other notification settings.
              tile(
                icon: Icons.notifications_paused_outlined,
                title: l10n.settingsScreenShieldNotificationsTitle,
                subtitle: l10n.settingsScreenShieldNotificationsSubtitle,
                onTap: () => push(const NotificationsScreen()),
              ),
            ],
            tile(
              icon: Icons.lock_outline_rounded,
              title: l10n.settingsEncryptionTitle,
              subtitle: ref.watch(keptRecoveryKeyProvider).value == null
                  ? l10n.settingsEncryptionSubtitle
                  : l10n.settingsEncryptionKeyUnsaved,
              onTap: () => push(const SecurityScreen()),
            ),
            tile(
              icon: Icons.archive_outlined,
              title: l10n.settingsBackupTitle,
              subtitle: l10n.settingsBackupSubtitle,
              onTap: () => push(const BackupScreen()),
            ),
          ],
        ),
        (
          title: l10n.settingsSectionConnections,
          rows: [
            tile(
              icon: Icons.widgets_outlined,
              title: l10n.settingsSurfacesTitle,
              subtitle: l10n.settingsSurfacesSubtitle,
              onTap: () => push(const SurfacesScreen()),
            ),
            // Phones only: desktop and the web have no calendar store, and
            // keep to shared calendars and .ics files (calendar.md).
            if (nativeCalendarPlatform)
              tile(
                icon: Icons.event_outlined,
                title: l10n.deviceCalendarTitle,
                subtitle: l10n.deviceCalendarSubtitle,
                onTap: () => push(const DeviceCalendarScreen()),
              ),
            tile(
              icon: Icons.home_outlined,
              title: l10n.settingsIntegrationsTitle,
              subtitle: l10n.settingsIntegrationsSubtitle,
              feature: ProFeature.integrations,
              onTap: () => push(const IntegrationsScreen()),
            ),
            // The browser build is the client; it does not serve itself.
            if (!kDemoMode && !kIsWeb)
              tile(
                icon: Icons.language_rounded,
                title: l10n.settingsSennitWebTitle,
                subtitle: l10n.settingsSennitWebSubtitle,
                onTap: () => push(const SennitWebScreen()),
              ),
            tile(
              icon: Icons.terminal_rounded,
              title: l10n.settingsMcpTitle,
              subtitle: l10n.settingsMcpSubtitle,
              feature: ProFeature.mcpServer,
              onTap: () => push(const McpScreen()),
            ),
          ],
        ),
        if (userId != null)
          (
            title: l10n.settingsSectionAccount,
            rows: [
              if (!kRemoteClient && !kDemoMode)
                tile(
                  icon: Icons.account_circle_outlined,
                  title: l10n.profilePictureTitle,
                  subtitle: l10n.profilePictureSettingsSubtitle,
                  onTap: () => push(const ProfilePictureScreen()),
                ),
              row(
                ListTile(
                  leading: Icon(
                    Icons.person_remove_outlined,
                    color: context.colors.error,
                  ),
                  title: Text(
                    l10n.settingsDeleteAccountTitle,
                    style: TextStyle(color: context.colors.error),
                  ),
                  subtitle: Text(
                    l10n.settingsDeleteAccountSubtitle(serverOfUserId(userId)),
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => push(const DeleteAccountScreen()),
                ),
                l10n.settingsDeleteAccountTitle,
              ),
            ],
          ),
      ],

      (
        title: l10n.settingsSectionAbout,
        rows: [
          if (pro.charges && !kRemoteClient)
            tile(
              icon: Icons.workspace_premium_outlined,
              title: l10n.proTitle,
              subtitle: pro.owned() || pro.subscribed()
                  ? l10n.proSettingsSubtitleOwned
                  : l10n.proSettingsSubtitle,
              onTap: () => pushProScreen(context),
            ),
          if ((installSource != null && !installSource.storeManaged) ||
              update is UpdateInAppStore)
            SettingsSearchEntry(
              title: l10n.settingsUpdatesTitle,
              subtitle: l10n.settingsUpdatesSubtitle,
              child: ListTile(
                leading: Icon(
                  newVersion == null
                      ? Icons.system_update_alt_rounded
                      : Icons.new_releases_rounded,
                  color: newVersion == null ? null : context.colors.primary,
                ),
                title: Text(l10n.settingsUpdatesTitle),
                subtitle: Text(
                  newVersion == null
                      ? l10n.settingsUpdatesSubtitle
                      : l10n.updateAvailableTitle(newVersion),
                  style: newVersion == null
                      ? null
                      : TextStyle(
                          color: context.colors.primary,
                          fontWeight: FontWeight.w600,
                        ),
                ),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => push(const UpdatesScreen()),
              ),
            ),
          tile(
            icon: Icons.info_outline_rounded,
            title: l10n.settingsAboutTitle,
            subtitle: l10n.settingsAboutSubtitle,
            onTap: () => SettingsScreen._showAbout(context),
          ),
          // The browser has no log of its own to send.
          if (!kIsWeb)
            tile(
              icon: Icons.bug_report_outlined,
              title: l10n.debugLogTitle,
              subtitle: l10n.debugLogSubtitle,
              onTap: () => push(const DebugLogScreen()),
            ),
          // Discover.
          for (final entry
              in ref
                  .read(featureRegistryProvider)
                  .settingsEntries(
                    featureContext(ref.read),
                    section: SettingsSection.about,
                  ))
            if (entry.tile case final tile?)
              row(tile(context), entry.title(context)),
          if (!kRemoteClient)
            if (praiseStore == ReviewStore.none)
              tile(
                icon: Icons.star_outline_rounded,
                title: l10n.settingsStarTitle,
                subtitle: l10n.settingsStarSubtitle,
                onTap: () => unawaited(openPraisePage(context, ref)),
              )
            else
              tile(
                icon: Icons.star_outline_rounded,
                title: l10n.settingsRateTitle,
                subtitle: l10n.settingsRateSubtitle,
                onTap: () => unawaited(openPraisePage(context, ref)),
              ),
        ],
      ),
    ];

    List<Widget> results() {
      final all = [
        for (final section in sections) ...section.rows,
        // The browser mirrors the phone's settings without holding them.
        if (!kRemoteClient)
          ...nestedSettingsEntries(
            l10n,
            android: defaultTargetPlatform == TargetPlatform.android,
            showSms: !kDemoMode && smsPlatformAvailable(defaultTargetPlatform),
            showSennitWeb: !kDemoMode && !kIsWeb,
            showSennitAi: ref.watch(sennitAiEnabledProvider),
            showRaiseToListen:
                ref.watch(raiseToListenSupportedProvider).value ?? false,
            push: (context, screen) => push(screen),
            locked: (feature) => !pro.unlocks(feature),
            openPro: pushProScreen,
            context: context,
            features: ref
                .read(featureRegistryProvider)
                .settingsEntries(featureContext(ref.read)),
          ),
      ];
      final hits = searchSettings(all, _query);
      if (hits.isEmpty) {
        return [
          Padding(
            padding: const EdgeInsets.all(WeftSpace.xl),
            child: Text(
              l10n.settingsSearchNoResults,
              textAlign: TextAlign.center,
              style: context.text.bodyMedium?.copyWith(
                color: context.colors.onSurfaceVariant,
              ),
            ),
          ),
        ];
      }
      return [for (final hit in hits) SettingsSearchResult(entry: hit)];
    }

    return Scaffold(
      appBar: WeftAppBar(title: Text(l10n.settingsTitle)),
      body: WeftReadingPane(
        child: SettingsList(
          padding: const EdgeInsets.only(bottom: WeftSpace.xxl),
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(
                WeftSpace.lg,
                WeftSpace.sm,
                WeftSpace.lg,
                0,
              ),
              child: SettingsSearchField(
                controller: _search,
                onChanged: (value) => setState(() => _query = value),
              ),
            ),
            if (_query.trim().isNotEmpty)
              ...results()
            else
              for (final section in sections)
                if (section.rows.isNotEmpty) ...[
                  SettingsGroupTitle(section.title),
                  for (final row in section.rows) row.child!,
                ],
          ],
        ),
      ),
    );
  }
}

/// The read-receipts switch.
///
/// Off keeps the *private* receipt — this account's own devices still clear
/// their badges — and withholds the public one, which is what bridges relay
/// to the remote network as its native read marker.
class _ReadReceiptsToggle extends ConsumerWidget {
  const _ReadReceiptsToggle();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(settingsRevisionProvider);
    final WeftStores stores;
    try {
      stores = ref.watch(storesProvider);
    } on Object {
      return const SizedBox.shrink();
    }

    return MoreTile(
      leading: const Icon(Icons.done_all_rounded),
      title: Text(context.l10n.settingsReadReceiptsTitle),
      text: context.l10n.settingsReadReceiptsSubtitle,
      more: context.l10n.settingsReadReceiptsMore,
      value: stores.settings.getBool(
        WeftSettings.sendReadReceipts,
        fallback: true,
      ),
      onChanged: (value) {
        stores.settings.setBool(WeftSettings.sendReadReceipts, value: value);
        ref.read(settingsRevisionProvider.notifier).bump();
      },
    );
  }
}

/// Whether archived chats stay put when a message arrives. Off, they come
/// back to the inbox; see [keepArchivedProvider].
class _KeepArchivedToggle extends ConsumerWidget {
  const _KeepArchivedToggle();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final SettingsStore settings;
    try {
      settings = ref.watch(storesProvider).settings;
    } on Object {
      return const SizedBox.shrink();
    }
    return SwitchListTile(
      key: const ValueKey('settings-keep-archived'),
      secondary: const Icon(Icons.archive_outlined),
      title: Text(context.l10n.settingsKeepArchivedTitle),
      subtitle: Text(context.l10n.settingsKeepArchivedSubtitle),
      value: ref.watch(keepArchivedProvider),
      onChanged: (value) {
        settings.setBool(WeftSettings.keepArchived, value: value);
        ref.read(settingsRevisionProvider.notifier).bump();
      },
    );
  }
}

/// The online-status switch. Off shows the user offline always; on, the
/// status still turns to away while Sennit is in the background (see
/// [ownPresenceProvider]).
class _SharePresenceToggle extends ConsumerWidget {
  const _SharePresenceToggle();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(settingsRevisionProvider);
    final WeftStores stores;
    try {
      stores = ref.watch(storesProvider);
    } on Object {
      return const SizedBox.shrink();
    }

    return SwitchListTile(
      secondary: const Icon(Icons.circle_outlined),
      title: Text(context.l10n.settingsSharePresenceTitle),
      subtitle: Text(context.l10n.settingsSharePresenceSubtitle),
      value: stores.settings.getBool(
        WeftSettings.sharePresence,
        fallback: true,
      ),
      onChanged: (value) {
        stores.settings.setBool(WeftSettings.sharePresence, value: value);
        ref.read(settingsRevisionProvider.notifier).bump();
      },
    );
  }
}

/// iOS lets screenshots through whatever an app does, so its subtitle says
/// what the switch can do there instead. macOS may ignore the request.
String _screenShieldSubtitle(AppL10n l10n) => switch (defaultTargetPlatform) {
  TargetPlatform.iOS => l10n.settingsScreenShieldSubtitleIos,
  TargetPlatform.macOS => l10n.settingsScreenShieldSubtitleMac,
  _ => l10n.settingsScreenShieldSubtitle,
};

/// What stays hidden with the switch off, behind "More".
String _screenShieldMore(AppL10n l10n) => switch (defaultTargetPlatform) {
  TargetPlatform.iOS => l10n.settingsScreenShieldMoreIos,
  TargetPlatform.macOS => l10n.settingsScreenShieldMoreMac,
  _ => l10n.settingsScreenShieldMore,
};

/// Whether the window is kept out of screenshots, screen sharing and the
/// assistants that read the screen. `ScreenShieldGate` applies it.
class _ScreenShieldToggle extends ConsumerWidget {
  const _ScreenShieldToggle();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(settingsRevisionProvider);
    final WeftStores stores;
    try {
      stores = ref.watch(storesProvider);
    } on Object {
      return const SizedBox.shrink();
    }

    return MoreTile(
      leading: const Icon(Icons.visibility_off_outlined),
      title: Text(context.l10n.settingsScreenShieldTitle),
      text: _screenShieldSubtitle(context.l10n),
      more: _screenShieldMore(context.l10n),
      value: screenShieldEnabled(stores.settings),
      onChanged: (value) {
        stores.settings.setBool(WeftSettings.screenShield, value: value);
        ref.read(settingsRevisionProvider.notifier).bump();
      },
    );
  }
}

/// Whether anonymous usage statistics go to Sennit's Plausible server.
///
/// Read at every event, so flipping it stops or starts the very next one. In
/// Sennit Web it can only take this browser out of what the phone allows.
class _UsageStatsToggle extends ConsumerWidget {
  const _UsageStatsToggle();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(settingsRevisionProvider);
    final WeftStores stores;
    try {
      stores = ref.watch(storesProvider);
    } on Object {
      return const SizedBox.shrink();
    }

    final l10n = context.l10n;
    final settings = stores.settings;
    final consent = UsageConsent.of(settings);
    if (kRemoteClient && consent != UsageConsent.earlier) {
      return const SizedBox.shrink();
    }
    final allowed = consent != UsageConsent.none;
    return SwitchListTile(
      secondary: const Icon(Icons.insights_outlined),
      title: Text(l10n.settingsUsageStatsTitle),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            consent == UsageConsent.earlier
                ? l10n.settingsUsageStatsEarlierYes
                : l10n.usageStatsConsentBody,
          ),
          if (consent == UsageConsent.earlier && !kRemoteClient)
            Padding(
              padding: const EdgeInsets.only(top: WeftSpace.sm),
              child: Text(l10n.settingsUsageStatsEarlierNote),
            ),
        ],
      ),
      value: allowed && !(kRemoteClient && browserStatsOff),
      onChanged: (value) {
        if (kRemoteClient) {
          browserStatsOff = !value;
        } else {
          // Answered here, so the question never comes.
          answerUsageStats(settings, allowed: value);
        }
        ref.read(settingsRevisionProvider.notifier).bump();
      },
    );
  }
}

/// Per-network "keep out of All" switches.
///
/// A work bridge that should not mingle with private conversations: its
/// chats leave the combined view and the network's spot in the rail becomes
/// the one door to them. Unread badges on the rail still count them — hidden
/// is not muted.
class _HiddenNetworksSection extends ConsumerWidget {
  const _HiddenNetworksSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final List<ChatNetwork> networks;
    try {
      networks = ref.watch(chatRepositoryProvider).availableNetworks;
    } on Object {
      return const SizedBox.shrink();
    }
    if (networks.isEmpty) return const SizedBox.shrink();
    final hidden = ref.watch(hiddenFromAllProvider);
    final l10n = context.l10n;

    return ExpansionTile(
      leading: const Icon(Icons.visibility_off_outlined),
      title: Text(l10n.settingsHiddenNetworksTitle),
      subtitle: Text(
        hidden.isEmpty
            ? l10n.settingsHiddenNetworksNone
            : l10n.settingsHiddenNetworksSome(
                hidden.map((n) => n.label).join(l10n.listSeparator),
              ),
      ),
      children: [
        for (final network in networks)
          SwitchListTile(
            dense: true,
            title: Text(l10n.settingsShowNetworkInAll(network.label)),
            value: !hidden.contains(network),
            onChanged: (_) =>
                ref.read(hiddenFromAllProvider.notifier).toggle(network),
          ),
      ],
    );
  }
}

/// The address-book-names switch.
///
/// Turning it on asks for the contacts permission there and then; a refusal
/// flips the switch straight back rather than leaving it on and doing
/// nothing. Matching runs entirely on the device.
class _ContactNamesToggle extends ConsumerWidget {
  const _ContactNamesToggle();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(settingsRevisionProvider);
    final WeftStores stores;
    try {
      stores = ref.watch(storesProvider);
    } on Object {
      return const SizedBox.shrink();
    }

    return SwitchListTile(
      secondary: const Icon(Icons.person_pin_rounded),
      title: Text(context.l10n.settingsContactNamesTitle),
      subtitle: Text(context.l10n.settingsContactNamesSubtitle),
      value: stores.settings.getBool(WeftSettings.useDeviceContactNames),
      onChanged: (value) async {
        if (value) {
          // The permission prompt belongs to the tap, not to a later sync.
          final access = await enableDeviceContacts(
            stores.settings,
            onChanged: ref.read(settingsRevisionProvider.notifier).bump,
          );
          if (context.mounted) showContactsAccessResult(context, access);
          return;
        }
        stores.settings.setBool(
          WeftSettings.useDeviceContactNames,
          value: value,
        );
        ref.read(settingsRevisionProvider.notifier).bump();
      },
    );
  }
}

/// The appointment-detection switch.
///
/// What the Return key does in the composer.
///
/// On by default, as in every desktop messenger. Off is for whoever writes
/// paragraphs in this five-line composer and would rather a stray Return broke
/// the line than sent half a message.
class _SendOnEnterToggle extends ConsumerWidget {
  const _SendOnEnterToggle();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(settingsRevisionProvider);
    final WeftStores stores;
    try {
      stores = ref.watch(storesProvider);
    } on StateError {
      return const SizedBox.shrink();
    }

    final on = ref.watch(sendOnEnterProvider);
    return SwitchListTile(
      secondary: Icon(
        composerHasSoftKeyboard
            ? Icons.keyboard_alt_outlined
            : Icons.keyboard_return_rounded,
      ),
      title: Text(
        composerHasSoftKeyboard
            ? context.l10n.settingsSendOnEnterHardwareTitle
            : context.l10n.settingsSendOnEnterTitle,
      ),
      subtitle: Text(
        on
            ? context.l10n.settingsSendOnEnterSubtitleOn
            : context.l10n.settingsSendOnEnterSubtitleOff,
      ),
      value: on,
      onChanged: (value) {
        stores.settings.setBool(WeftSettings.sendOnEnter, value: value);
        ref.read(settingsRevisionProvider.notifier).bump();
      },
    );
  }
}

/// What the on-screen keyboard's Return key does, on a phone or tablet.
///
/// Off by default: Return breaks the line and the Send button sends. On, the
/// keyboard shows a send key. A hardware keyboard follows
/// [_SendOnEnterToggle] instead.
class _SendWithReturnToggle extends ConsumerWidget {
  const _SendWithReturnToggle();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(settingsRevisionProvider);
    final WeftStores stores;
    try {
      stores = ref.watch(storesProvider);
    } on StateError {
      return const SizedBox.shrink();
    }

    final on = ref.watch(sendWithReturnProvider);
    return SwitchListTile(
      secondary: const Icon(Icons.keyboard_return_rounded),
      title: Text(context.l10n.settingsSendWithReturnTitle),
      subtitle: Text(
        on
            ? context.l10n.settingsSendWithReturnSubtitleOn
            : context.l10n.settingsSendWithReturnSubtitleOff,
      ),
      value: on,
      onChanged: (value) {
        stores.settings.setBool(WeftSettings.sendWithReturn, value: value);
        ref.read(settingsRevisionProvider.notifier).bump();
      },
    );
  }
}

/// Whether the chat composer shows the AI reply button and the reply chips.
///
/// Here rather than behind the AI screen's Pro gate: someone without Pro is
/// shown the button too, badged, and must be able to put it away.
class _AiComposerButtonToggle extends ConsumerWidget {
  const _AiComposerButtonToggle();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(settingsRevisionProvider);
    final WeftStores stores;
    try {
      stores = ref.watch(storesProvider);
    } on StateError {
      return const SizedBox.shrink();
    }

    return SwitchListTile(
      secondary: const Icon(Icons.auto_awesome_rounded),
      title: Text(context.l10n.aiComposerButtonTitle),
      subtitle: Text(context.l10n.aiComposerButtonSubtitle),
      value: aiComposerButtonWanted(stores.settings),
      onChanged: (value) {
        stores.settings.setBool(WeftSettings.aiComposerButton, value: value);
        ref.read(settingsRevisionProvider.notifier).bump();
      },
    );
  }
}

/// How large the photos the user sends go out.
///
/// A sheet of three rather than a switch: the middle choice is the one most
/// people want, and a switch has no middle.
class _MediaQualityTile extends ConsumerWidget {
  const _MediaQualityTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(settingsRevisionProvider);
    final WeftStores stores;
    try {
      stores = ref.watch(storesProvider);
    } on Object {
      return const SizedBox.shrink();
    }
    final l10n = context.l10n;
    final current = MediaQuality.fromId(
      stores.settings.getString(WeftSettings.mediaQuality),
    );

    Future<void> choose() async {
      final picked = await showModalBottomSheet<MediaQuality>(
        context: context,
        showDragHandle: true,
        builder: (context) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final quality in MediaQuality.values)
                ListTile(
                  title: Text(l10n.mediaQualityLabel(quality)),
                  subtitle: Text(l10n.mediaQualityHint(quality)),
                  trailing: quality == current
                      ? const Icon(Icons.check_rounded)
                      : null,
                  selected: quality == current,
                  onTap: () => Navigator.of(context).pop(quality),
                ),
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(
                  WeftSpace.lg,
                  WeftSpace.xs,
                  WeftSpace.lg,
                  WeftSpace.lg,
                ),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(
                    l10n.mediaQualityLocationNote,
                    style: context.text.bodySmall?.copyWith(
                      color: context.colors.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
      if (picked == null || picked == current) return;
      stores.settings.setString(WeftSettings.mediaQuality, picked.id);
      ref.read(settingsRevisionProvider.notifier).bump();
    }

    return ListTile(
      leading: const Icon(Icons.photo_size_select_large_rounded),
      title: Text(l10n.settingsMediaQualityTitle),
      subtitle: Text(l10n.mediaQualityLabel(current)),
      onTap: choose,
    );
  }
}

/// Its own widget because it is the one row on this screen with state. Fully
/// on-device — rules plus, when installed, the local embedding model — which
/// is why it defaults on where the remote-endpoint gates default off.
class _AgendaToggle extends ConsumerWidget {
  const _AgendaToggle();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(settingsRevisionProvider);
    final WeftStores stores;
    try {
      stores = ref.watch(storesProvider);
    } on Object {
      // Settings opened before bootstrap finished; the row simply waits.
      return const SizedBox.shrink();
    }

    return SwitchListTile(
      secondary: const Icon(Icons.event_available_rounded),
      title: Text(context.l10n.settingsAgendaTitle),
      subtitle: Text(context.l10n.settingsAgendaSubtitle),
      value: stores.settings.getBool(WeftSettings.agendaDetect, fallback: true),
      onChanged: (value) {
        stores.settings.setBool(WeftSettings.agendaDetect, value: value);
        ref.read(settingsRevisionProvider.notifier).bump();
      },
    );
  }
}

/// How statuses appear: rings, the plain group, or nowhere at all — plus
/// the way back for people hidden with a long-press on their ring.
class _StatusRingsToggle extends ConsumerWidget {
  const _StatusRingsToggle();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(settingsRevisionProvider);
    final WeftStores stores;
    try {
      stores = ref.watch(storesProvider);
    } on Object {
      return const SizedBox.shrink();
    }
    final mode = ref.watch(statusModeProvider);
    final hidden = ref.watch(hiddenStatusSendersProvider);
    final l10n = context.l10n;

    void setMode(StatusMode next) {
      stores.settings.setString(WeftSettings.statusMode, switch (next) {
        StatusMode.rings => 'rings',
        StatusMode.group => 'group',
        StatusMode.off => 'off',
      });
      ref.read(settingsRevisionProvider.notifier).bump();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ListTile(
          leading: const Icon(Icons.donut_large_rounded),
          title: Text(l10n.settingsStatusesTitle),
          subtitle: Text(switch (mode) {
            StatusMode.rings => l10n.settingsStatusesSubtitleRings,
            StatusMode.group => l10n.settingsStatusesSubtitleGroup,
            StatusMode.off => l10n.settingsStatusesSubtitleOff,
          }),
        ),
        Padding(
          padding: const EdgeInsetsDirectional.only(
            start: WeftSpace.xl + WeftSpace.xl,
            end: WeftSpace.lg,
            bottom: WeftSpace.sm,
          ),
          child: Wrap(
            spacing: WeftSpace.sm,
            children: [
              for (final (value, label) in [
                (StatusMode.rings, l10n.settingsStatusModeRings),
                (StatusMode.group, l10n.settingsStatusModeGroup),
                (StatusMode.off, l10n.settingsStatusModeOff),
              ])
                ChoiceChip(
                  label: Text(label),
                  selected: mode == value,
                  onSelected: (_) => setMode(value),
                ),
              if (hidden.isNotEmpty)
                ActionChip(
                  avatar: const Icon(Icons.visibility_rounded, size: 16),
                  label: Text(l10n.settingsUnhideStatusSenders(hidden.length)),
                  onPressed: () =>
                      ref.read(hiddenStatusSendersProvider.notifier).reset(),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
