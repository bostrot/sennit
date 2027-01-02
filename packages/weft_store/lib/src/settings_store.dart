import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'android_secret_saved.dart'
    if (dart.library.js_interop) 'android_secret_saved_web.dart';
import 'device_storage.dart';
import 'index_key.dart';
import 'secrets_unavailable.dart';
import 'weft_database.dart';

/// Non-secret preferences, as a typed key/value store.
///
/// Anything that would be embarrassing in a plain database file — API keys,
/// tokens — belongs in [SecretStore] instead.
class SettingsStore {
  SettingsStore(this._db);

  final WeftDatabase _db;

  String? getString(String key) {
    final rows = _db.raw.select('SELECT value FROM settings WHERE key = ?', [
      key,
    ]);
    return rows.isEmpty ? null : rows.first['value'] as String;
  }

  void setString(String key, String value) {
    _db.raw.execute(
      '''
      INSERT INTO settings (key, value) VALUES (?, ?)
      ON CONFLICT(key) DO UPDATE SET value = excluded.value
      ''',
      [key, value],
    );
  }

  bool getBool(String key, {bool fallback = false}) {
    final raw = getString(key);
    return raw == null ? fallback : raw == 'true';
  }

  void setBool(String key, {required bool value}) =>
      setString(key, value ? 'true' : 'false');

  int? getInt(String key) => int.tryParse(getString(key) ?? '');

  void setInt(String key, int value) => setString(key, '$value');

  double? getDouble(String key) => double.tryParse(getString(key) ?? '');

  void setDouble(String key, double value) => setString(key, '$value');

  Map<String, Object?>? getJson(String key) {
    final raw = getString(key);
    if (raw == null) return null;
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map<String, Object?> ? decoded : null;
    } on FormatException {
      // A corrupt value should read as "unset" rather than crash startup.
      return null;
    }
  }

  void setJson(String key, Map<String, Object?> value) =>
      setString(key, jsonEncode(value));

  /// Writes [value] and says whether that changed anything. One statement, so
  /// of two copies of the app writing the same at once only one hears yes.
  bool change(String key, String value) {
    _db.raw.execute(
      '''
      INSERT INTO settings (key, value) VALUES (?, ?)
      ON CONFLICT(key) DO UPDATE SET value = excluded.value
      WHERE value <> excluded.value
      ''',
      [key, value],
    );
    return _db.raw.updatedRows > 0;
  }

  void remove(String key) =>
      _db.raw.execute('DELETE FROM settings WHERE key = ?', [key]);

  /// Puts [to] in the place of [from], or removes it when that is null. False
  /// when [key] no longer is [from]: another isolate was there first.
  bool replace(String key, String from, String? to) {
    if (to == null) {
      _db.raw.execute('DELETE FROM settings WHERE key = ? AND value = ?', [
        key,
        from,
      ]);
    } else {
      _db.raw.execute(
        'UPDATE settings SET value = ? WHERE key = ? AND value = ?',
        [to, key, from],
      );
    }
    return _db.raw.updatedRows > 0;
  }

  /// All that [change] does, or none of it.
  T together<T>(T Function() change) => _db.transaction(change);

  /// Every stored preference, for device sync to compare against what it last
  /// shared.
  Map<String, String> all() => {
    for (final row in _db.raw.select('SELECT key, value FROM settings'))
      row['key'] as String: row['value'] as String,
  };

  /// The keys that start with [prefix], for settings kept one row each.
  List<String> keysUnder(String prefix) => [
    for (final row in _db.raw.select(
      'SELECT key FROM settings WHERE substr(key, 1, ?) = ?',
      [prefix.length, prefix],
    ))
      row['key'] as String,
  ];
}

/// Whether the window is kept out of screen capture; see
/// [WeftSettings.screenShield].
extension ScreenShieldStart on SettingsStore {
  bool get screenShieldOn => getBool(
    WeftSettings.screenShield,
    fallback: getBool(WeftSettings.screenShieldDefault),
  );

  /// What [screenShieldOn] is to be once every setting is deleted. Null where
  /// nothing was decided and there is nothing to decide it by.
  bool? get screenShieldToKeep {
    if (getString(WeftSettings.screenShield) != null ||
        getString(WeftSettings.screenShieldDefault) != null) {
      return screenShieldOn;
    }
    return all().isEmpty ? null : true;
  }

  /// Decides, the first time this version opens the settings, whether
  /// screenshots start blocked. To be asked before anything else is written: a
  /// new installation is one with no setting at all, and every version wrote
  /// some at its first start. [replaced] when the settings are empty only
  /// because the file with the old ones could not be opened any more.
  void decideScreenShield({required bool replaced}) {
    if (getString(WeftSettings.screenShieldDefault) != null) return;
    setBool(
      WeftSettings.screenShieldDefault,
      value: replaced || all().isNotEmpty,
    );
  }
}

/// An entry the keychain holds but can never decrypt again: it was written
/// under a key that is gone. Not thrown for a keychain that is merely locked
/// or busy — that one still has the entry.
class SecretDamaged implements Exception {
  const SecretDamaged(this.key);

  /// The entry's name, never its value.
  final String key;

  @override
  String toString() => 'SecretDamaged($key)';
}

/// Credentials, in the platform keychain rather than the database.
///
/// Weft asks users to supply their own transcription and embedding endpoints,
/// which means holding their API keys. Those go to Keychain / Keystore /
/// libsecret, never to a file next to the messages.
class SecretStore {
  SecretStore({FlutterSecureStorage? storage})
    // Defaults are already backed by Keychain on Apple platforms, the
    // Keystore-encrypted store on Android, and libsecret on Linux.
    : _storage = DeviceStorage.over(
        storage ?? const FlutterSecureStorage(aOptions: _keepOnError),
      );

  /// The Android plugin's own default deletes what it fails to read — one
  /// entry, or all of them when the Keystore does not answer at start — and
  /// then reports it as never stored. A failed read must stay a failure.
  static const AndroidOptions _keepOnError = AndroidOptions(
    resetOnError: false,
  );

  final DeviceStorage _storage;

  static const String transcriptionApiKey = 'transcription_api_key';
  static const String embeddingApiKey = 'embedding_api_key';
  static const String mcpTunnelToken = 'mcp_tunnel_token';
  static const String homeAssistantToken = 'home_assistant_token';
  static const String llmApiKey = 'llm_api_key';
  static const String paperlessToken = 'paperless_token';

  /// The key Sennit AI's gateway issued for this device's subscription.
  static const String sennitAiKey = 'sennit_ai_key';

  /// The key for the account's free Sennit AI requests, issued only once
  /// the user turned them on. Apart from [sennitAiKey]: that one is the
  /// subscription's.
  static const String sennitAiFreeKey = 'sennit_ai_free_key';

  /// The random id that tells this install apart on a Sennit Pro licence key
  /// (only a salted hash of it is sent). Never synced: it names this device.
  static const String licenseInstallId = 'licence_install_id';

  /// The shared calendars' ICS addresses, one per line. A secret because a
  /// private address is one: Google's, iCloud's and Nextcloud's carry the
  /// token that grants read access in the URL itself.
  static const String calendarIcsUrl = 'calendar_ics_url';

  /// What the user noted about the people they write to, as one JSON blob —
  /// see `PersonMemoryBook`. A secret not because it opens anything but
  /// because it is the most personal thing Sennit keeps outside a message: a
  /// birthday, a partner's name, what someone is going through.
  static const String personMemory = 'person_memory';

