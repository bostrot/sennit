import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_merge/weft_merge.dart';
import 'package:weft_store/weft_store.dart';

import '../services/contacts/device_contacts.dart' show kContactNamesCacheKey;
import 'localisation.dart';
import 'providers.dart';
import 'stores.dart';

/// The one-to-one chats a typed phone number belongs to, by chat id, each
/// with the number it was found by. Empty for a query that is no number.
///
/// Every place that finds a chat by typing asks this, so a number finds the
/// same people everywhere. Nothing is looked up anywhere but in what is on
/// the device already.
final phoneMatchesProvider = Provider.autoDispose
    .family<Map<String, KnownPhone>, String>((ref, query) {
      // The index is only built once somebody types a number.
      if (!looksLikePhoneNumber(query)) return const {};
      return ref.watch(phoneIndexProvider).search(query);
    });

/// The numbers behind every chat; see [buildPhoneIndex].
final phoneIndexProvider = Provider.autoDispose<PhoneIndex>((ref) {
  final chats = ref.watch(chatsProvider).value ?? const <Chat>[];
  Iterable<NetworkHandle> handles;
  try {
    handles = ref.watch(chatRepositoryProvider).identityGraph.handles;
  } on Object {
    // Signed out, or still starting: the titles are all there is.
    handles = const [];
  }
  final settings = storesOrNull(ref)?.settings;
  final region = settings?.getString(WeftSettings.defaultCountryCode)?.trim();
  return buildPhoneIndex(
    chats: chats,
    handles: handles,
    contactIdOf: (handle) =>
        ref.read(chatRepositoryProvider).identityGraph.contactIdOf(handle.id),
    addressBook: ref.watch(addressBookNumbersProvider),
    region: region == null || region.isEmpty ? null : region,
    deviceRegion: ref.watch(deviceCallingCodeProvider),
  );
});

/// The calling code of the region this device is set to.
final deviceCallingCodeProvider = Provider<String?>((ref) {
  for (final locale in WidgetsBinding.instance.platformDispatcher.locales) {
    final code = callingCodeOf(locale.countryCode);
    if (code != null) return code;
  }
  return null;
});

/// Number to name out of the address book, as last read, while the user has
/// it switched on.
final addressBookNumbersProvider = Provider.autoDispose<Map<String, String>>((
  ref,
) {
  ref.watch(settingsRevisionProvider);
  final settings = storesOrNull(ref)?.settings;
  if (settings == null ||
      !settings.getBool(WeftSettings.useDeviceContactNames)) {
    return const {};
  }
  return {
    for (final MapEntry(:key, :value)
        in (settings.getJson(kContactNamesCacheKey) ?? const {}).entries)
      if (value is String && value.trim().isNotEmpty) key: value,
  };
});

/// Collects the numbers of every one-to-one chat: what its own accounts and
/// the others merged into the same contact are known by, a title that is a
/// number, and the numbers the address book has under the same name.
///
/// One pass over each list, whatever their length.
PhoneIndex buildPhoneIndex({
  required Iterable<Chat> chats,
  required Iterable<NetworkHandle> handles,
  required String? Function(NetworkHandle handle) contactIdOf,
  Map<String, String> addressBook = const {},
  String? region,
  String? deviceRegion,
}) {
  final byContact = <String, Set<String>>{};
  final byRoom = <String, Set<String>>{};
  final countries = <String, int>{};
  for (final handle in handles) {
    final number = handlePhone(handle);
    if (number == null) continue;
    if (callingCodeIn(number) case final code?) {
      countries[code] = (countries[code] ?? 0) + 1;
    }
    final contact = contactIdOf(handle);
    if (contact != null) (byContact[contact] ??= {}).add(number);
    if (handle.roomId case final room?) (byRoom[room] ??= {}).add(number);
  }

  // The stored region is the user's word. Without one the device's region is
  // only half an answer, since plenty of phones in Germany are set to US
  // English, so the country most of the user's people are in counts as well.
  final common = countries.entries.fold<MapEntry<String, int>?>(
    null,
    (best, entry) => best == null || entry.value > best.value ? entry : best,
  );
  final regions = region != null
      ? [region]
      : <String>{?deviceRegion, ?common?.key}.toList();

  final byName = <String, Set<String>>{};
  for (final MapEntry(key: number, value: name) in addressBook.entries) {
    if (_isFullName(name)) (byName[_nameKey(name)] ??= {}).add(number);
  }

  return PhoneIndex({
    for (final chat in chats)
      if (!chat.isGroup)
        if (_phonesOf(chat, byContact, byRoom, byName, regions)
            case final phones when phones.isNotEmpty)
          chat.id: phones,
  }, regions: regions);
}

