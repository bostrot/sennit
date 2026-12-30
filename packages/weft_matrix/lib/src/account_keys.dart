import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:matrix/encryption.dart' as enc;
import 'package:matrix/matrix.dart' as sdk;

import 'key_backup.dart';

/// What a sign-in finds on the account it signed in to.
enum AccountKeysState {
  /// The server did not answer, or not completely. Never the same as [none]:
  /// acting on it would replace keys nobody looked for.
  unknown,

  /// The server says there are no keys, no recovery key and no key backup.
  /// Setting them up replaces nothing.
  none,

  /// This device began setting them up and was stopped halfway. The keys on
  /// the server are the ones it made, and no other device uses them.
  unfinished,

  /// The account has keys and this device does not hold them. Only another
  /// device or the recovery key can unlock them, so the user is asked.
  locked,

  /// This device is signed with the account's keys.
  ready,
}

/// The account's keys, and which ways there are to unlock them.
@immutable
class AccountKeys {
  const AccountKeys(
    this.state, {
    this.hasRecoveryKey = false,
    this.hasOtherDevices = false,
  });

  static const unknown = AccountKeys(AccountKeysState.unknown);

  final AccountKeysState state;

  /// Whether a recovery key exists that opens the account's keys.
  final bool hasRecoveryKey;

  /// Whether another signed-in device holds the keys and can vouch for this
  /// one.
  final bool hasOtherDevices;

  /// Whether to ask the user to unlock the keys. Without a recovery key or
  /// another device the question would have no answer.
  bool get needsAnswer =>
      state == AccountKeysState.locked && (hasRecoveryKey || hasOtherDevices);

  @override
  bool operator ==(Object other) =>
      other is AccountKeys &&
      other.state == state &&
      other.hasRecoveryKey == hasRecoveryKey &&
      other.hasOtherDevices == hasOtherDevices;

  @override
  int get hashCode => Object.hash(state, hasRecoveryKey, hasOtherDevices);

  @override
  String toString() =>
      'AccountKeys(${state.name}, recoveryKey: $hasRecoveryKey, '
      'otherDevices: $hasOtherDevices)';
}

/// A recovery key Sennit made and keeps on this device until the user has
/// saved it.
@immutable
class KeptRecoveryKey {
  const KeptRecoveryKey({
    required this.key,
    required this.deviceId,
    this.masterKey,
    this.earlierKeys = const {},
    this.finished = false,
  });

  /// Null for anything that is not one, a damaged entry included.
  static KeptRecoveryKey? decode(String? source) {
    if (source == null) return null;
    try {
      if (jsonDecode(source)
          case {'key': final String key, 'device': final String device} &&
              final json) {
        return KeptRecoveryKey(
          key: key,
          deviceId: device,
          masterKey: json['master'] as String?,
          earlierKeys: {
            ...?(json['earlier'] as List<Object?>?)?.whereType<String>(),
          },
          finished: json['finished'] == true,
        );
      }
    } on Object {
      // Falls through.
    }
    return null;
  }

  String encode() => jsonEncode({
    'key': key,
    'device': deviceId,
    'master': ?masterKey,
    if (earlierKeys.isNotEmpty) 'earlier': [...earlierKeys],
    'finished': finished,
  });

  final String key;

  /// The device that made it.
  final String deviceId;

  /// The public half of the account key made with it, written down before the
  /// key is uploaded. It is how a setup that was cut off recognises its own
  /// half-made keys.
  final String? masterKey;

  /// The account keys of attempts before this one that were cut off as well.
  /// The server may still have one of them.
  final Set<String> earlierKeys;

  /// Whether [key] is one this device made and never finished setting up.
  bool isUnfinished(String? key) =>
      !finished &&
      key != null &&
      (key == masterKey || earlierKeys.contains(key));

  /// Whether the setup it belongs to went through.
  final bool finished;

