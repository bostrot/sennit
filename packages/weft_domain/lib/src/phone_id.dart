/// Which account ids are phone numbers.
///
/// Most are not, however many digits they have: a Telegram or Facebook account
/// number, a Signal uuid, and the hidden id (`lid-184320151555123`) WhatsApp
/// gives people whose number it does not show. Taking one for a number gives a
/// chat the name of whoever has that number.
library;

import 'network.dart';

final RegExp _number = RegExp(r'^[1-9]\d{6,14}$');
final RegExp _hidden = RegExp(r'^lid-\d+$');
final RegExp _nonDigit = RegExp(r'\D');

/// Networks whose accounts are phone numbers, written with their country.
const Set<ChatNetwork> _numbered = {
  ChatNetwork.whatsapp,
  ChatNetwork.sms,
  ChatNetwork.imessage,
};

/// The phone number (`+4915112345678`) the account [remoteId] on [network] is,
/// or null when the id is not one.
///
/// An id counts when its network numbers people by phone, or when it is
/// written with the plus only a phone number has (`=2b` in a Matrix id).
String? phoneFromRemoteId(ChatNetwork network, String remoteId) {
  final id = remoteId.replaceFirst('=2b', '+');
  final plus = id.startsWith('+');
  if (!plus && !_numbered.contains(network)) return null;
  final digits = plus ? id.substring(1) : id;
  // WhatsApp's bridge takes no longer one for a number either: that is a
  // hidden id without its prefix.
  if (!plus && network == ChatNetwork.whatsapp && digits.length > 13) {
    return null;
  }
  return _number.hasMatch(digits) ? '+$digits' : null;
}

/// Whether [remoteId] is an id WhatsApp uses in place of the phone number.
bool isHiddenPhoneId(ChatNetwork network, String remoteId) =>
    network == ChatNetwork.whatsapp && _hidden.hasMatch(remoteId);

/// The number in one of the identifiers a bridge lists for somebody
/// (`tel:+4915112345678`), or null for any other kind.
String? phoneFromIdentifier(Object? identifier) {
  if (identifier is! String || !identifier.startsWith('tel:+')) return null;
  final digits = identifier.substring(5);
  return _number.hasMatch(digits) ? '+$digits' : null;
}

/// The user name on [network] in one of those identifiers
/// (`telegram:somebody`), or null for any other kind, an account's id among
/// them.
String? usernameFromIdentifier(Object? identifier, ChatNetwork network) {
  final scheme = '${network.id}:';
  if (identifier is! String || !identifier.startsWith(scheme)) return null;
  final name = identifier.substring(scheme.length).replaceFirst('@', '');
  return _username.hasMatch(name) ? name : null;
}

final RegExp _username = RegExp(
  r'^(?=.*[A-Za-z])[A-Za-z0-9._][A-Za-z0-9._#-]{0,63}$',
);

/// [phone] as stored for the account [remoteId], or null when it was only made
/// from the digits of an id that is no number, as versions up to 1.0.50 did.
String? checkedPhone(ChatNetwork network, String remoteId, String? phone) {
  // None stays none: the id alone does not say whose account it is.
  if (phone == null || phoneFromRemoteId(network, remoteId) != null) {
    return phone;
  }
  final digits = phone.replaceAll(_nonDigit, '');
  return remoteId.replaceAll(_nonDigit, '').endsWith(digits) ? null : phone;
}