  /// Sennit Web's static X25519 key, as a base64 seed. Paired browsers know
  /// its public half from the QR code; losing it unpairs every browser.
  static const String sennitWebKey = 'sennit_web_key';

  /// What this device proves to its Sennit Web relay. The relay files the
  /// device under a hash of it; losing it moves the device's relay address.
  static const String sennitWebRelaySecret = 'sennit_web_relay_secret';

  /// The same for the relay address before this one, with the time until which
  /// it still works, as JSON.
  static const String sennitWebRelayOldSecret = 'sennit_web_relay_old_secret';

  /// The key the Matrix database is encrypted with. Never synced and never
  /// exported: it opens one file on one device.
  static const String matrixDatabaseKey = kMatrixDatabaseKeyEntry;

  /// The recovery key Sennit made for an account, by the account's id, until
  /// the user has saved it. Never synced and never exported: it opens every
  /// encrypted message of that account.
  static const String recoveryKeyPrefix = 'recovery_key.';

  /// How [matrixDatabaseKey] is kept on Apple platforms: readable from the
  /// first unlock after a restart on, so a push that arrives while the phone
  /// is locked can still open the database. The keychain's default, readable
  /// only while unlocked, would leave the background sync locked out.
  ///
  /// Not "this device only", which is what lets an encrypted backup restored
  /// onto a new iPhone keep its session, as it did before the database was
  /// encrypted.
  static const IOSOptions _afterFirstUnlock = IOSOptions(
    accessibility: KeychainAccessibility.first_unlock,
  );
  static const MacOsOptions _afterFirstUnlockMac = MacOsOptions(
    accessibility: KeychainAccessibility.first_unlock,
  );

  /// Reads the Matrix database key. Its own call because the keychain only
  /// finds an item asked for with the options it was written with.
  ///
  /// A damaged entry reads as none: the database it opened cannot be read by
  /// anyone any more, and the answer to that is a new one. The user is signed
  /// out by it, so the entry has to stay damaged for a few seconds first.
  Future<String?> readMatrixDatabaseKey() async {
    try {
      final key = await _tellDamaged(
        matrixDatabaseKey,
        () => _storage.read(
          key: matrixDatabaseKey,
          iOptions: _afterFirstUnlock,
          mOptions: _afterFirstUnlockMac,
        ),
        pause: const Duration(seconds: 1),
      );
      if (key == null) await checkMacKeychain(_storage);
      return key;
    } on SecretDamaged {
      return null;
    }
  }

  /// Keeps the Matrix database key, and comes back when it is kept: the
  /// database is encrypted with it next. Android says so earlier, see
  /// [AndroidSecretSaved].
  Future<void> writeMatrixDatabaseKey(String value) async {
    Future<void> write() => _storage.write(
      key: matrixDatabaseKey,
      value: value,
      iOptions: _afterFirstUnlock,
      mOptions: _afterFirstUnlockMac,
    );
    try {
      await _untilSaved(matrixDatabaseKey, write);
    } on SecretNotSavedException {
      // Still in memory, where the next to ask would take it for kept.
      await _storage.delete(key: matrixDatabaseKey);
      rethrow;
    }
  }

  /// Writes [value] and comes back when it is kept, and with it everything
  /// written before. For what others are told next. Throws
  /// [SecretNotSavedException] when Android does not keep it; the old value
  /// may be the one of the next start then.
  Future<void> writeSaved(String key, String value) =>
      _untilSaved(key, () => write(key, value));

  Future<void> _untilSaved(String key, Future<void> Function() write) =>
      kIsWeb || defaultTargetPlatform != TargetPlatform.android
      ? write()
      : androidSecretSaved.during(key, write);

  @visibleForTesting
  AndroidSecretSaved androidSecretSaved = AndroidSecretSaved();

  /// The message index's key, kept as [KeychainIndexKeys] describes.
  late final IndexKeyStore indexKeys = KeychainIndexKeys(storage: _storage);

  /// The value under [key], or null when there is none. Throws
  /// [SecretDamaged] when there is one that cannot be decrypted, and
  /// [SecretsUnavailable] or the platform's own error when the keychain
  /// cannot be asked.
  Future<String?> read(String key) =>
      _tellDamaged(key, () => _storage.read(key: key));

  /// Tells a damaged entry from a keychain that does not answer. Android
  /// only: there a keychain that opened answers [FlutterSecureStorage
  /// .containsKey] and decrypts in the app itself, so a failure left over is
  /// the entry's. Elsewhere a locked keychain can know an entry and not give
  /// it out.
  ///
  /// The plugin tries to open the keychain on every call until it does, so one
  /// that was busy for the read can be open for [FlutterSecureStorage
  /// .containsKey] a moment later. Hence the entry is read again, twice, with
  /// [pause] in between, before it counts as damaged.
  Future<String?> _tellDamaged(
    String key,
    Future<String?> Function() read, {
    Duration pause = Duration.zero,
  }) async {
    for (var left = 2; ; left--) {
      try {
        return await read();
      } on PlatformException {
        if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) rethrow;
        var there = false;
        try {
          there = await _storage.containsKey(key: key);
        } on Object {
          // Not open at all: the first error is the answer.
        }
        if (!there) rethrow;
      }
      if (left == 0) throw SecretDamaged(key);
      if (pause > Duration.zero) await Future<void>.delayed(pause);
    }
  }

  /// Starts the Android keychain over after its key was lost for good, which
  /// takes every entry with it. The plugin only does so when the keychain
  /// does not open, and only then is there nothing left to lose.
  Future<void> startOver() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    await _storage.read(
      key: matrixDatabaseKey,
      // ignore: avoid_redundant_argument_values, the point of this call
      aOptions: const AndroidOptions(resetOnError: true),
    );
  }

  Future<void> write(String key, String? value) async {
    if (value == null || value.isEmpty) {
      await _storage.delete(key: key);
      return;
    }
    await _storage.write(key: key, value: value);
  }

  Future<void> delete(String key) => _storage.delete(key: key);

  /// Forgets every credential Sennit stored on this device.
  ///
  /// All but the keys of the two databases: they stay open, emptied, and a
  /// sign-in after this writes into them. A key gone, the next start could
  /// not read that sign-in back and would sign the user out again.
  ///
  /// One entry at a time rather than wiping the store and writing the key
  /// back: the push handler may open the database in between, and a key
  /// missing even for that moment makes it start a new, empty database.
  ///
  /// On Windows and Linux one that throws is not over: see
  /// [DeviceStorage.erase].
  Future<void> deleteAll() async {
    if (_storage.erasesLater) return _storage.erase();
    Iterable<String> keys;
    try {
      keys = (await _storage.readAll()).keys;
    } on SecretsUnavailable {
      // Wiping what cannot be read would take the database keys along.
      rethrow;
    } on Object {
      // The store does not read back (damaged entries): wipe it as a whole
      // and keep the database key as well as that allows.
      final databaseKey = await _orNull(readMatrixDatabaseKey);
      final indexKey = await _orNull(indexKeys.read);
      await _storage.deleteAll();
      if (databaseKey != null) await writeMatrixDatabaseKey(databaseKey);
      if (indexKey != null) await indexKeys.write(indexKey);
      return;
    }
    for (final key in keys) {
      if (key == matrixDatabaseKey || key == KeychainIndexKeys.entry) continue;
      await _storage.delete(key: key);
    }
  }

  /// [deleteAll] for a user erasing everything: also done when the storage
  /// cannot be asked now but has noted that it is to be erased.
  Future<void> eraseAll() async {
    try {
      await deleteAll();
    } on Object {
      if (!await _storage.eraseOwed) rethrow;
    }
  }
}

