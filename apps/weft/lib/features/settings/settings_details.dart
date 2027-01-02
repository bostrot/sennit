import '../../app/localisation.dart';

/// What stands folded behind "More", for the settings search can find,
/// by the setting's title.
///
/// Search reads it beside the row's line, so a word that was folded away
/// still leads to its setting. `short_settings_test.dart` checks that no
/// folded text of a row in search is missing.
Map<String, String> settingsDetails(AppL10n l10n) => {
  l10n.notificationsStayConnectedTitle: l10n.notificationsStayConnectedMore,
  l10n.endpointsLlmTitle: l10n.endpointsLlmMore,
  l10n.endpointsTranscriptionTitle: l10n.endpointsTranscriptionMore,
  l10n.linkPreviewsEncryptedTitle: l10n.linkPreviewsEncryptedMore,
  l10n.securityRecoveryTitle: l10n.securityRecoveryMore,
  l10n.surfacesWatchTitle: l10n.surfacesWatchMore,
  l10n.integrationsCalendarTitle: l10n.integrationsCalendarMore,
  l10n.integrationsHomeAssistantTitle: l10n.integrationsHomeAssistantMore,
  l10n.occasionsAutoSendTitle: l10n.occasionsAutoSendMore,
  l10n.occasionsUpcomingTitle: l10n.occasionsUpcomingMore,
  l10n.smsRoleTitle: l10n.smsRoleMore,
  l10n.settingsNetworksSectionTitle: l10n.surfacesNetworksMore,
  l10n.deviceCalendarMirrorTitle: l10n.deviceCalendarMirrorMore,
};
