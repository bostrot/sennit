/// The Matrix database with the app started twice, which Linux and Windows
/// allow: two real processes, one of which can be frozen or killed.
@TestOn('!windows')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart'
    show OpenDatabaseOptions, databaseFactoryFfi;
import 'package:weft_matrix/weft_matrix.dart';

import 'support/matrix_database_process.dart';

void main() {
  late Directory programs;
  late String program;
  late Directory dir;
  late String path;
  late String keyPath;
  late MatrixDatabaseProcess one;
  late MatrixDatabaseProcess two;

  setUpAll(() async {
    programs = Directory.systemTemp.createTempSync('weft_program_');
    program = await MatrixDatabaseProcess.build(programs.path);
  });

  tearDownAll(() => programs.deleteSync(recursive: true));

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('weft_db_');
    path = p.join(dir.path, 'weft.sqlite');
    keyPath = p.join(dir.path, 'key');
    one = await MatrixDatabaseProcess.start(program);
    two = await MatrixDatabaseProcess.start(program);
  });

  tearDown(() {
    one.kill();
    two.kill();
    dir.deleteSync(recursive: true);
  });

  Future<void> plainInstall(String path, int rows) async {
    final db = await openWeftSqfliteDatabase(path);
    await db.execute('CREATE TABLE t (v TEXT)');
    await db.execute(
      'WITH RECURSIVE c(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM c '
      'WHERE i < $rows) '
      "INSERT INTO t SELECT i || ' ' || hex(randomblob(50)) FROM c",
    );
    await db.close();
  }

  bool isPlain(String path) {
    final head = File(path).openSync();
    try {
      return String.fromCharCodes(head.readSync(15)) == 'SQLite format 3';
    } finally {
      head.closeSync();
    }
  }

  /// Waits until the copy of a conversion has [bytes].
  Future<void> copying(int bytes) async {
    final copy = File('$path.new');
    final waited = Stopwatch()..start();
    while (!copy.existsSync() || copy.lengthSync() < bytes) {
      expect(waited.elapsed, lessThan(const Duration(seconds: 30)));
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
  }

  const many = 250000; // About 30 MB.

  test('a second start during the conversion waits for it', () async {
    await plainInstall(path, many);
    final first = one.open(path, keyPath, value: 'from the first');
    await copying(1);
    final second = two.open(path, keyPath, value: 'from the second');
    expect(await first, 'rows ${many + 1}');
    expect(await second, 'rows ${many + 2}');
    expect(isPlain(path), isFalse);
  });

  test('a process that is only suspended keeps its lock', () async {
    await plainInstall(path, many);
    final first = one.open(path, keyPath);
    await copying(1);
    one.freeze();
    // As old as a minute of sleep would make whatever tells its age.
    for (final file in dir.listSync().whereType<File>()) {
      if (!file.path.contains('.new')) {
        file.setLastModifiedSync(DateTime(2020));
      }
    }
    var over = false;
    final second = two.open(path, keyPath).then((answer) {
      over = true;
      return answer;
    });
    await Future<void>.delayed(const Duration(seconds: 2));
    expect(over, isFalse);
    one.thaw();
    expect(await first, 'rows $many');
    expect(await second, 'rows $many');
    expect(isPlain(path), isFalse);
  });

  test('a process killed during the conversion leaves everything', () async {
    await plainInstall(path, many);
    final first = one.open(path, keyPath);
    await copying(1);
    one.kill();
    expect(await first, 'gone');
    expect(isPlain(path), isTrue);
    expect(await two.open(path, keyPath), 'rows $many');
    expect(isPlain(path), isFalse);
  });

  test(
    'no write is lost when both start at the same moment',
    () async {
      for (var round = 0; round < 40; round++) {
        final path = p.join(dir.path, '$round.sqlite');
        final keyPath = p.join(dir.path, '$round.key');
        await plainInstall(path, 3000);
        final answers = await Future.wait([
          one.open(path, keyPath, value: 'from the first'),
          two.open(path, keyPath, value: 'from the second'),
        ]);
        expect(answers..sort(), ['rows 3001', 'rows 3002'], reason: '$round');
        expect(await two.open(path, keyPath), 'rows 3002', reason: '$round');
        expect(isPlain(path), isFalse);
      }
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  // Those versions know nothing of today's lock, and encrypt the file where it
  // lies.
  group('beside 1.0.52', () {
    late MatrixDatabaseProcess old;

    setUp(() async {
      old = await MatrixDatabaseProcess.start(program, released: true);
    });
    tearDown(() => old.kill());

    /// Makes the lock as old as a minute without a touch would.
    void ageLock() => File(
      '$path.lock',
    ).setLastModifiedSync(DateTime.now().subtract(const Duration(minutes: 2)));

    test('started during the conversion, it waits', () async {
      await plainInstall(path, many);
      final first = one.open(path, keyPath, value: 'from today');
      await copying(1);
      final second = old.open(path, keyPath, value: 'from 1.0.52');
      expect(await first, 'rows ${many + 1}');
      expect(await second, 'rows ${many + 2}');
      expect(await two.open(path, keyPath), 'rows ${many + 2}');
      expect(isPlain(path), isFalse);
    });

    test(
      'no write is lost, whichever starts first',
      () async {
        for (var round = 0; round < 30; round++) {
          final path = p.join(dir.path, '$round.sqlite');
          final keyPath = p.join(dir.path, '$round.key');
          await plainInstall(path, 3000);
          final (first, second) = round.isEven ? (one, old) : (old, one);
          final answers = [first.open(path, keyPath, value: 'from the first')];
          await Future<void>.delayed(Duration(milliseconds: round));
          answers.add(second.open(path, keyPath, value: 'from the second'));
          expect(
            await Future.wait(answers),
            everyElement(startsWith('rows 300')),
            reason: '$round',
          );
          expect(await two.open(path, keyPath), 'rows 3002', reason: '$round');
        }
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test('a conversion that was killed costs neither anything', () async {
      await plainInstall(path, many);
      final first = one.open(path, keyPath);
      await copying(1);
      one.kill();
      expect(await first, 'gone');
      ageLock();
      expect(await old.open(path, keyPath, value: 'a'), 'rows ${many + 1}');
      expect(await two.open(path, keyPath), 'rows ${many + 1}');
      expect(isPlain(path), isFalse);
    });

    test('a conversion suspended past its minute replaces nothing', () async {
      await plainInstall(path, many);
      final first = one.open(path, keyPath);
      await copying(1);
      one.freeze();
      ageLock();
      final second = old.open(path, keyPath, value: 'from 1.0.52');
      await Future<void>.delayed(const Duration(seconds: 2));
      one.thaw();
      await first;
      expect(await second, startsWith('rows'));
      expect(await two.open(path, keyPath), 'rows ${many + 1}');
    });
  });

  // Closing a file drops this process's locks on it, whoever took them. Seen
  // to open the file and look, the app lost the lock of its open connection,
  // and the other process replaced the file under it.
  test('looking at a file keeps the lock of whoever has it open', () async {
    await plainInstall(path, 100);
    final inUse = await databaseFactoryFfi.openDatabase(
      path,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    await inUse.rawQuery('SELECT count(*) FROM t');
    final again = await openWeftMatrixDatabase(path, keys: _NoKeychain());
    await again.close();

    expect(await two.open(path, keyPath), 'rows 100, plain');
    await inUse.insert('t', {'v': 'written meanwhile'});
    await inUse.close();
    expect(await two.open(path, keyPath), 'rows 101');
    expect(isPlain(path), isFalse);
  });
}

class _NoKeychain implements MatrixDatabaseKeyStore {
  @override
  Future<String?> read() async => throw StateError('no keychain');

  @override
  Future<void> write(String key) async => throw StateError('no keychain');
}