/// Null for an entry that is damaged; one that cannot be asked for now is no
/// reason to go on without it.
Future<String?> _orNull(Future<String?> Function() read) async {
  try {
    return await read();
  } on SecretsUnavailable {
    rethrow;
  } on Object {
    return null;
  }
}

/// Which keychain entries this device has kept, by name — never a value.
///
/// A keychain that lost an entry answers exactly like one that never had it.
/// This list, in the settings table, is what tells the two apart, so a lost
/// entry can be named to the user and is not taken for one they removed.
class KeptSecrets {
  KeptSecrets(this._settings);

  /// Of this device only: neither synced nor put in a backup.
  static const String settingKey = 'secrets.kept';

  final SettingsStore _settings;

  Set<String> get names {
    final list = _settings.getJson(settingKey)?['names'];
    return {
      if (list is List)
        for (final name in list)
          if (name is String) name,
    };
  }

  void mark(String name, {required bool kept}) {
    final before = names;
    final after = kept ? {...before, name} : ({...before}..remove(name));
    if (setEquals(before, after)) return;
    _settings.setJson(settingKey, {'names': after.toList()..sort()});
  }
}

/// Setting keys, gathered so a typo is a compile error rather than a silently
/// missing preference.
abstract final class WeftSettings {
  static const String themeMode = 'appearance.theme_mode';

  /// The user's answer to "Show advanced settings". Synced like the rest of
  /// the look. Unset until it is touched: [advancedStart] answers until then.
  static const String showAdvanced = 'appearance.show_advanced';

  /// What the switch started as on this device, worked out once: on for
  /// somebody who already used an advanced setting. Not synced, so that a
  /// device working it out never speaks over a choice made on another.
  static const String advancedStart = 'onboarding.advanced_start';

  /// Set while the note about the new settings is still to be shown.
  static const String advancedNote = 'onboarding.advanced_note';

  /// When false (the default), the network rail is single-select: tapping a
  /// network shows only it, tapping again returns to All.
  static const String railMultiSelect = 'rail.multi_select';

  /// Leaves the "Message deleted" placeholders out of conversations.
  static const String hideDeletedMessages = 'appearance.hide_deleted';

  /// Whether a message of only a few emoji keeps its bubble behind the
  /// enlarged glyphs. On (true) by default; off draws them on the page.
  static const String emojiOnlyBubble = 'appearance.emoji_only_bubble';

  /// One row per message the user hid for themselves, keyed by this prefix
  /// and the event id; the value is the room it is in. Rows rather than one
  /// list, so two devices hiding different messages at once both keep theirs.
  static const String hiddenMessagePrefix = 'hidden.';

  /// One row per snoozed chat, keyed by this prefix and the chat id; the value
  /// is `{"until": <ms since epoch, UTC>}`. The row stays after the time is up,
  /// marking the chat as back from snooze, until the chat is opened. Rows
  /// rather than one map, so two devices snoozing different chats at once both
  /// keep theirs.
  static const String snoozePrefix = 'snooze.';

  /// One row per message the user saved, keyed by this prefix and the event
  /// id; the value is a JSON snapshot of the message (see `SavedMessage`), so
  /// the list reads without the room's history loaded. Rows rather than one
  /// list, so two devices saving different messages at once both keep theirs.
  static const String savedMessagePrefix = 'saved.';

  /// One row per broadcast list — a named set of people a message can go to
  /// one by one — keyed by this prefix and the list's id; the value is JSON
  /// (see `BroadcastList`). Rows rather than one blob, so two devices editing
  /// different lists at once both keep theirs.
  static const String broadcastListPrefix = 'broadcast.list.';

  /// One row per message sent to several people at once, keyed by this prefix
  /// and the send's id: where it went and whether it arrived (see
  /// `BroadcastRecord`). Only the most recent few are kept.
  static const String broadcastSentPrefix = 'broadcast.sent.';

  /// Whether Return sends the message.
  ///
  /// False by default, which is the opposite of most messengers and is the
  /// right default for this one: Sennit's composer grows to five lines, people
  /// write paragraphs in it, and a Return that sends turns every attempt at a
  /// second line into a message nobody meant to send. Off, Return breaks the
  /// line and the platform's send chord — Cmd+Return, Ctrl+Return — sends.
  static const String sendOnEnter = 'composer.send_on_enter';

  /// Whether the on-screen keyboard's Return key sends, on a phone or tablet.
  ///
  /// False by default: Return breaks the line and the Send button sends. On,
  /// the keyboard shows a send key instead. A hardware keyboard follows
  /// [sendOnEnter], whatever this says.
  static const String sendWithReturn = 'composer.send_with_return';

  /// How large photos and videos go out — a `MediaQuality` id. Unset is
  /// the standard one.
  static const String mediaQuality = 'composer.media_quality';
  static const String seedColor = 'appearance.seed_color';
  static const String density = 'appearance.density';

  /// The look of the whole app, by its id: `current`, `clean`, `bold` or
  /// `now`. Unset, unknown, or not offered yet is `current`.
  static const String design = 'appearance.design';

  /// Sennit's own text size, multiplied into the system's: 1.0 (the default)
  /// follows the phone, 1.4 is the phone's size and 40 % more. Synced, because
  /// the reader who needs bigger text on the phone needs it on the laptop too.
  static const String textScale = 'appearance.text_scale';

  /// Message text only, on top of [textScale]: the words people sent, not the
  /// chrome around them.
  static const String messageTextScale = 'appearance.message_text_scale';

  static const String autoMergeOnIdentitySignal = 'merge.auto_on_identity';
  static const String mergeSuggestThreshold = 'merge.suggest_threshold';
  static const String defaultCountryCode = 'merge.default_country_code';

  static const String transcriptionEnabled = 'transcribe.enabled';
  static const String transcriptionProvider = 'transcribe.provider';
  static const String transcriptionBaseUrl = 'transcribe.base_url';
  static const String transcriptionModel = 'transcribe.model';
  static const String transcriptionLanguage = 'transcribe.language';
  static const String transcriptionAutoRun = 'transcribe.auto';

  /// Network ids whose voice messages are never transcribed, as a JSON list:
  /// not on arrival, not for an AI feature, not by a tap.
  static const String transcriptionExcludedNetworks =
      'transcribe.excluded_networks';

  /// Which downloaded model on-device transcription should use, by catalog id.
  /// Empty means "use the configured endpoint instead".
  static const String transcriptionLocalModel = 'transcribe.local_model';

  static const String embeddingEnabled = 'search.embedding_enabled';
  static const String embeddingProvider = 'search.embedding_provider';
  static const String embeddingBaseUrl = 'search.embedding_base_url';
  static const String embeddingModel = 'search.embedding_model';

  /// Which downloaded model on-device embeddings should use, by catalog id.
  /// Empty means "use the configured endpoint instead". The exact counterpart
  /// of [transcriptionLocalModel], for the same reason: the local model is the
  /// only option that keeps message text on the device.
  static const String embeddingLocalModel = 'search.local_model';

