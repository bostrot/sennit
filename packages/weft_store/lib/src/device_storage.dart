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

  Future<T> _guarded<T>(Future<T> Function() call) {
    if (kIsWeb) return call();
    return switch (defaultTargetPlatform) {
      TargetPlatform.windows => _file.use(call),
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

  /// Windows: puts back what the file lacks and its copy still has, and
  /// brings the copy up to date.
  ///
  /// A file that is gone is replaced as a whole. In one that is there only
  /// [entries] are looked for, which nothing in Sennit ever removes; another
  /// entry the copy still has may be one the user deleted. Returns those of
  /// [entries] that came from the copy.
  ///
  /// Throws [SecretsBusy] when the copy cannot be read and an entry is
  /// [needed] from it.
  Future<Map<String, String>> recover(
    Set<String> entries, {
    required bool needed,
  }) async {
    final Map<String, String>? copy;
    try {
      copy = await _file.inCopy(_plugin.readAll);
    } on SecretsBusy {
      if (needed) rethrow;
      return const {};
    }
    final found = {
      if (copy != null)
        for (final name in entries)
          if (copy[name] case final value? when value.isNotEmpty) name: value,
    };
    if (copy != null && await _file.restoreIfMissing()) {
      debugPrint('weft: keychain: the secrets file is back from its copy');
      return found;
    }
    final there = await readAll();
    found.removeWhere((name, _) => there[name]?.isNotEmpty ?? false);
    try {
      for (final MapEntry(:key, :value) in found.entries) {
        debugPrint('weft: keychain: $key is back from the copy');
        await write(key: key, value: value);
      }
    } on Object catch (error) {
      // They are known all the same, and the copy still has them.
      debugPrint('weft: keychain: not put back: ${error.runtimeType}');
      return found;
    }
    if (there.isNotEmpty || found.isNotEmpty) await _file.refreshCopy();
    return found;
  }

  /// Windows: brings the copy up to date with the file.
  Future<void> refreshCopy() => _file.refreshCopy();

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) => _guarded(
    () => _plugin.read(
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
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) => _guarded(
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
  );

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
  );
}
