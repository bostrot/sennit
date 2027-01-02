/// Finding a setting by what it is called or what it does.
///
/// The settings tree is deep — notifications, AI, endpoints, integrations,
/// SMS — and the switch someone wants is often two screens down under a name
/// they would not have guessed. The search field on the settings screen
/// matches every word typed against a row's title, its description and the
/// screens it sits under, so "quiet" finds quiet hours whether they live under
/// Notifications or Reply reminders.
library;

import 'package:flutter/material.dart';
import 'package:weft_core/weft_core.dart' show SettingsEntry, SettingsSection;
import 'package:weft_design/weft_design.dart';

import '../../app/advanced_settings.dart';
import '../../app/ai_features.dart';
import '../../app/app_icon.dart';
import '../../app/localisation.dart';
import '../../services/ai/on_device/on_device_models.dart'
    show onDeviceLlmSupported;
import '../../services/agenda/native_calendar.dart' show nativeCalendarPlatform;
import '../../services/billing/entitlements.dart';
import '../../services/notifications/notification_sounds.dart'
    show canChooseSoundFile;
import 'ai_advanced_screen.dart';
import 'ai_features_screen.dart';
import 'ai_privacy_screen.dart';
import 'ai_screen.dart';
import 'app_lock_screen.dart';
import 'auto_reply_screen.dart';
import 'backup_screen.dart';
import 'device_calendar_screen.dart';
import 'device_sync_screen.dart';
import 'endpoints_screen.dart';
import 'integrations_screen.dart';
import 'link_previews_screen.dart';
import 'look_screen.dart';
import 'main_screen_settings_screen.dart';
import 'mcp_screen.dart';
import 'models_screen.dart';
import 'notifications_screen.dart';
import 'person_memory_settings_screen.dart';
import 'security_screen.dart';
import 'settings_details.dart';
import 'sennit_web_screen.dart';
import 'settings_section.dart';
import 'sms_screen.dart';
import 'storage_screen.dart';
import 'surfaces_screen.dart';

/// One row search can find.
///
/// [trail] names the screens it sits under, outermost first, and is what a
/// result shows above its title — "Notifications › Quiet hours" says where
/// the row will be when the screen opens.
@immutable
class SettingsSearchEntry {
  const SettingsSearchEntry({
    required this.title,
    this.subtitle,
    this.more,
    this.trail = const [],
    this.keywords = const [],
    this.setting,
    this.icon,
    this.open,
    this.child,
  });

  final String title;
  final String? subtitle;

  /// What [subtitle] leaves out, folded behind "More". Searched, and not
  /// shown in the result.
  final String? more;
  final List<String> trail;

  /// Words that lead here without being shown: what it was called before.
  final List<String> keywords;

  /// Which advanced setting it is, for the badge that says it was changed.
  final AdvancedSetting? setting;
  final IconData? icon;

  /// Opens the screen the row lives on.
  final void Function(BuildContext context)? open;

  /// The row itself, as its page draws it.
  final Widget? child;

  /// This row as search finds it, on the page [trail] ends with. [open] is
  /// the way there for a row that does not lead anywhere by itself.
  SettingsSearchEntry under(
    List<String> trail, {
    IconData? icon,
    void Function(BuildContext context)? open,
  }) => SettingsSearchEntry(
    title: title,
    subtitle: subtitle,
    more: more,
    trail: trail,
    keywords: keywords,
    setting: setting,
    icon: this.icon ?? icon,
    open: this.open ?? open,
    child: child,
  );

  /// Whether every word of [query] is somewhere in this entry.
  ///
  /// Words rather than the whole string, so "previews link" finds "Link
  /// previews"; case-folded, so a phone keyboard's capital letter does not
  /// hide everything.
  bool matches(String query) {
    final words = query.toLowerCase().split(RegExp(r'\s+'));
    final haystack = [
      title,
      subtitle ?? '',
      more ?? '',
      ...trail,
      ...keywords,
    ].join('\n').toLowerCase();
    return words.where((w) => w.isNotEmpty).every(haystack.contains);
  }

  /// Whether [query] is all of its name, or of one it used to have.
  bool _isCalled(String query) => [
    title,
    ...keywords,
  ].any((name) => name.toLowerCase() == query.trim().toLowerCase());

  /// Whether the title alone, or a name it used to have, carries every word,
  /// which sorts a result first.
  bool _titleMatches(String query) =>
      SettingsSearchEntry(title: title, keywords: keywords).matches(query);
}