  /// Networks excluded from any remote endpoint, as a JSON list of network ids.
  static const String remoteExcludedNetworks = 'privacy.remote_excluded';

  /// Whether reading a chat tells the *sender* it was read. Off sends only
  /// private receipts — unread counts still clear on this account's devices,
  /// but the other side sees no blue-tick equivalent.
  static const String sendReadReceipts = 'privacy.read_receipts';

  /// Whether others see this user as online while Sennit is open. Off shows
  /// them as offline always; on, the status still turns to away once Sennit
  /// goes to the background. On unless set.
  static const String sharePresence = 'privacy.share_presence';

  /// Whether Sennit's window is kept out of screen capture — screenshots,
  /// recordings, screen sharing, Windows Recall and the assistants that read
  /// the screen. Synced, so a device added later starts with the answer the
  /// others already have. Unset, [screenShieldDefault] says.
  static const String screenShield = 'privacy.screen_shield';

  /// What [screenShield] is while nobody has set it: on for whoever used
  /// Sennit before screenshots were allowed, off on a new installation.
  /// Written once, by [ScreenShieldStart]. Never a choice, and kept on this
  /// device, or it would overrule a choice made on another one.
  static const String screenShieldDefault = 'onboarding.screen_shield_default';

  /// The answer to the first question about usage statistics, which was asked
  /// up to 1.0.53: screens opened, features used, the app version and the
  /// platform. Nobody is asked it any more, so it is never written as true
  /// again; see [usageAllowed] for the one asked now. Synced, and a no wins
  /// over a yes on every device and in every backup.
  static const String usageStats = 'privacy.usage_stats';

  /// Whether that first question was asked. Synced.
  static const String usageStatsAsked = 'privacy.usage_stats_asked';

  /// This device's answer to the question asked now: app starts, pages opened
  /// and features used, as listed in the app's `usage_list.dart`. There from
  /// the moment the question opens. Never leaves the device, by sync or
  /// backup, as every device is asked for itself.
  static const String usageAllowed = 'usage.allowed';

  /// The last calendar day (UTC) this device was counted as in use. Never
  /// leaves the device either.
  static const String usageCountedDay = 'usage.counted_day';

  /// Whether the timeline fetches pictures by itself. Off, each one waits for
  /// a tap. Per device, like the limit below: a phone on mobile data and a
  /// desktop on fibre want different answers.
  static const String mediaAutoDownload = 'media.auto_download';

  /// Whether photos taken with Sennit's camera button also go to the phone's
  /// photo library. Off by default. Per device, as the permission is.
  static const String mediaKeepCameraPhotos = 'media.keep_camera_photos';

  /// Whether GIFs, animated stickers and animated avatars move by
  /// themselves. On by default; off, each holds its first frame until
  /// tapped. Per device, like the switch above. The system's reduce-motion
  /// setting holds them still whatever this says.
  static const String mediaAutoplay = 'media.autoplay';

  /// Whether a playing voice message moves to the earpiece when the phone is
  /// held to the ear. On by default. Per device, like the switches above: it
  /// is about this phone's sensor.
  static const String raiseToListen = 'media.raise_to_listen';

  /// How many megabytes of downloaded attachments this device keeps before
  /// the oldest go; 0 is no limit.
  static const String mediaLimitMb = 'media.limit_mb';

  /// When recent chats and their pictures load ahead of being opened:
  /// `off`, `wifi` (on an unmetered network, the default) or `always`. Per
  /// device, like the two above.
  static const String mediaPrefetch = 'media.prefetch';

  /// Whether messages are scanned for appointments to offer "add to
  /// calendar". Fully on-device — rules plus, when installed, the local
  /// embedding model — which is why it may default on.
  static const String agendaDetect = 'agenda.detect';

  /// The device calendars Sennit reads for its agenda and for busy times, as
  /// a JSON list under `ids`. Unset means every visible calendar.
  ///
  /// The `calendar.` keys stay on this device: device sync carries no
  /// `calendar.` prefix, and a calendar id means nothing on another phone.
  static const String calendarNativeRead = 'calendar.native_read';

  /// The device calendar new events and accepted invitations go into. Unset
  /// means the account's primary calendar.
  static const String calendarNativeTarget = 'calendar.native_target';

  /// Whether auto-replies and reply suggestions may be told when the device
  /// calendar says the user is busy. Off unless set: granting calendar access
  /// is for the agenda and invitations, and sharing busy times with a model is
  /// a separate yes. Times only, never titles, as with
  /// [calendarForAi].
  static const String calendarNativeForAi = 'calendar.native_for_ai';

  /// Invitations saved into the device calendar: a JSON map of invitation
  /// uid to device event id, so an answer, a reschedule or a cancellation
  /// finds the event again. Local, like every `calendar.` key.
  static const String calendarInviteLinks = 'calendar.invite_links';

  /// Group chats linked to a device calendar: a JSON map of chat id to
  /// calendar id. The chat shows that calendar's next event, and invitations
  /// accepted in it are saved there. Local, like every `calendar.` key.
  static const String calendarChatPins = 'calendar.chat_pins';

  /// Whether Sennit keeps a calendar of its own, "Sennit", in the phone's
  /// calendar store, so other apps show its invitations. Off unless set.
  /// Local, like every `calendar.` key.
  static const String calendarMirror = 'calendar.mirror';

  /// Whether that calendar also carries the shared ICS calendars' events.
  /// Off unless set.
  static const String calendarMirrorSubscribed = 'calendar.mirror_subscribed';

  /// What the "Sennit" calendar holds: its id, the invitations seen and the
  /// event written for each entry — see `CalendarMirror`. Local.
  static const String calendarMirrorState = 'calendar.mirror_state';

  /// Messages whose offer to add a date to the calendar was answered: a JSON
  /// list of event ids. Local, like every `calendar.` key.
  static const String calendarOffersPutAway = 'calendar.offers_put_away';

  /// Networks whose chats stay out of the combined "All" inbox, as a JSON
  /// list of ids under `networks`. Tapping the network in the rail is the
  /// way in — a work bridge that should not mingle with private chats, most
  /// of the time. Merged chats with a visible leg stay visible.
  static const String inboxHiddenFromAll = 'inbox.hidden_from_all';

  /// The rail entries the inbox was last filtered to, as a JSON list of
  /// entry keys under `entries`, restored on the next start. Kept on this
  /// device: the phone and the laptop are often looked at for different
  /// things, and each should open where it was left.
  static const String inboxLastRail = 'inbox.last_rail';

  /// The quick filter (unread, groups…) the inbox was last on, by name.
  /// Per device, like [inboxLastRail].
  static const String inboxLastQuickFilter = 'inbox.last_quick_filter';

  /// The label the inbox was last filtered to. Per device, like
  /// [inboxLastRail].
  static const String inboxLastLabel = 'inbox.last_label';

  /// The conversation list's width beside an open chat, in logical pixels,
  /// as last dragged. Per device, like [inboxLastRail]: a laptop and a
  /// desktop monitor want different splits.
  static const String inboxLastListWidth = 'inbox.last_list_width';

  /// The shortcut icons in the inbox's header, in order, as a JSON list of
  /// shortcut ids under `ids`. Unset is the default set. Synced: the same
  /// person wants the same doors on every device, and one a device cannot
  /// open (a calendar on a laptop) is simply left out there.
  static const String inboxShortcuts = 'inbox.shortcuts';

