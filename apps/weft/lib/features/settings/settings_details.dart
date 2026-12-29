import '../../app/localisation.dart';

/// What stands folded under "Show more", for the settings search can find,
/// by the setting's title.
///
/// Search reads it beside the row's line, so a word that was folded away
/// still leads to its setting. `short_settings_test.dart` checks that no
/// folded text of a row in search is missing.
Map<String, String> settingsDetails(AppL10n l10n) => {
  l10n.notificationsShowPreviewsTitle: l10n.notificationsShowPreviewsMore,
  l10n.callAppsTitle: l10n.callAppsMore,
  l10n.notificationsPushTitle: l10n.notificationsPushMore,
  l10n.notificationsStayConnectedTitle: l10n.notificationsStayConnectedMore,
  l10n.aiAdvancedTitle: l10n.aiAdvancedMore,
  l10n.endpointsLlmTitle: l10n.endpointsLlmMore,
  l10n.endpointsLimitsTitle: l10n.endpointsLimitsMore,
  l10n.endpointsEmbeddingsTitle: l10n.endpointsEmbeddingsMore,
  l10n.endpointsTranscriptionTitle: l10n.endpointsTranscriptionMore,
  l10n.modelsUseForSearchTitle: l10n.modelsUseForSearchMore,
  l10n.linkPreviewsShowTitle: l10n.linkPreviewsShowMore,
  l10n.linkPreviewsEncryptedTitle: l10n.linkPreviewsEncryptedMore,
  l10n.linkPreviewsCacheTitle: l10n.linkPreviewsCacheMore,
  l10n.securityRecoveryTitle: l10n.securityRecoveryMore,
  l10n.securityRestoreTitle: l10n.securityRestoreMore,
  l10n.surfacesWatchTitle: l10n.surfacesWatchMore,
  l10n.integrationsCalendarTitle: l10n.integrationsCalendarMore,
  l10n.integrationsHomeAssistantTitle: l10n.integrationsHomeAssistantMore,
  l10n.occasionsAutoSendTitle: l10n.occasionsAutoSendMore,
  l10n.occasionsUpcomingTitle: l10n.occasionsUpcomingMore,
  l10n.replyRemindersEnableTitle: l10n.replyRemindersEnableMore,
  l10n.companionEnableTitle: l10n.companionSettingsMore,
  l10n.companionToolsWriteTitle: l10n.companionToolsWriteMore,
};