/// A row on a page below the settings start page.
class _Row {
  const _Row(
    this.title,
    this.subtitle, {
    this.advanced = false,
    this.setting,
    this.near = const [],
    this.keywords = const [],
  });

  final String title;
  final String? subtitle;

  /// Whether it is in the page's folded part.
  final bool advanced;

  final AdvancedSetting? setting;

  /// The rows to go to when it is not there: it may need another one on.
  final List<String> near;

  final List<String> keywords;
}

/// The entries of [all] that match [query]: what is called exactly that, then
/// title hits, then the rest.
///
/// Stable inside each group, so results keep the order of the settings
/// screen itself rather than jumping around as letters are typed.
List<SettingsSearchEntry> searchSettings(
  List<SettingsSearchEntry> all,
  String query,
) {
  if (query.trim().isEmpty) return const [];
  final hits = all.where((e) => e.matches(query)).toList();
  int rank(SettingsSearchEntry e) => e._isCalled(query)
      ? 0
      : e._titleMatches(query)
      ? 1
      : 2;
  return [
    for (var wanted = 0; wanted < 3; wanted++)
      ...hits.where((e) => rank(e) == wanted),
  ];
}

/// The rows on screens below the settings screen.
///
/// Only rows whose words are fixed: a description that changes with the
/// setting's value would match one state and not the other. The gates mirror
/// the settings screen's own, so a result never opens a screen this build
/// does not show. A row added to one of these screens belongs here too.
List<SettingsSearchEntry> nestedSettingsEntries(
  AppL10n l10n, {
  required bool android,
  required bool showSms,
  required bool showSennitWeb,
  bool showSennitAi = false,
  bool showRaiseToListen = false,
  bool showKeepPhotos = false,
  bool homeBar = false,
  required void Function(BuildContext context, Widget screen) push,
  required bool Function(ProFeature feature) locked,
  required void Function(BuildContext context) openPro,
  required BuildContext context,
  required List<SettingsEntry> features,
}) {
  final details = settingsDetails(l10n);

  List<SettingsSearchEntry> under(
    List<String> trail,
    IconData icon,
    Widget screen,
    List<_Row> rows, {
    ProFeature? gate,
    // The switch the page's other rows wait for.
    String? master,
  }) => [
    for (final row in rows)
      SettingsSearchEntry(
        title: row.title,
        subtitle: row.subtitle,
        more: details[row.title],
        trail: [...trail, if (row.advanced) l10n.settingsAdvancedTitle],
        keywords: row.keywords,
        setting: row.setting,
        icon: icon,
        open: (context) => gate != null && locked(gate)
            ? openPro(context)
            : push(
                context,
                SettingsTarget(
                  titles: [row.title, ...row.near, ?master],
                  advanced: row.advanced,
                  child: screen,
                ),
              ),
      ),
  ];

  // A feature's page under its section's screens, found by its own rows.
  List<SettingsSearchEntry> fromFeatures(
    SettingsSection section,
    List<String> trail,
  ) => [
    for (final entry in features)
      if (entry.section == section)
        ...under(
          [...trail, entry.title(context)],
          entry.icon,
          entry.page(context),
          [
            for (final row in entry.searchRows?.call(context) ?? const [])
              _Row(row.title, row.subtitle),
          ],
          // A feature's first row is the one that turns it on.
          master: entry.searchRows?.call(context).firstOrNull?.title,
        ),
  ];

  final notifications = [l10n.settingsNotificationsTitle];
  final ai = [l10n.settingsAiTitle];

  return [
    ...under(
      notifications,
      Icons.notifications_outlined,
      const NotificationsScreen(),
      [
        _Row(
          l10n.notificationsMentionsOnlyTitle,
          l10n.notificationsMentionsOnlySubtitle,
          advanced: true,
          setting: AdvancedSetting.mentionsOnly,
        ),
        _Row(
          l10n.notificationsMentionsBypassTitle,
          l10n.notificationsMentionsBypassSubtitle,
          advanced: true,
          setting: AdvancedSetting.mentionsBreakMute,
        ),
        _Row(
          l10n.notificationsReactionsTitle,
          l10n.notificationsReactionsSubtitle,
          advanced: true,
          setting: AdvancedSetting.reactions,
        ),
        _Row(
          l10n.notificationsReactionsSoundTitle,
          l10n.notificationsReactionsSoundSubtitle,
          advanced: true,
          setting: AdvancedSetting.reactionSound,
          near: [l10n.notificationsReactionsTitle],
        ),
        _Row(
          l10n.notificationsShowPreviewsTitle,
          l10n.notificationsShowPreviewsSubtitle,
          keywords: [
            l10n.settingsScreenShieldNotificationsTitle,
            l10n.settingsScreenShieldNotificationsSubtitle,
          ],
        ),
        _Row(
          l10n.notificationsQuietHoursTitle,
          l10n.notificationsQuietHoursSubtitle,
        ),
        _Row(
          l10n.notificationsDeliverSilentlyTitle,
          l10n.notificationsDeliverSilentlySubtitle,
          advanced: true,
          setting: AdvancedSetting.quietSilently,
          near: [l10n.notificationsQuietHoursTitle],
        ),
        _Row(
          l10n.notificationsMutedChatsTitle,
          l10n.notificationsMutedChatsSubtitle,
        ),
        _Row(
          l10n.notificationsSmartRepliesTitle,
          l10n.notificationsSmartRepliesSubtitle,
        ),
        _Row(l10n.callAppsTitle, l10n.callAppsSubtitle),
        _Row(
          l10n.notificationsPushTitle,
          l10n.notificationsPushSubtitle,
          advanced: true,
          setting: AdvancedSetting.push,
        ),
        _Row(
          l10n.notificationsTestTitle,
          l10n.notificationsTestSubtitle,
          advanced: true,
        ),
        _Row(
          l10n.notificationsLetMentionsThrough,
          null,
          advanced: true,
          setting: AdvancedSetting.quietMentions,
          near: [l10n.notificationsQuietHoursTitle],
        ),
        _Row(
          l10n.settingsNetworksSectionTitle,
          l10n.notificationsNetworksSubtitle,
        ),
        _Row(l10n.replyRemindersTitle, null),
        _Row(l10n.occasionsTitle, null),
        if (canChooseSoundFile) _Row(l10n.chatSoundTitle, null),
        if (android) ...[
          _Row(
            l10n.notificationsStayConnectedTitle,
            l10n.notificationsStayConnectedSubtitle,
            advanced: true,
          ),
          _Row(
            l10n.notificationsUnifiedPushTitle,
            l10n.notificationsUnifiedPushOff,
            advanced: true,
          ),
          _Row(
            l10n.notificationsBatteryToggleTitle,
            l10n.notificationsBatteryToggleSubtitle,
            advanced: true,
            near: [l10n.notificationsStayConnectedTitle],
          ),
        ],
      ],
      master: l10n.notificationsTitle,
    ),
    // Reply reminders and greetings.
    ...fromFeatures(SettingsSection.notifications, notifications),
    ...under(
      [l10n.settingsLookTitle],
      Icons.palette_outlined,
      const LookScreen(),
      [
        _Row(l10n.appearanceDesign, null),
        _Row(
          l10n.appearanceThemeHeading,
          [
            l10n.appearanceThemeLight,
            l10n.appearanceThemeDark,
            'AMOLED',
          ].join(' · '),
        ),
        _Row(l10n.appearanceAccentHeading, null),
        _Row(l10n.appearanceTextSize, l10n.appearanceTextSizeHint),
        if (appIconSupported) _Row(l10n.appearanceAppIcon, null),
        _Row(l10n.settingsSurfacesTitle, l10n.settingsSurfacesSubtitle),
        _Row(
          l10n.appearanceDensityHeading,
          null,
          advanced: true,
          setting: AdvancedSetting.density,
        ),
        _Row(
          l10n.appearanceMessageTextSize,
          null,
          advanced: true,
          setting: AdvancedSetting.messageTextSize,
        ),
        if (!context.isMac)
          _Row(
            l10n.mainScreenSettingsTitle,
            homeBar
                ? l10n.mainScreenSettingsSubtitleBar
                : l10n.mainScreenSettingsSubtitle,
            advanced: true,
          ),
        _Row(
          l10n.appearanceHideDeletedTitle,
          l10n.appearanceHideDeletedSubtitle,
          advanced: true,
          setting: AdvancedSetting.hideDeleted,
        ),
        _Row(
          l10n.appearanceEmojiBubbleTitle,
          l10n.appearanceEmojiBubbleSubtitle,
          advanced: true,
          setting: AdvancedSetting.emojiBubble,
        ),
        _Row(
          l10n.appearanceRailMultiSelectTitle,
          l10n.appearanceRailMultiSelectSubtitle,
          advanced: true,
          setting: AdvancedSetting.severalNetworks,
        ),
      ],
    ),
    if (!context.isMac)
      ...under(
        [
          l10n.settingsLookTitle,
          l10n.settingsAdvancedTitle,
          l10n.mainScreenSettingsTitle,
        ],
        Icons.space_dashboard_outlined,
        const MainScreenSettingsScreen(),
        [
          if (homeBar)
            _Row(
              l10n.mainScreenBarHeading,
              null,
              setting: AdvancedSetting.chatListIcons,
            ),
          _Row(
            l10n.mainScreenTitleHeading,
            l10n.mainScreenTitleHeadingSubtitle,
            setting: AdvancedSetting.chatListTitle,
          ),
          _Row(
            l10n.mainScreenShortcutsHeading,
            l10n.mainScreenShortcutsSubtitle,
            setting: AdvancedSetting.chatListIcons,
          ),
        ],
      ),
    ...under(
      [l10n.settingsSectionChats, l10n.settingsStorageTitle],
      Icons.sd_storage_outlined,
      const StorageScreen(),
      [
        _Row(l10n.storageAutoDownloadTitle, l10n.storageAutoDownloadSubtitle),
        if (showKeepPhotos) _Row(l10n.keepPhotosTitle, l10n.keepPhotosSubtitle),
        if (showRaiseToListen)
          _Row(l10n.raiseToListenTitle, l10n.raiseToListenSubtitle),
        _Row(l10n.appearanceAutoplayTitle, l10n.appearanceAutoplaySubtitle),
        _Row(l10n.storageSpaceTitle, l10n.storageSpaceSubtitle),
        _Row(l10n.storageLimitTitle, null),
        _Row(l10n.storageClear, null),
        _Row(
          l10n.storagePrefetchTitle,
          l10n.storagePrefetchSubtitle,
          advanced: true,
          setting: AdvancedSetting.loadAhead,
        ),
      ],
    ),
    ...under(
      [l10n.settingsSectionPrivacyAndSecurity, l10n.settingsAppLockTitle],
      Icons.pin_outlined,
      const AppLockSettingsScreen(),
      [
        _Row(l10n.appLockSwitchTitle, l10n.appLockSwitchSubtitle),
        _Row(
          l10n.appLockBiometricsTitle,
          l10n.appLockBiometricsSubtitle,
          near: [l10n.appLockSwitchTitle],
        ),
        _Row(l10n.appLockAfterTitle, null, near: [l10n.appLockSwitchTitle]),
      ],
    ),
    if (showSms)
      ...under(
        [l10n.settingsBridgesTitle, l10n.settingsSmsTitle],
        Icons.sms_outlined,
        const SmsScreen(),
        master: l10n.smsDefaultAppTitle,
        [
          _Row(l10n.smsRoleTitle, l10n.smsRoleSubtitle),
          _Row(l10n.smsRcsTitle, null),
        ],
      ),
    ...under(
      ai,
      Icons.auto_awesome_outlined,
      const AiSettingsScreen(),
      [
        _Row(l10n.aiWhereTitle, l10n.aiWhereSubtitle),
        if (showSennitAi)
          _Row(l10n.endpointsLlmProviderSennitAi, l10n.aiSourceSennitAiBody),
        if (onDeviceLlmSupported)
          _Row(l10n.endpointsLlmProviderOnDevice, l10n.aiSourceOnDeviceBody),
        _Row(l10n.aiSourceServerTitle, l10n.aiSourceServerBody),
        _Row(
          l10n.aiSplitTitle,
          l10n.aiAdvancedSubtitle,
          keywords: [l10n.aiAdvancedTitle],
          advanced: true,
          setting: AdvancedSetting.aiSources,
        ),
        _Row(l10n.aiFeaturesTitle, l10n.aiFeaturesSubtitle),
        _Row(l10n.aiPrivacyTitle, l10n.aiPrivacySubtitle),
        _Row(l10n.aiSettingHistoryTitle, l10n.aiSettingHistorySubtitle),
      ],
      gate: ProFeature.aiReplies,
    ),
    ...under(
      [...ai, l10n.settingsAdvancedTitle, l10n.aiSplitTitle],
      Icons.tune_rounded,
      const AiAdvancedScreen(),
      [
        _Row(l10n.aiCapabilityChat, l10n.aiCapabilityChatSubtitle),
        _Row(l10n.aiCapabilitySearch, l10n.aiCapabilitySearchSubtitle),
        _Row(l10n.aiCapabilityVoice, l10n.aiCapabilityVoiceSubtitle),
        _Row(
          l10n.endpointsTranscriptionLanguageField,
          l10n.endpointsTranscriptionLanguageHelper,
          setting: AdvancedSetting.voiceLanguage,
        ),
        _Row(
          l10n.endpointsAutoTranscribeTitle,
          l10n.endpointsAutoTranscribeSubtitle,
        ),
        _Row(
          l10n.settingsNetworksSectionTitle,
          l10n.aiVoiceNetworksSubtitle,
          setting: AdvancedSetting.voiceNetworks,
        ),
      ],
      gate: ProFeature.aiReplies,
    ),
    ...under(
      [...ai, l10n.aiSourceServerTitle],
      Icons.dns_outlined,
      const EndpointsScreen(),
      [
        _Row(l10n.endpointsLlmTitle, l10n.endpointsLlmSubtitle),
        _Row(l10n.endpointsThinkingTitle, l10n.endpointsThinkingSubtitle),
        _Row(l10n.endpointsLimitsTitle, l10n.endpointsLimitsSubtitle),
        _Row(l10n.endpointsEmbeddingsTitle, l10n.endpointsEmbeddingsSubtitle),
        _Row(
          l10n.endpointsTranscriptionTitle,
          l10n.endpointsTranscriptionSubtitle,
        ),
      ],
      gate: ProFeature.aiReplies,
    ),
    ...under(
      [...ai, l10n.settingsModelsTitle],
      Icons.memory_rounded,
      const ModelsScreen(),
      master: l10n.modelsChatSection,
      [
        _Row(l10n.settingsModelsTitle, l10n.aiModelsIndependent),
        if (onDeviceLlmSupported)
          _Row(l10n.modelsUseForAiTitle, l10n.modelsUseForAiSubtitle),
        _Row(l10n.modelsUseForSearchTitle, l10n.modelsUseForSearchSubtitle),
        _Row(l10n.modelsUseForVoiceTitle, l10n.modelsUseForVoiceSubtitle),
      ],
      gate: ProFeature.aiReplies,
    ),
    ...under(
      [...ai, l10n.aiFeaturesTitle],
      Icons.auto_awesome_outlined,
      const AiFeaturesScreen(),
      [
        for (final feature in AiFeatureSwitch.values)
          _Row(aiFeatureTitle(l10n, feature), aiFeatureBody(l10n, feature)),
        _Row(
          l10n.aiPromptsSectionTitle,
          l10n.aiPromptsSectionIntro,
          advanced: true,
          setting: AdvancedSetting.prompts,
        ),
      ],
      gate: ProFeature.aiReplies,
    ),
    // Discover.
    ...fromFeatures(SettingsSection.start, const []),
    // The companion.
    ...fromFeatures(SettingsSection.aiFeatures, [...ai, l10n.aiFeaturesTitle]),
    ...under(
      [...ai, l10n.aiFeaturesTitle, l10n.settingsAutoReplyTitle],
      Icons.reply_all_rounded,
      const AutoReplyScreen(),
      [
        _Row(
          l10n.autoReplyRulesTitle,
          l10n.autoReplyRulesSubtitle,
          setting: AdvancedSetting.autoReply,
        ),
      ],
      gate: ProFeature.aiReplies,
    ),
    ...under(
      [...ai, l10n.aiFeaturesTitle, l10n.personMemorySettingsTitle],
      Icons.person_search_outlined,
      const PersonMemorySettingsScreen(),
      master: l10n.personMemoryUseInAi,
      [
        _Row(l10n.personMemoryAutoTitle, l10n.personMemoryAutoSubtitle),
        _Row(
          l10n.personMemoryEncryptedTitle,
          l10n.personMemoryEncryptedSubtitle,
        ),
      ],
      gate: ProFeature.aiReplies,
    ),
    ...under(
      [...ai, l10n.aiPrivacyTitle],
      Icons.shield_outlined,
      const AiPrivacyScreen(),
      [
        _Row(l10n.aiPrivacyWhereTitle, l10n.aiPrivacySubtitle),
        _Row(l10n.aiPrivacyEncryptedTitle, null),
      ],
      gate: ProFeature.aiReplies,
    ),
    ...under(
      [l10n.settingsSectionPrivacyAndSecurity, l10n.settingsLinkPreviewsTitle],
      Icons.link_rounded,
      const LinkPreviewsScreen(),
      master: l10n.linkPreviewsShowTitle,
      [
        _Row(l10n.linkPreviewsShowTitle, l10n.linkPreviewsShowSubtitle),
        _Row(
          l10n.linkPreviewsEncryptedTitle,
          l10n.linkPreviewsEncryptedWarning,
          advanced: true,
          setting: AdvancedSetting.previewsEncrypted,
        ),
        _Row(
          l10n.settingsNetworksSectionTitle,
          l10n.linkPreviewsNetworksSubtitle,
          advanced: true,
          setting: AdvancedSetting.previewNetworks,
        ),
        _Row(
          l10n.linkPreviewsCacheTitle,
          l10n.linkPreviewsCacheSubtitle,
          advanced: true,
        ),
      ],
    ),
    ...under(
      [l10n.settingsSectionAccount, l10n.settingsDeviceSyncTitle],
      Icons.sync_rounded,
      const DeviceSyncScreen(),
      [
        _Row(l10n.deviceSyncEnableTitle, l10n.deviceSyncEnableSubtitle),
        _Row(
          l10n.deviceSyncSecretsTitle,
          l10n.deviceSyncSecretsSubtitle,
          advanced: true,
          setting: AdvancedSetting.syncSecrets,
          near: [l10n.deviceSyncEnableTitle],
        ),
      ],
    ),
    ...under(
      [l10n.settingsSectionPrivacyAndSecurity, l10n.settingsRecoveryKeyTitle],
      Icons.key_rounded,
      const SecurityScreen(),
      master: l10n.securityRecoveryTitle,
      [
        _Row(l10n.securityRecoveryTitle, l10n.securityRecoverySubtitle),
        _Row(
          l10n.securityReplaceKeyButton,
          null,
          advanced: true,
          near: [l10n.securityRecoveryTitle],
        ),
        _Row(l10n.securityRestoreTitle, l10n.securityRestoreSubtitle),
      ],
    ),
    ...under(
      [l10n.settingsSectionPrivacyAndSecurity, l10n.settingsBackupTitle],
      Icons.archive_outlined,
      const BackupScreen(),
      [
        _Row(l10n.backupExportSectionTitle, l10n.backupExportSectionSubtitle),
        _Row(l10n.backupIncludeMediaTitle, l10n.backupIncludeMediaSubtitle),
        _Row(l10n.backupRestoreSectionTitle, l10n.backupRestoreSectionSubtitle),
      ],
    ),
    ...under(
      [l10n.settingsLookTitle, l10n.settingsSurfacesTitle],
      Icons.widgets_outlined,
      const SurfacesScreen(),
      [
        _Row(l10n.surfacesWidgetsTitle, l10n.surfacesWidgetsSubtitle),
        _Row(l10n.surfacesWatchTitle, l10n.surfacesWatchSubtitle),
        _Row(
          l10n.surfacesNamesTitle,
          l10n.surfacesNamesSubtitle,
          advanced: true,
          setting: AdvancedSetting.widgetNames,
          near: [l10n.surfacesWidgetsTitle],
        ),
        _Row(
          l10n.settingsNetworksSectionTitle,
          l10n.surfacesNetworksSubtitle,
          advanced: true,
          setting: AdvancedSetting.widgetNetworks,
          near: [l10n.surfacesWidgetsTitle],
        ),
        _Row(
          l10n.surfacesPreviewsTitle,
          l10n.surfacesPreviewsSubtitle,
          advanced: true,
          setting: AdvancedSetting.widgetPreviews,
          near: [l10n.surfacesWidgetsTitle],
        ),
      ],
    ),
    if (nativeCalendarPlatform)
      ...under(
        [l10n.settingsSectionChats, l10n.deviceCalendarTitle],
        Icons.event_outlined,
        const DeviceCalendarScreen(),
        [
          _Row(l10n.deviceCalendarUseSection, l10n.deviceCalendarUseSubtitle),
          _Row(
            l10n.deviceCalendarMirrorTitle,
            l10n.deviceCalendarMirrorSubtitle,
            advanced: true,
            setting: AdvancedSetting.calendarMirror,
          ),
          _Row(
            l10n.deviceCalendarTargetSection,
            l10n.deviceCalendarTargetSubtitle,
          ),
        ],
      ),
    ...under(
      [l10n.settingsToolsTitle, l10n.settingsIntegrationsTitle],
      Icons.home_outlined,
      const IntegrationsScreen(),
      [
        _Row(l10n.integrationsCalendarTitle, l10n.integrationsCalendarSubtitle),
        _Row(
          l10n.integrationsCalendarForAiTitle,
          l10n.integrationsCalendarForAiSubtitle,
        ),
        _Row(
          l10n.integrationsHomeAssistantTitle,
          l10n.integrationsHomeAssistantSubtitle,
        ),
        _Row(
          l10n.integrationsPaperlessTitle,
          l10n.integrationsPaperlessSubtitle,
        ),
      ],
      gate: ProFeature.integrations,
    ),
    if (showSennitWeb)
      ...under(
        [l10n.settingsSectionAccount, l10n.settingsSennitWebTitle],
        Icons.language_rounded,
        const SennitWebScreen(),
        master: l10n.sennitWebBundleTitle,
        [
          _Row(l10n.sennitWebServeTitle, l10n.sennitWebServeSubtitle),
          _Row(l10n.sennitWebRelayTitle, null),
        ],
      ),
    ...under(
      [l10n.settingsToolsTitle, l10n.settingsMcpTitle],
      Icons.terminal_rounded,
      const McpScreen(),
      master: l10n.mcpRunServerTitle,
      [
        _Row(l10n.mcpRunServerTitle, null),
        _Row(l10n.mcpTunnelTitle, null),
        _Row(l10n.mcpApiKeysTitle, null),
      ],
      gate: ProFeature.mcpServer,
    ),
  ];
}

