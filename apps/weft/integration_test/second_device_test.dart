import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:matrix/encryption.dart' as enc;
import 'package:matrix/matrix.dart' as sdk;
import 'package:path/path.dart' as p;
import 'package:weft/app/stores.dart';
import 'package:weft/services/sync/matrix_sync_channel.dart';
import 'package:weft/services/sync/store_sync_local.dart';
import 'package:weft_domain/weft_domain.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_store/weft_store.dart';
import 'package:weft_sync/weft_sync.dart';

/// A second device of one account, confirmed by the first, against the local
/// Synapse from `tooling/docker`: both trust each other at once and after a
/// restart, the secrets come, older messages open in a chat that is already
/// open, and the shared settings can be read.
///
/// Every test makes an account of its own.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final tempRoot = Directory.systemTemp.createTempSync('weft-second-');
  tearDownAll(() {
    if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
  });

  /// The account's first device with a chat of two old messages, each under a
  /// key of its own, and a second device that has just signed in.
  Future<_Account> account() async {
    final name = await _register();
    final first = _Device('first', tempRoot);
    addTearDown(first.close);
    await first.signIn(name);
    await first.session.accountEncryption.createRecovery();

    final roomId = await first.client.createRoom(
      preset: sdk.CreateRoomPreset.privateChat,
    );
    await _until('the room', () => first.client.getRoomById(roomId) != null);
    final room = first.client.getRoomById(roomId)!;
    await room.enableEncryption();
    await _until('encryption', () => room.encrypted);
    await room.sendTextEvent('the older one');
    await first.client.encryption!.keyManager.clearOrUseOutboundGroupSession(
      roomId,
      wipe: true,
    );
    await room.sendTextEvent('the newer one');
    await _until(
      'both keys in the backup',
      () async => (await first.client.getRoomKeysVersionCurrent()).count >= 2,
    );

    final second = _Device('second', tempRoot);
    addTearDown(second.close);
    await second.signIn(name);
    expect(second.session.state, WeftSessionState.unverified);
    await _until('the account', () => second.own?.masterKey != null);
    await _until('its chat', () => second.client.getRoomById(roomId) != null);
    // Asked for by hand: Synapse loses the news of the second device when its
    // keys come in at the moment the first one starts to wait for news.
    await _until('the first device to see the second', () async {
      await first.client.updateUserDeviceKeys(
        additionalUsers: {first.client.userID!},
      );
      return first.own?.deviceKeys[second.id] != null;
    });
    return _Account(first, second, roomId);
  }

  /// Everything a confirmation is for, on both devices.
  Future<void> expectConfirmed(_Account a, MatrixTimelineSource chat) async {
    final _Account(:first, :second) = a;
    await _until(
      'both to trust both',
      () => second.trusts(first) && first.trusts(second),
    );
    await _until('its own signature', () => !second.client.isUnknownSession);
    await _until('all secrets', second.hasSecrets);
    await _until(
      'the open chat to be readable',
      () => {
        'the older one',
        'the newer one',
      }.difference({for (final m in chat.loaded) m.body}).isEmpty,
    );
    await _until(
      'the wait to be over',
      () =>
          !second.session.unlock!.waiting.value &&
          second.session.state == WeftSessionState.ready,
    );

    // Not only until the app is closed.
    await _until(
      'it to be written down',
      () async => await first.stored(second) && await second.stored(first),
    );
    await second.restart();
    expect(second.trusts(first), isTrue);
    expect(second.client.isUnknownSession, isFalse);
    await first.restart();
    expect(first.trusts(second), isTrue);
  }

  for (final asks in ['first', 'second']) {
    for (final scans in ['first', 'second']) {
      _test('the $asks device asks, the $scans one scans', () async {
        final a = await account();
        final chat = await a.second.open(a.roomId);
        final (first, second) = await a.begin(asks: asks);
        final (scanning, showing) = scans == 'first'
            ? (first, second)
            : (second, first);
        await _scan(scanning, showing);
        await showing.acceptQRScanConfirmation();
        await _untilDone(first, second);
        await expectConfirmed(a, chat);
      });
    }

    _test('the $asks device asks, both compare symbols', () async {
      final a = await account();
      final chat = await a.second.open(a.roomId);
      final (first, second) = await a.begin(asks: asks);
      final asking = asks == 'first' ? first : second;
      await chooseVerification(asking, VerificationChoice.emoji);
      await _until(
        'the symbols',
        () =>
            first.state == KeyVerificationState.askSas &&
            second.state == KeyVerificationState.askSas,
      );
      expect(
        first.sasEmojis.map((e) => e.name),
        second.sasEmojis.map((e) => e.name),
      );
      await first.acceptSas();
      await second.acceptSas();
      await _untilDone(first, second);
      await expectConfirmed(a, chat);
    });
  }

  _test('somebody else sees the new device as the account’s own', () async {
    final a = await account();
    final other = _Device('other', tempRoot);
    addTearDown(other.close);
    await other.signIn(await _register());
    final userId = a.first.client.userID!;
    Future<bool> vouchedFor() async {
      await other.client.updateUserDeviceKeys(additionalUsers: {userId});
      return other.client.userDeviceKeys[userId]?.deviceKeys[a.second.id]
              ?.hasValidSignatureChain(verifiedByTheirMasterKey: true) ??
          false;
    }

    expect(await vouchedFor(), isFalse);
    final (first, second) = await a.begin(asks: 'second');
    await _scan(first, second);
    await second.acceptQRScanConfirmation();
    await _untilDone(first, second);
    await _until('the signature', vouchedFor);
  });

  _test('the other device goes offline before it answers', () async {
    final a = await account();
    final chat = await a.second.open(a.roomId);
    final (first, second) = await a.begin(asks: 'second');
    await _scan(second, first);
    await first.acceptQRScanConfirmation();
    a.first.goOffline();

    final waiting = a.second.session.unlock!.waiting;
    await _until('the second device to wait', () => waiting.value);
    await Future<void>.delayed(const Duration(seconds: 5));
    expect(waiting.value, isTrue);
    expect(await a.second.hasSecrets(), isFalse);

    a.first.goOnline();
    await _untilDone(first, second);
    await expectConfirmed(a, chat);
  });

  _test('the app is closed after the scan, before the yes', () async {
    final a = await account();
    final (first, second) = await a.begin(asks: 'second');
    await _scan(second, first);
    await a.second.restart();
    await first.acceptQRScanConfirmation();
    await expectConfirmed(a, await a.second.open(a.roomId));
  });

  _test('a scan the other device refuses confirms nothing', () async {
    final a = await account();
    final (first, second) = await a.begin(asks: 'second');
    await _scan(second, first);
    await first.cancel('m.user');
    await _until(
      'the refusal',
      () => second.state == KeyVerificationState.error,
    );
    await _until('the trust to go', () => !a.second.trusts(a.first));
    await a.second.restart();
    expect(a.second.trusts(a.first), isFalse);
    expect(a.second.client.isUnknownSession, isTrue);
    expect(a.first.trusts(a.second), isFalse);
  });

  _test('an older device list written late does not undo it', () async {
    final a = await account();
    final chat = await a.second.open(a.roomId);
    final (first, second) = await a.begin(asks: 'first');
    final before = a.first.own!.deviceKeys[a.second.id]!;
    final old = jsonEncode(before.toJson());
    await _scan(first, second);
    await second.acceptQRScanConfirmation();
    await _untilDone(first, second);
    // Again when the app has already put it right: on a slow machine that
    // happens between the two.
    await _until('the old one to be stored', () async {
      await a.first.client.database.storeUserDeviceKey(
        a.first.client.userID!,
        a.second.id,
        old,
        false,
        false,
        before.lastActive.millisecondsSinceEpoch,
      );
      return !await a.first.stored(a.second);
    });
    await expectConfirmed(a, chat);
  });

  _test('leaving the page after the scan does not undo it', () async {
    final a = await account();
    final chat = await a.second.open(a.roomId);
    final (first, second) = await a.begin(asks: 'second');
    await _scan(second, first);
    leaveVerification(second);
    await first.acceptQRScanConfirmation();
    leaveVerification(first);
    await _untilDone(first, second);
    await expectConfirmed(a, chat);
  });

  _test('shared settings come once the key does, and only where on', () async {
    final a = await account();
    final phone = WeftStores.inMemory();
    final tablet = WeftStores.inMemory();
    addTearDown(phone.dispose);
    addTearDown(tablet.dispose);
    phone.settings.setString(WeftSettings.themeMode, 'dark');
    expect(await _sync(a.first, phone).run(), SyncOutcome.synced);

    final sync = _sync(a.second, tablet);
    final channel = MatrixSyncChannel(a.second.client);
    await _until('the shared copy', () => channel.read(kSyncEventType) != null);
    // Heard of before it can be opened: that is what the question goes by.
    expect(await sync.run(), SyncOutcome.noKey);

    final arrived = a.second.session.unlock!.arrivals.first;
    final (first, second) = await a.begin(asks: 'second');
    await _scan(first, second);
    await second.acceptQRScanConfirmation();
    await arrived.timeout(const Duration(seconds: 20));
    // Off, nothing has been written here.
    expect(tablet.settings.getString(WeftSettings.themeMode), isNull);
    expect(await sync.run(), SyncOutcome.synced);
    expect(tablet.settings.getString(WeftSettings.themeMode), 'dark');
  });
}