  /// The arrangement of one design's bars: the ids in the floating bar under
  /// `bottom` and in the header under `top`, each a list and each unset until
  /// the user changes it. One row per design, so changing one design here and
  /// another on the tablet keeps both. Synced like [inboxShortcuts], which
  /// older builds and the design without a bar go on reading.
  static const String inboxBarPrefix = 'inbox.bar.';

  static String inboxBar(String design) => '$inboxBarPrefix$design';

  /// Whether the AI's chat is left out of the chat list, and whether it stands
  /// among the other chats by its last message instead of on top of them. Both
  /// unset is shown and on top. Synced: a list arranged on one device is
  /// arranged on all of them. Nothing of the conversation is in here.
  static const String inboxAiChatHidden = 'inbox.ai_chat_hidden';
  static const String inboxAiChatNotOnTop = 'inbox.ai_chat_not_on_top';

  /// What the inbox's header says: `default` (unset), `custom` or `hidden`.
  static const String inboxTitleMode = 'inbox.title_mode';

  /// The header's own words, when [inboxTitleMode] is `custom`.
  static const String inboxTitleText = 'inbox.title_text';

  /// Rooms whose message request the user accepted, as `{"rooms": [...]}`.
  ///
  /// Accepting an *invitation* is recorded by the homeserver — the room is
  /// joined. Accepting a stranger's conversation on a bridged network changes
  /// nothing the server knows about, so without this the answer lived only in
  /// memory and the request was back in the list on the next launch.
  static const String acceptedRequests = 'requests.accepted';

  /// Per room, the newest message and reaction this device has seen — what
  /// the inbox is ordered by. Ids and times only, no content; kept on this
  /// device, since each one reads its own timeline.
  static const String roomActivity = 'rooms.activity';

  /// The labels on each chat, and the hours each label is active: what
  /// `LabelSchedules.fromJson` reads.
  static const String chatLabels = 'labels.by_chat';
  static const String labelSchedules = 'labels.schedules';

  /// Whether a chat stays in the archive, and quiet, when a message arrives in
  /// it. Off by default: the chat comes back to the inbox. Synced, so two
  /// devices never disagree about whether to bring one back.
  static const String keepArchived = 'inbox.keep_archived';

  /// Per archived room, the time up to which this device has looked at its
  /// messages. Kept on this device; see `ArchiveSeen`.
  static const String archiveSeen = 'rooms.archive_seen';

  /// Whether the note was agreed to that the server sees a picture from an
  /// encrypted chat while passing it on. Kept on this device.
  static const String mediaRecoveryNoteRead = 'media.recovery_note_read';

  /// One row per chat whose notice about unverified devices was put away,
  /// keyed by this prefix and the chat id; the value is a JSON list, under
  /// `ids`, of the devices it was about. Per device: a warning read on one is
  /// still news on the next.
  static const String unverifiedSeenPrefix = 'rooms.unverified_seen.';

  /// The rooms that left the inbox when this device first read their archive
  /// tag. Kept on this device; see `ArchiveMoved`.
  static const String archiveMoved = 'rooms.archive_moved';

  /// Whether the note about them was closed. Synced, so it is closed on every
  /// device.
  static const String archiveNoteClosed = 'inbox.archive_note_closed';

  /// The chats taken out of a contact again that the user has yet to read
  /// about; see `SeparatedChats`. This device's own.
  static const String separatedChats = 'rooms.separated';

  /// The pairs taken apart whose chats this device has already tidied up
  /// after; see `SeparatedChats`.
  static const String separatedDone = 'rooms.separated_done';

  /// The pairs this device took apart whose nickname, broadcast lists and
  /// greetings it has yet to look at; see `SeparatedChats`.
  static const String separatedOwn = 'rooms.separated_own';

  /// One row for each pair taken apart, by pair key: which of the two left the
  /// contact. Synced, and says that its nickname, broadcast lists and greetings
  /// were seen to, so no other device does that again.
  static const String separatedPrefix = 'merge.separated.';

  /// One row for each chat that is merged, by room: the labels, the sound and
  /// the rest it had of its own before that. Synced, like those.
  static const String beforeMergePrefix = 'merge.before.';

  /// The merged chats that came apart while nobody has said yet who left, with
  /// their rooms. This device's own; see `ChatStateCarrier`.
  static const String separatedWaiting = 'rooms.separated_waiting';

  /// The rooms of merged chats that are not listed under their id any more, by
  /// that id. This device's own; see `SeparatedChats`.
  static const String separatedFormer = 'rooms.separated_former';

  /// The pairs that came apart while this device has not heard who left, with
  /// their rooms. This device's own; see `SeparatedChats`.
  static const String separatedOpen = 'rooms.separated_open';

  /// One row for each pair merged by itself whose numbers are in one entry of
  /// an address book, by pair key. Synced: a device without that address book
  /// would take them for merged by name alone.
  static const String oneContactPrefix = 'merge.one_contact.';

  /// What people were called when the user first answered them, by room, as
  /// far as the homeserver was asked.
  static const String firstNames = 'rooms.first_names';

  /// The rooms another room took the place of, by id; see `RoomHistory`.
  static const String replacedRooms = 'rooms.replaced';

  /// Whether the note about contacts merged by name alone was put away.
  /// Synced, so it is shown once and not once on every device.
  static const String nameMergesClosed = 'inbox.name_merges_closed';

  /// The rooms taken out of a contact that the messages to send later have
  /// yet to be held back from.
  static const String separatedHeld = 'rooms.separated_held';

  /// The rooms put back into a contact again, whose messages to send later
  /// have yet to be let go.
  static const String separatedReleased = 'rooms.separated_released';

  /// The connected accounts whose sign-in the network ended, what each bridge
  /// last said, and which the user was told about. This device's own.
  static const String lostSignIns = 'bridges.lost_sign_ins';

  /// What each bridge last answered about one account's sign-ins, shown while
  /// it is asked again. This device's own.
  static const String lastKnownBridgeStates = 'bridges.last_known';

  /// Which of those notices were put away, by a number that names no account.
  /// Synced, so one put away here does not wait on the next device.
  static const String dismissedSignIns = 'inbox.dismissed_sign_ins';

  /// Messages that failed to send and why, by event id. Kept on this device:
  /// the failed echoes it describes exist only here.
  static const String sendQueue = 'send.queue';

  /// The attachments that are not sent yet, by the id they go out under, in
  /// order. Only on this device, where their files are.
  static const String sendFiles = 'send.files';

  /// Replies typed into a notification and not known to be out, one entry
  /// each, by an id of their own. Kept on this device; see `KeptReplies`.
  static const String keptReplyPrefix = 'send.kept_reply.';

  /// Whether the first-start setup flow has run. It runs once per install —
  /// including once on the update that introduced it, which is deliberate:
  /// existing installs get the same defaults offered the same way.
  static const String onboardingDone = 'onboarding.done';

  /// Whether the account signed in to here may still need its encryption keys
  /// set up; see `AccountKeysSetup`. Set by the sign-in screen, cleared by a
  /// clear answer. Kept on this device.
  static const String accountKeysOwed = 'onboarding.account_keys_owed';

  /// Whether the user still has to be asked for another device or a recovery
  /// key to unlock the account's messages. Kept on this device.
  static const String unlockOwed = 'onboarding.unlock_owed';

