import 'dart:io';

import 'package:firebase_messaging/firebase_messaging.dart' show RemoteMessage;
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:weft/services/notifications/background_push.dart';
import 'package:weft_matrix/weft_matrix.dart';

import 'support/background_process.dart';

/// A background start whose keychain has no key for the Matrix database. The
/// push and the daemon share the one boot, so a push stands for both.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a background start leaves a Matrix database without its key where it '
      'is', () async {
    // Where the keychain of this test keeps a new key: on Android one that is
    // not seen saved puts the database back, whatever the setting.
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final device = BackgroundDevice();
    addTearDown(device.dispose);
    final path = p.join(device.folder.path, 'matrix', 'weft.sqlite');
    final elsewhere = _Keys();
    await (await openWeftMatrixDatabase(path, keys: elsewhere)).close();
    final before = File(path).readAsBytesSync();

    // The real session, only without the native library.
    var opened = false;
    debugBackgroundSession = ({required databaseKeys, required mayStartOver}) {
      opened = true;
      return WeftMatrixSession(
        databaseKeys: databaseKeys,
        mayStartOver: mayStartOver,
        withEncryption: false,
      );
    };
    addTearDown(() => debugBackgroundSession = null);

    await runFirebaseBackgroundPush(
      const RemoteMessage(
        data: {'room_id': '!a:example.org', 'event_id': r'$event'},
      ),
    );
    expect(opened, isTrue);
    expect(File(path).readAsBytesSync(), before);
    expect(
      Directory(p.dirname(path)).listSync().map((f) => p.basename(f.path)),
      isNot(contains(contains('unreadable'))),
    );
    expect(
      File(p.join(device.folder.path, 'waiting_pushes.json')).existsSync(),
      isTrue,
      reason: 'the push waits',
    );
  });
}

class _Keys implements MatrixDatabaseKeyStore {
  String? _key;

  @override
  Future<String?> read() async => _key;

  @override
  Future<void> write(String key) async => _key = key;
}