const _homeserver = String.fromEnvironment(
  'WEFT_HOMESERVER',
  defaultValue: 'localhost:8008',
);
const _password = 'weft-test-password';

/// A test that survives the SDK's own timers: some look into the database
/// again a minute after a confirmation, when the device is long switched off.
void _test(String what, Future<void> Function() body) => test(what, () {
  final over = Completer<void>();
  runZonedGuarded(
    () async {
      await body();
      if (!over.isCompleted) over.complete();
    },
    (error, stack) {
      if (over.isCompleted || '$error'.contains('closed')) return;
      over.completeError(error, stack);
    },
  );
  return over.future;
}, timeout: const Timeout(Duration(minutes: 2)));

DeviceSync _sync(_Device device, WeftStores stores) => DeviceSync(
  channel: MatrixSyncChannel(device.client),
  local: StoreSyncLocal(
    stores,
    onSettingsChanged: () {},
    onMergesChanged: () {},
  ),
  deviceId: device.label,
);

class _Account {
  _Account(this.first, this.second, this.roomId);

  final _Device first;
  final _Device second;
  final String roomId;

  /// Starts a confirmation on the device named [asks] and accepts it on the
  /// other. The sides come back as the first and the second device's.
  Future<(enc.KeyVerification, enc.KeyVerification)> begin({
    required String asks,
  }) async {
    final (asking, asked) = asks == 'first' ? (first, second) : (second, first);
    final request = asked.client.onKeyVerificationRequest.stream.first;
    final mine = (await asking.session.startVerification())!;
    asking.session.followVerification(mine, () {});
    final theirs = await request.timeout(const Duration(seconds: 20));
    asked.session.followVerification(theirs, () {});
    await theirs.acceptVerification();
    await _until(
      'both to choose',
      () =>
          mine.state == KeyVerificationState.askChoice &&
          theirs.state == KeyVerificationState.askChoice,
    );
    return asks == 'first' ? (mine, theirs) : (theirs, mine);
  }
}