  /// The design shown while nobody has chosen one, by its id: set when an
  /// account is created here, so that a new user starts with another design
  /// than those who were here before. Never a choice: only a tap on a design
  /// stores [design]. Kept on this device, or it would change the account's
  /// other devices too.
  static const String designDefault = 'onboarding.design_default';

  /// Whether the account signed in to was created on this device and its
  /// first start is not through yet. Kept on this device.
  static const String createdHere = 'onboarding.created_here';

  /// The page of the first start to go on with after a restart. Kept on this
  /// device.
  static const String firstStartPage = 'onboarding.page';

  /// The day the first start ended, as `yyyy-mm-dd`: what can wait is asked
  /// on a later one. Unset on an install from before. Kept on this device.
  static const String firstStartEndedOn = 'onboarding.ended_on';

  /// Whether the names out of the phone's address book are still to be
  /// offered, once a messenger with phone numbers is connected. Kept on this
  /// device.
  static const String contactsOffered = 'onboarding.offer_contacts';

  /// The day the first messenger was connected here, as `yyyy-mm-dd`, while
  /// the card with the first steps may still show. Kept on this device.
  static const String firstStepsSince = 'onboarding.first_steps';

  /// Whether the steps against double alerts have led a page here already;
  /// after that they are one line. Kept on this device.
  static const String quietAppsOffered = 'onboarding.quiet_offered';

  /// Whether somebody went through those steps to the end on this device.
  static const String quietAppsDone = 'onboarding.quiet_done';

  /// Whether the note about the other designs was closed, or never needed.
  static const String designNoteClosed = 'inbox.design_note_closed';

  /// The Matrix ID this install last signed in or signed up as, so a sign-in
  /// that tried an e-mail address can offer the username instead.
  static const String lastUserId = 'auth.last_user_id';

  /// Whether the walkthrough has been shown, so signing out and back in does
  /// not owe it a second time.
  static const String walkthroughDone = 'onboarding.walkthrough_done';

  /// The app version this install last started as, e.g. `1.0.12`. Written on
  /// every start; a stored version older than the running one is an update.
  static const String whatsNewLastVersion = 'whats_new.last_version';

  /// The version whose release notes are owed: set on the start that found
  /// an update, cleared the moment the notes are shown, so they show once.
  static const String whatsNewPendingVersion = 'whats_new.pending_version';

  /// The store-rating prompt's local counters — see `ReviewPrompter`. When
  /// this install was first started, in epoch milliseconds.
  static const String reviewFirstSeenMs = 'review.first_seen_ms';

  /// How many distinct days the app was used on, and the last one counted
  /// (`yyyy-mm-dd`, local time).
  static const String reviewActiveDays = 'review.active_days';
  static const String reviewLastActiveDay = 'review.last_active_day';

  /// Messages sent from this install.
  static const String reviewMessagesSent = 'review.messages_sent';

  /// When the store was last asked for its rating sheet, and as which
  /// version.
  static const String reviewLastPromptMs = 'review.last_prompt_ms';
  static const String reviewLastPromptVersion = 'review.last_prompt_version';

  /// The queue of everything that may ask for attention, see `AttentionLog`:
  /// since when it runs, when something last took its turn, when that was
  /// "What's new", and the card still waiting for an answer. This device's,
  /// and in no backup: `attention.` is not a synced prefix.
  static const String attentionStartedMs = 'attention.started_ms';
  static const String attentionLastMs = 'attention.last_ms';
  static const String attentionWhatsNewMs = 'attention.whats_new_ms';
  static const String attentionCard = 'attention.card';

  /// When somebody was last asked what stopped them from connecting a
  /// messenger, and about which ones; see `ConnectQuestionLog`.
  static const String attentionConnectQuestion = 'attention.connect_question';

  /// Whether features not used yet are pointed out now and then, and one row
  /// per tip that was, see `TipLog`. Synced, so a tip answered on one device
  /// does not come on the next.
  static const String tipsEnabled = 'tips.enabled';
  static const String tipPrefix = 'tips.tip.';

  /// The same for the note about a star on GitHub, see `StarLog`.
  static const String starNote = 'tips.star';

  /// What speaks for a tip, counted on this device only; see `TipSigns`.
  static const String tipSignNights = 'tip_signs.nights';
  static const String tipSignVoices = 'tip_signs.voices';
  static const String tipSignArchived = 'tip_signs.archived';
  static const String tipSignUnread = 'tip_signs.unread';
  static const String tipSignSearches = 'tip_signs.searches';

  /// The updater for copies no store updates — see `UpdateController`. All
  /// per device: `update.` is not a synced prefix. Whether a new version is
  /// announced with a notification; on unless set.
  static const String updateNotify = 'update.notify';

  /// Whether pre-releases count as updates.
  static const String updateBeta = 'update.beta';

  /// When the release page was last read, in epoch milliseconds.
  static const String updateLastCheckMs = 'update.last_check_ms';

  /// The version a notification was last posted for, so each is announced
  /// once.
  static const String updateNotifiedVersion = 'update.notified_version';

  /// Whether people are named from the device address book when a phone
  /// number matches, instead of whatever the network calls them. Off by
  /// default: reading contacts is a permission the user grants knowingly.
  static const String useDeviceContactNames = 'contacts.use_device_names';

  /// Whether people whose birthday is out of the address book are greeted
  /// automatically too: `{yes: […], no: […]}`, each a digest of a contact and
  /// their birthday. Whoever is in neither is asked about, and not greeted
  /// automatically until then. Not synced: every device asks about the address
  /// book it reads.
  static const String contactGreetings = 'contacts.greetings';

  /// Whether bridge status broadcasts (WhatsApp statuses) show as story
  /// rings above the inbox instead of as the broadcast group chat.
  static const String statusRings = 'status.rings';

  /// How statuses appear at all: `rings` (default), `group`, or `off` —
  /// off hides both the ring row and the broadcast conversation.
  static const String statusMode = 'status.mode';

  /// Sender ids whose statuses are never shown, as a JSON list under
  /// `senders`. Long-press a ring to add someone.
  static const String statusHiddenSenders = 'status.hidden_senders';

  /// Story event ids the user has watched, as a JSON map of id to the epoch
  /// milliseconds it was first seen. Local only: never sent as a receipt.
  static const String storySeen = 'status.seen';

  /// The user's Home Assistant base URL, e.g. `http://homeassistant.local:8123`.
  static const String homeAssistantUrl = 'integrations.ha_url';

  /// The user's paperless-ngx base URL.
  static const String paperlessUrl = 'integrations.paperless_url';

  /// Whether auto-replies and reply suggestions may be told when the user is
  /// busy, from the calendar under [SecretStore.calendarIcsUrl].
  ///
  /// On unless set: adding the calendar is the opt-in, and the integrations
  /// screen says beside the address what it is used for. Even on, only busy
  /// times are sent — never what the appointments are — and only when the
  /// conversation is about when someone is free.
  static const String calendarForAi = 'integrations.calendar_for_ai';

  /// An OpenAI-compatible chat-completions endpoint, e.g. a local Ollama.
  /// Empty means no LLM is configured and every feature that would use one
  /// stays dormant.
  static const String llmBaseUrl = 'ai.llm_base_url';
  static const String llmModel = 'ai.llm_model';

  /// The model the notification reply chips ask instead of [llmModel], at the
  /// same endpoint — a small or non-thinking one, so two short answers come
  /// in a second or two. Empty means [llmModel].
  static const String llmSuggestionModel = 'ai.llm_suggestion_model';

