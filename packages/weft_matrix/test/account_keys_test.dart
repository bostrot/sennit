import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' show EventTypes;
import 'package:weft_matrix/weft_matrix.dart';

/// What counts as an account without keys, and what as a setup this device
/// may finish. The live half is `integration_test/first_sign_in_test.dart`.
void main() {
  const complete = AccountKeyFacts(
    masterKey: 'master',
    secrets: {
      EventTypes.CrossSigningMasterKey,
      EventTypes.CrossSigningSelfSigning,
      EventTypes.CrossSigningUserSigning,
      EventTypes.MegolmBackup,
    },
    defaultKeyId: 'storage',
    backupKeyCount: 12,
    signedDevices: {'LAPTOP'},
  );
  const kept = KeptRecoveryKey(
    key: 'EsAA',
    deviceId: 'PHONE',
    masterKey: 'master',
  );
  AccountKeysState read(AccountKeyFacts facts, [KeptRecoveryKey? kept]) =>
      accountKeysFrom(facts, deviceId: 'PHONE', kept: kept).state;

  test('only an account with nothing at all has no keys', () {
    expect(read(const AccountKeyFacts()), AccountKeysState.none);
    for (final facts in const [
      AccountKeyFacts(masterKey: 'master'),
      AccountKeyFacts(secrets: {EventTypes.CrossSigningMasterKey}),
      AccountKeyFacts(defaultKeyId: 'storage'),
      AccountKeyFacts(backupKeyCount: 0),
    ]) {
      expect(read(facts), AccountKeysState.locked);
    }
  });

  test('the ways to unlock are the ones that exist', () {
    expect(
      accountKeysFrom(complete, deviceId: 'PHONE'),
      const AccountKeys(
        AccountKeysState.locked,
        hasRecoveryKey: true,
        hasOtherDevices: true,
      ),
    );
    final alone = accountKeysFrom(
      const AccountKeyFacts(masterKey: 'master'),
      deviceId: 'PHONE',
    );
    expect(alone.needsAnswer, isFalse, reason: 'nobody could answer it');
  });

  test('a signed device is done', () {
    expect(
      accountKeysFrom(complete, deviceId: 'LAPTOP').state,
      AccountKeysState.ready,
    );
  });

  group('a half-made setup', () {
    const half = AccountKeyFacts(masterKey: 'master', backupKeyCount: 0);

    test('is this device\'s own when it wrote the key down first', () {
      expect(read(half, kept), AccountKeysState.unfinished);
      expect(
        read(
          half,
          const KeptRecoveryKey(
            key: 'EsBB',
            deviceId: 'PHONE',
            masterKey: 'refused',
            earlierKeys: {'master'},
          ),
        ),
        AccountKeysState.unfinished,
      );
    });

    test('is left alone in every other case', () {
      expect(read(half), AccountKeysState.locked);
      expect(
        read(half, kept.copyWith(masterKey: 'another')),
        AccountKeysState.locked,
      );
      expect(
        read(half, kept.copyWith(finished: true)),
        AccountKeysState.locked,
      );
      expect(
        read(
          half,
          const KeptRecoveryKey(
            key: 'EsAA',
            deviceId: 'OLD PHONE',
            masterKey: 'master',
          ),
        ),
        AccountKeysState.locked,
      );
      expect(
        read(
          const AccountKeyFacts(masterKey: 'master', signedDevices: {'LAPTOP'}),
          kept,
        ),
        AccountKeysState.locked,
        reason: 'another device relies on these keys',
      );
      expect(
        read(
          const AccountKeyFacts(masterKey: 'master', backupKeyCount: 3),
          kept,
        ),
        AccountKeysState.locked,
        reason: 'the backup holds message keys',
      );
    });
  });

  test('a kept key survives being written down', () {
    const key = KeptRecoveryKey(
      key: 'EsAA BBCC',
      deviceId: 'PHONE',
      masterKey: 'master',
      earlierKeys: {'before'},
      finished: true,
    );
    final read = KeptRecoveryKey.decode(key.encode())!;
    expect(read.encode(), key.encode());
    for (final damaged in [null, '', '{', '[]', '{"key": 3}']) {
      expect(KeptRecoveryKey.decode(damaged), isNull);
    }
  });
}