  KeptRecoveryKey copyWith({String? masterKey, bool? finished}) =>
      KeptRecoveryKey(
        key: key,
        deviceId: deviceId,
        masterKey: masterKey ?? this.masterKey,
        earlierKeys: earlierKeys,
        finished: finished ?? this.finished,
      );
}

/// Where [KeptRecoveryKey]s are kept: the platform's keychain, in the app.
abstract interface class RecoveryKeyStore {
  Future<KeptRecoveryKey?> read(String userId);
  Future<void> write(String userId, KeptRecoveryKey key);
  Future<void> delete(String userId);
}

/// What the server holds, as far as [accountKeysFrom] needs it.
@immutable
class AccountKeyFacts {
  const AccountKeyFacts({
    this.masterKey,
    this.secrets = const {},
    this.defaultKeyId,
    this.backupKeyCount,
    this.signedDevices = const {},
  });

  /// The public account key other devices are checked against.
  final String? masterKey;

  /// The encrypted secrets in the account's storage, by type.
  final Set<String> secrets;

  /// The storage key a recovery key opens.
  final String? defaultKeyId;

  /// How many message keys the backup holds; null without a backup.
  final int? backupKeyCount;

  /// The devices signed with the account's keys.
  final Set<String> signedDevices;

  bool get isEmpty =>
      masterKey == null &&
      secrets.isEmpty &&
      defaultKeyId == null &&
      backupKeyCount == null;
}

/// The secrets a complete setup stores.
const Set<String> accountSecretTypes = {
  sdk.EventTypes.CrossSigningMasterKey,
  sdk.EventTypes.CrossSigningSelfSigning,
  sdk.EventTypes.CrossSigningUserSigning,
};

/// Reads [facts] for the device [deviceId].
///
/// [kept] is the recovery key this device made, if it did. A half-made setup
/// counts as this device's own only when the account key on the server is one
/// it wrote down before uploading it, no other device was signed
/// with it, and no backup holds anything.
AccountKeys accountKeysFrom(
  AccountKeyFacts facts, {
  required String deviceId,
  KeptRecoveryKey? kept,
}) {
  if (facts.isEmpty) return const AccountKeys(AccountKeysState.none);

  final others = facts.signedDevices.difference({deviceId});
  final signed = facts.signedDevices.contains(deviceId);
  final hasBackupSecret = facts.secrets.contains(sdk.EventTypes.MegolmBackup);
  final complete =
      signed &&
      facts.defaultKeyId != null &&
      facts.secrets.containsAll(accountSecretTypes) &&
      hasBackupSecret &&
      facts.backupKeyCount != null;

  if (!complete &&
      kept != null &&
      kept.deviceId == deviceId &&
      kept.isUnfinished(facts.masterKey) &&
      others.isEmpty &&
      (hasBackupSecret || (facts.backupKeyCount ?? 0) == 0)) {
    return const AccountKeys(AccountKeysState.unfinished);
  }
  return AccountKeys(
    signed ? AccountKeysState.ready : AccountKeysState.locked,
    hasRecoveryKey:
        facts.defaultKeyId != null &&
        facts.secrets.contains(sdk.EventTypes.CrossSigningSelfSigning),
    hasOtherDevices: others.isNotEmpty,
  );
}

/// Looks up and sets up the account's encryption keys.
class AccountEncryption {
  AccountEncryption(this._client, {this.keptKeys});

  final sdk.Client _client;

  /// Without one nothing is set up unasked: a recovery key that cannot be
  /// kept would be lost the moment it is made.
  final RecoveryKeyStore? keptKeys;

  Future<KeptRecoveryKey?> kept() async {
    final userId = _client.userID;
    return userId == null ? null : keptKeys?.read(userId);
  }

  Future<void> forgetKept() async {
    final userId = _client.userID;
    if (userId != null) await keptKeys?.delete(userId);
  }

