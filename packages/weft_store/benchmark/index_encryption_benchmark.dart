import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:weft_store/weft_store.dart';

/// What encrypting the index costs: the one conversion, and every start,
/// search and page of messages after it, next to the same without a key.
///
///   cd packages/weft_store
///   flutter test benchmark/index_encryption_benchmark.dart
///
/// The messages are invented; word frequencies fall off as a language's do.
void main() {
  for (final messages in [50000, 500000]) {
    test('$messages messages', () async {
      final directory = Directory.systemTemp.createTempSync('index-bench');
      addTearDown(() => directory.deleteSync(recursive: true));
      final words = _writePlain(p.join(directory.path, 'weft.db'), messages);

      final report = StringBuffer('BENCH index_encryption $messages msgs');
      final keys = _Keys();
      await _measure(report, 'plain', directory, words, keys, convert: false);

      var longestGap = Duration.zero;
      final gap = Stopwatch()..start();
      final clock = Stopwatch()..start();
      final db = await WeftDatabase.open(
        directoryOverride: directory.path,
        keys: keys,
        convert: true,
        onProgress: (_) {
          if (gap.elapsed > longestGap) longestGap = gap.elapsed;
          gap.reset();
        },
      );
      clock.stop();
      expect(db.encrypted, isTrue);
      expect(SearchStore(db).indexedCount, messages);
      db.dispose();
      report.write(
        '\n  conversion ${clock.elapsedMilliseconds}ms, longest silence '
        '${longestGap.inMilliseconds}ms',
      );
      await _measure(report, 'encrypted', directory, words, keys);
      // ignore: avoid_print
      print(report);
    }, timeout: const Timeout(Duration(minutes: 10)));
  }
}

Future<void> _measure(
  StringBuffer report,
  String label,
  Directory directory,
  List<String> words,
  IndexKeyStore keys, {
  bool convert = true,
}) async {
  Future<WeftDatabase> open() => WeftDatabase.open(
    directoryOverride: directory.path,
    keys: keys,
    convert: convert,
  );
  final starts = <double>[];
  for (var i = 0; i < 5; i++) {
    final clock = Stopwatch()..start();
    final db = await open();
    starts.add(clock.elapsedMicroseconds / 1000);
    db.dispose();
  }
  final db = await open();
  final store = SearchStore(db);
  Future<(double, double)> search(String query) async {
    final times = <double>[];
    for (var i = 0; i < 7; i++) {
      final clock = Stopwatch()..start();
      await store.keywordSearch(query);
      times.add(clock.elapsedMicroseconds / 1000);
    }
    return (times.first, _median(times));
  }

  final common = await search(words[5]);
  final rare = await search(words[15000]);
  final pages = Stopwatch()..start();
  for (var i = 0; i < 50; i++) {
    db.raw.select(
      'SELECT * FROM search_message WHERE chat_id = ? '
      'ORDER BY timestamp DESC LIMIT 60 OFFSET ?',
      ['chat3', i * 60],
    );
  }
  pages.stop();
  db.dispose();
  String ms((double, double) t) =>
      'first ${t.$1.toStringAsFixed(1)}ms then ${t.$2.toStringAsFixed(1)}ms';
  report.write(
    '\n  $label: open ${_median(starts).toStringAsFixed(1)}ms, '
    'common word ${ms(common)}, rare word ${ms(rare)}, '
    '50 pages ${pages.elapsedMilliseconds}ms',
  );
}

double _median(List<double> values) =>
    ([...values]..sort())[values.length ~/ 2];

List<String> _writePlain(String path, int messages) {
  final random = Random(7);
  final words = [
    for (var i = 0; i < 20000; i++)
      String.fromCharCodes([
        for (var j = 0; j < 3 + random.nextInt(8); j++) 97 + random.nextInt(26),
      ]),
  ];
  final db = WeftDatabase.openAt(path);
  final insert = db.raw.prepare(
    'INSERT INTO search_message (event_id, room_id, chat_id, network, '
    'sender_id, timestamp, kind, body, sender_name, chat_title) '
    'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
  );
  db.transaction(() {
    for (var i = 0; i < messages; i++) {
      insert.execute([
        '\$event_$i',
        '!room${i % 200}:example.org',
        'chat${i % 200}',
        'whatsapp',
        '@peer${i % 500}:example.org',
        1700000000000 + i * 1000,
        'text',
        [
          for (var j = 0; j < 12; j++)
            words[(pow(random.nextDouble(), 3) * words.length).floor()],
        ].join(' '),
        'Peer ${i % 500}',
        'Chat ${i % 200}',
      ]);
    }
  });
  insert.close();
  db.dispose();
  return words;
}

class _Keys implements IndexKeyStore {
  String? _key;

  @override
  Future<String?> read() async => _key;

  @override
  Future<void> write(String key) async => _key = key;
}
