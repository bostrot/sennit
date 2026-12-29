import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show PaintingBinding;
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:flutter_contacts/flutter_contacts.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:weft_domain/weft_domain.dart' show ChatNetwork;
import 'package:weft_store/weft_store.dart';

import '../../app/providers.dart';
import '../../app/stores.dart';
import '../../data/chat_repository.dart' show ChatRepository;
import 'contact_book.dart';

/// How asking for the address book ended.
enum ContactsAccess {
  /// Read, and the preference is on.
  granted,

  /// Refused this time; asking again shows the system prompt again.
  denied,

  /// Refused for good ("Don't ask again"); only the system settings can
  /// change it, so the caller offers those instead of a prompt that will not
  /// appear.
  blocked,
}

/// The address book, folded down to what titling needs: number → name and
/// photo.
///
/// Matching happens entirely on this device — the book never leaves the
/// process, and the store only caches it so the very first inbox after a cold
/// start already shows the right names instead of waiting on a platform
/// channel. Photos are small thumbnails written to the app's own storage.
///
/// [request] false reads only when permission is already there, which is what
/// a background refresh wants: a system prompt nobody tapped for is a prompt
/// that gets denied.
Future<(ContactBook?, ContactsAccess)> loadDeviceContacts({
  bool request = true,
  String? defaultCountryCode,
}) async {
  try {
    final status = request
        ? await FlutterContacts.permissions.request(PermissionType.read)
        : await FlutterContacts.permissions.check(PermissionType.read);
    switch (status) {
      case PermissionStatus.granted || PermissionStatus.limited:
        break;
      case PermissionStatus.permanentlyDenied || PermissionStatus.restricted:
        return (null, ContactsAccess.blocked);
      default:
        return (null, ContactsAccess.denied);
    }
    final contacts = await FlutterContacts.getAll(
      properties: {
        ContactProperty.name,
        ContactProperty.phone,
        ContactProperty.photoThumbnail,
        // Birthdays, for occasion greetings; read with the rest so the book
        // is one walk over the platform channel.
        ContactProperty.event,
      },
    );
    final photos = await _writePhotos(contacts);
    final details = await _readDetails();
    final book = ContactBook.fromEntries([
      for (final contact in contacts)
        ...contactEntries(
          contact,
          photoPath: photos[contact.id],
          rawBirthdays: details.birthdays[contact.id] ?? const [],
          telegramIds: details.telegram[contact.id] ?? const [],
        ),
    ], defaultCountryCode: defaultCountryCode);
    return (book, ContactsAccess.granted);
  } on Object catch (error) {
    // The kind of error, never its text: that may quote a contact.
    debugPrint('weft: could not read device contacts: ${error.runtimeType}');
    return (null, ContactsAccess.denied);
  }
}

/// [contact] as the book files it: once, or once per birthday when the
/// accounts it is put together from disagree about the day.
@visibleForTesting
List<ContactEntry> contactEntries(
  Contact contact, {
  String? photoPath,
  List<String> rawBirthdays = const [],
  List<String> telegramIds = const [],
}) {
  final birthdays = <String>{
    for (final event in contact.events)
      if (event.label.label == EventLabel.birthday)
        ?contactBirthday(
          '${event.year == null ? '-' : event.year.toString().padLeft(4, '0')}'
          '-${event.month}-${event.day}',
        )?.encode(),
    for (final raw in rawBirthdays) ?contactBirthday(raw)?.encode(),
  };
  return [
    for (final String? birthday in birthdays.isEmpty ? const [null] : birthdays)
      ContactEntry(
        name: contact.displayName ?? '',
        id: contact.id,
        photoPath: photoPath,
        numbers: [
          for (final phone in contact.phones) ...[
            // Android's own E.164 first: it was formatted against the
            // phone's region, which is the one thing Dart cannot know. It
            // leaves out an extension, and is a company's own line then.
            if (!ContactBook.hasExtension(phone.number))
              ?phone.normalizedNumber,
            phone.number,
          ],
        ],
        birthday: birthday,
        accounts: [
          for (final id in telegramIds)
            contactAccount(ChatNetwork.telegram.id, id),
        ],
      ),
  ];
}

const MethodChannel _detailsChannel = MethodChannel(
  'com.bostrot.weft/contact_details',
);

/// What the contacts plugin leaves out on Android, by contact id: birthdays
/// as they are written there — it drops those with a time, for one — and the
/// account ids Telegram files under its contacts.
Future<
  ({Map<String, List<String>> birthdays, Map<String, List<String>> telegram})