  /// Asks the server what keys the account has.
  ///
  /// The server, not the SDK's own copy: that one is empty until the first
  /// sync is through, and an empty copy reads as an account without keys.
  /// Anything but a clear answer is [AccountKeysState.unknown].
  Future<AccountKeys> check() async {
    final deviceId = _client.deviceID;
    if (deviceId == null || !_client.encryptionEnabled) {
      return AccountKeys.unknown;
    }
    try {
      final (facts, kept) = await (_facts(), this.kept()).wait;
      return accountKeysFrom(facts, deviceId: deviceId, kept: kept);
    } on Object catch (error) {
      debugPrint('weft: account keys not checked: ${error.runtimeType}');
      return AccountKeys.unknown;
    }
  }

  Future<AccountKeyFacts> _facts() async {
    final userId = _client.userID!;
    final keysFuture = _client.queryKeys({userId: []});
    final backupFuture = _orNull(_client.getRoomKeysVersionCurrent);
    final defaultKeyFuture = _accountData(
      sdk.EventTypes.SecretStorageDefaultKey,
    );
    final secretTypes = [...accountSecretTypes, sdk.EventTypes.MegolmBackup];
    final secretsFuture = Future.wait(secretTypes.map(_accountData));
    final (keys, backup, defaultKey, secrets) = await (
      keysFuture,
      backupFuture,
      defaultKeyFuture,
      secretsFuture,
    ).wait;

    if (keys.failures?.isNotEmpty ?? false) {
      throw StateError('The server could not look up all keys');
    }
    final signingKey = keys.selfSigningKeys?[userId]?.publicKey;
    final defaultKeyId = defaultKey?['key'];
    // The key's own description, which unlocking reads from the local copy.
    if (defaultKeyId is String && defaultKeyId.isNotEmpty) {
      await _accountData(sdk.EventTypes.secretStorageKey(defaultKeyId));
    }
    return AccountKeyFacts(
      masterKey: keys.masterKeys?[userId]?.publicKey,
      secrets: {
        for (final (i, content) in secrets.indexed)
          if (content?['encrypted'] case final Map<Object?, Object?> encrypted
              when encrypted.isNotEmpty)
            secretTypes[i],
      },
      defaultKeyId: defaultKeyId is String && defaultKeyId.isNotEmpty
          ? defaultKeyId
          : null,
      backupKeyCount: backup?.count,
      signedDevices: {
        for (final MapEntry(key: id, value: device)
            in keys.deviceKeys?[userId]?.entries ??
                const <MapEntry<String, sdk.MatrixDeviceKeys>>[])
          if (signingKey != null &&
              (device.signatures?[userId]?.containsKey('ed25519:$signingKey') ??
                  false))
            id,
      },
    );
  }

  /// Account data of [type] from the server, null when it says there is none.
  ///
  /// Also handed to the SDK, whose first sync can leave these entries out.
  Future<Map<String, Object?>?> _accountData(String type) async {
    final content = await _orNull(
      () => _client.getAccountData(_client.userID!, type),
    );
    if (content != null) {
      _client.accountData[type] ??= sdk.BasicEvent(
        type: type,
        content: content,
      );
    }
    return content;
  }

  /// Null only for the server's own "there is none".
  static Future<T?> _orNull<T>(Future<T> Function() ask) async {
    try {
      return await ask();
    } on sdk.MatrixException catch (e) {
      if (e.errcode == 'M_NOT_FOUND') return null;
      rethrow;
    }
  }

  Future<AccountKeysState>? _settling;

  /// Does what can be done without asking the user, and says what is left.
  ///
  /// An account without keys gets them, a setup that was cut off is finished,
  /// and keys this device still holds the recovery key for are unlocked with
  /// it. Keys somebody else made are never touched.
  Future<AccountKeysState> settle() =>
      _settling ??= _settle().whenComplete(() => _settling = null);

  Future<AccountKeysState> _settle() async {
    final keys = await check();
    switch (keys.state) {
      case AccountKeysState.none || AccountKeysState.unfinished
          when keptKeys != null:
        await createRecovery();
        return AccountKeysState.ready;
      case AccountKeysState.locked:
        final kept = await this.kept();
        if (kept == null) return keys.state;
        try {
          await MatrixKeyBackup(_client).restore(kept.key);
          return AccountKeysState.ready;
        } on KeyBackupException {
          return keys.state;
        }
      case AccountKeysState.ready:
        await _noteFinished();
        return keys.state;
      default:
        return keys.state;
    }
  }

