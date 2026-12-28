import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:weft/app/matrix_database_keys.dart';
import 'package:weft_matrix/weft_matrix.dart';
import 'package:weft_store/weft_store.dart';

/// The Matrix database's key in the real key store of an Android device that
/// has no account: it replaces the key.
///
///     flutter build apk --debug
///     flutter test integration_test/matrix_database_key_test.dart -d DEVICE
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a key is on the disk when the write is over', (tester) async {
    await tester.runAsync(() async {
      final support = await getApplicationSupportDirectory();
      final saved = File(
        p.join(support.parent.path, 'shared_prefs', 'FlutterSecureStorage.xml'),
      );
      final secrets = SecretStore();
      final seen = <String>{};
      for (var i = 0; i < 20; i++) {
        final clock = Stopwatch()..start();
        await secrets.writeMatrixDatabaseKey('$i'.padLeft(64, '0'));
        clock.stop();
        // ignore: avoid_print
        print('kept after ${clock.elapsedMilliseconds} ms');
        final entry = RegExp(
          '_matrix_database_key">([^<]*)<',
        ).firstMatch(saved.readAsStringSync());
        expect(entry, isNotNull);
        expect(seen.add(entry!.group(1)!), isTrue);
        expect(await secrets.readMatrixDatabaseKey(), endsWith('$i'));
      }
    });
  }, skip: !Platform.isAndroid);

  testWidgets('a plain database is encrypted and opens again', (tester) async {
    await tester.runAsync(() async {
      final support = await getApplicationSupportDirectory();
      final folder = Directory(p.join(support.path, 'matrix-key-test'));
      if (folder.existsSync()) folder.deleteSync(recursive: true);
      folder.createSync();
      addTearDown(() => folder.deleteSync(recursive: true));
      final path = p.join(folder.path, 'weft.sqlite');
      final plain = await openWeftSqfliteDatabase(path);
      await plain.execute('CREATE TABLE t (v TEXT)');
      await plain.execute(
        'WITH RECURSIVE c(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM c '
        'WHERE i < 200000) '
        "INSERT INTO t SELECT i || ' ' || hex(randomblob(50)) FROM c",
      );
      await plain.close();

      for (var start = 0; start < 2; start++) {
        final clock = Stopwatch()..start();
        final db = await openWeftMatrixDatabase(
          path,
          keys: KeychainMatrixDatabaseKeys(),
          onPlain: () => fail('It is not encrypted'),
        );
        // ignore: avoid_print
        print('open after ${clock.elapsedMilliseconds} ms');
        final rows = await db.rawQuery('SELECT count(*) AS n FROM t');
        expect(rows.single['n'], 200000);
        await db.close();
      }
    });
  }, skip: !Platform.isAndroid);
}
