import 'localisation.dart';

/// Where a setting is, for a sentence that sends somebody there.
///
/// Built from the titles the pages carry, so a page that is renamed or moved
/// cannot leave a help text behind that points nowhere.
abstract final class SettingsPaths {
  static String ai(AppL10n l10n) => _path(l10n, [l10n.settingsAiTitle]);

  static String integrations(AppL10n l10n) =>
      _path(l10n, [l10n.settingsToolsTitle, l10n.settingsIntegrationsTitle]);

  static String privacy(AppL10n l10n) =>
      _path(l10n, [l10n.settingsSectionPrivacyAndSecurity]);

  static String recoveryKey(AppL10n l10n) => _path(l10n, [
    l10n.settingsSectionPrivacyAndSecurity,
    l10n.settingsRecoveryKeyTitle,
  ]);

  /// Under Account rather than Tools & connections: that is where everybody
  /// sees it, whatever "Show advanced settings" says.
  static String sennitWeb(AppL10n l10n) =>
      _path(l10n, [l10n.settingsSectionAccount, l10n.settingsSennitWebTitle]);

  static String deviceSync(AppL10n l10n) =>
      _path(l10n, [l10n.settingsSectionAccount, l10n.settingsDeviceSyncTitle]);

  static String discover(AppL10n l10n) =>
      _path(l10n, [l10n.settingsHelpTitle, l10n.discoverTitle]);

  static String statuses(AppL10n l10n) =>
      _path(l10n, [l10n.settingsSectionChats, l10n.settingsStatusesTitle]);

  static String _path(AppL10n l10n, List<String> pages) =>
      [l10n.settingsTitle, ...pages].join(' › ');
}