  /// Marks a setup as gone through that was cut off right after its last step.
  Future<void> _noteFinished() async {
    final kept = await this.kept();
    if (kept == null || kept.finished || kept.masterKey == null) return;
    if (await _currentMasterKey() != kept.masterKey) return;
    await keptKeys?.write(_client.userID!, kept.copyWith(finished: true));
  }

  KeptRecoveryKey? _making;

  /// Writes down the account key about to be uploaded; called by the session's
  /// client right before it sends it.
  Future<void> noteMasterKey(String? publicKey) async {
    final making = _making;
    if (making == null || publicKey == null) return;
    await _keep(making.copyWith(masterKey: publicKey));
  }

  Future<void> _keep(KeptRecoveryKey key) async {
    _making = key;
    await keptKeys?.write(_client.userID!, key);
  }

  /// Makes the account's keys, a key backup and a recovery key, and returns
  /// the recovery key.
  ///
  /// Keys that already exist are replaced only with [replaceExisting], which
  /// is the user's clear yes; an account that could not be looked up is not
  /// touched without it either.
  Future<String> createRecovery({
    String? passphrase,
    bool replaceExisting = false,
  }) async {
    final encryption = _client.encryption;
    if (encryption == null) {
      throw const KeyBackupException.of(KeyBackupProblem.unavailable);
    }
    // The SDK decides from its own copy of the account; it has to be there.
    await _client.accountDataLoading;
    await _client.firstSyncReceived;

    final before = await kept();
    if (!replaceExisting) {
      switch ((await check()).state) {
        case AccountKeysState.none:
          break;
        case AccountKeysState.unfinished:
          if (await _finish(before!) case final key?) return key;
        case AccountKeysState.unknown:
          throw const KeyBackupException.of(KeyBackupProblem.notChecked);
        case AccountKeysState.locked || AccountKeysState.ready:
          throw const KeyBackupException.of(KeyBackupProblem.alreadySetUp);
      }
    }

    try {
      final key = await runBootstrap(
        SdkBootstrapController(encryption.bootstrap()),
        // What was there is either nothing, this device's own unfinished
        // setup, or something the user said yes to replacing.
        replaceExisting: true,
        passphrase: passphrase,
        onRecoveryKey: (key) => _keep(
          KeptRecoveryKey(
            key: key,
            deviceId: _client.deviceID!,
            earlierKeys: {
              if (before != null && !before.finished) ...{
                ?before.masterKey,
                ...before.earlierKeys,
              },
            },
          ),
        ),
      );
      await _keep(_making!.copyWith(finished: true));
      return key;
    } on Object {
      // Refused before anything was replaced: the key kept until now is still
      // the right one.
      if (before != null &&
          before.masterKey != null &&
          await _currentMasterKey() == before.masterKey) {
        await _keep(before);
      }
      rethrow;
    } finally {
      _making = null;
    }
  }

  Future<String?> _currentMasterKey() async {
    try {
      return (await _facts()).masterKey;
    } on Object {
      return null;
    }
  }

  /// Completes a setup whose secrets are all stored; null when they are not
  /// and the keys have to be made again.
  Future<String?> _finish(KeptRecoveryKey kept) async {
    if (!_client.encryption!.crossSigning.enabled) return null;
    try {
      await _client.initCryptoIdentity(
        reuseExistingStorageRecoveryKeyOrPassphrase: kept.key,
        setupMasterKey: false,
        setupSelfSigningKey: false,
        setupUserSigningKey: false,
      );
    } on enc.InvalidPassphraseException {
      return null;
    }
    await keptKeys?.write(_client.userID!, kept.copyWith(finished: true));
    return kept.key;
  }
}
