import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'device_storage.dart';

/// Where the key of the message index is kept.
///
/// An interface because where a key lives is a decision that may change — one
/// that follows the user between devices would be another implementation —
/// and so that tests need no keychain.
abstract interface class IndexKeyStore {
  /// The key, or null when there is none. Throws when the store cannot be
  /// asked: locked, or missing altogether. The two must never be mixed up,
  /// because a key that is merely out of reach still opens the index later.
  Future<String?> read();

  /// Keeps [key]; returns once it would survive the app being killed.
  Future<void> write(String key);
}

/// How long an opening waits for the key store. One that is only slow answers
/// within a second or two; past this it counts as not answering, and the app
/// can say so and ask again instead of standing still.
const Duration kKeyStorePatience = Duration(seconds: 10);

/// [IndexKeyStore] over the platform's secure storage.
///
/// The key opens data that exists nowhere else, so it is kept apart from
/// what the storage plugin does to entries it cannot read:
///
/// * On Android the plugin's default is to erase every entry after one failed
///   read. The index key has an area (and a Keystore key) of its own with that
///   turned off, so neither its own failed read nor another entry's removes
///   it.
/// * On Windows all entries share one file, which can be damaged by a write
///   cut short or lose an entry to an older version of the app. A copy of it,
///   as encrypted as the original, is kept beside the index and gives back
///   what the original lacks; see [DeviceStorage.align].
/// * On a Mac an app without the right entitlement is told that a key does not
///   exist; see [checkMacKeychain].
class KeychainIndexKeys implements IndexKeyStore {
  KeychainIndexKeys({FlutterSecureStorage? storage})
    : _storage = DeviceStorage.over(storage ?? const FlutterSecureStorage());

  final DeviceStorage _storage;

  /// The entry's name. Never synced and never exported.
  static const String entry = kIndexKeyEntry;

  /// Readable from the first unlock after a restart on, for the background
  /// starts that open the index while the device is locked. Not "this device
  /// only", so an encrypted computer backup restored onto a new iPhone brings
  /// the key along with the file it opens.
  static const _ios = IOSOptions(
    accessibility: KeychainAccessibility.first_unlock,
  );
  static const _mac = MacOsOptions(
    accessibility: KeychainAccessibility.first_unlock,
  );
  static const _android = AndroidOptions(
    storageNamespace: 'sennit_index',
    resetOnError: false,
  );

  bool get _windows =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

  /// The question that has no answer yet, whoever asked it.
  static Future<String?>? _asking;

  /// Asked again while the last question is open, it is the same question: an
  /// answer that takes longer than anyone waited is then not lost, and a
  /// system that asks for a password asks once.
  @override
  Future<String?> read() {
    if (_asking case final asking?) return asking;
    final asking = _asking = _ask();
    void answered() {
      if (identical(_asking, asking)) _asking = null;
    }

    asking.then((_) => answered(), onError: (Object _) => answered());
    return asking;
  }

  Future<String?> _ask() async {
    final key = await _read();
    if (key == null) await checkMacKeychain(_storage);
    // Not needed for the answer: a Matrix key the file lacks is looked for
    // again when it is asked for.
    if (key != null && _windows) await _storage.tryAlign();
    return key;
  }

  Future<String?> _read() async {
    final key = await _storage.read(
      key: entry,
      iOptions: _ios,
      mOptions: _mac,
      aOptions: _android,
    );
    return key == null || key.isEmpty ? null : key;
  }

  @override
  Future<void> write(String key) async {
    await _storage.write(
      key: entry,
      value: key,
      iOptions: _ios,
      mOptions: _mac,
      aOptions: _android,
    );
    if (kIsWeb) return;
    // The Android plugin writes in the background, about a tenth of a second
    // later, and has no call that waits for it. Data encrypted before then
    // would be lost with the key if the process died.
    if (defaultTargetPlatform == TargetPlatform.android) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
  }
}

/// Throws where a Mac app may not use the keychain.
///
/// Signed without its keychain entitlement or the profile that allows it, an
/// app that asks for a key is told there is none — the same words as for a
/// key that is really gone, and data encrypted with it would be given up for
/// lost. Only writing says what is wrong (-34018). So this writes, and is
/// called only when a key was not found.
Future<void> checkMacKeychain(FlutterSecureStorage storage) async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.macOS) return;
  const probe = 'keychain_check';
  try {
    await storage.write(
      key: probe,
      value: '1',
      mOptions: KeychainIndexKeys._mac,
    );
    await storage.delete(key: probe, mOptions: KeychainIndexKeys._mac);
  } on PlatformException catch (error) {
    // errSecMissingEntitlement. Anything else says nothing about the read.
    if (error.details == -34018) rethrow;
  }
}

final _keyPattern = RegExp(r'^[0-9a-f]{64}$');

/// Whether [key] has the shape of one [newIndexKey] made.
bool isIndexKey(String? key) => key != null && _keyPattern.hasMatch(key);

/// 256 random bits from the system's generator, in hex.
String newIndexKey() {
  final random = Random.secure();
  return [
    for (var i = 0; i < 32; i++)
      random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ].join();
}

/// Whether the index file is encrypted, and if not, why.
enum IndexEncryption {
  on,

  /// This device has nowhere to keep a key — a Linux desktop without a secret
  /// service, mostly.
  noKeyStore,

  /// Not yet: it is from before encryption and there was no room, no free
  /// moment or no answer from the key store. The app tries again when it starts.
  pending,

  /// Kept in memory only; there is no file.
  noFile,
}

/// The index is encrypted and the store holding its key does not answer now.
/// Nothing is wrong with either; asking again later is the remedy.
class IndexKeyUnavailableException implements Exception {
  const IndexKeyUnavailableException();

  @override
  String toString() => 'The key of the message index cannot be read now';
}

/// The index is encrypted and its key is gone or is not the one it was
/// encrypted with. The file is left as it is.
class IndexUnreadableException implements Exception {
  const IndexUnreadableException({required this.keyMissing});

  /// False when there is a key and it does not fit.
  final bool keyMissing;

  @override
  String toString() => keyMissing
      ? 'The key of the message index is missing'
      : 'The message index does not open with its key';
}

/// Not everything of an account that was removed from this device could be
/// erased yet. What is left is erased by trying again, or at a later start.
class IndexEraseException implements Exception {
  const IndexEraseException([this.cause]);

  final Object? cause;

  @override
  String toString() => 'Not everything could be erased yet';
}