  /// Each model's context window and answer length — what the user typed and
  /// what the server reported — as one JSON object keyed by base URL and
  /// model (`LlmModelSettings.keyFor`), so switching models keeps each one's.
  static const String llmModelLimits = 'ai.llm_model_limits';

  /// Whether the AI features read the pictures in a chat — reply chips,
  /// drafts, reply checks, calendar suggestions — rather than only their
  /// captions. Read by the configured AI when it can see, else on this
  /// device when it can; defaults on.
  static const String aiReadImages = 'ai.read_images';

  /// The downloaded model the AI features use instead of [llmBaseUrl], when
  /// the user picked "On this phone"; empty or absent means the server.
  ///
  /// Kept per device, like every downloaded model: the laptop that synced
  /// this phone's settings has no copy of the model, and keeps its server.
  static const String onDeviceLlmModel = 'ai.on_device_model';

  /// Whether the on-device model may download over mobile data. Off unless
  /// set: it is a gigabyte. Per device.
  static const String onDeviceLlmMobileData = 'ai.on_device_mobile_data';

  /// Whether the AI features use Sennit AI, the subscription's model hosted
  /// in Germany, instead of the user's server or the device. Per device, like
  /// the subscription that pays for it.
  static const String sennitAi = 'ai.sennit_ai';

  /// Whether the user turned on Sennit AI's free requests, after the step
  /// that says what is sent where. Set only once the free key is stored;
  /// nothing goes to Sennit AI without it or a subscription. Per device.
  static const String sennitAiFree = 'ai.sennit_ai_free';

  /// The day (local, `yyyy-MM-dd`) the trial was last offered for used-up
  /// free requests: at most once a day. Per device.
  static const String sennitAiTrialOffered = 'ai.sennit_ai_trial_offered';

  /// Where the AI features run unless one is set apart below: `sennit_ai`,
  /// `on_device` or `server`. Absent until the user picks one on the AI
  /// screen; until then it is read from [sennitAi] and [onDeviceLlmModel], as
  /// before there was a choice. Per device, like both of those.
  static const String aiSource = 'ai.source';

  /// Where chat replies, search and voice messages run when the user set them
  /// apart from [aiSource] under Advanced. Absent follows [aiSource]. Per
  /// device.
  static const String aiSourceChat = 'ai.source.chat';
  static const String aiSourceSearch = 'ai.source.search';
  static const String aiSourceVoice = 'ai.source.voice';

  /// What the user answered to "Search by meaning, too?" for Sennit AI:
  /// `all`, `unencrypted` or `declined`. Absent until they answer, and until
  /// then no message is sent for search. Per device, like [aiSource].
  static const String aiSearchConsent = 'ai.source.search_consent';

  /// How much text this device sent to Sennit AI for search this month:
  /// `{"month": "2026-12", "chars": 1234}`. Per device.
  static const String aiSearchSent = 'ai.source.search_sent';

  /// Every auto-reply rule, as one JSON blob under a `rules` key.
  ///
  /// One key rather than a row per rule, for the reasons [notifyPolicy] gives:
  /// the list is read as a unit on every incoming message and written as a unit
  /// by the editor, and `AutoReplyRule.listFromJson` already degrades rule by
  /// rule — so a blob written by a newer build drops the rules this one cannot
  /// understand and keeps the rest.
  ///
  /// Absent means no rules, which means the feature is dormant. There is no
  /// master switch beside it on purpose: a rule is off unless someone turned it
  /// on, and a second place to say "not now" would be a second place to forget
  /// that a message is going out.
  static const String autoReplyRules = 'ai.auto_reply_rules';

  /// The quick messages offered in the composer's attach menu, as one JSON
  /// blob under a `messages` key, in the order they are shown.
  ///
  /// Absent means the built-in list, which is also what "Restore defaults"
  /// writes by removing the key — so an untouched list keeps following the
  /// app's language and any improvement to a shipped prompt.
  static const String quickMessages = 'ai.quick_messages';

  /// The language code messages are translated into, as last picked.
  static const String translateLanguage = 'ai.translate_language';

  /// Whether what the user noted about a person goes to the model with the
  /// quick messages, auto-replies and reply chips written for them.
  ///
  /// Off unless set, like every other gate that sends something off the
  /// device. The notes themselves are not here — they are in [SecretStore]
  /// under [SecretStore.personMemory] — and writing one never needs this on:
  /// a note nobody sends is still a note.
  static const String personMemoryInAi = 'ai.person_memory';

  /// Whether Sennit keeps the memory up to date by itself: every so often it
  /// sends an active chat to the model and writes what it learned straight
  /// into the chat's and its people's memory, marked as learned, for the user
  /// to edit, pin or undo. On unless set — the owner's call — but only ever
  /// acted on while [personMemoryInAi] is on too.
  static const String personMemoryAutoLearn = 'ai.person_memory_auto';

  /// Whether facts may be learned from end-to-end encrypted chats too.
  ///
  /// Off unless set, the same trade as [linkPreviewEncryptedRooms]: learning
  /// sends the conversation to the endpoint for a purpose the user did not
  /// start a quick message or an auto-reply for.
  static const String personMemoryEncryptedChats =
      'privacy.person_memory_encrypted';

  /// Whether the chat composer shows the AI button, which writes a reply
  /// draft into the field, and the reply chips above it. Unset, it follows
  /// whether a model is set up; set on without one, the button shows dimmed
  /// and says where to add one. Synced, like every other `ai.` setting.
  static const String aiComposerButton = 'ai.composer_button';

  /// Whether incoming-message notifications carry one or two AI-suggested
  /// answers. Its own gate on top of the endpoint existing, because
  /// configuring an LLM for anything sends every notified message's text to
  /// it — that trade is made here, not implied there.
  static const String notifySmartReplies = 'notify.smart_replies';

  /// Whether a link in a message may be previewed.
  ///
  /// On unless set. A preview is fetched by the *homeserver*, so it never
  /// exposes the reader's IP to the site, and in a room that is not encrypted
  /// the homeserver already holds the link — asking it about one tells it
  /// nothing new. The trade that is not free, encrypted rooms, has its own
  /// key: [linkPreviewEncryptedRooms].
  static const String linkPreviewEnabled = 'privacy.link_previews';

  /// Whether links in end-to-end encrypted rooms may be previewed too.
  ///
  /// Off unless set, like every other gate that sends something off the
  /// device: asking the homeserver about a link in an encrypted room tells it
  /// a url it would otherwise never see.
  static const String linkPreviewEncryptedRooms =
      'privacy.link_previews_encrypted';

  /// Networks whose messages are never previewed, as a JSON list of ids under
  /// a `networks` key. The escape hatch the transcription gate already has:
  /// previews for the group chat, nothing for the one conversation that must
  /// leave no trace on the homeserver beyond its ciphertext.
  static const String linkPreviewExcludedNetworks =
      'privacy.link_preview_excluded';

