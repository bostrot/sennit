import 'package:weft_store/weft_store.dart' show SettingsStore, WeftSettings;

/// What somebody said yes to. The two are stored apart, so that what each of
/// them allows can change without asking about the other.
enum UsageConsent {
  /// Nothing, or no answer yet.
  none,

  /// The question asked now: what `kUsageList` names, and nothing else.
  current,

  /// The question asked up to 1.0.53: screens, features and the platform. It
  /// did not name the system's version.
  earlier;

  /// This device's own answer first, whatever an earlier one that arrives from
  /// another device or out of a backup may say.
  static UsageConsent of(SettingsStore settings) =>
      switch (settings.getString(WeftSettings.usageAllowed)) {
        'true' => current,
        null when settings.getBool(WeftSettings.usageStats) => earlier,
        _ => none,
      };

  /// Whether there is an answer, on this device or an earlier one from any of
  /// the account's.
  static bool answered(SettingsStore settings) =>
      settings.getString(WeftSettings.usageAllowed) != null ||
      settings.getString(WeftSettings.usageStats) != null ||
      settings.getBool(WeftSettings.usageStatsAsked);
}

/// Writes this device's answer down, from the question or from the switch. A
/// yes is always one to the question asked now. Where an earlier yes applied,
/// that one ends, and with it on the account's other devices.
void answerUsageStats(SettingsStore settings, {required bool allowed}) {
  if (UsageConsent.of(settings) == UsageConsent.earlier) {
    settings.setBool(WeftSettings.usageStats, value: false);
  }
  settings.setBool(WeftSettings.usageAllowed, value: allowed);
}