>
_readDetails() async {
  const none = (
    birthdays: <String, List<String>>{},
    telegram: <String, List<String>>{},
  );
  if (!Platform.isAndroid) return none;
  Map<String, List<String>> read(Object? raw) => {
    if (raw is Map)
      for (final MapEntry(:key, :value) in raw.entries)
        if (key is String && value is List) key: [...value.whereType<String>()],
  };
  try {
    final raw = await _detailsChannel.invokeMapMethod<String, Object?>('read');
    return (
      birthdays: read(raw?['birthdays']),
      telegram: read(raw?['telegram']),
    );
  } on Object catch (error) {
    debugPrint('weft: could not read contact rows: ${error.runtimeType}');
    return none;
  }
}

/// Writes each contact's thumbnail to disk and returns contact id → path.
///
/// A file is rewritten only when its size changed, and files for contacts
/// that are gone or lost their photo are deleted, so a refresh after one edit
/// in the address book costs one write rather than a thousand.
Future<Map<String, String>> _writePhotos(List<Contact> contacts) async {
  final out = <String, String>{};
  try {
    final dir = Directory(
      '${(await getApplicationSupportDirectory()).path}/contact-photos',
    );
    await dir.create(recursive: true);
    final keep = <String>{};
    var rewrote = false;
    for (final contact in contacts) {
      final id = contact.id;
      final bytes = contact.photo?.thumbnail;
      if (id == null || bytes == null || bytes.isEmpty) continue;
      final file = File(
        '${dir.path}/${id.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_')}.jpg',
      );
      if (!file.existsSync() || file.lengthSync() != bytes.length) {
        await file.writeAsBytes(bytes, flush: true);
        rewrote = true;
      }
      keep.add(file.path);
      out[id] = file.path;
    }
    await for (final entry in dir.list()) {
      if (entry is File && !keep.contains(entry.path)) await entry.delete();
    }
    // A rewritten file keeps its path, and the image cache would keep showing
    // the old face under it.
    if (rewrote) PaintingBinding.instance.imageCache.clear();
  } on Object catch (error) {
    debugPrint('weft: could not store contact photos: ${error.runtimeType}');
  }
  return out;
}

/// The settings key of the cached number→name map.
const String kContactNamesCacheKey = 'contacts.device_names_cache';

/// Where versions before 1.0.54 cached number→birthday. Only removed now: a
/// copy would outlive the permission to read the address book.
const String kContactBirthdaysCacheKey = 'contacts.device_birthdays_cache';

/// The settings key of the cached number→photo-path map.
const String kContactPhotosCacheKey = 'contacts.device_photos_cache';

/// The settings key recording that the SMS prompt for contacts was dismissed.
const String kContactsSmsPromptDismissedKey = 'contacts.sms_prompt_dismissed';

/// The stored country calling code, or null.
String? _countryCode(SettingsStore settings) {
  final stored = settings.getString(WeftSettings.defaultCountryCode)?.trim();
  return stored == null || stored.isEmpty ? null : stored;
}

/// Asks for the address book and, when it is given, turns names on.
///
/// The one path every "use my contacts" button takes — setup, the settings
/// switch, the SMS screen and the strip in an SMS chat — so the permission
/// prompt always belongs to a tap and the cache is always written the same
/// way.
Future<ContactsAccess> enableDeviceContacts(
  SettingsStore settings, {
  required VoidCallback onChanged,
}) async {
  final (book, access) = await loadDeviceContacts(
    defaultCountryCode: _countryCode(settings),
  );
  if (book == null) return access;
  _writeCache(settings, book);
  settings.setBool(WeftSettings.useDeviceContactNames, value: true);
  onChanged();
  return ContactsAccess.granted;
}

void _writeCache(SettingsStore settings, ContactBook book) {
  final cache = book.toCache();
  settings
    ..setJson(kContactNamesCacheKey, cache.names)
    ..setJson(kContactPhotosCacheKey, cache.photos)
    ..remove(kContactBirthdaysCacheKey);
}

/// The names and photos of the last read, without anything else. With
/// [isComplete] nothing better will come: the address book cannot be read.
ContactBook _cached(SettingsStore settings, {required bool isComplete}) =>
    ContactBook.fromCache(
      settings.getJson(kContactNamesCacheKey),
      settings.getJson(kContactPhotosCacheKey),
      defaultCountryCode: _countryCode(settings),
      isComplete: isComplete,
    );

/// Reads the address book without asking for it. Replaced in tests.
final deviceContactsReaderProvider =
    Provider<Future<(ContactBook?, ContactsAccess)> Function(String? country)>(
      (ref) =>
          (country) =>
              loadDeviceContacts(request: false, defaultCountryCode: country),
    );

/// Every change of the address book, or null where it says nothing. Replaced
/// in tests.
final deviceContactChangesProvider = Provider<Stream<void>?>(
  (ref) => !kIsWeb && (Platform.isAndroid || Platform.isIOS)
      ? FlutterContacts.onDatabaseChange
      : null,
);

/// How the last read of the address book ended, or null before the first.
class DeviceContactsAccess extends Notifier<ContactsAccess?> {
  @override
  ContactsAccess? build() => null;