/// One result: the row's name and the pages it sits under. A tap goes there.
class SettingsSearchResult extends StatelessWidget {
  const SettingsSearchResult({
    super.key,
    required this.entry,
    this.changed = false,
  });

  final SettingsSearchEntry entry;

  /// Whether it differs from its default.
  final bool changed;

  @override
  Widget build(BuildContext context) {
    final open = entry.open;
    final subtitle = entry.subtitle;
    final lines = [
      if (entry.trail.isNotEmpty) entry.trail.join(' › '),
      ?subtitle,
    ];
    return ListTile(
      leading: entry.icon == null ? null : Icon(entry.icon),
      title: Text(entry.title),
      subtitle: lines.isEmpty
          ? null
          : Text(
              lines.join('\n'),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            ),
      isThreeLine: lines.length > 1,
      trailing: changed
          ? SettingsBadge(context.l10n.settingsChangedBadge)
          : const Icon(Icons.chevron_right_rounded),
      onTap: open == null ? null : () => open(context),
    );
  }
}

/// A word in a tinted pill at the end of a row.
class SettingsBadge extends StatelessWidget {
  const SettingsBadge(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: WeftSpace.sm, vertical: 3),
    decoration: BoxDecoration(
      color: context.colors.primary.withValues(alpha: 0.12),
      borderRadius: WeftRadius.pill,
    ),
    child: Text(
      text,
      style: context.text.labelSmall?.copyWith(
        color: context.colors.primary,
        fontWeight: FontWeight.w700,
      ),
    ),
  );
}

/// The field at the top of the settings screen.
class SettingsSearchField extends StatelessWidget {
  const SettingsSearchField({
    super.key,
    required this.controller,
    required this.onChanged,
  });

  final TextEditingController controller;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: controller,
      inputFormatters: const [TabMovesFocusFormatter()],
      onChanged: onChanged,
      textInputAction: TextInputAction.search,
      decoration: InputDecoration(
        isDense: true,
        hintText: context.l10n.settingsSearchHint,
        prefixIcon: const Icon(Icons.search_rounded, size: 20),
        suffixIcon: controller.text.isEmpty
            ? null
            : IconButton(
                tooltip: context.l10n.settingsSearchClear,
                icon: const Icon(Icons.close_rounded, size: 18),
                onPressed: () {
                  controller.clear();
                  onChanged('');
                },
              ),
        border: const OutlineInputBorder(borderRadius: WeftRadius.pill),
      ),
    );
  }
}