List<KnownPhone> _phonesOf(
  Chat chat,
  Map<String, Set<String>> byContact,
  Map<String, Set<String>> byRoom,
  Map<String, Set<String>> byName,
  List<String> regions,
) {
  final own = <String>{
    ...?byContact[chat.contactId],
    for (final source in chat.sources) ...?byRoom[source.roomId],
  };
  return [
    for (final number in own) KnownPhone.international(number),
    ?KnownPhone.parse(chat.title, regions: regions),
    if (byName[_nameKey(chat.title)] case final numbers?)
      for (final number in _longest(numbers))
        ?KnownPhone.parse(
          _asWritten(number),
          regions: regions,
          fromAddressBook: true,
        ),
  ];
}

/// A number out of the address book's cache, which files it without its plus.
/// Eleven digits that do not start with a zero have their country in front.
String _asWritten(String number) =>
    number.startsWith('0') || number.length < 11 ? number : '+$number';

/// Those of the address book's [numbers] that [query] is, by the rule of
/// [phoneMatchesProvider].
Map<String, KnownPhone> searchNumbers(
  WidgetRef ref,
  Iterable<String> numbers,
  String query,
) {
  if (!looksLikePhoneNumber(query)) return const {};
  final regions = ref.watch(phoneIndexProvider).regions;
  return PhoneIndex({
    for (final number in numbers)
      number: [?KnownPhone.parse(_asWritten(number), regions: regions)],
  }, regions: regions).search(query);
}

/// The book files a number both with its country and as it was written; the
/// second says nothing the first does not.
Iterable<String> _longest(Set<String> numbers) => numbers.where((number) {
  final tail = number.replaceFirst(_leadingZeros, '');
  return !numbers.any(
    (other) => other.length > tail.length && other != number
        ? other.endsWith(tail)
        : false,
  );
});

final RegExp _leadingZeros = RegExp('^0+');
final RegExp _whitespace = RegExp(r'\s+');
final RegExp _digit = RegExp(r'\d');
final RegExp _chineseName = RegExp(r'^[\u4e00-\u9fff]{3,}$');

String _nameKey(String name) =>
    name.trim().toLowerCase().replaceAll(_whitespace, ' ');

/// Whether a name says who somebody is. Half the address book may be an
/// "Anna", which is why merging does not go by a first name either.
bool _isFullName(String name) {
  final key = _nameKey(name);
  return !key.contains(_digit) &&
      (key.contains(' ') || _chineseName.hasMatch(key));
}

/// The digits of the number [handle] is known by on its network, or null.
///
/// Only from an id that is a number. `NetworkHandle.phoneE164` is also filled
/// from ids that merely have enough digits in them (an account number, a
/// uuid), and those must not be shown as somebody's phone number.
String? handlePhone(NetworkHandle handle) {
  final id = handle.remoteId.replaceFirst('=2b', '+');
  final digits = id.startsWith('+') ? id.substring(1) : id;
  if (!_wholeNumber.hasMatch(digits)) return null;
  return id.startsWith('+') || _numberedNetworks.contains(handle.network)
      ? digits
      : null;
}

final RegExp _wholeNumber = RegExp(r'^[1-9]\d{6,14}$');

/// Networks whose accounts are phone numbers, written with their country.
const Set<ChatNetwork> _numberedNetworks = {
  ChatNetwork.whatsapp,
  ChatNetwork.sms,
  ChatNetwork.imessage,
};

/// [phone] as a line of its own or part of one: isolated, so the plus stays
/// in front where the text runs right to left.
String isolatedNumber(KnownPhone phone) => '\u2066${phone.label}\u2069';

/// What a row called [title] says to explain that it was found by [phone],
/// or null when the title is that number already.
String? phoneMatchNote(AppL10n l10n, KnownPhone? phone, String title) {
  if (phone == null) return null;
  final shown = title.replaceAll(_nonDigit, '');
  final number = phone.label.replaceAll(_nonDigit, '');
  if (shown == number) return null;
  return phone.fromAddressBook
      ? '${isolatedNumber(phone)} · ${l10n.newChatFromAddressBook}'
      : isolatedNumber(phone);
}

final RegExp _nonDigit = RegExp(r'\D');