class _Device {
  _Device(this.label, Directory root)
    : _path = p.join(root.path, '$label-${_count++}.sqlite');

  static int _count = 0;

  final String label;
  final String _path;
  late WeftMatrixSession session;

  sdk.Client get client => session.client;
  String get id => client.deviceID!;
  sdk.DeviceKeysList? get own => client.userDeviceKeys[client.userID];

  bool trusts(_Device other) => own?.deviceKeys[other.id]?.verified ?? false;

  /// Whether [trusts] would still hold after a restart.
  Future<bool> stored(_Device other) async =>
      (await client.database.getUserDeviceKeys(
        client,
      ))[client.userID]?.deviceKeys[other.id]?.signed ??
      false;

  Future<bool> hasSecrets() async {
    final encryption = client.encryption!;
    return await encryption.crossSigning.isCached() &&
        await encryption.keyManager.isCached();
  }

  Future<void> _start() async {
    session = WeftMatrixSession(
      clientName: 'weft-$label',
      canScanQr: true,
      databaseOverride: () async => sdk.MatrixSdkDatabase.init(
        'weft-$label',
        database: await openWeftSqfliteDatabase(_path),
      ),
    );
    await session.initialize();
  }

  Future<void> signIn(String name) async {
    await _start();
    await session.checkHomeserver(_homeserver);
    await session.loginWithPassword(username: name, password: _password);
    await client.firstSyncReceived;
  }

  Future<void> restart() async {
    await session.dispose();
    await _start();
    await client.accountDataLoading;
    await client.userDeviceKeysLoading;
  }

  Future<MatrixTimelineSource> open(String roomId) async {
    final source = MatrixTimelineSource(
      timeline: await client.getRoomById(roomId)!.getTimeline(),
      network: ChatNetwork.matrix,
      ownUserId: client.userID,
    );
    addTearDown(source.dispose);
    return source;
  }

  void goOffline() {
    client.backgroundSync = false;
    unawaited(client.abortSync());
  }

  void goOnline() => client.backgroundSync = true;

  Future<void> close() => session.dispose();
}

Future<String> _register() async {
  final name = 'second${DateTime.now().microsecondsSinceEpoch}';
  final response = await http.post(
    Uri.parse('http://$_homeserver/_matrix/client/v3/register'),
    body: jsonEncode({
      'username': name,
      'password': _password,
      'inhibit_login': true,
      'auth': {'type': 'm.login.dummy'},
    }),
  );
  expect(response.statusCode, 200, reason: response.body);
  return name;
}

Future<void> _scan(
  enc.KeyVerification scanning,
  enc.KeyVerification showing,
) async {
  await chooseVerification(
    scanning,
    VerificationChoice.scanQr,
    qrBytes: verificationQrBytes(showing),
  );
  await _until(
    'the question after the scan',
    () => showing.state == KeyVerificationState.confirmQRScan,
  );
}

Future<void> _untilDone(enc.KeyVerification a, enc.KeyVerification b) => _until(
  'both sides to be through',
  () =>
      a.state == KeyVerificationState.done &&
      b.state == KeyVerificationState.done,
);

Future<void> _until(String what, FutureOr<bool> Function() reached) async {
  final waited = Stopwatch()..start();
  while (!await reached()) {
    if (waited.elapsed > const Duration(seconds: 25)) {
      fail('Waited in vain for $what');
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}
