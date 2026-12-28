import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:weft_matrix/src/database_key.dart';
import 'package:weft_matrix/src/database_native.dart';

import 'database_1_0_52.dart' as released;

/// A key several processes share, as they share the keychain.
class FileKeys implements MatrixDatabaseKeyStore {
  FileKeys(this.path, {this.writeDelay = Duration.zero});

  final String path;
  final Duration writeDelay;

  @override
  Future<String?> read() async {
    final file = File(path);
    return file.existsSync() ? file.readAsStringSync() : null;
  }

  @override
  Future<void> write(String key) async {
    await Future<void>.delayed(writeDelay);
    File('$path.$pid').writeAsStringSync(key);
    File('$path.$pid').renameSync(path);
  }
}

/// A process of its own that opens a Matrix database: the app started twice.
class MatrixDatabaseProcess {
  MatrixDatabaseProcess._(this._process)
    : _lines = StreamIterator(
        _process.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            // 1.0.52 prints lines of its own.
            .where((line) => line.startsWith('#'))
            .map((line) => line.substring(1)),
      );

  final Process _process;
  final StreamIterator<String> _lines;

  /// Builds the program into [folder] and returns its path. Plain Dart, so it
  /// takes seconds; and not `dart run`, which puts its libraries in place
  /// again at every start, under whoever is using them.
  static Future<String> build(String folder) async {
    final flutter =
        Platform.environment['FLUTTER_ROOT'] ??
        Platform.resolvedExecutable.split('${p.separator}bin').first;
    final built = await Process.run(
      p.join(flutter, 'bin', 'cache', 'dart-sdk', 'bin', 'dart'),
      [
        'build',
        'cli',
        '--target',
        p.join('test', 'support', 'matrix_database_process.dart'),
        '--output',
        folder,
      ],
    );
    if (built.exitCode != 0) throw StateError('${built.stdout}${built.stderr}');
    return p.join(folder, 'bundle', 'bin', 'matrix_database_process');
  }

  /// With [released], the process opens databases as Sennit 1.0.52 does.
  static Future<MatrixDatabaseProcess> start(
    String program, {
    bool released = false,
  }) async {
    final process = await Process.start(program, [if (released) '1.0.52']);
    unawaited(process.stderr.drain<void>());
    return MatrixDatabaseProcess._(process);
  }

  /// Opens the database at [path], notes [value] in it if there is one, and
  /// closes it: `rows N`, `rows N, plain` or `error …`.
  Future<String> open(String path, String keyPath, {String? value}) {
    _process.stdin.writeln(jsonEncode([path, keyPath, value]));
    return _answer();
  }

  Future<String> _answer() async =>
      await _lines.moveNext() ? _lines.current : 'gone';

  void freeze() => _process.kill(ProcessSignal.sigstop);
  void thaw() => _process.kill(ProcessSignal.sigcont);
  void kill() => _process.kill(ProcessSignal.sigkill);
}

Future<void> main(List<String> arguments) async {
  await for (final line
      in stdin.transform(utf8.decoder).transform(const LineSplitter())) {
    final [path, keyPath, value] = jsonDecode(line) as List;
    var plain = false;
    try {
      final keys = FileKeys(keyPath as String);
      final db = arguments.isEmpty
          ? await openWeftMatrixDatabase(
              path as String,
              keys: keys,
              log: (line) => plain |= line.contains('not encrypted'),
            )
          : await released.openWeftMatrixDatabase(path as String, keys: keys);
      if (value != null) await db.insert('t', {'v': value as String});
      final rows = await db.rawQuery('SELECT count(*) AS n FROM t');
      await db.close();
      stdout.writeln('#rows ${rows.first['n']}${plain ? ', plain' : ''}');
    } on Object catch (error) {
      stdout.writeln('#error ${error.runtimeType}');
    }
  }
}