  void _ended(ContactsAccess access) => state = access;
}

final deviceContactsAccessProvider =
    NotifierProvider<DeviceContactsAccess, ContactsAccess?>(
      DeviceContactsAccess.new,
    );

/// Reads the address book once per app run and again whenever it changes.
///
/// Outside [contactNamesSyncProvider], which runs again with every changed
/// setting: a change waiting to be read must outlive that, and re-walking a
/// thousand contacts each time was launch jank nobody ordered.
class _ContactsWatch {
  _ContactsWatch(this._ref);

  final Ref _ref;

  /// The book as last read on this run, or null once it may not be read any
  /// more. The cache holds less: names and photos.
  ContactBook? fresh;

  /// Where the book goes: the account shown now.
  ChatRepository? repository;

  bool _on = false;
  Timer? _debounce;
  StreamSubscription<void>? _changes;
  AppLifecycleListener? _lifecycle;
  Future<void>? _reading;
  bool _again = false;

  void start() {
    if (_on) return;
    _on = true;
    _listen();
    // Access given in the system settings: nothing else says so.
    _lifecycle = AppLifecycleListener(
      onResume: () {
        if (_ref.read(deviceContactsAccessProvider) != ContactsAccess.granted) {
          refresh();
        }
      },
    );
    refresh();
  }

  void stop() {
    _on = false;
    _debounce?.cancel();
    unawaited(_changes?.cancel());
    _changes = null;
    _lifecycle?.dispose();
    _lifecycle = null;
    fresh = null;
  }

  void _listen() {
    // A contact added or renamed while Sennit runs shows up without a
    // restart. Debounced: one edit in the contacts app is several provider
    // writes.
    _changes ??= _ref
        .read(deviceContactChangesProvider)
        ?.listen(
          (_) {
            _debounce?.cancel();
            _debounce = Timer(const Duration(seconds: 2), refresh);
          },
          onError: (Object error) {
            debugPrint(
              'weft: cannot watch device contacts: ${error.runtimeType}',
            );
            unawaited(_changes?.cancel());
            _changes = null;
          },
        );
  }

  void refresh() {
    if (_reading != null) {
      _again = true;
      return;
    }
    _reading = _read().whenComplete(() {
      _reading = null;
      if (_again && _on) {
        _again = false;
        refresh();
      }
    });
  }

  Future<void> _read() async {
    final settings = storesOrNull(_ref)?.settings;
    if (settings == null) return;
    final country = _countryCode(settings);
    final (book, access) = await _ref.read(deviceContactsReaderProvider)(
      country,
    );
    // Turned off, or signed out, while it was being read.
    if (!_on || !_ref.mounted) return;
    if (book != null) {
      _listen();
      _writeCache(settings, book);
    }
    fresh = book;
    repository?.setDeviceContacts(book ?? _cached(settings, isComplete: true));
    // Last: greetings wait for this, and go by what was read.
    _ref.read(deviceContactsAccessProvider.notifier)._ended(access);
  }
}

final _contactsWatchProvider = Provider<_ContactsWatch>((ref) {
  final watch = _ContactsWatch(ref);
  ref.onDispose(watch.stop);
  return watch;
});

/// Keeps the repository's address book in step with the preference.
///
/// Watched from the inbox shell so it lives exactly as long as the app shows
/// conversations. Off (the default) applies an empty book, which is also what
/// clears the names the moment the user changes their mind. On, the cached
/// book applies immediately and a fresh read of the address book follows —
/// permission was granted when the toggle was turned on, so the refresh is
/// silent — and again whenever the address book itself changes.
final contactNamesSyncProvider = Provider<void>((ref) {
  ref.watch(settingsRevisionProvider);
  final repository = ref.watch(chatRepositoryProvider);
  final stores = storesOrNull(ref);
  if (stores == null) return;
  final settings = stores.settings;
  if (settings.getString(kContactBirthdaysCacheKey) != null) {
    settings.remove(kContactBirthdaysCacheKey);
  }
  final watch = ref.read(_contactsWatchProvider)..repository = repository;

  if (!settings.getBool(WeftSettings.useDeviceContactNames)) {
    watch.stop();
    repository.setDeviceContacts(ContactBook.empty);
    return;
  }

  final countryCode = _countryCode(settings);
  final fresh = watch.fresh;
  final access = ref.read(deviceContactsAccessProvider);
  final isRefused = access != null && access != ContactsAccess.granted;
  repository.setDeviceContacts(
    fresh ?? _cached(settings, isComplete: isRefused),
  );
  watch.start();
  // The numbers are read against another country now, or the permission may
  // have come since the last read.
  if ((fresh != null && fresh.defaultCountryCode != countryCode) || isRefused) {
    watch.refresh();
  }
});
