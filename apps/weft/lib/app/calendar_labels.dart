import '../services/agenda/native_calendar.dart';
import 'localisation.dart' show AppL10n;

/// Where a device calendar lives, in words a picker can show next to its
/// name: the provider for the accounts people know by it ("Google",
/// "DAVx5", "Exchange"), "On this phone" for a calendar nothing syncs, else
/// the account as the OS names it. Null when the OS names none.
String? calendarAccountLabel(DeviceCalendarInfo calendar, AppL10n l10n) {
  if (calendar.localOnly) return l10n.calendarAccountOnPhone;
  final type = calendar.accountType?.toLowerCase() ?? '';
  if (type == 'com.google') return 'Google';
  if (type.contains('davdroid') || type.contains('davx5')) return 'DAVx5';
  if (type.contains('exchange')) return 'Exchange';
  final account = calendar.account?.trim();
  return account == null || account.isEmpty ? null : account;
}

/// A calendar as a picker shows it: "Name (Google)", or the bare name when
/// the account says nothing more.
String calendarPickerLabel(DeviceCalendarInfo calendar, AppL10n l10n) {
  final account = calendarAccountLabel(calendar, l10n);
  if (account == null || account == calendar.name) return calendar.name;
  return '${calendar.name} ($account)';
}
