import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'secret_service_native.dart'
    if (dart.library.js_interop) 'secret_service_web.dart';
import 'secrets_file_native.dart'
    if (dart.library.js_interop) 'secrets_file_web.dart';
import 'secrets_unavailable.dart';

/// The name of the entry with the Matrix database's key.
const String kMatrixDatabaseKeyEntry = 'matrix_database_key';

/// The name of the entry with the message index's key.
const String kIndexKeyEntry = 'index_database_key';

/// The entries whose loss costs a database.
const _databaseKeys = {kIndexKeyEntry, kMatrixDatabaseKeyEntry};

/// The storage plugin, made to say when it could not look.
///
/// On the desktop it does not: on Windows it reports a file it cannot read as
/// one without entries, and on Linux a keyring that stays locked and no
/// keyring at all come as the same error. Here the first two throw
/// [SecretsBusy] and the last [SecretServiceMissing], before the plugin could
/// change anything. On other platforms every call goes straight through.
class DeviceStorage extends FlutterSecureStorage {
  DeviceStorage(
    this._plugin, {
    SecretsFile? file,
    Future<bool?> Function()? serviceThere,
  }) : _file = file ?? SecretsFile(),
       _serviceThere = serviceThere ?? secretServiceThere;

  /// [storage] itself when it is one already.
  factory DeviceStorage.over(FlutterSecureStorage storage) =>
      storage is DeviceStorage ? storage : DeviceStorage(storage);

  final FlutterSecureStorage _plugin;
  final SecretsFile _file;
  final Future<bool?> Function() _serviceThere;

  bool get _windows =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

  Future<T> _guarded<T>(Future<T> Function() call, {bool writes = false}) {
    if (kIsWeb) return call();
    return switch (defaultTargetPlatform) {
      TargetPlatform.windows => _file.use(call, writes: writes),
      TargetPlatform.linux => _asked(call),
      _ => call(),
    };
  }

  /// The question to the session bus that has no answer yet. The start reads
  /// many entries at once; they need it asked once.
  Future<bool?>? _asking;

  Future<T> _asked<T>(Future<T> Function() call) async {
    final asking = _asking ??= _serviceThere().whenComplete(
      () => _asking = null,
    );
    final there = await asking;
    if (there == false) throw const SecretServiceMissing();
    try {
      return await call();
    } on PlatformException catch (error) {
      // The plugin's codes for what the secret service answered.
      final locked = error.code == 'KeyringLocked';
      if (!locked && error.code != 'Libsecret error') rethrow;
      debugPrint('weft: keychain: ${error.code}');
      // Without a bus there is no service on it, but a locked keyring is one.
      if (there == null && !locked) throw const SecretServiceMissing();
      throw const SecretsBusy();
    }
  }

  /// Windows: gives the file back what its copy still has of the database
  /// keys, and brings the copy up to date; see [SecretsFile.align].
  Future<void> align() async {
    if (!_windows) return;
    await _file.align(
      keep: _databaseKeys,
      readAll: _plugin.readAll,
      write: (key, value) => _plugin.write(key: key, value: value),
    );
  }

  /// [align] where the answer is known already, and another time will do.
  Future<void> tryAlign() async {
    try {
      await align();
    } on Object catch (error) {
      debugPrint('weft: keychain: the copy waits: ${error.runtimeType}');
    }
  }

  /// Windows: removes the damaged file and what the copy has of entries that
  /// were deleted.
  Future<void> forgetLeftovers() async {
    if (_windows) await _file.forgetLeftovers();
  }

  /// A database key, on Windows. Null only when neither the file nor its copy
  /// has it, because the database is given up for lost then.
  Future<String?> _databaseKey(Future<String?> Function() read) async {
    Object? damage;
    try {
      final key = await _file.use(read);
      if (key != null && key.isNotEmpty) return key;
    } on SecretsUnavailable {
      rethrow;
    } on Object catch (error) {
      damage = error;
    }
    await align();
    final key = await _file.use(read);
    if (key != null && key.isNotEmpty) return key;
    if (damage != null) Error.throwWithStackTrace(damage, StackTrace.current);
    return null;
  }

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) {
    Future<String?> ask() => _plugin.read(
      key: key,
      iOptions: iOptions,
      aOptions: aOptions,
      lOptions: lOptions,
      webOptions: webOptions,
      mOptions: mOptions,
      wOptions: wOptions,
    );
    return _windows && _databaseKeys.contains(key)
        ? _databaseKey(ask)
        : _guarded(ask);
  }

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    await _guarded(
      () => _plugin.write(
        key: key,
        value: value,
        iOptions: iOptions,
        aOptions: aOptions,
        lOptions: lOptions,
        webOptions: webOptions,
        mOptions: mOptions,
        wOptions: wOptions,
      ),
      writes: true,
    );
    // At once: until then the file is the only place that has it.
    if (_databaseKeys.contains(key)) await tryAlign();
  }

  @override
  Future<bool> containsKey({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) => _guarded(
    () => _plugin.containsKey(
      key: key,
      iOptions: iOptions,
      aOptions: aOptions,
      lOptions: lOptions,
      webOptions: webOptions,
      mOptions: mOptions,
      wOptions: wOptions,
    ),
  );

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) => _guarded(
    () => _plugin.delete(
      key: key,
      iOptions: iOptions,
      aOptions: aOptions,
      lOptions: lOptions,
      webOptions: webOptions,
      mOptions: mOptions,
      wOptions: wOptions,
    ),
    writes: true,
  );

  @override
  Future<Map<String, String>> readAll({
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) => _guarded(
    () => _plugin.readAll(
      iOptions: iOptions,
      aOptions: aOptions,
      lOptions: lOptions,
      webOptions: webOptions,
      mOptions: mOptions,
      wOptions: wOptions,
    ),
  );

  @override
  Future<void> deleteAll({
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) => _guarded(
    () => _plugin.deleteAll(
      iOptions: iOptions,
      aOptions: aOptions,
      lOptions: lOptions,
      webOptions: webOptions,
      mOptions: mOptions,
      wOptions: wOptions,
    ),
    writes: true,
  );
}