  /// Whether the inbox snapshot reaches home screen widgets.
  ///
  /// The third gate of this shape, under the same `privacy.` prefix as the
  /// other two and off unless set, for the same reason. What it discloses is
  /// larger than either of them: a widget row is conversation content written
  /// *outside* the encrypted store, into a container the OS reads on its own
  /// schedule and any device-level backup copies. See `SnapshotSettings` in
  /// `apps/weft/lib/services/snapshot/snapshot_writer.dart`.
  ///
  /// **Deliberately no migration.** These five keys are rows in the generic
  /// `settings` key/value table that has existed since v1, exactly like the two
  /// link-preview keys above, which were added without one. A migration here
  /// would be an empty statement bumping `user_version` for nothing, and the
  /// rule this file's neighbours follow is that a migration exists when the
  /// *schema* changes.
  static const String snapshotWidgets = 'privacy.snapshot_widgets';

  /// Whether the inbox snapshot reaches the watch companions.
  ///
  /// Separate from [snapshotWidgets] because they are separate disclosures: a
  /// widget sits on a home screen anyone standing nearby can read, and a watch
  /// is on a wrist. Someone may well want one and not the other, and a single
  /// switch would make them decide for both.
  static const String snapshotWatch = 'privacy.snapshot_watch';

  /// Whether a snapshot row carries what the last message said.
  static const String snapshotPreviews = 'privacy.snapshot_previews';

  /// Whether a snapshot row carries the conversation's title, the last sender's
  /// name and its avatar.
  ///
  /// Split from [snapshotPreviews] because "don't show what they said" and
  /// "don't show who they are" are not the same worry — the split `weft_notify`
  /// documents between Android's hide-sensitive-content and iOS's
  /// hide-previews, made into two switches.
  static const String snapshotSenderNames = 'privacy.snapshot_senders';

  /// Networks that never reach a companion surface, as a JSON list of ids under
  /// a `networks` key — the same shape as [linkPreviewExcludedNetworks], read
  /// by the same kind of `fromStore`.
  static const String snapshotExcludedNetworks = 'privacy.snapshot_excluded';

  /// Every chat that self-deletes its messages, as one JSON blob under a
  /// `chats` key — see `RetentionSettings` in `weft_domain`.
  ///
  /// One key rather than a column on `chat_prefs`, and the reason is the
  /// archive rather than the schema: `settings` already travels in a backup,
  /// so a policy the user set survives a restore without the backup format
  /// growing a record type for it. Losing it silently would be the worst
  /// outcome available here — a user who believes a conversation still erases
  /// itself and finds out otherwise.
  ///
  /// Absent means no chat deletes anything, which is what almost every install
  /// says. There is deliberately no master switch beside it: a policy is set
  /// per conversation, and a global "pause" would be a second place for a
  /// conversation to quietly stop erasing itself.
  static const String retentionPolicies = 'privacy.retention';

  /// Whether this device shares merges and settings with the account's other
  /// devices through the homeserver, sealed. Off unless set: it is one more
  /// thing written off the device, even if only as ciphertext. Per device —
  /// see `SyncPolicy` in weft_sync for what travels and what does not.
  static const String syncEnabled = 'sync.enabled';

  /// Whether the keychain values — API keys, tokens, the calendar address and
  /// the person notes — travel too. Off unless set, and itself synced, so
  /// turning it off anywhere takes them out of the shared copy everywhere.
  static const String syncSecrets = 'sync.secrets';

  /// This install's id in sync clocks, minted once.
  static const String syncDeviceId = 'sync.device';

  /// Whether the question if this device should have the settings the others
  /// share was answered with no. Kept on this device.
  static const String syncOfferClosed = 'sync.offer_closed';

  static const String mcpEnabled = 'mcp.enabled';
  static const String mcpPort = 'mcp.port';
  static const String mcpTunnelEnabled = 'mcp.tunnel_enabled';

  /// The whole of `NotificationPolicy`, as one JSON blob.
  ///
  /// One key rather than a dozen because the policy is read as a unit on every
  /// message and written as a unit by the settings screen, and because
  /// `NotificationPolicy.fromJson` already degrades field by field — so a blob
  /// written by a newer build loses the fields this one does not know about and
  /// keeps the rest, which a column-per-setting layout could not do.
  static const String notifyPolicy = 'notify.policy';

  /// A call that rang while Sennit's UI was not running, as JSON: the
  /// headless push stack rings and writes it, the app's call service reads
  /// the invite back and clears it. Under `call.`, which device sync leaves
  /// alone: a call rings on the device it rang on.
  static const String callPendingInvite = 'call.pending_invite';

  /// `ReplyReminderSettings` from `weft_notify`, as one JSON blob. Absent
  /// means off, which is the default: nothing is reminded about until the user
  /// asks for it.
  static const String notifyReplyReminders = 'notify.reply_reminders';

  /// `ReplyReminderLedger`: which chats are waiting for a reply and since
  /// when. Kept so the reminder clock survives a restart.
  static const String notifyReplyReminderLedger =
      'notify.reply_reminder_ledger';

  /// The user's own reactions this device has seen, per room (see
  /// `OwnReactionLog`), so a chat answered with a reaction stays answered
  /// across a restart. Bookkeeping of this device: the reactions themselves
  /// reach the others through Matrix.
  static const String notifyOwnReactions = 'notify.own_reactions';

  /// The reply reminders currently queued with the OS, as a list of plan keys
  /// under `keys`, so the next plan can cancel exactly what it replaces.
  static const String notifyReplyRemindersQueued =
      'notify.reply_reminders_queued';

  /// What the AI said about each message a reply reminder waited on — whether
  /// it needs an answer, and why — keyed by event id, so no message is asked
  /// about twice. Pruned to the messages still waiting.
  static const String notifyReplyReminderAi = 'notify.reply_reminder_ai';

  /// The push gateway's `/_matrix/push/v1/notify` endpoint.
  ///
  /// The user's own gateway, used when [notifyPushMode] is `custom`. Empty
  /// means "no push" in that mode — the app still notifies from the
  /// foreground sync path.
  static const String notifyPushGateway = 'notify.push_gateway';

  /// Which gateway wakes this device: `sennit`, `custom` (the URL under
  /// [notifyPushGateway]) or `off`.
  ///
  /// Unset means the user has not chosen yet. A store build then explains
  /// Sennit's gateway once and registers nothing until they answer; any other
  /// build, or an install that already has a URL under [notifyPushGateway],
  /// reads unset as `custom`.
  static const String notifyPushMode = 'notify.push_mode';

  /// The push key this device registered with last time.
  ///
  /// Persisted because it cannot be inferred: every device of the account
  /// registers under the same app id, so "the other pushers with my app id" is
  /// the user's other phones. Without this record a rotated FCM token leaves a
  /// dead pusher on the account forever.
  static const String notifyPushKey = 'notify.push_key';

  /// Whether the notification permission has already been asked for once.
  ///
  /// Android and iOS both give an app exactly one prompt; a second call
  /// returns the previous answer without showing anything. This is what lets
  /// the rationale sheet be shown *before* that one chance is spent.
  static const String notifyPermissionAsked = 'notify.permission_asked';

  /// Whether the note about notifications for long tasks was shown.
  static const String notifyTaskAsked = 'notify.task_asked';

  /// Whether the built-in connection has had its one look against a working
  /// pusher. Turned off then if it was on; after that it is the user's alone.
  static const String notifyConnectionMigrated = 'notify.connection_migrated';

  /// Set while push is what delivers in place of the built-in connection —
  /// the setup skipped it, or the migration turned it off — so a pusher that
  /// stops working is answered by offering the connection again, once.
  static const String notifyConnectionReliesOnPush =
      'notify.connection_relies_on_push';
}
